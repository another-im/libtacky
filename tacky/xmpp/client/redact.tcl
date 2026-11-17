# The redactions every log and trace goes through: jlog's lines and stanza
# dumps (log_redact), and the traces tacky_bg and tacky_call report. Plain
# text in, text out; nothing here knows a stanza. Sourced by tacky/xmpp/client/client.tcl; the
# package tacky::redact (lib/libtacky) until 2026-10-07, when the front
# end's own bgerror that needed it without backend went.
namespace eval ::tacky::redact {
    # errorInfo prints the failing commands with their arguments; a method
    # handed a password, a PIN or a secret carries it as
    # -secret/-password, `account add` a FAST token as -token/-fast_token
    # and an OAuth one as -oauth_token/-oauth_refresh_token (XEP-0493; a
    # token endpoint's JSON answer names them access_token and
    # refresh_token, the PKCE secret is code_verifier, a registered
    # client's secret is client_secret (oauth_client_secret on the
    # account), the sign-in a host carries across a reload, verifier and
    # all, is oauth_pending (oauth_begin's answer, oauth_finish's option,
    # since 1.2.16), and `account
    # oauth_finish` gets the authorization code as -code, though not Tcl's
    # own `return -code error`), and `storage
    # unlock` the key and device key -- and, on a store split into two
    # tiers (2026-10-20), the main tier's presence key K2 as -mainKey and
    # -mainDeviceKey, which with data.keys opens the DEK of every archive
    # and is what the split keeps off the device's readable files (`split`,
    # `set_pin` and `set_device_key` take them too; until the review of
    # 2026-10-20 they went into a trace in the clear beside a blanked
    # -key) -- so all of them are
    # blanked before a trace is logged or put on the front-end wire -- as
    # options, and as the JSON keys of a frame the embedded backend's
    # Tcl_EvalObjv puts into errorInfo whole. A message's text (`message
    # send` and `edit`'s -body, `send_file`'s -desc) goes the same way: it
    # is the user's, and under OMEMO plaintext the server never sees. A
    # value is read as the word of a Tcl list it is (`word`), whatever
    # braces or backslashes it holds. An account's proxy
    # (`socks5://user:pass@host:port`, account.tcl) and the route dict a
    # connection is handed as -proxy carry its login: blanked whole. So is
    # `matrix backup_restore`'s -recovery_key (since 1.3.0): it opens every
    # room key in the account's backup.
    variable secretKeys {secret|password|proxy|passphrase|pin|token|preauth|fast_token|oauth_token|oauth_refresh_token|access_token|refresh_token|client_secret|oauth_client_secret|code_verifier|oauth_pending|code(?!\s+(?:ok|error|return|break|continue)\M)|key|recovery_key|deviceKey|mainKey|mainDeviceKey|body|desc}
}

