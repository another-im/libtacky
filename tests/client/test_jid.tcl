# Unit tests for tacky/xmpp's jid.tcl (RFC 7622): parsing, the part limits, the
# characters a localpart may not hold, and the preparation JIDs are
# compared by.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp
# The core's text tables (NFC, the PRECIS check): every build that runs
# this suite has them, and jid.tcl uses them once loaded.
package require tacky::core

# -- parsing -------------------------------------------------------------------

test jid-parts {a JID splits into localpart, domain and resource, and a bare one may carry Tacky's ?query} -body {
    set j "Alice@Example.com/Phone 1"
    list [jid username $j] [jid domain $j] [jid resource $j] [jid bare $j] \
        [jid query room@muc.example?join] [jid noquery room@muc.example?join]
} -result {Alice Example.com {Phone 1} Alice@Example.com join room@muc.example}

test jid-domain-only-and-no-dot {a bare domain is a JID, and a domain needs no dot} -body {
    list [jid valid example.com] [jid valid localhost] [jid valid localhost/res]
} -result {1 1 1}

test jid-invalid-shapes {an empty part, two @, a space in a localpart or domain, a trailing slash are no JIDs} -body {
    lmap j {"" @example.com a@b@c "a b@example.com" "a@exa mple.com" a@example.com/ /res} { jid valid $j }
} -result {0 0 0 0 0 0 0}

# -- RFC 7622 3.2-3.4: at most 1023 bytes a part ----------------------------------

test jid-part-limits {each part is at most 1023 bytes of UTF-8: 1023 passes, 1024 does not, and a multi-byte character counts its bytes} -body {
    set ok [string repeat a 1023]
    set long [string repeat a 1024]
    set wide [string repeat é 512]
    list [jid valid $ok@example.com] [jid valid $long@example.com] \
        [jid valid a@example.com/$ok] [jid valid a@example.com/$long] \
        [jid valid a@[string repeat b 1020].com] [jid valid $wide@example.com] \
        [jid why $long@example.com]
} -result {1 0 1 0 0 0 {the localpart is longer than 1023 bytes}}

