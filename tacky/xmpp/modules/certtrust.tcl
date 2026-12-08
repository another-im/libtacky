# The answers a user gave about certificates that do not verify (CERTPIN),
# as every holder of them keeps them. Three hold them, one record per host:
#
#   an account           its encrypted store, module state `certificate`
#                        (account.tcl): the account's XMPP connection and
#                        its HTTPS transfers
#   the installation     the installation's store beside tls_ca_file, app
#                        state `certificate` (setting.tcl): the process-wide
#                        requests -- `http request` (the SSO broker) --
#                        which belong to no account
#   a registration       held by tacky_register per domain until the account
#                        `account add` makes for it exists, and then copied
#                        into that account's store (register.tcl)
#
# A record is a dict {sha256 trusted_at ignore_until ignored_at
# ignore_sha256 pin_use}, "" for what is not set: sha256 the pinned leaf
# (AB:CD:...), pin_use what the pin is for (since 1.3.8: `xmpp`, the
# account's XMPP connection, or `https`, its HTTPS transfers -- the source
# of the <CertificateUntrusted> it answered -- and "" for both: a pin taken
# before 1.3.8, or with no refusal to tell, keeps meaning both, so no stored
# pin stops working), ignore_until the end of an ignore_certificate_errors
# exception, ignore_sha256 the one leaf that exception accepts -- the one
# the last <CertificateUntrusted> for the host showed the user (`shown`),
# since an exception for any certificate would accept an attacker's as
# readily, and say nothing. What the session and the HTTPS client are
# handed is `overrides`; what a host is shown is `listing`; how a refusal
# compares with what is held is `judge`. Nothing here stores or emits: the
# holders do, and each keeps what it showed per host for `shown`.

namespace eval ::tacky_cert {}

# A record with nothing set.
proc ::tacky_cert::blank {} {
    return [dict create sha256 "" trusted_at "" ignore_until "" ignored_at "" ignore_sha256 "" pin_use ""]
}

# A record as it came out of a store (UTF-8 bytes of a dict), completed.
# An exception that names no leaf (or none that reads as one) was taken
# when exceptions accepted any certificate on the host: it has ended, so
# the next refusal there asks the user again rather than accepting a leaf
# the user never saw.
proc ::tacky_cert::decode {raw} {
    return [complete [dict merge [blank] [encoding convertfrom utf-8 $raw]]]
}

# The record `rec` with an exception bound to no leaf ended: it ends when
# it was taken (at 1 when that is unknown), and the listing says expired.
proc ::tacky_cert::complete {rec} {
    # A use that is neither (a document's text) pins for both, as before.
    if {[dict getdef $rec pin_use ""] ni {xmpp https}} { dict set rec pin_use "" }
    if {[dict get $rec ignore_until] eq ""} { return $rec }
    if {[dict get $rec ignore_sha256] ne ""
            && ![catch {fingerprint -sha256 [dict get $rec ignore_sha256]} fp]} {
        dict set rec ignore_sha256 $fp
        return $rec
    }
    dict set rec ignore_sha256 ""
    set at [dict get $rec ignored_at]
    if {![string is entier -strict $at] || $at < 1} { set at 1 }
    set until [dict get $rec ignore_until]
    if {![string is entier -strict $until] || $until > $at} {
        dict set rec ignore_until $at
    }
    return $rec
}

# How long ignore_certificate_errors lasts: account.tcl's
# CERT_IGNORE_SECONDS, which the suites shorten.
proc ::tacky_cert::ignore_seconds {} {
    return $::tacky_account::CERT_IGNORE_SECONDS
}

# The -host argument as the TLS layer compares it: ASCII case does not count.
proc ::tacky_cert::host {args} {
    if {![dict exists $args -host]} { error "-host is required" }
    set host [string tolower [string trim [dict get $args -host]]]
    if {$host eq ""} { error "-host is required" }
    return $host
}

