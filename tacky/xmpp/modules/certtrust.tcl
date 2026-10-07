# The answers a user gave about certificates that do not verify (CERTPIN),
# as every holder of them keeps them. Three hold them, one record per host:
#
#   an account           its encrypted store, module state `certificate`
#                        (account.tcl): the account's XMPP connection and
#                        its HTTPS transfers
#   the installation     the installation's store beside tls_ca_file, app
#                        state `certificate` (setting.tcl): the process-wide
#                        requests -- `http request` (the SSO broker), the
#                        directory lookup -- which belong to no account
#   a registration       held by tacky_register per domain until the account
#                        `account add` makes for it exists, and then copied
#                        into that account's store (register.tcl)
#
# A record is a dict {sha256 trusted_at ignore_until ignored_at}, "" for
# what is not set: sha256 the pinned leaf (AB:CD:...), ignore_until the end
# of an ignore_certificate_errors exception. What the session and the HTTPS
# client are handed is `overrides`; what a host is shown is `listing`; how a
# refusal compares with what is held is `judge`. Nothing here stores or
# emits: the holders do.

namespace eval ::tacky_cert {}

# A record with nothing set.
proc ::tacky_cert::blank {} {
    return [dict create sha256 "" trusted_at "" ignore_until "" ignored_at ""]
}

# A record as it came out of a store (UTF-8 bytes of a dict), completed.
proc ::tacky_cert::decode {raw} {
    return [dict merge [blank] [encoding convertfrom utf-8 $raw]]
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

# trust_certificate's record: the pin, an exception held there ended (the
# pin is the narrower answer).
proc ::tacky_cert::pinned {fp} {
    return [dict create sha256 $fp trusted_at [clock seconds] ignore_until "" ignored_at ""]
}

# ignore_certificate_errors' record from what was held (`records` may lack
# the host): the exception from now, a pin kept so a change is flagged
# again after it.
proc ::tacky_cert::ignored {records host} {
    set rec [blank]
    if {[dict exists $records $host]} { set rec [dict get $records $host] }
    set now [clock seconds]
    dict set rec ignore_until [expr {$now + [ignore_seconds]}]
    dict set rec ignored_at $now
    return $rec
}

# What the session and the HTTPS client take: a list of dicts {host sha256
# ignore_until}, an ended exception included (the verifier compares the
# clock itself, so one that ends while connected ends).
proc ::tacky_cert::overrides {records} {
    set out {}
    dict for {host r} $records {
        set o [dict create host $host]
        if {[dict get $r sha256] ne ""} { dict set o sha256 [dict get $r sha256] }
        if {[dict get $r ignore_until] ne ""} { dict set o ignore_until [dict get $r ignore_until] }
        lappend out $o
    }
    return $out
}

# What `certificates` answers (the schema's CertificateTrust): one dict per
# host, the times 0 when not set, and expired for an ended exception.
proc ::tacky_cert::listing {records} {
    set now [clock seconds]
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
            ignored_at $v(ignored_at) expired $expired]
    }
    return $out
}

# A refusal (the verifier's report: host reason sha256 subject issuer
# not_before not_after detail) against what is held: the event's fields,
# as -name value pairs, with -changed and -previous_sha256 when a pin for
# the host held another certificate and -exception_ended when an exception
# there has ended. Logs a changed certificate loudly, with `logargs` (an
# -acc for jlog, or nothing).
proc ::tacky_cert::judge {records source report args} {
    set host [string tolower [dict get $report host]]
    set fp [dict get $report sha256]
    set changed 0
    set previous ""
    set ended 0
    if {[dict exists $records $host]} {
        set r [dict get $records $host]
        if {[dict get $r sha256] ne "" && [dict get $r sha256] ne $fp} {
            set changed 1
            set previous [dict get $r sha256]
        }
        if {[dict get $r ignore_until] ne "" && [dict get $r ignore_until] <= [clock seconds]} {
            set ended 1
        }
    }
    if {$changed} {
        jlog error "the certificate of $host changed: pinned $previous, presented $fp" {*}$args
    }
    return [list -source $source -host $host -reason [dict get $report reason] -sha256 $fp \
        -subject [dict get $report subject] -issuer [dict get $report issuer] \
        -not_before [dict get $report not_before] -not_after [dict get $report not_after] \
        -detail [dict get $report detail] \
        -changed $changed -previous_sha256 $previous -exception_ended $ended]
}

# The key a report is asked about once by: the session's retries (or a
# directory lookup per keystroke) would otherwise ask every few seconds.
proc ::tacky_cert::key {source report} {
    return [list $source [string tolower [dict get $report host]] \
        [dict get $report sha256] [dict get $report reason]]
}