# The one redaction of an aesgcm:// URL (XEP-0454 §4, ROBOTS.md rule 6), of
# an aescbc:// one (file.tcl: a XEP-0448 aes-256-cbc source, since 1.2.5) and
# of a Matrix file's mxc:// one (matrix.tcl: the fragment holds its key, iv
# and hash), for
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
    set text [regsub -all -nocase {((?:aesgcm|aescbc|mxc):(?://|\\/\\/)(?:[^\s#"'<>{}\\]|\\/)*)#[^\s"'<>{}\\]+} \
        $text {\1#<redacted>}]
    set text [regsub -all -nocase {((?:aesgcm|aescbc|mxc)%3A%2F%2F(?:[^\s#%"'<>{}\\&]|%(?!23)[0-9a-f]{2})*)(%23|#)[^\s"'<>{}\\&]+} \
        $text {\1\2<redacted>}]
    uriParams [oauthParams $text]
}

# The URL of a refused redirect ("redirect refused: URL", tacky/http's
# redirect.tcl, in a transfer's error a log line quotes): its scheme and
# host (and port), `/…` for whatever followed, as log_url shows any URL a
# log line names (the TG5B review of 1.2.14, L3: a redirect's target is as
# often a signed path as the slot it came from). The userinfo is dropped.
proc ::tacky::redact::refusedRedirects {text} {
    regsub -all -command -nocase {(redirect refused: )([a-z][a-z0-9+.-]*://)([^\s/?#"'<>{}\\]*)([^\s"'<>{}\\]*)} $text \
        {apply {{all lead scheme auth rest} {
            set host [lindex [split $auth @] end]
            # a closing parenthesis after it is the line's (file.tcl's
            # "PUT status=... (ERROR)"), kept
            set close [expr {[string index $rest end] eq ")" ? ")" : ""}]
            if {$close ne ""} { set rest [string range $rest 0 end-1] }
            string cat $lead [string tolower $scheme] $host [expr {$rest ne "" ? "/…" : ""}] $close
        }}}
}

# The invitation credentials an xmpp: URI carries (XEP-0147 query
# components, XEP-0401's `?roster;preauth=T;ibr=y` and `?register;preauth=T`,
# a room's `?join;password=T`, an `ibr-token=`): each value becomes
# `<redacted>`, up to the next `;`, `#`, `&`, space, quote or angle
# bracket; the rest of the URI stays (audit 2026-11-02 W2-3).
proc ::tacky::redact::uriParams {text} {
    regsub -all -nocase {([?;](?:preauth|password|ibr-token)=)(?!<redacted>)[^;#&\s'"<>{}\\]+} \
        $text {\1<redacted>}
}

# The typed-dict and plain word pairs a Matrix key travels in through a
# callback's arguments into errorInfo (matrix.tcl: a room key's
# `session_key {s <base64>}`, a file key's JWK `k {s <base64>}`, or the
# same with the value bare): the base64 becomes `<redacted>`, the shape
# stays. A key word counts only as a whole list word (at the start, or
# after a space or an opening brace) and only before a value of
# MIN_KEY_WORD base64 characters or more, so `foreach k $list` or a `k`
# inside another word is left as it is (audit 2026-11-02, F2's
# "For other owners").
namespace eval ::tacky::redact {
    variable keyWords {session_key|k}
    variable MIN_KEY_WORD 16
}
proc ::tacky::redact::keyWords {text} {
    variable keyWords
    variable MIN_KEY_WORD
    set b64 "\[A-Za-z0-9+/=_-\]{$MIN_KEY_WORD,}"
    set typed [string map [list @K $keyWords @V $b64] {(^|[\s\{])(@K)(\s+\{s\s+)@V(\})}]
    set text [regsub -all -- $typed $text {\1\2\3<redacted>\4}]
    set plain [string map [list @K $keyWords @V $b64] {(^|[\s\{])(@K)(\s+)@V(?=[\s\}]|$)}]
    regsub -all -- $plain $text {\1\2\3<redacted>}
}

# The values keyWords blanks, for trace's recurrence pass.
proc ::tacky::redact::keyWordValues {text} {
    variable keyWords
    variable MIN_KEY_WORD
    set b64 "(\[A-Za-z0-9+/=_-\]{$MIN_KEY_WORD,})"
    set re [string map [list @K $keyWords @V $b64] {(?:^|[\s\{])(?:@K)\s+(?:\{s\s+)?@V(?=[\s\}]|$)}]
    lmap {- v} [regexp -all -inline -- $re $text] { set v }
}

# The OAuth credentials a redirect URL carries (RFC 6749 §4.1.2, §4.2.2):
# `access_token`, `code`, `refresh_token` and `id_token` as query or
# fragment parameters -- ejabberd's page puts the token in the query of the
# URL the host hands to `account oauth_finish -url`. Each value becomes
# `<redacted>`, up to the next `&`, `#`, space, quote, brace, backslash or
# angle bracket; the parameter names and the rest of the URL stay.
proc ::tacky::redact::oauthParams {text} {
    regsub -all -nocase {([?&#;](?:access_token|code|refresh_token|id_token)=)(?!<redacted>)[^&#\s"'<>{}\\]+} \
        $text {\1<redacted>}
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
    set json [string map [list @K $secretKeys] {("(?:@K)"\s*:\s*)"(?:[^"\\]|\\.)*"}]
    set text [options $text $secretKeys {<redacted>}]
    set text [regsub -all -nocase -- $json $text {\1"<redacted>"}]
    set text [keyWords $text]
    set text [url $text]
    if {[llength $vals]} {
        set text [string map [concat {*}[lmap v $vals {list $v {[redacted]}}]] $text]
    }
    return $text
}

# One word of a Tcl list -- how errorInfo prints a command and its
# arguments -- starting at index `at` of `text`: braced (braces nest, a
# backslash quotes the character after it), double-quoted, or bare, with
# backslashes quoting the characters after them (`smiley\ :\}\ face`, how
# `list` writes a value whose braces do not balance). Returns {end value}:
# the index just past the word, and its text with the quoting undone. A
# regular expression that allowed one level of braces (until 2026-10-02)
# left the rest of a two-level body, or of a backslash-quoted one, in the
# trace.
proc ::tacky::redact::word {text at} {
    set n [string length $text]
    set c [string index $text $at]
    if {$c eq "\{"} {
        set depth 0
        for {set i $at} {$i < $n} {incr i} {
            switch -exact -- [string index $text $i] {
                "\\" { incr i }
                "\{" { incr depth }
                "\}" {
                    if {[incr depth -1] == 0} {
                        return [list [expr {$i + 1}] [string range $text [expr {$at + 1}] [expr {$i - 1}]]]
                    }
                }
            }
        }
        return [list $n [string range $text [expr {$at + 1}] end]]
    }
    if {$c eq "\""} {
        for {set i [expr {$at + 1}]} {$i < $n} {incr i} {
            switch -exact -- [string index $text $i] {
                "\\" { incr i }
                "\"" {
                    return [list [expr {$i + 1}] [string range $text [expr {$at + 1}] [expr {$i - 1}]]]
                }
            }
        }
        return [list $n [string range $text [expr {$at + 1}] end]]
    }
    for {set i $at} {$i < $n} {incr i} {
        set ch [string index $text $i]
        if {$ch eq "\\"} { incr i; continue }
        if {[string is space $ch]} break
    }
    set raw [string range $text $at [expr {$i - 1}]]
    if {[string first "\\" $raw] >= 0} {
        catch {set raw [subst -nocommands -novariables $raw]}
    }
    return [list $i $raw]
}

# Every `-key value` in `text` whose key is one of `keys` (a regular
# expression alternation), the value read as the list word it is, replaced
# by `with`; a key inside a value already replaced is not looked at again.
proc ::tacky::redact::options {text keys with} {
    set pat [string map [list @K $keys] {-(?:@K)\s+}]
    set out ""
    set at 0
    foreach span [regexp -all -inline -indices -nocase -- $pat $text] {
        lassign $span s e
        if {$s < $at} continue
        incr e
        lassign [word $text $e] end -
        append out [string range $text $at [expr {$e - 1}]] $with
        set at $end
    }
    append out [string range $text $at end]
    return $out
}

# The values a trace names that are blanked wherever they recur: those of
# the options and JSON keys in valueKeys (a message's text and caption, the
# passwords, passphrases, secrets and tokens, a host's device keys K1 and
# K2, a Matrix key backup's recovery key), and the fragment of every aesgcm:// URL. Not -key or -pin: `setting set -key` names a setting, and
# a PIN is too short to look for. A value shorter than MIN_VALUE characters
# is not looked for elsewhere (a "1" or an "ok" would shred the trace; the
# option form above still blanks it where it is named), nor is one that is
# a frame's source text (`$var`, `[cmd]`) or already redacted. Longest
# first, so a value inside another is not cut out of it first.
namespace eval ::tacky::redact {
    variable valueKeys {secret|password|proxy|passphrase|token|fast_token|oauth_token|oauth_refresh_token|access_token|refresh_token|client_secret|oauth_client_secret|code_verifier|oauth_pending|code(?!\s+(?:ok|error|return|break|continue)\M)|recovery_key|deviceKey|mainKey|mainDeviceKey|body|desc}
    variable MIN_VALUE 4
}
proc ::tacky::redact::values {text} {
    variable valueKeys
    variable MIN_VALUE
    set found {}
    set pat [string map [list @K $valueKeys] {-(?:@K)\s+}]
    foreach span [regexp -all -inline -indices -nocase -- $pat $text] {
        lassign $span - e
        lassign [word $text [incr e]] - v
        lappend found $v
    }
    # A JSON string's value as written, and as it reads: `\"`, `\\`, `\/`,
    # `\n`, `\t` and a `\uXXXX` (any non-ASCII character on the wire) undone,
    # so a value an error quotes in the clear is found as well.
    set json [string map [list @K $valueKeys] {"(?:@K)"\s*:\s*"((?:[^"\\]|\\.)*)"}]
    foreach {- v} [regexp -all -inline -nocase -- $json $text] {
        lappend found $v
        if {![catch {subst -nocommands -novariables $v} plain]} { lappend found $plain }
    }
    foreach {- v} [regexp -all -inline -nocase \
            {(?:aesgcm|aescbc|mxc)(?::(?://|\\/\\/)|%3A%2F%2F)[^\s#"'<>{}\\]*?(?:#|%23)([^\s"'<>{}\\&]+)} $text] {
        lappend found $v
    }
    lappend found {*}[keyWordValues $text]
    foreach {- v} [regexp -all -inline -nocase \
            {[?;](?:preauth|password|ibr-token)=([^;#&\s'"<>{}\\]+)} $text] {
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
