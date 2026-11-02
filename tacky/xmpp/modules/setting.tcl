# Arbitrary key-value preferences set by the host UI.
#
# Two scopes, one type. With -account empty the settings belong to the
# installation (what accounts.db's `setting` table used to hold); with -account
# set they belong to that account. backend installs the first, tacky_client the
# second, exactly as before.
#
# This is the one place a key-value bucket is the honest shape: the keys are the
# UI's to invent and the storage has no business knowing them. Anything with a
# known shape -- an account's password and resource, a roster item -- gets typed
# storage instead.
#
# The installation's instance also holds the certificates the user accepted
# although they do not verify for the process-wide requests (CERTPIN,
# certtrust.tcl): `http request` (the SSO broker) and the directory lookup,
# which belong to no account and go through the transfer object without an
# -acc. They live in the same store as tls_ca_file, app state
# `certificate`, one key per host, and are not settings (`setting list`
# does not show them):
#
#   setting certificates                        -> list of CertificateTrust
#   setting trust_certificate -host H -sha256 S -> {host sha256}
#   setting ignore_certificate_errors -host H   -> the end, epoch seconds
#   setting untrust_certificate -host H         -> ""
#   setting <CertificateUntrusted> -source https -host H ...  (the account
#       event's fields without -acc)
#
# Nothing reconnects on an answer: those requests are one-shot, and the
# host asks again (a sign-in retried, a lookup typed again). The same
# refusal is asked about once a minute at most, so a lookup per keystroke
# does not ask per keystroke.

