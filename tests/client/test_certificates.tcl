# Certificates that do not verify (CERTPIN, account.tcl's header): the
# session's report becomes `account <CertificateUntrusted>`, the two answers
# (trust_certificate, ignore_certificate_errors) are stored per account and
# host and reach the next dial as -tls-overrides, and a certificate that
# changed under a pin is flagged. The real conn and client over the
# recording stand-in for the session (mock_session.tcl); what the verifier
# does with the overrides is Rust's and is tested in the stream core's
# certtrust.rs and tests/stream_tls.rs and the tacky::core::net::tls suite.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mocksession

set SHA1 [join [lrepeat 32 AB] :]
set SHA2 [join [lrepeat 32 CD] :]
set SHA3 [join [lrepeat 32 EF] :]

set common {
    -modes direct
    -setup {
        # The emits recorded on their way through (not in place of them, as
        # -capture-emit does: the replies the suite waits on are emits too).
        set ::_emitted {}
        oo::objdefine tacky method emit {module event args} {
            lappend ::_emitted [list $module $event {*}$args]
            next $module $event {*}$args
        }
        mocksession::install
        tacky account add -acc user@example.com -password secret
        wait_call tacky account exists -acc user@example.com
        tacky account enable -acc user@example.com
        set ::h [mocksession::last]
    }
    -cleanup {
        set ::tacky_account::CERT_IGNORE_SECONDS [expr {7 * 86400}]
        mocksession::uninstall
        catch {oo::objdefine tacky deletemethod emit}
    }
}

# The session refusing the server's certificate, and the failure behind it.
proc refuse {h sha {reason self_signed} {host example.com}} {
    mocksession::event $h [dict create type certificate_untrusted host $host reason $reason \
        sha256 $sha subject CN=$host issuer CN=$host not_before 1700000000 \
        not_after 1800000000 detail "invalid peer certificate: UnknownIssuer"]
    mocksession::event $h {type conn_error reason "invalid peer certificate: UnknownIssuer" condition "" retry_in_ms 1000}
}

# The <CertificateUntrusted> emits so far, each as its args dict.
proc untrusted {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "account" && [lindex $e 1] eq "<CertificateUntrusted>"} {
            lappend out [lrange $e 2 end]
        }
    }
    return $out
}

proc overrides {h} { dict get [mocksession::config $h] -tls-overrides }

tacky_test cert-refusal-is-an-event {a refused certificate is <CertificateUntrusted> with what a user needs to decide} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        set e [lindex [untrusted] 0]
        list [llength [untrusted]] [dict get $e -acc] [dict get $e -source] [dict get $e -host] \
            [dict get $e -reason] [expr {[dict get $e -sha256] eq $::SHA1}] [dict get $e -subject] \
            [dict get $e -not_after] [dict get $e -changed] [dict get $e -previous_sha256] \
            [dict get $e -exception_ended]
    } -result {1 user@example.com xmpp example.com self_signed 1 CN=example.com 1800000000 0 {} 0}

tacky_test cert-refusal-asked-once-per-retry-run {the session's retries do not ask again; a different certificate does} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        refuse $::h $::SHA1
        refuse $::h $::SHA1 expired
        refuse $::h $::SHA2
        lmap e [untrusted] { list [string range [dict get $e -sha256] 0 1] [dict get $e -reason] }
    } -result {{AB self_signed} {AB expired} {CD self_signed}}

tacky_test cert-trust-reconnects-with-the-pin {trust_certificate stores the pin and the next dial carries it; the stream then comes up} \
    {*}$common \
    -body {
        set before [overrides $::h]
        refuse $::h $::SHA1
        mocksession::clear $::h
        set r [wait_call tacky account trust_certificate -acc user@example.com -host Example.COM \
            -sha256 [string tolower [string map {: ""} $::SHA1]]]
        set calls [mocksession::calls $::h]
        mocksession::event $::h {type state state connected}
        mocksession::event $::h {type ready jid user@example.com/r resumed 0}
        set list [wait_call tacky account certificates -acc user@example.com]
        list $before [expr {[dict get $r sha256] eq $::SHA1}] [dict get $r host] \
            [expr {"configure" in $calls && "connect" in $calls}] \
            [expr {[overrides $::h] eq [list [dict create host example.com sha256 $::SHA1]]}] \
            [[tacky client user@example.com] conn state] \
            [llength $list] [dict get [lindex $list 0] host] [dict get [lindex $list 0] ignore_until] \
            [dict get [lindex $list 0] expired] [expr {[dict get [lindex $list 0] trusted_at] > 0}]
    } -result {{} 1 example.com 1 1 connected 1 example.com 0 0 1}

tacky_test cert-changed-under-a-pin-is-flagged {a certificate other than the pinned one is reported as changed, naming the pin} \
    {*}$common \
    -body {
        wait_call tacky account trust_certificate -acc user@example.com -host example.com -sha256 $::SHA1
        refuse $::h $::SHA2
        set e [lindex [untrusted] end]
        list [dict get $e -changed] [expr {[dict get $e -previous_sha256] eq $::SHA1}] \
            [expr {[dict get $e -sha256] eq $::SHA2}]
    } -result {1 1 1}