# The -sha256 argument, AB:CD:... from any spelling of 32 bytes of hex.
proc ::tacky_cert::fingerprint {args} {
    if {![dict exists $args -sha256]} { error "-sha256 is required" }
    set fp [dict get $args -sha256]
    set hex [string toupper [string map {: "" " " ""} $fp]]
    if {![regexp {^[0-9A-F]{64}$} $hex]} {
        error "-sha256 is not a SHA-256 fingerprint: $fp"
    }
    return [join [regexp -all -inline {..} $hex] :]
}

# trust_certificate's record: the pin, for `use` (xmpp, https, "" for
# both), an exception held there ended (the pin is the narrower answer).
proc ::tacky_cert::pinned {fp {use ""}} {
    return [dict merge [blank] [dict create sha256 $fp trusted_at [tacky::clock seconds] pin_use $use]]
}

# What a pin is for, as a record's pin_use takes it: `source` (xmpp or
# https) when the caller named one, else the one source the refusals the
# holder emitted for the host and the leaf `fp` came from (`keys`, the
# holder's list of `key`s), "" (both) when they name none or both.
proc ::tacky_cert::use {keys host fp {source ""}} {
    if {$source ne ""} {
        if {$source ni {xmpp https}} { error "-source must be xmpp or https: $source" }
        return $source
    }
    set host [string tolower $host]
    set seen {}
    foreach k $keys {
        lassign $k src h sha
        if {$h eq $host && [same $sha $fp] && $src in {xmpp https} && $src ni $seen} { lappend seen $src }
    }
    return [expr {[llength $seen] == 1 ? [lindex $seen 0] : ""}]
}

# Whether the record `r` pins a leaf for `use` ("" asks for any use).
proc ::tacky_cert::pins_for {r use} {
    if {[dict get $r sha256] eq ""} { return 0 }
    set u [dict getdef $r pin_use ""]
    expr {$use eq "" || $u eq "" || $u eq $use}
}

# The fingerprint of the certificate last shown to the user for the host:
# `seen` is the holder's {host fingerprint ...} of the refusals it emitted.
# An exception is for that certificate, and with none shown there is
# nothing to take one for. `args` may carry the -sha256 the user answered
# (the event's): it must be that one, since a dialog answered late may be
# for a certificate another has followed, and the exception would be bound
# to one the user never saw.
proc ::tacky_cert::shown {seen host args} {
    if {![dict exists $seen $host]} {
        error "No certificate of $host was refused: ignore_certificate_errors answers a <CertificateUntrusted>, for the certificate it named"
    }
    set fp [dict get $seen $host]
    if {[dict exists $args -sha256]} {
        set asked [fingerprint {*}$args]
        if {[same $asked $fp]} { return $asked }
        error "The certificate last refused for $host is $fp, not $asked: ignore_certificate_errors answers the last <CertificateUntrusted> for the host"
    }
    return $fp
}

# Whether two fingerprints name one certificate, whatever their spelling.
proc ::tacky_cert::same {a b} {
    set norm {x { string toupper [string map {: "" " " ""} $x] }}
    expr {[apply $norm $a] eq [apply $norm $b]}
}

# Whether the refusal `report` names the certificate the last one emitted
# for its host showed (`seen` as for `shown`): only then is a repeat of it
# left unasked, so what the user is shown is always what `shown` answers
# (a refusal seen before, then another, then the first again, shows the
# first again).
proc ::tacky_cert::showing {seen report} {
    set host [string tolower [dict get $report host]]
    expr {[dict exists $seen $host] && [same [dict get $seen $host] [dict get $report sha256]]}
}

# `seen` with the refusal `report` the holder just emitted remembered for
# its host, the newest last, and at most `max` hosts (the oldest go: a
# transfer reaches whatever host a peer names).
proc ::tacky_cert::remember {seen report max} {
    set host [string tolower [dict get $report host]]
    dict unset seen $host
    while {[dict size $seen] >= $max} {
        dict unset seen [lindex [dict keys $seen] 0]
    }
    dict set seen $host [dict get $report sha256]
    return $seen
}