snit::type tacky_setting {
    option -store -default ""
    option -owner -default ""
    # Storage account id, or "" for installation-wide settings.
    option -account -default ""
    # Called as {*}$cmd KEY VALUE after a set has been committed and
    # announced, for the owner that keeps state derived from a setting
    # (backend's tls_ca_file). "" for none.
    option -onchange -default ""
    # report key -> when it was last asked about (the header's CERTPIN),
    # oldest first.
    variable CertAsked {}
    typevariable CERT_ASK_AGAIN_SECONDS 60
    # The most refusals remembered: each distinct host and fingerprint adds
    # one, and auto-fetch reaches hosts a peer names; past it the oldest goes.
    typevariable CERT_ASKED_MAX 64

    # Values are stored as UTF-8 bytes. Settings are text as far as every
    # caller is concerned, so the encoding is applied here rather than leaking
    # a byte array to the UI.
    method Get {key} {
        if {$options(-account) eq ""} {
            set raw [$options(-store) app_get_bytes setting $key]
        } else {
            set raw [$options(-store) module_get $options(-account) setting $key]
        }
        if {$raw eq ""} { return "" }
        return [encoding convertfrom utf-8 $raw]
    }

    method PutOp {key value} {
        set raw [encoding convertto utf-8 $value]
        if {$options(-account) eq ""} {
            return [::tacky::core::storage::op_app_put setting $key $raw]
        }
        return [::tacky::core::storage::op_module_put $options(-account) setting $key $raw]
    }

    # The installation's instance hands `-acc A` to that account's own
    # instance: a host asks for an account's setting by naming it, and the
    # wire has one `setting` module (JS and iOS keep profile_answered per
    # account this way). An account's instance ignores -acc; it is the scope.
    method ForAccount {args} {
        if {$options(-account) ne "" || ![dict exists $args -acc]} { return "" }
        set acc [dict get $args -acc]
        if {$acc eq ""} { return "" }
        # The account's module object: the client installs it as
        # `$client.setting` (client.tcl); `$client setting` is the delegate,
        # which wants a subcommand.
        return [$options(-owner) client $acc].setting
    }

    tackymethod get {args} {
        # Get, not get: this tackymethod answers -command itself, once.
        set other [$self ForAccount {*}$args]
        if {$other ne ""} {
            return [$other Get [dict get $args -key]]
        }
        $self Get [dict get $args -key]
    }

    # get_many -keys {K ..} ?-acc A?: each key's value as `get` answers it
    # ("" when unset), one round trip for a host that reads many at start.
    tackymethod get_many {args} {
        set other [$self ForAccount {*}$args]
        set from [expr {$other ne "" ? $other : $self}]
        set out [dict create]
        foreach key [dict get $args -keys] {
            dict set out $key [$from Get $key]
        }
        return $out
    }

    method set {args} {
        set other [$self ForAccount {*}$args]
        if {$other ne ""} {
            dict unset args -acc
            return [$other set {*}$args]
        }
        array set opts $args
        # Committed rather than merely submitted: a setting has no ack to gate,
        # and a UI that writes a preference and immediately reads it back must
        # not see the old value.
        $options(-store) commit [list [$self PutOp $opts(-key) $opts(-value)]]
        $options(-owner) emit setting <Changed> -key $opts(-key) -value $opts(-value)
        if {$options(-onchange) ne ""} {
            {*}$options(-onchange) $opts(-key) $opts(-value)
        }
    }

    # pull -event <Changed> -key K  (-event ignored - setting has one event)
    tackymethod pull {args} {
        set key [dict get $args -key]
        $options(-owner) emit setting <Changed> \
            -key $key -value [$self Get $key]
    }

    tackymethod list {args} {
        if {$options(-account) eq ""} {
            return [$options(-store) app_keys setting]
        }
        return [dict keys [$options(-store) module_prefix $options(-account) setting]]
    }

    # ---- the installation's certificate answers (the header's CERTPIN) ----

    method RequireInstallation {what} {
        if {$options(-account) ne ""} {
            error "setting $what is the installation's; an account's is account $what"
        }
    }

    method CertRecords {} {
        set out {}
        foreach host [$options(-store) app_keys certificate] {
            set raw [$options(-store) app_get_bytes certificate $host]
            if {$raw ne ""} { dict set out $host [::tacky_cert::decode $raw] }
        }
        return $out
    }

    method PutCert {host rec} {
        $options(-store) commit [list [::tacky::core::storage::op_app_put certificate $host \
            [encoding convertto utf-8 $rec]]]
        set CertAsked {}
    }

    # What a request of no account hands the HTTPS client (transfer.tcl).
    method TlsOverrides {} {
        if {$options(-account) ne ""} { return {} }
        return [::tacky_cert::overrides [$self CertRecords]]
    }

    tackymethod certificates {args} {
        $self RequireInstallation certificates
        return [::tacky_cert::listing [$self CertRecords]]
    }

    tackymethod trust_certificate {args} {
        $self RequireInstallation trust_certificate
        set host [::tacky_cert::host {*}$args]
        set fp [::tacky_cert::fingerprint {*}$args]
        $self PutCert $host [::tacky_cert::pinned $fp]
        jlog inform "certificate $fp pinned for $host (the installation's requests)"
        return [dict create host $host sha256 $fp]
    }

    tackymethod ignore_certificate_errors {args} {
        $self RequireInstallation ignore_certificate_errors
        set host [::tacky_cert::host {*}$args]
        set rec [::tacky_cert::ignored [$self CertRecords] $host]
        $self PutCert $host $rec
        jlog inform "certificate errors ignored for $host until [clock format [dict get $rec ignore_until] -gmt 1] (the installation's requests)"
        return [dict get $rec ignore_until]
    }

    tackymethod untrust_certificate {args} {
        $self RequireInstallation untrust_certificate
        set host [::tacky_cert::host {*}$args]
        $options(-store) commit [list [::tacky::core::storage::op_app_delete certificate $host]]
        set CertAsked {}
        return ""
    }

    # A request of no account (`source` https) refused a certificate: emits
    # setting <CertificateUntrusted> unless the same one was asked about in the
    # last minute.
    method CertificateRejected {source report} {
        set key [::tacky_cert::key $source $report]
        set now [clock seconds]
        if {[dict exists $CertAsked $key] && $now - [dict get $CertAsked $key] < $CERT_ASK_AGAIN_SECONDS} return
        # Oldest first: the one asked about again moves to the end.
        dict unset CertAsked $key
        while {[dict size $CertAsked] >= $CERT_ASKED_MAX} {
            dict unset CertAsked [lindex [dict keys $CertAsked] 0]
        }
        dict set CertAsked $key $now
        $options(-owner) emit setting <CertificateUntrusted> \
            {*}[::tacky_cert::judge [$self CertRecords] $source $report]
    }
}

# The backend-level (per-process, not per-account) setting a client module reads
# through its client's backend object: $default when unset or unreadable.
proc tacky_setting_get {client key {default ""}} {
    if {[catch {[$client cget -owner] setting get -key $key} value]} {
        return $default
    }
    if {$value eq ""} { return $default }
    return $value
}