tacky_test cert-ignore-for-seven-days {ignore_certificate_errors answers the end a week ahead and the next dial carries it, bound to the certificate the report showed} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        set t0 [clock seconds]
        set until [wait_call tacky account ignore_certificate_errors -acc user@example.com -host example.com]
        set o [lindex [overrides $::h] 0]
        set l [lindex [wait_call tacky account certificates -acc user@example.com] 0]
        list [expr {$until - $t0 >= 7 * 86400 && $until - $t0 <= 7 * 86400 + 5}] \
            [dict get $o host] [expr {[dict get $o ignore_until] == $until}] [dict exists $o sha256] \
            [expr {[dict get $o ignore_sha256] eq $::SHA1}] \
            [dict get $l expired] [expr {[dict get $l ignore_sha256] eq $::SHA1}] [dict get $l sha256]
    } -result {1 example.com 1 0 1 0 1 {}}

tacky_test cert-ignore-binds-the-last-shown {two certificates refused on the host: the exception is for the one the last report showed} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        refuse $::h $::SHA2
        wait_call tacky account ignore_certificate_errors -acc user@example.com -host EXAMPLE.com
        expr {[dict get [lindex [overrides $::h] 0] ignore_sha256] eq $::SHA2}
    } -result 1

# A dialog answered late: the host passes the fingerprint its dialog showed,
# and an exception is only taken for the certificate last shown.
tacky_test cert-ignore-with-the-fingerprint-answered {ignore_certificate_errors given the fingerprint the report showed, in any spelling, binds the exception to it} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        wait_call tacky account ignore_certificate_errors -acc user@example.com -host example.com \
            -sha256 [string tolower [string map {: ""} $::SHA1]]
        expr {[dict get [lindex [overrides $::h] 0] ignore_sha256] eq $::SHA1}
    } -result 1

tacky_test cert-ignore-for-an-older-refusal-is-refused {ignore_certificate_errors given the fingerprint of a refusal another has followed is an error naming both, and nothing is stored} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        refuse $::h $::SHA2
        list [expr {[wait_call_error tacky account ignore_certificate_errors -acc user@example.com \
                -host example.com -sha256 $::SHA1] eq "The certificate last refused for example.com is $::SHA2, not $::SHA1: ignore_certificate_errors answers the last <CertificateUntrusted> for the host"}] \
            [wait_call tacky account certificates -acc user@example.com] [overrides $::h]
    } -result {1 {} {}}

tacky_test cert-refusal-shown-again-after-another {a certificate refused, then another, then the first again: the first is reported again, and the exception is for it} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        refuse $::h $::SHA2
        refuse $::h $::SHA1
        refuse $::h $::SHA1
        set shas [lmap e [untrusted] { string range [dict get $e -sha256] 0 1 }]
        wait_call tacky account ignore_certificate_errors -acc user@example.com -host example.com -sha256 $::SHA1
        list $shas [expr {[dict get [lindex [overrides $::h] 0] ignore_sha256] eq $::SHA1}]
    } -result {{AB CD AB} 1}

tacky_test cert-ignore-needs-a-refusal {with no certificate of the host reported, there is nothing to ignore: refused by name, nothing stored} \
    {*}$common \
    -body {
        refuse $::h $::SHA1 self_signed other.example.com
        list [wait_call_error tacky account ignore_certificate_errors -acc user@example.com -host example.com] \
            [wait_call tacky account certificates -acc user@example.com] [overrides $::h]
    } -result {{No certificate of example.com was refused: ignore_certificate_errors answers a <CertificateUntrusted>, for the certificate it named} {} {}}

# The issue's MITM: the user ignored the errors of the certificate shown,
# and another one appears on the host while the exception runs. The
# verifier refuses it (certtrust.rs); the report says it changed.
tacky_test cert-ignored-then-another-certificate-is-changed {under an exception, another certificate on the host is reported as changed, naming the one accepted, and the exception still names only that one} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        wait_call tacky account ignore_certificate_errors -acc user@example.com -host example.com
        refuse $::h $::SHA2
        set e [lindex [untrusted] end]
        list [llength [untrusted]] [dict get $e -changed] [expr {[dict get $e -previous_sha256] eq $::SHA1}] \
            [expr {[dict get $e -sha256] eq $::SHA2}] [dict get $e -exception_ended] \
            [expr {[dict get [lindex [overrides $::h] 0] ignore_sha256] eq $::SHA1}]
    } -result {2 1 1 1 0 1}