# ignore_certificate_errors' record from what was held (`records` may lack
# the host): the exception for the leaf `fp` from now, a pin kept so a
# change is flagged again after it.
proc ::tacky_cert::ignored {records host fp} {
    set rec [blank]
    if {[dict exists $records $host]} { set rec [dict merge $rec [dict get $records $host]] }
    set now [tacky::clock seconds]
    dict set rec ignore_until [expr {$now + [ignore_seconds]}]
    dict set rec ignored_at $now
    dict set rec ignore_sha256 $fp
    return $rec
}

# What the session and the HTTPS client take: a list of dicts {host sha256
# ignore_until ignore_sha256}, an ended exception included (the verifier
# compares the clock itself, so one that ends while connected ends). `use`
# (xmpp or https) leaves out a pin taken for the other use; "" keeps all.
proc ::tacky_cert::overrides {records {use ""}} {
    set out {}
    dict for {host r} $records {
        set o [dict create host $host]
        if {[pins_for $r $use]} { dict set o sha256 [dict get $r sha256] }
        if {[dict get $r ignore_until] ne ""} { dict set o ignore_until [dict get $r ignore_until] }
        if {[dict get $r ignore_sha256] ne ""} { dict set o ignore_sha256 [dict get $r ignore_sha256] }
        lappend out $o
    }
    return $out
}

# What `certificates` answers (the schema's CertificateTrust): one dict per
# host, the times 0 when not set, expired for an ended exception, and
# ignore_sha256 the leaf the exception is for.
proc ::tacky_cert::listing {records} {
    set now [tacky::clock seconds]
    set out {}
    dict for {host r} $records {
        set until [dict get $r ignore_until]
        set expired [expr {$until ne "" && $until <= $now}]
        foreach k {trusted_at ignore_until ignored_at} {
            set v($k) [dict get $r $k]
            if {$v($k) eq ""} { set v($k) 0 }
        }
        lappend out [dict create host $host sha256 [dict get $r sha256] \
            trusted_at $v(trusted_at) ignore_until $v(ignore_until) \
            ignored_at $v(ignored_at) ignore_sha256 [dict get $r ignore_sha256] \
            pin_use [dict getdef $r pin_use ""] expired $expired]
    }
    return $out
}

# A refusal (the verifier's report: host reason sha256 subject issuer
# not_before not_after detail) against what is held: the event's fields,
# as -name value pairs, with -changed and -previous_sha256 when a pin for
# the host, or an exception there that has not ended, held another
# certificate, and -exception_ended when an exception there has ended. Logs a changed certificate loudly, with `logargs` (an
# -acc for jlog, or nothing).
proc ::tacky_cert::judge {records source report args} {
    set host [string tolower [dict get $report host]]
    set fp [dict get $report sha256]
    set changed 0
    set previous ""
    set ended 0
    if {[dict exists $records $host]} {
        set r [dict get $records $host]
        set until [dict get $r ignore_until]
        if {$until ne "" && $until <= [tacky::clock seconds]} {
            set ended 1
        }
        if {[pins_for $r $source] && [dict get $r sha256] ne $fp} {
            set changed 1
            set previous [dict get $r sha256]
            set held pinned
        } elseif {$until ne "" && !$ended && [dict get $r ignore_sha256] ni [list "" $fp]} {
            set changed 1
            set previous [dict get $r ignore_sha256]
            set held "accepted for now"
        }
    }
    if {$changed} {
        jlog error "the certificate of $host changed: $held $previous, presented $fp" {*}$args
    }
    return [list -source $source -host $host -reason [dict get $report reason] -sha256 $fp \
        -subject [dict get $report subject] -issuer [dict get $report issuer] \
        -not_before [dict get $report not_before] -not_after [dict get $report not_after] \
        -detail [dict get $report detail] \
        -changed $changed -previous_sha256 $previous -exception_ended $ended]
}

# The key a report is asked about once by: the session's retries (or a
# request of no account per keystroke) would otherwise ask every few seconds.
proc ::tacky_cert::key {source report} {
    return [list $source [string tolower [dict get $report host]] \
        [dict get $report sha256] [dict get $report reason]]
}
