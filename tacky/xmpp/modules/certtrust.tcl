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
# ignore_sha256 pin_use other_sha256 other_trusted_at ignore_use}, "" for what is not set: sha256 the pinned leaf
# (AB:CD:...), pin_use what the pin is for (since 1.3.8: `xmpp`, the
# account's XMPP connection, or `https`, its HTTPS transfers -- the source
# of the <CertificateUntrusted> it answered -- and "" for both: a pin taken
# before 1.3.8, or with no refusal to tell, keeps meaning both, so no stored
# pin stops working), other_sha256 and other_trusted_at the pin for the
# other use (since 1.5.0, issue #155: a host may have one for each use, and
# taking one leaves the other alone, where the second took the first's
# place and the first's certificate changing was then no alarm). It stands
# only beside a pin_use of `xmpp`, so an older version of this library reads
# the connection's pin and does not know the transfers': `pins` reads both,
# `pinned` writes them. ignore_until is the end of an
# ignore_certificate_errors exception, ignore_use what the refusal it
# answered was for (as pin_use, "" for both or not known; the exception
# holds for both all the same), ignore_sha256 the one leaf that exception accepts -- the one
# the last <CertificateUntrusted> for the host showed the user (`shown`),
# since an exception for any certificate would accept an attacker's as
# readily, and say nothing. What the session and the HTTPS client are
# handed is `overrides`; what a host is shown is `listing`; how a refusal
# compares with what is held is `judge`. Nothing here stores or emits: the
# holders do, and each keeps what it showed per host for `shown`.

namespace eval ::tacky_cert {}