# What a build before the binding stored: an exception for any certificate
# on the host. Honouring it would accept whatever is presented, so it reads
# as ended, and the next refusal asks again.
tacky_test cert-unbound-exception-from-storage-has-ended {a stored exception naming no certificate reads as ended: the listing says expired, the dial carries it ended, and a refusal says exception_ended} \
    {*}$common \
    -body {
        set until [expr {[clock seconds] + 86400}]
        set acct [set [tacky info vars account]]
        [$acct cget -store] commit [list [::tacky::core::storage::op_module_put_text \
            [$acct Id user@example.com] certificate example.com \
            [dict create sha256 "" trusted_at "" ignore_until $until ignored_at 1000]]]
        tacky account enable -acc user@example.com
        set h [mocksession::last]
        set o [lindex [overrides $h] 0]
        set l [lindex [wait_call tacky account certificates -acc user@example.com] 0]
        refuse $h $::SHA1
        set e [lindex [untrusted] end]
        list [dict get $l expired] [dict get $l ignore_until] [dict get $l ignore_sha256] \
            [dict get $o ignore_until] [dict exists $o ignore_sha256] \
            [dict get $e -exception_ended] [dict get $e -changed]
    } -result {1 1000 {} 1000 0 1 0}

tacky_test cert-trust-after-ignore-pins {trust_certificate after an exception pins the leaf, and the exception ends with it} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        wait_call tacky account ignore_certificate_errors -acc user@example.com -host example.com
        wait_call tacky account trust_certificate -acc user@example.com -host example.com -sha256 $::SHA1
        set l [lindex [wait_call tacky account certificates -acc user@example.com] 0]
        list [expr {[overrides $::h] eq [list [dict create host example.com sha256 $::SHA1]]}] \
            [expr {[dict get $l sha256] eq $::SHA1}] [dict get $l ignore_until] [dict get $l ignore_sha256]
    } -result {1 1 0 {}}

tacky_test cert-ignore-ended-asks-again {once the exception has ended the refusal is reported again, saying so} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        # A week that is already over, so the dial after it is the one past it.
        set ::tacky_account::CERT_IGNORE_SECONDS -10
        wait_call tacky account ignore_certificate_errors -acc user@example.com -host example.com
        refuse $::h $::SHA1
        set e [lindex [untrusted] end]
        list [llength [untrusted]] [dict get $e -exception_ended] [dict get $e -changed] \
            [dict get [lindex [wait_call tacky account certificates -acc user@example.com] 0] expired]
    } -result {2 1 0 1}

tacky_test cert-ignore-keeps-the-pin {an exception taken under a pin keeps the pin, so a change is still flagged after it} \
    {*}$common \
    -body {
        wait_call tacky account trust_certificate -acc user@example.com -host example.com -sha256 $::SHA1
        refuse [mocksession::last] $::SHA2
        wait_call tacky account ignore_certificate_errors -acc user@example.com -host example.com
        set o [lindex [overrides [mocksession::last]] 0]
        list [expr {[dict get $o sha256] eq $::SHA1}] [dict exists $o ignore_until] \
            [expr {[dict get $o ignore_sha256] eq $::SHA2}]
    } -result {1 1 1}

tacky_test cert-untrust-forgets-the-host {untrust_certificate removes the pin and the exception; the next enable dials without them} \
    {*}$common \
    -body {
        wait_call tacky account trust_certificate -acc user@example.com -host example.com -sha256 $::SHA1
        wait_call tacky account untrust_certificate -acc user@example.com -host example.com
        set list [wait_call tacky account certificates -acc user@example.com]
        tacky account enable -acc user@example.com
        list $list [overrides $::h]
    } -result {{} {}}

tacky_test cert-untrust-reaches-the-live-session {untrust_certificate hands the live client and its session the shorter list at once, so the session's own reconnects dial without the pin} \
    {*}$common \
    -body {
        wait_call tacky account trust_certificate -acc user@example.com -host example.com -sha256 $::SHA1
        tacky account CertificateRejected user@example.com https [dict create host other.example.com \
            reason expired sha256 $::SHA2 subject CN=other issuer CN=ca not_before 1 not_after 2 detail x]
        wait_call tacky account ignore_certificate_errors -acc user@example.com -host other.example.com
        set h [mocksession::last]
        set client [tacky account live_client -acc user@example.com]
        set before [lsort [lmap o [overrides $h] { dict get $o host }]]
        wait_call tacky account untrust_certificate -acc user@example.com -host example.com
        list $before [lmap o [$client cget -tls-overrides] { dict get $o host }] \
            [lmap o [overrides $h] { dict get $o host }] [expr {[mocksession::last] eq $h}]
    } -result {{example.com other.example.com} other.example.com other.example.com 1}