test jid-memo-keeps-no-string-longer-than-a-jid \
    {a string longer than any JID (3071 bytes) is answered and never memoised, so a flood of long peer-sent "JIDs" holds no memory; a short one still is (the audit of 2026-10-26 #12)} -body {
    set before [expr {[array size ::jid::Parsed] + [array size ::jid::Valid]
                      + [array size ::jid::Norm] + [array size ::jid::Comp]}]
    set pad [string repeat x 4000]
    set answers {}
    for {set i 0} {$i < 50} {incr i} {
        set j u$i@$pad.example
        lappend answers [jid valid $j] [jid bare $j/r] [jid norm u$i@example.com/$pad]
    }
    set after [expr {[array size ::jid::Parsed] + [array size ::jid::Valid]
                     + [array size ::jid::Norm] + [array size ::jid::Comp]}]
    set ok [jid valid short-memo-probe@example.com]
    list [lsort -unique [lmap {v b n} $answers { set v }]] \
        [expr {[string length [lindex $answers 1]] > 4000}] \
        [expr {$after - $before}] $ok [info exists ::jid::Valid(short-memo-probe@example.com)]
} -result {0 1 0 1 1}

# -- RFC 7622 3.3.1: what a localpart may not hold ---------------------------------

test jid-localpart-forbidden-characters {a localpart with " & ' : < > is no JID, and neither is a control character anywhere} -body {
    set out [lmap c {\" & ' : < >} { jid valid "a${c}b@example.com" }]
    lappend out [jid valid "a\x01b@example.com"] [jid valid "a@example.com/r\x7f"] \
        [jid valid "a@example.com/it's: <fine> & \"so\""]
} -result {0 0 0 0 0 0 0 0 1}

test jid-noncharacters-are-no-jid {a Unicode noncharacter (U+FDD0..U+FDEF, U+FFFE and U+FFFF of any plane), which PRECIS disallows in every part (RFC 8264 9.14), makes a JID invalid wherever it is; the characters beside them are fine (interop #29 batch 7c, repro-fuzz-3)} -body {
    set out {}
    foreach c [list \uFDD0 \uFDEF \uFFFE \uFFFF \U0001FFFE \U0010FFFF] {
        lappend out [jid valid "fuzz${c}@example.com"] [jid valid "a@ex${c}ample.com"] [jid valid "a@example.com/r${c}"]
    }
    lappend out [jid why "fuzz\uFDD0@example.com"]
    # (U+FDF0, a ligature, is a compatibility form a localpart may not
    # hold since 1.3.0, and U+1FFFD is unassigned: both in a resource
    # now, U+1F600 for the latter.)
    lappend out [jid valid "fuzz\uFDCF@example.com"] [jid valid "fuzz@example.com/\uFDF0\uFFFD"] [jid valid "a@example.com/\U0001F600"]
} -result [list {*}[lrepeat 18 0] {the localpart has a noncharacter} 1 1 1]

# -- the preparation JIDs are compared by ---------------------------------------------

test jid-norm-localpart-and-domain-fold-case {localpart and domain are lower-cased, Unicode letters too; the resource keeps its case} -body {
    list [jid norm "ÄNNE@ÖÖ.Example/Phone"] [jid norm "JÜRI@Example.COM"]
} -result {änne@öö.example/Phone jüri@example.com}

test jid-norm-width-mapping {fullwidth forms in a localpart and domain are their ASCII (PRECIS width mapping)} -body {
    jid norm "Ａｌｉｃｅ@ｅxample.com"
} -result alice@example.com

test jid-norm-domain-dots {a final dot is dropped, and the ideographic full stops are dots} -body {
    list [jid norm alice@example.com.] [jid norm "alice@example。com"] [jid norm "example．com"]
} -result {alice@example.com alice@example.com example.com}

test jid-norm-keeps-a-labels-and-comparisons-equate-them {norm keeps an xn-- label as written, lower-cased, so keys stored by 0.9.9-alpha1 still match, while matches-bare, forMe and fromMe compare it as the Unicode it spells (RFC 7622 3.2)} -body {
    list [jid norm user@xn--bcher-kva.example] [jid norm user@XN--MNCHEN-3YA.DE] \
        [jid matches-bare user@xn--bcher-kva.example user@Bücher.example/x] \
        [jid forMe user@münchen.de user@xn--mnchen-3ya.de/r] \
        [jid fromMe user@XN--MNCHEN-3YA.DE user@münchen.de/r] \
        [jid matches-bare user@xn--bcher-kva.example user@xn--mnchen-3ya.de]
} -result {user@xn--bcher-kva.example user@xn--mnchen-3ya.de 1 1 1 0}

test jid-bad-a-label-is-invalid {an xn-- label that is not punycode makes the JID invalid rather than compared wrongly} -body {
    list [jid valid user@xn--a-bé.example] [jid valid user@xn--.example] [catch {jid norm user@xn--99999999999999.example}]
} -result {0 0 1}

test jid-norm-resource-spaces {a resource's non-ASCII spaces are U+0020 (OpaqueString), nothing else changes} -body {
    jid norm "room@muc.example/Ann B　C"
} -result {room@muc.example/Ann B C}

test jid-comparisons-use-the-preparation {matches-bare, forMe and fromMe compare prepared forms, not raw case-blind strings} -body {
    set me "Ａnne@Example.com/res"
    list [jid matches-bare anne@example.com $me] \
        [jid forMe Anne@EXAMPLE.com $me] [jid forMe anne@example.com/res $me] \
        [jid forMe anne@example.com/RES $me] \
        [jid fromMe ANNE@example.com. $me] [jid fromMe anne@example.com/other $me]
} -result {1 1 1 0 1 0}

test jid-norm-is-idempotent {norm of a normed JID is itself} -body {
    set out {}
    foreach j {"ÄNNE@xn--bcher-kva.example./R x" "Ａ@Ｂ.c" user@example.com} {
        set n [jid norm $j]
        lappend out [expr {[jid norm $n] eq $n}]
    }
    set out
} -result {1 1 1}

test jid-account-shape {valid-account wants a localpart, no resource and a domain of hostname labels} -body {
    lmap j {user@example.com example.com user@example.com/r "user@exa,mple.com" user@bücher.example} {
        jid valid-account $j
    }
} -result {1 0 0 0 1}

test jid-account-ip-literal {an account at a server of one's own or a test one: localhost, an IPv4 address, a bracketed IPv6 one (anotherim-js #228); a malformed literal is not} -body {
    lmap j {alice@localhost alice@127.0.0.1 alice@\[::1\] alice@\[2001:db8::5\] alice@\[::ffff:127.0.0.1\]
            alice@\[1:2:3:4:5:6:7:8\] alice@\[::1::2\] alice@\[1.2.3.4\] alice@\[12345::1\] alice@\[1:2:3\] alice@\[::ffff:300.0.0.1\]} {
        jid valid-account $j
    }
} -result {1 1 1 1 1 1 0 0 0 0 0}

# RFC 7622 forbids only space and " & ' / : < > @ in a localpart, so `?` is a
# user's to take, and ejabberd and Prosody route such a user. Until 1.2.0
# the localpart class refused it and `myserver.org?x@evil.com` parsed as the
# bare domain myserver.org with Tacky's own ?query `x@evil.com`: a remote
# user named so was our server, or a gateway, to every module that compared
# `jid bare` with a domain (the review of 2026-11-07, H1).
test jid-question-mark-in-a-localpart {a ? in a localpart is the user's: myserver.org?x@evil.com is the user myserver.org?x at evil.com, never the bare domain myserver.org with a query; a ?query still follows a bare domain or a bare JID} -body {
    set j myserver.org?x@evil.com/r
    list [jid bare $j] [jid username $j] [jid domain $j] [jid resource $j] [jid query $j] \
        [jid valid $j] [jid matches-bare $j myserver.org] [jid norm "A?B@Evil.com"] \
        [jid bare room@muc.example?join] [jid query room@muc.example?join] \
        [jid domain muc.example?x] [jid query muc.example?x] [jid valid-account a?b@example.com]
} -result {myserver.org?x@evil.com myserver.org?x evil.com r {} 1 0 a?b@evil.com room@muc.example join muc.example x 1}

test jid-prepared-form-is-judged-too {a JID clean as written whose prepared form holds a separator (a fullwidth ／ ＠ ： maps to the ASCII one under norm) is not valid, and valid-account refuses it; a fullwidth letter is fine} -body {
    lmap j [list "..\uFF0F..\uFF0Fx@evil.tld" "a\uFF0Fb@x" "ju\uFF20liet@x" "c\uFF1Ajuliet@x" "a@x\uFF0Fy" "\uFF21nne@example.com"] {
        list [jid valid $j] [jid valid-account $j]
    }
} -result {{0 0} {0 0} {0 0} {0 0} {0 0} {1 1}}


# -- NFC and PRECIS by the core's tables (since 1.3.0) ---------------------------

test jid-nfc-equates-composed-and-decomposed {a JID written decomposed is the precomposed one under norm, compared and matches-bare, in every part} -body {
    set d "Caf\u0065\u0301@b\u0065\u0301.example/t\u0065\u0301"
    set c "caf\u00e9@b\u00e9.example/t\u00e9"
    list [expr {[jid norm $d] eq $c}] [jid matches-bare $d $c] [jid valid $d] \
        [expr {[jid compared $d] eq [jid compared $c]}]
} -result {1 1 1 1}

test jid-rfc7622-examples {RFC 7622 3.5's JIDs: ß is a letter of its own (fußball is not fussball), Σ is σ under norm while ς stays, a ♚ resource is fine; henryⅣ (a compatibility form) is no JID we write, though one received is taken} -body {
    list [jid valid fußball@example.com] \
        [expr {[jid norm fußball@example.com] eq [jid norm fussball@example.com]}] \
        [jid valid π@example.com] [jid norm Σ@example.com/foo] [jid norm ς@example.com/foo] \
        [jid valid king@example.com/♚] [jid why king@example.com/♚] [jid valid henryⅣ@example.com] \
        [jid why henryⅣ@example.com] [jid valid-account henryⅣ@example.com]
} -result [list 1 0 1 σ@example.com/foo ς@example.com/foo 1 {} 1 \
    {the localpart has a compatibility form (RFC 8264 9.17)} 0]

# The review's examples (FABLE-REVIEW M1): what stringprep's nodeprep and
# resourceprep pass and PRECIS refuses -- a middle dot not between two l, a
# katakana middle dot without kana, a tatweel, a Hangul filler or jamo, an
# unassigned or default-ignorable code point, a joiner out of context.
set jid_precis_refused [list a͸@example.com juliet@example.com/foo­ juliet@ex‍ample.com \
    ᄀ@example.com room@muc.example/ـnick "room@muc.example/a · b" room@muc.example/x・y \
    room@muc.example/ㅤ a·b@example.com]

test jid-precis-disallowed-code-points {a code point PRECIS refuses in every class makes no JID we write in any part (why names it, valid-account refuses it); a PRECIS-valid one passes} -body {
    list [lmap j $::jid_precis_refused { expr {[jid why $j] ne ""} }] \
        [lmap j [list a͸@example.com ᄀ@example.com a·b@example.com] { jid valid-account $j }] \
        [jid why juliet@example.com/〇] [jid why l·l@example.com] [jid why "room@muc.example/ア・イ"]
} -result {{1 1 1 1 1 1 1 1 1} {0 0 0} {} {} {}}

test jid-receive-gate-takes-what-stringprep-passes {the receive gate (valid) refuses no part for PRECIS alone: an occupant or contact a stringprep server named so is a JID, prepared the same (NFC) (FABLE-REVIEW M1)} -body {
    list [lmap j $::jid_precis_refused { jid valid $j }] \
        [expr {[jid norm "room@muc.example/a · b"] eq "room@muc.example/a · b"}] \
        [expr {[jid norm "room@muc.example/té"] eq "room@muc.example/té"}]
} -result {{1 1 1 1 1 1 1 1 1} 1 1}

test jid-precis-lets-a-localparts-symbols-through {a symbol or punctuation in a localpart, which IdentifierClass refuses but the servers' nodeprep registers, is still a JID we write; a fullwidth letter is width-mapped before the compatibility check} -body {
    lmap j [list ♚@example.com "¿que?@example.com" Ａnne@example.com] {
        list [jid valid $j] [jid why $j]
    }
} -result {{1 {}} {1 {}} {1 {}}}

# -- the memo of the pure answers ------------------------------------------------

test jid-memo-answers-as-the-parse-does {a JID asked again is answered from the memo as the first time, invalid ones and errors included} -body {
    set out {}
    foreach round {1 2} {
        lappend out [list [jid valid a@b/c] [jid valid "a b@c"] [jid bare A@B/r] \
            [jid norm A@B/r] [jid compared a@xn--mnchen-3ya.de] [jid resource a@b/x?y] \
            [jid query a@b?join] [catch {jid bare a@b@c} e] $e [catch {jid norm a@xn--99999999999999.de} e] $e]
    }
    expr {[lindex $out 0] eq [lindex $out 1] ? [lindex $out 0] : $out}
} -result {1 0 A@B a@b/r a@münchen.de x?y join 1 {Invalid JID: a@b@c} 1 {Invalid JID: a@xn--99999999999999.de}}

test jid-memo-is-bounded {the memo empties once it holds MEMO_MAX strings, and answers the same after} -body {
    set max $::jid::MEMO_MAX
    for {set i 0} {$i < $max + 10} {incr i} { jid valid user$i@example.com }
    list [expr {[array size ::jid::Valid] + [array size ::jid::Parsed] <= $max}] \
        [jid valid user1@example.com] [jid valid "user 1@example.com"]
} -result {1 1 0}

# -- XEP-0106 --------------------------------------------------------------------

test jid-escape-and-unescape-are-xep-0106s {the XEP's own examples: the ten characters escaped, a backslash only where it would read as an escape, and each read back} -body {
    set out {}
    foreach t {{space cadet} {call me "ishmael"} {at&t guy} d'artagnan /.fanboy ::foo:: <foo> user@host
            {c:\net} {c:\\net} {c:\cool stuff} {c:\5commas} {\5c} {\3and\2is\5@example.com} Ünï%} {
        lappend out [jid escape $t]
        if {[jid unescape [jid escape $t]] ne $t} { lappend out "NOT $t" }
    }
    set out
} -result [list {space\20cadet} {call\20me\20\22ishmael\22} {at\26t\20guy} {d\27artagnan} {\2f.fanboy} {\3a\3afoo\3a\3a} \
    {\3cfoo\3e} {user\40host} {c\3a\net} {c\3a\\net} {c\3a\cool\20stuff} {c\3a\5c5commas} {\5c5c} \
    {\5c3and\2is\5\40example.com} Ünï%]

test jid-escape-exact-is-reversed-exactly {every text comes back from its exact escape byte for byte, capitals, %, the backslash, what is not ASCII and what reads as an escape included; the escape itself is one no server changes (preparing it leaves it as it is)} -body {
    set bad {}
    foreach t [list "" bob Bob BOB a.b_c-d {a b} {a@b.c} {50%} {a\b} {\62ob} {\5c} "É" "\U1F600x" AbCdEfGhIjK abcdefghijk \
            {=+~!$*(),;[]^{}|`#?} "tab\there" "\u00e9\u0301" {a/b} {"q"} {<&'>:} ] {
        set e [jid escape_exact $t]
        if {[jid unescape_exact $e] ne $t} { lappend bad [list back $t] }
        if {$e ne "" && [jid norm $e@example.com] ne "$e@example.com"} { lappend bad [list folded $t] }
        if {![regexp {^[\x21-\x7e]*$} $e] || [regexp {[A-Z%@/:<>&'"]} $e]} { lappend bad [list bytes $t $e] }
    }
    list $bad [jid escape_exact Bob] [jid escape_exact AbC] [jid escape_exact {a\b%}] [jid unescape_exact {\42ob}] \
        [expr {[jid escape_exact Bob] ne [jid escape_exact bob]}]
} -result {{} {\42ob} {\41b\43} {a\5cb\25} Bob 1}

test jid-unescape-exact-refuses-what-is-no-escape {a backslash that begins no escape, and bytes that are no UTF-8, are errors; another spelling of a text is read, for the caller to write back and compare} -body {
    list [catch {jid unescape_exact {a\zz}}] [catch {jid unescape_exact "a\\"}] [catch {jid unescape_exact {\ff\fe}}] \
        [jid unescape_exact {\62ob}] [expr {[jid escape_exact [jid unescape_exact {\62ob}]] eq {\62ob}}]
} -result {1 1 1 bob 0}

test jid-escape-refuses-a-space-at-an-end {XEP-0106 lets no localpart begin or end with \20} -body {
    list [catch {jid escape " a"}] [catch {jid escape "a "}] [jid escape ""]
} -result {1 1 {}}