# A record with nothing set.
proc ::tacky_cert::blank {} {
    return [dict create sha256 "" trusted_at "" ignore_until "" ignored_at "" ignore_sha256 "" pin_use "" \
        other_sha256 "" other_trusted_at "" ignore_use ""]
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
    if {[dict getdef $rec ignore_use ""] ni {xmpp https}} { dict set rec ignore_use "" }
    # The other use's pin stands beside the connection's alone.
    if {[dict get $rec pin_use] ne "xmpp" || [dict getdef $rec sha256 ""] eq ""} {
        dict set rec other_sha256 ""
        dict set rec other_trusted_at ""
    }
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

# trust_certificate's record from what was held for the host (`rec`, {} for
# nothing): the pin, for `use` (xmpp, https, "" for both). A pin held for
# the other use stays, one held for both staying for the other; one for both
# takes the place of all. An exception held there ends (the pin is the
# narrower answer), unless it answered the other use's refusal alone.
proc ::tacky_cert::pinned {fp {use ""} {rec {}}} {
    set new [blank]
    set rec [dict merge $new $rec]
    set by [dict create $use [list $fp [tacky::clock seconds]]]
    if {$use ne ""} {
        set other [expr {$use eq "xmpp" ? "https" : "xmpp"}]
        set held [pin_of $rec $other]
        if {[llength $held]} { dict set by $other $held }
        if {[dict get $rec ignore_use] eq $other} {
            foreach k {ignore_until ignored_at ignore_sha256 ignore_use} { dict set new $k [dict get $rec $k] }
        }
    }
    # The connection's first, the one an older version reads.
    set first [lindex [lsort -decreasing [dict keys $by]] 0]
    lassign [dict get $by $first] sha at
    dict set new pin_use $first
    dict set new sha256 $sha
    dict set new trusted_at $at
    if {[dict size $by] == 2} {
        lassign [dict get $by https] sha at
        dict set new other_sha256 $sha
        dict set new other_trusted_at $at
    }
    return $new
}

# The pins of the record: a list of {use sha256 trusted_at}, none to two.
proc ::tacky_cert::pins {rec} {
    if {[dict get $rec sha256] eq ""} { return {} }
    set use [dict getdef $rec pin_use ""]
    set out [list [list $use [dict get $rec sha256] [dict get $rec trusted_at]]]
    if {$use eq "xmpp" && [dict getdef $rec other_sha256 ""] ne ""} {
        lappend out [list https [dict get $rec other_sha256] [dict getdef $rec other_trusted_at ""]]
    }
    return $out
}

# {sha256 trusted_at} of the pin that holds for `use` ("" asks for any, the
# connection's first), {} when none does.
proc ::tacky_cert::pin_of {rec use} {
    foreach p [pins $rec] {
        if {$use eq "" || [lindex $p 0] in [list "" $use]} { return [lrange $p 1 2] }
    }
    return {}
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
# the host): the exception for the leaf `fp` from now, the pins kept so a
# change is flagged again after it; `use` is what refused the leaf (`use`
# above).
proc ::tacky_cert::ignored {records host fp {use ""}} {
    set rec [blank]
    if {[dict exists $records $host]} { set rec [dict merge $rec [dict get $records $host]] }
    set now [tacky::clock seconds]
    dict set rec ignore_until [expr {$now + [ignore_seconds]}]
    dict set rec ignored_at $now
    dict set rec ignore_sha256 $fp
    dict set rec ignore_use $use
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
        set pin [pin_of $r $use]
        if {[llength $pin]} { dict set o sha256 [lindex $pin 0] }
        if {[dict get $r ignore_until] ne ""} { dict set o ignore_until [dict get $r ignore_until] }
        if {[dict get $r ignore_sha256] ne ""} { dict set o ignore_sha256 [dict get $r ignore_sha256] }
        lappend out $o
    }
    return $out
}

# What `certificates` answers (the schema's CertificateTrust): one dict per
# host, two for a host with a pin for each use (the exception in both, as it
# holds for both), the times 0 when not set, expired for an ended exception, and
# ignore_sha256 the leaf the exception is for.
proc ::tacky_cert::listing {records} {
    set now [tacky::clock seconds]
    set out {}
    dict for {host r} $records {
        set until [dict get $r ignore_until]
        set expired [expr {$until ne "" && $until <= $now}]
        foreach k {ignore_until ignored_at} {
            set v($k) [dict get $r $k]
            if {$v($k) eq ""} { set v($k) 0 }
        }
        set pins [pins $r]
        if {![llength $pins]} { set pins [list [list "" "" 0]] }
        foreach p $pins {
            lassign $p use sha at
            if {$at eq ""} { set at 0 }
            lappend out [dict create host $host sha256 $sha \
                trusted_at $at ignore_until $v(ignore_until) \
                ignored_at $v(ignored_at) ignore_sha256 [dict get $r ignore_sha256] \
                pin_use $use expired $expired]
        }
    }
    return $out
}

# A refusal (the verifier's report: host reason sha256 subject issuer
# not_before not_after detail) against what is held: the event's fields,
# as -name value pairs, with -changed and -previous_sha256 when a pin for
# the host, or an exception there that has not ended, held another
# certificate, and -exception_ended when an exception there has ended. The
# pin for the refused use counts first, then the exception, then the pin
# for the other use: a host whose transfers present another certificate than
# the connection's pinned one is no first question. -previous_use says what
# the previous certificate was accepted for (as pin_use). Logs a changed
# certificate loudly, with `args` (an -acc for jlog, or nothing).
proc ::tacky_cert::judge {records source report args} {
    set host [string tolower [dict get $report host]]
    set fp [dict get $report sha256]
    set changed 0
    set previous ""
    set previousUse ""
    set ended 0
    if {[dict exists $records $host]} {
        set r [dict get $records $host]
        set until [dict get $r ignore_until]
        if {$until ne "" && $until <= [tacky::clock seconds]} {
            set ended 1
        }
        set own {}
        set other {}
        foreach p [pins $r] {
            if {[lindex $p 0] in [list "" $source]} { set own $p } else { set other $p }
        }
        if {[llength $own] && [lindex $own 1] ne $fp} {
            set changed 1
            lassign $own previousUse previous
            set held pinned
        } elseif {$until ne "" && !$ended && [dict get $r ignore_sha256] ni [list "" $fp]} {
            set changed 1
            set previous [dict get $r ignore_sha256]
            set previousUse [dict getdef $r ignore_use ""]
            set held "accepted for now"
        } elseif {![llength $own] && [llength $other] && [lindex $other 1] ne $fp} {
            set changed 1
            lassign $other previousUse previous
            set held "pinned for $previousUse"
        }
    }
    if {$changed} {
        jlog error "the certificate of $host changed: $held $previous, presented $fp ($source)" {*}$args
    }
    return [list -source $source -host $host -reason [dict get $report reason] -sha256 $fp \
        -subject [dict get $report subject] -issuer [dict get $report issuer] \
        -not_before [dict get $report not_before] -not_after [dict get $report not_after] \
        -detail [dict get $report detail] \
        -changed $changed -previous_sha256 $previous -previous_use $previousUse \
        -exception_ended $ended]
}

# The key a report is asked about once by: the session's retries (or a
# request of no account per keystroke) would otherwise ask every few seconds.
proc ::tacky_cert::key {source report} {
    return [list $source [string tolower [dict get $report host]] \
        [dict get $report sha256] [dict get $report reason]]
}