tacky_test cert-refusals-of-bad-arguments {a missing host, a fingerprint that is not SHA-256, and an unknown account are refused by name} \
    {*}$common \
    -body {
        list [wait_call_error tacky account trust_certificate -acc user@example.com -sha256 $::SHA1] \
            [wait_call_error tacky account trust_certificate -acc user@example.com -host example.com -sha256 AB:CD] \
            [wait_call_error tacky account trust_certificate -acc user@example.com -host example.com] \
            [wait_call_error tacky account ignore_certificate_errors -acc nobody@example.com -host x]
    } -result {{-host is required} {-sha256 is not a SHA-256 fingerprint: AB:CD} {-sha256 is required} {Account doesn't exist: nobody@example.com}}

tacky_test cert-disabled-account-is-not-dialled {trusting for a disabled account only stores the answer} \
    {*}$common \
    -body {
        tacky account disable -acc user@example.com
        mocksession::clear $::h
        wait_call tacky account trust_certificate -acc user@example.com -host example.com -sha256 $::SHA1
        list [expr {"connect" in [mocksession::calls $::h]}] \
            [llength [wait_call tacky account certificates -acc user@example.com]]
    } -result {0 1}

tacky_test cert-https-refusal-is-the-accounts {an HTTPS transfer of the account refusing a certificate reports it as source https} \
    {*}$common \
    -body {
        tacky account CertificateRejected user@example.com https [dict create host upload.example.com \
            reason expired sha256 $::SHA2 subject CN=upload issuer CN=ca not_before 1 not_after 2 detail x]
        set e [lindex [untrusted] end]
        list [dict get $e -source] [dict get $e -host] [dict get $e -reason]
    } -result {https upload.example.com expired}

# N17: what was asked is remembered per account up to LAST_CERT_MAX reports;
# past it the oldest is forgotten (asked about again), the newest kept.
tacky_test cert-asked-memory-is-capped {the remembered refusals of an account are capped, the oldest forgotten first} \
    {*}$common \
    -body {
        set max $::tacky_account::LAST_CERT_MAX
        proc report {i} {
            tacky account CertificateRejected user@example.com https [dict create host h$i.example \
                reason expired sha256 $::SHA2 subject CN=x issuer CN=ca not_before 1 not_after 2 detail x]
        }
        for {set i 0} {$i <= $max} {incr i} { report $i }
        set n [llength [untrusted]]
        report $max
        set newest [expr {[llength [untrusted]] - $n}]
        report 0
        set oldest [expr {[llength [untrusted]] - $n - $newest}]
        list [expr {$n == $max + 1}] $newest $oldest
    } -result {1 0 1}

tacky_test cert-transfers-carry-the-accounts-overrides {a transfer naming the account hands its overrides to the HTTP client} \
    {*}$common \
    -body {
        wait_call tacky account trust_certificate -acc user@example.com -host upload.example.com -sha256 $::SHA1
        set o [tacky transfer TlsOverrides user@example.com]
        list [llength $o] [dict get [lindex $o 0] host] [tacky transfer TlsOverrides nobody@example.com]
    } -result {1 upload.example.com {}}


# -- a pin is for the use it answered (since 1.3.8, audit 2026-12-07 I1) ----

# -changed, whether -previous_sha256 is SHA1, and -previous_use of the last
# question.
proc changedOf {} {
    set e [lindex [untrusted] end]
    list [dict get $e -changed] [expr {[dict get $e -previous_sha256] eq $::SHA1}] [dict get $e -previous_use]
}
proc refuseHttps {sha} {
    tacky account CertificateRejected user@example.com https [dict create host example.com \
        reason self_signed sha256 $sha subject CN=x issuer CN=x not_before 0 not_after 0 detail d]
}
proc trust {sha args} {
    wait_call tacky account trust_certificate -acc user@example.com -host example.com -sha256 $sha {*}$args
}
# What each use is handed as the pin of example.com, SHA1 as 1 and so on.
proc pinsNow {} {
    set names [dict create $::SHA1 1 $::SHA2 2 $::SHA3 3]
    lmap o [list [lindex [tacky account TlsOverrides user@example.com] 0] [lindex [tacky transfer TlsOverrides user@example.com] 0]] {
        if {[dict exists $o sha256]} { dict get $names [dict get $o sha256] } else { string cat - }
    }
}

tacky_test cert-pin-scoped-to-xmpp {a pin answering the XMPP connection's refusal is the connection's alone: the session's dial carries it, the account's HTTPS transfers to the same host do not; the answer and the listing say xmpp} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        set r [wait_call tacky account trust_certificate -acc user@example.com -host example.com -sha256 $::SHA1]
        set list [wait_call tacky account certificates -acc user@example.com]
        list [dict get $r pin_use] [dict get [lindex $list 0] pin_use] \
            [expr {[overrides $::h] eq [list [dict create host example.com sha256 $::SHA1]]}] \
            [tacky transfer TlsOverrides user@example.com]
    } -result {xmpp xmpp 1 {{host example.com}}}

tacky_test cert-pin-scoped-to-https {a pin answering an HTTPS transfer's refusal is the transfers' alone: the XMPP connection to that host is not let through by it; another certificate seen by the connection is flagged with the use of the known one (since 1.5.0, issue #155)} \
    {*}$common \
    -body {
        tacky account CertificateRejected user@example.com https [dict create host example.com \
            reason self_signed sha256 $::SHA1 subject CN=x issuer CN=x not_before 0 not_after 0 detail d]
        set r [wait_call tacky account trust_certificate -acc user@example.com -host example.com -sha256 $::SHA1]
        set o [tacky transfer TlsOverrides user@example.com]
        refuse $::h $::SHA2
        list [dict get $r pin_use] [expr {$o eq [list [dict create host example.com sha256 $::SHA1]]}] \
            [tacky account TlsOverrides user@example.com] {*}[changedOf]
    } -result {https 1 {{host example.com}} 1 1 https}

tacky_test cert-pin-per-use {issue #155: accepting a certificate for the transfers leaves the connection's pin alone, and the other way round; each use has its own, the listing has both, and a third certificate on the connection is an alarm naming the first} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        trust $::SHA1
        refuseHttps $::SHA2
        set asked [changedOf]
        trust $::SHA2
        set out [list $asked [pinsNow]]
        refuse [mocksession::last] $::SHA3
        lappend out [changedOf] \
            [lmap r [wait_call tacky account certificates -acc user@example.com] { dict get $r pin_use }]
        wait_call tacky account untrust_certificate -acc user@example.com -host example.com
        # The other order: files first, then the connection.
        trust $::SHA1 -source https
        trust $::SHA2 -source xmpp
        lappend out [pinsNow]
        trust $::SHA3 -source https
        lappend out [pinsNow]
        wait_call tacky account untrust_certificate -acc user@example.com -host example.com
        lappend out [pinsNow]
    } -result {{1 1 xmpp} {1 2} {1 1 xmpp} {xmpp https} {2 1} {2 3} {- -}}

tacky_test cert-pin-same-certificate-for-each-use {one certificate serving both, accepted for one use and then for the other, holds for both (issue #155)} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        trust $::SHA1
        refuseHttps $::SHA1
        set asked [dict get [lindex [untrusted] end] -changed]
        trust $::SHA1 -source https
        list $asked [pinsNow]
    } -result {0 {1 1}}

tacky_test cert-pin-old-records {a record an older version stored is read as before: no pin_use or an empty one holds for both uses, xmpp or https for that one; another certificate accepted for one use then leaves the old one to the other} \
    {*}$common \
    -body {
        set id [tacky account Id user@example.com]
        set out {}
        foreach use {none {} xmpp https} {
            set rec [dict create sha256 $::SHA1 trusted_at 1000 ignore_until "" ignored_at "" ignore_sha256 ""]
            if {$use ne "none"} { dict set rec pin_use $use }
            tacky account PutCert user@example.com example.com $rec
            lappend out [pinsNow]
            trust $::SHA2 -source https
            lappend out [pinsNow]
            tacky account PutCert user@example.com example.com $rec
            trust $::SHA2 -source xmpp
            lappend out [pinsNow]
        }
        set out
    } -result {{1 1} {1 2} {2 1} {1 1} {1 2} {2 1} {1 -} {1 2} {2 -} {- 1} {- 2} {2 1}}

tacky_test cert-pin-both-replaces-both {a pin for both uses (no refusal to tell, no source) takes the place of both} \
    {*}$common \
    -body {
        trust $::SHA1 -source xmpp
        trust $::SHA2 -source https
        trust $::SHA3
        list [pinsNow] [lmap r [wait_call tacky account certificates -acc user@example.com] { dict get $r pin_use }]
    } -result {{3 3} {{}}}

tacky_test cert-pin-leaves-the-other-uses-exception {an exception that answered the connection's refusal outlives a pin for the transfers (issue #155), and ends with one for the connection} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        wait_call tacky account ignore_certificate_errors -acc user@example.com -host example.com
        refuseHttps $::SHA2
        set asked [changedOf]
        trust $::SHA2
        set kept [dict get [lindex [tacky account TlsOverrides user@example.com] 0] ignore_sha256]
        refuse [mocksession::last] $::SHA3
        set alarm [changedOf]
        trust $::SHA3
        list $asked [expr {$kept eq $::SHA1}] $alarm \
            [dict exists [lindex [tacky account TlsOverrides user@example.com] 0] ignore_sha256] [pinsNow]
    } -result {{1 1 xmpp} 1 {1 1 xmpp} 0 {3 2}}

tacky_test cert-pin-use-given-or-both {-source names the use whatever was refused; refusals from both uses for that certificate, or none at all, pin for both, as every pin before 1.3.8 does; a source that is neither is refused} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        set given [dict get [wait_call tacky account trust_certificate -acc user@example.com -host example.com \
            -sha256 $::SHA1 -source https] pin_use]
        refuse $::h $::SHA2
        tacky account CertificateRejected user@example.com https [dict create host example.com \
            reason self_signed sha256 $::SHA2 subject CN=x issuer CN=x not_before 0 not_after 0 detail d]
        set both [dict get [wait_call tacky account trust_certificate -acc user@example.com -host example.com \
            -sha256 $::SHA2] pin_use]
        set none [dict get [wait_call tacky account trust_certificate -acc user@example.com -host none.example.com \
            -sha256 $::SHA1] pin_use]
        set err [wait_call_error tacky account trust_certificate -acc user@example.com -host example.com \
            -sha256 $::SHA1 -source smtp]
        list $given $both $none [expr {$err ne ""}] [string match *xmpp\ or\ https* $err] \
            [llength [lsearch -all -glob [tacky transfer TlsOverrides user@example.com] *sha256*]] \
            [llength [lsearch -all -glob [tacky account TlsOverrides user@example.com] *sha256*]]
    } -result {https {} {} 1 1 2 2}

tacky_test cert-pin-use-records {certificates.tcl: a record stored before 1.3.8 (no pin_use) or with a use that reads as neither pins for both; one for xmpp or https only for that; an exception is for both whatever the pin's use} \
    {*}$common \
    -body {
    set fp [join [lrepeat 32 AB] :]
    set records [dict create \
        old.example [dict create sha256 $fp trusted_at 1 ignore_until "" ignored_at "" ignore_sha256 ""] \
        odd.example [::tacky_cert::decode [encoding convertto utf-8 [dict create sha256 $fp pin_use smtp]]] \
        x.example [::tacky_cert::pinned $fp xmpp] \
        h.example [dict merge [::tacky_cert::pinned $fp https] [dict create ignore_until 9999999999 ignore_sha256 $fp]]]
    list [lmap o [::tacky_cert::overrides $records xmpp] { dict exists $o sha256 }] \
        [lmap o [::tacky_cert::overrides $records https] { dict exists $o sha256 }] \
        [lmap o [::tacky_cert::overrides $records] { dict exists $o sha256 }] \
        [lmap o [::tacky_cert::overrides $records xmpp] { dict exists $o ignore_sha256 }]
} -result {{1 1 1 0} {1 1 0 1} {1 1 1 1} {0 0 0 1}}

# -- an in-band registration's certificate (register.tcl's CERTPIN) ---------
#
# The registration's bareconn over the same recording session: the refusal
# is asked about as the domain's, with -registration and -token, the account
# methods answer it for the domain while no account has it, the session
# dials again with the answer, and the account added there starts with it.

# The registration session on example.com, and its bare handle.
proc register_at {{token r1}} {
    tacky register connect -host example.com -token $token
    return [mocksession::last]
}

tacky_test cert-registration-refusal-is-the-domains {a registration's refused certificate is <CertificateUntrusted> for its domain, flagged as a registration} \
    {*}$common \
    -body {
        set b [register_at]
        refuse $b $::SHA1
        refuse $b $::SHA1
        set e [lindex [untrusted] end]
        list [llength [untrusted]] [dict get $e -acc] [dict get $e -registration] [dict get $e -token] \
            [dict get $e -source] [dict get $e -host] [dict get $e -changed] \
            [dict get [mocksession::config $b] -tls-overrides]
    } -cleanup {
        tacky register cancel -token r1
    } -result {1 example.com 1 r1 xmpp example.com 0 {}}

tacky_test cert-registration-trust-redials-with-the-pin {trust_certificate for the domain holds the pin for the registration, which dials again with it; no store is written} \
    {*}$common \
    -body {
        set b [register_at]
        refuse $b $::SHA1
        set r [wait_call tacky account trust_certificate -acc example.com -host example.com -sha256 $::SHA1]
        set b2 [mocksession::last]
        set list [wait_call tacky account certificates -acc example.com]
        list [expr {$b2 ne $b}] [expr {[dict get $r sha256] eq $::SHA1}] \
            [expr {[dict get [mocksession::config $b2] -tls-overrides] eq [list [dict create host example.com sha256 $::SHA1]]}] \
            [expr {"connect" in [mocksession::calls $b2]}] \
            [llength $list] [dict get [lindex $list 0] host] \
            [wait_call tacky account certificates -acc user@example.com]
    } -cleanup {
        tacky register cancel -token r1
    } -result {1 1 1 1 1 example.com {}}

tacky_test cert-registration-answer-reaches-the-new-account {the account added on the domain after the registration starts with the held answer, once} \
    {*}$common \
    -body {
        set b [register_at]
        refuse $b $::SHA1
        set until [wait_call tacky account ignore_certificate_errors -acc example.com -host example.com]
        set redial [dict get [mocksession::config [mocksession::last]] -tls-overrides]
        tacky register cancel -token r1
        tacky account add -acc alice@example.com -password pw
        set mine [wait_call tacky account certificates -acc alice@example.com]
        tacky account add -acc bob@example.com -password pw
        list [llength $mine] [dict get [lindex $mine 0] host] \
            [expr {[dict get [lindex $mine 0] ignore_until] == $until}] \
            [expr {[dict get [lindex $mine 0] ignore_sha256] eq $::SHA1}] \
            [expr {[dict get [lindex $redial 0] ignore_sha256] eq $::SHA1}] \
            [wait_call tacky account certificates -acc bob@example.com]
    } -cleanup {
        catch {tacky account remove -acc alice@example.com}
        catch {tacky account remove -acc bob@example.com}
    } -result {1 example.com 1 1 1 {}}

tacky_test cert-registration-ignore-needs-a-refusal {a registration's ignore_certificate_errors with no refusal of the host reported is refused by name} \
    {*}$common \
    -body {
        register_at
        wait_call_error tacky account ignore_certificate_errors -acc example.com -host example.com
    } -cleanup {
        tacky register cancel -token r1
    } -result {No certificate of example.com was refused: ignore_certificate_errors answers a <CertificateUntrusted>, for the certificate it named}

tacky_test cert-registration-ignore-for-an-older-refusal-is-refused {a registration's ignore_certificate_errors given the fingerprint of a refusal another has followed is an error, nothing held; given the last one, it is held} \
    {*}$common \
    -body {
        set b [register_at]
        refuse $b $::SHA1
        refuse $b $::SHA2
        set err [wait_call_error tacky account ignore_certificate_errors -acc example.com -host example.com -sha256 $::SHA1]
        set before [dict get [mocksession::config [mocksession::last]] -tls-overrides]
        wait_call tacky account ignore_certificate_errors -acc example.com -host example.com -sha256 $::SHA2
        list [string match "The certificate last refused for example.com is $::SHA2, not $::SHA1:*" $err] $before \
            [expr {[dict get [lindex [dict get [mocksession::config [mocksession::last]] -tls-overrides] 0] ignore_sha256] eq $::SHA2}]
    } -cleanup {
        tacky register cancel -token r1
    } -result {1 {} 1}

tacky_test cert-registration-changed-and-untrust {a registration's other certificate under a held pin is flagged; untrust drops the held answer} \
    {*}$common \
    -body {
        set b [register_at]
        wait_call tacky account trust_certificate -acc example.com -host example.com -sha256 $::SHA1
        set b [mocksession::last]
        refuse $b $::SHA2
        set e [lindex [untrusted] end]
        wait_call tacky account untrust_certificate -acc example.com -host example.com
        list [dict get $e -changed] [expr {[dict get $e -previous_sha256] eq $::SHA1}] \
            [wait_call tacky account certificates -acc example.com]
    } -cleanup {
        tacky register cancel -token r1
    } -result {1 1 {}}

tacky_test cert-registration-gone-is-no-account {with no registration dialling it, a domain is an unknown account again} \
    {*}$common \
    -body {
        register_at
        tacky register cancel -token r1
        wait_call_error tacky account trust_certificate -acc example.com -host example.com -sha256 $::SHA1
    } -result {Account doesn't exist: example.com}

# -- the installation's list (setting.tcl's CERTPIN) ------------------------
#
# The requests of no account -- `http request` -- go
# through the transfer object without -acc: they carry the installation's
# answers, and a refusal is setting <CertificateUntrusted>.

proc untrusted_global {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "setting" && [lindex $e 1] eq "<CertificateUntrusted>"} {
            lappend out [lrange $e 2 end]
        }
    }
    return $out
}

proc sso_report {sha {reason unknown_issuer}} {
    dict create host SSO.example.com reason $reason sha256 $sha subject CN=sso \
        issuer CN=private-ca not_before 1700000000 not_after 1800000000 detail x
}

tacky_test cert-global-refusal-is-the-installations {a request of no account refusing a certificate is setting <CertificateUntrusted>, asked once a minute at most} \
    {*}$common \
    -body {
        tacky setting CertificateRejected https [sso_report $::SHA1]
        tacky setting CertificateRejected https [sso_report $::SHA1]
        set e [lindex [untrusted_global] 0]
        list [llength [untrusted_global]] [dict exists $e -acc] [dict get $e -source] \
            [dict get $e -host] [dict get $e -reason] [dict get $e -changed] [llength [untrusted]]
    } -result {1 0 https sso.example.com unknown_issuer 0 0}

tacky_test cert-global-trust-and-the-transfers {setting trust_certificate pins for the requests of no account only; an account's transfers do not get it} \
    {*}$common \
    -body {
        set r [wait_call tacky setting trust_certificate -host sso.example.com -sha256 $::SHA1]
        set list [wait_call tacky setting certificates]
        set keys [wait_call tacky setting list]
        list [dict get $r host] [expr {[dict get $r sha256] eq $::SHA1}] \
            [llength $list] [dict get [lindex $list 0] host] [expr {[dict get [lindex $list 0] trusted_at] > 0}] \
            [expr {[tacky transfer TlsOverrides ""] eq [list [dict create host sso.example.com sha256 $::SHA1]]}] \
            [tacky transfer TlsOverrides user@example.com] [expr {"sso.example.com" in $keys}]
    } -result {sso.example.com 1 1 sso.example.com 1 1 {} 0}

tacky_test cert-global-ignore-change-untrust {the week's exception keeps the pin, a changed certificate is flagged, and untrust forgets the host} \
    {*}$common \
    -body {
        wait_call tacky setting trust_certificate -host sso.example.com -sha256 $::SHA1
        tacky setting CertificateRejected https [sso_report $::SHA2]
        set e [lindex [untrusted_global] end]
        set t0 [clock seconds]
        set until [wait_call tacky setting ignore_certificate_errors -host sso.example.com]
        set o [lindex [tacky transfer TlsOverrides ""] 0]
        wait_call tacky setting untrust_certificate -host SSO.example.com
        list [expr {$until - $t0 >= 7 * 86400 && $until - $t0 <= 7 * 86400 + 5}] \
            [expr {[dict get $o sha256] eq $::SHA1}] [expr {[dict get $o ignore_until] == $until}] \
            [expr {[dict get $o ignore_sha256] eq $::SHA2}] \
            [dict get $e -changed] [expr {[dict get $e -previous_sha256] eq $::SHA1}] \
            [wait_call tacky setting certificates] [tacky transfer TlsOverrides ""]
    } -result {1 1 1 1 1 1 {} {}}

tacky_test cert-global-ignore-is-bound {the installation's exception is for the certificate its last report showed; another one under it is changed; none reported is an error} \
    {*}$common \
    -body {
        set err [wait_call_error tacky setting ignore_certificate_errors -host sso.example.com]
        tacky setting CertificateRejected https [sso_report $::SHA1]
        wait_call tacky setting ignore_certificate_errors -host sso.example.com
        set o [lindex [tacky transfer TlsOverrides ""] 0]
        tacky setting CertificateRejected https [sso_report $::SHA2]
        set e [lindex [untrusted_global] end]
        list $err [expr {[dict get $o ignore_sha256] eq $::SHA1}] [dict get $e -changed] \
            [expr {[dict get $e -previous_sha256] eq $::SHA1}]
    } -result {{No certificate of sso.example.com was refused: ignore_certificate_errors answers a <CertificateUntrusted>, for the certificate it named} 1 1 1}

# Audit N17 (the installation's half): the refusals remembered are capped,
# the oldest going, however many hosts refuse.
tacky_test cert-global-ignore-checks-the-fingerprint {setting ignore_certificate_errors given an older refusal's fingerprint is an error; a refusal seen before is asked again after another, and given that one binds it} \
    {*}$common \
    -body {
        tacky setting CertificateRejected https [sso_report $::SHA1]
        tacky setting CertificateRejected https [sso_report $::SHA2]
        set err [wait_call_error tacky setting ignore_certificate_errors -host sso.example.com -sha256 $::SHA1]
        set none [tacky transfer TlsOverrides ""]
        tacky setting CertificateRejected https [sso_report $::SHA1]
        wait_call tacky setting ignore_certificate_errors -host sso.example.com -sha256 $::SHA1
        list [string match "The certificate last refused for sso.example.com is $::SHA2, not $::SHA1:*" $err] $none \
            [llength [untrusted_global]] \
            [expr {[dict get [lindex [tacky transfer TlsOverrides ""] 0] ignore_sha256] eq $::SHA1}]
    } -result {1 {} 3 1}

tacky_test cert-global-asked-is-bounded {past CERT_ASKED_MAX remembered refusals the oldest is forgotten and asked about again} \
    {*}$common \
    -body {
        set old [expr {[info exists ::tacky_setting::CERT_ASKED_MAX] ? $::tacky_setting::CERT_ASKED_MAX : 64}]
        set ::tacky_setting::CERT_ASKED_MAX 2
        try {
            foreach h {a b c} {
                tacky setting CertificateRejected https [dict replace [sso_report $::SHA1] host $h.example.com]
            }
            set asked [llength [dict keys [set [tacky setting info vars CertAsked]]]]
            tacky setting CertificateRejected https [dict replace [sso_report $::SHA1] host a.example.com]
            list $asked [llength [untrusted_global]]
        } finally { set ::tacky_setting::CERT_ASKED_MAX $old }
    } -result {2 4}

tacky_test cert-global-answer-asks-again {an answer lets the next refusal through at once} \
    {*}$common \
    -body {
        tacky setting CertificateRejected https [sso_report $::SHA1]
        wait_call tacky setting ignore_certificate_errors -host sso.example.com
        tacky setting CertificateRejected https [sso_report $::SHA1]
        llength [untrusted_global]
    } -result 2

tacky_test cert-global-refusals {a missing host or fingerprint is refused, and an account's own setting object has no installation list} \
    {*}$common \
    -body {
        list [wait_call_error tacky setting trust_certificate -sha256 $::SHA1] \
            [wait_call_error tacky setting trust_certificate -host sso.example.com -sha256 12] \
            [wait_call_error tacky setting ignore_certificate_errors] \
            [catch {[tacky client user@example.com].setting certificates} err] $err
    } -result {{-host is required} {-sha256 is not a SHA-256 fingerprint: 12} {-host is required} 1 {setting certificates is the installation's; an account's is account certificates}}

tacky_test cert-untrust-forgets-the-refusals-shown {after untrust_certificate an exception needs a new refusal of the host, for the account and the installation alike} \
    {*}$common \
    -body {
        refuse $::h $::SHA1
        wait_call tacky account untrust_certificate -acc user@example.com -host example.com
        tacky setting CertificateRejected https [sso_report $::SHA1]
        wait_call tacky setting untrust_certificate -host sso.example.com
        list [string match "No certificate of example.com was refused:*" \
                [wait_call_error tacky account ignore_certificate_errors -acc user@example.com -host example.com]] \
            [string match "No certificate of sso.example.com was refused:*" \
                [wait_call_error tacky setting ignore_certificate_errors -host sso.example.com]]
    } -result {1 1}
