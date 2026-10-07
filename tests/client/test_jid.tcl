# Unit tests for tacky/xmpp's jid.tcl (RFC 7622): parsing, the part limits, the
# characters a localpart may not hold, and the preparation JIDs are
# compared by.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp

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

# -- RFC 7622 3.3.1: what a localpart may not hold ---------------------------------

test jid-localpart-forbidden-characters {a localpart with " & ' : < > is no JID, and neither is a control character anywhere} -body {
    set out [lmap c {\" & ' : < >} { jid valid "a${c}b@example.com" }]
    lappend out [jid valid "a\x01b@example.com"] [jid valid "a@example.com/r\x7f"] \
        [jid valid "a@example.com/it's: <fine> & \"so\""]
} -result {0 0 0 0 0 0 0 0 1}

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

