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
# certificates.tcl): `http request` (the SSO broker), which belongs to no
# account and goes through the transfer object without an -acc. They live in the same store as tls_ca_file, app state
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

tacky::type tacky_setting {
    # tacky_setting_memo's: its depth, and {client key} -> {failed value}.
    typevariable MemoDepth 0
    # Counts the writes, for a reader that keeps a value between stanzas
    # (client.tcl WithinSize).
    typevariable Epoch 0
    typevariable Memo {}
    option -store -default ""
    option -owner -default ""
    # Storage account id, or "" for installation-wide settings.
    option -account -default ""
    # Called as {*}$cmd KEY VALUE after a set has been committed and
    # announced, for the owner that keeps state derived from a setting
    # (backend's tls_ca_file). "" for none.
    option -onchange -default ""
    # The value the last put found before writing (method previous).
    variable Previous ""
    # report key -> when it was last asked about (the header's CERTPIN),
    # oldest first.
    variable CertAsked {}
    # {host sha256 ...}: the certificate the last report per host showed,
    # what setting ignore_certificate_errors binds to (certificates.tcl shown),
    # at most CERT_ASKED_MAX hosts.
    variable CertShown {}
    typevariable CERT_ASK_AGAIN_SECONDS 60
    # The most refusals remembered: each distinct host and fingerprint adds
    # one, and auto-fetch reaches hosts a peer names; past it the oldest goes.
    typevariable CERT_ASKED_MAX 64

    # The auto-download policies (tacky_autofetch_policy) whose stored
    # `everyone` -- the permissive value before 1.2.2 -- is rewritten as
    # `contacts` once the store opens (MigrateAutofetch).
    typevariable AUTOFETCH_KEYS {attachment_autofetch attachment_autofetch_stickers}

    # A setting renamed, new name -> the one before. The store keeps the row
    # under the older name, so an older version, or a backup of one, reads it;
    # a host may still say that name, and hears the new one back.
    typevariable RENAMED {olm_enabled matrix_e2e_enabled}

    proc NameNow {key} {
        dict for {now before} $RENAMED { if {$key eq $before} { return $now } }
        return $key
    }

    proc NameStored {key} { return [dict getdef $RENAMED $key $key] }

    constructor {args} {
        $self configurelist $args
        if {$options(-store) ne ""} { $self MigrateAutofetch }
    }

    # Since 1.2.2 the auto-download policies take `contacts` (unset),
    # `never` and `anyone`; the older `everyone` is not `anyone` but
    # `contacts` (auto-download is from contacts,
    # and a permissive value is one nobody chose by default). A stored
    # `everyone` -- the installation's, or an account's copy a host put
    # there -- is rewritten as `contacts` when the store opens, so no later
    # reading or migration meets it. Idempotent: once rewritten nothing is
    # left to do. Not announced as <Changed>: nothing has changed for the
    # policy, which read `everyone` as contacts already.
    method MigrateAutofetch {} {
        set ops {}
        set keys {}
        foreach key $AUTOFETCH_KEYS {
            if {[catch {$self Get $key} v]} continue
            if {[string tolower [string trim $v]] eq "everyone"} {
                lappend ops [$self PutOp $key contacts]
                lappend keys $key
            }
        }
        if {$ops eq ""} return
        if {[catch {$options(-store) commit $ops} err]} {
            jlog warn "the auto-download policy's older `everyone` was not rewritten: $err"
            return
        }
        set scope [expr {$options(-account) eq "" ? "the installation's" : "an account's"}]
        jlog inform "$scope [join $keys { and }]: the older `everyone` rewritten as `contacts` (since 1.2.2)"
    }

    # Values are stored as UTF-8 bytes. Settings are text as far as every
    # caller is concerned, so the encoding is applied here rather than leaking
    # a byte array to the UI.
    method Get {key} {
        set key [NameStored $key]
        if {$options(-account) eq ""} {
            set raw [$options(-store) app_get_bytes setting $key]
        } else {
            set raw [$options(-store) module_get $options(-account) setting $key]
        }
        if {$raw eq ""} { return "" }
        return [encoding convertfrom utf-8 $raw]
    }

    method PutOp {key value} {
        set key [NameStored $key]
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
        set opts(-key) [NameNow $opts(-key)]
        tacky_setting_check $opts(-key) $opts(-value)
        # What turns on a module this build does not carry says so, rather
        # than be written and do nothing.
        set needs [dict getdef {openpgp_enabled openpgp chatmail_enabled chatmail} $opts(-key) ""]
        if {$needs ne "" && $opts(-value) eq "1" && ![::tacky::core::build::has $needs]} {
            ::tacky::core::build::refuse "setting $opts(-key)" $needs
        }
        $self put $opts(-key) $opts(-value)
    }

    # put KEY VALUE ?-synced 1 -dev D?: the write `set` makes once the value
    # passed its check, the extra words told with <Changed> (an account's
    # privacy choice another device of the account set, privacy.tcl).
    method put {key value args} {
        set ::tacky_setting::Memo {}
        if {[catch {$self Get $key} Previous]} { set Previous "" }
        # Committed rather than merely submitted: a setting has no ack to gate,
        # and a UI that writes a preference and immediately reads it back must
        # not see the old value.
        $options(-store) commit [list [$self PutOp $key $value]]
        incr ::tacky_setting::Epoch
        $options(-owner) emit setting <Changed> -key $key -value $value {*}$args
        if {$options(-onchange) ne ""} {
            {*}$options(-onchange) $key $value
        }
    }

    # The value the last put found before it wrote, "" when unset: an
    # -onchange handler tells a change from the same value written again.
    method previous {} { return $Previous }

    # privacy_status -acc A: the account's privacy choices on this device
    # (privacy.tcl): whether they joined the account's, whether this device
    # keeps its own, and the devices that said which.
    tackymethod privacy_status {args} {
        set other [$self ForAccount {*}$args]
        if {$other ne ""} { return [$other privacy_status] }
        if {$options(-account) eq ""} {
            error "setting privacy_status: an account's (-acc)"
        }
        $options(-owner) privacy status
    }

    # pull -event <Changed> -key K  (-event ignored - setting has one event)
    tackymethod pull {args} {
        set key [NameNow [dict get $args -key]]
        $options(-owner) emit setting <Changed> \
            -key $key -value [$self Get $key]
    }

    tackymethod list {args} {
        if {$options(-account) eq ""} {
            set keys [$options(-store) app_keys setting]
        } else {
            set keys [dict keys [$options(-store) module_prefix $options(-account) setting]]
        }
        return [lmap key $keys { NameNow $key }]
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

    # What a request of no account hands the HTTPS client (httptransfer.tcl).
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
        set fp [::tacky_cert::shown $CertShown $host {*}$args]
        set rec [::tacky_cert::ignored [$self CertRecords] $host $fp]
        $self PutCert $host $rec
        jlog inform "certificate $fp accepted for $host until [clock format [dict get $rec ignore_until] -gmt 1] (the installation's requests)"
        return [dict get $rec ignore_until]
    }

    tackymethod untrust_certificate {args} {
        $self RequireInstallation untrust_certificate
        set host [::tacky_cert::host {*}$args]
        $options(-store) commit [list [::tacky::core::storage::op_app_delete certificate $host]]
        set CertAsked {}
        dict unset CertShown $host
        return ""
    }

    # A request of no account (`source` https) refused a certificate: emits
    # setting <CertificateUntrusted> unless the same one was asked about in the
    # last minute and is still the last shown for its host.
    method CertificateRejected {source report} {
        set key [::tacky_cert::key $source $report]
        set now [tacky::clock seconds]
        if {[dict exists $CertAsked $key] && $now - [dict get $CertAsked $key] < $CERT_ASK_AGAIN_SECONDS
                && [::tacky_cert::showing $CertShown $report]} return
        # Oldest first: the one asked about again moves to the end.
        dict unset CertAsked $key
        while {[dict size $CertAsked] >= $CERT_ASKED_MAX} {
            dict unset CertAsked [lindex [dict keys $CertAsked] 0]
        }
        dict set CertAsked $key $now
        set CertShown [::tacky_cert::remember $CertShown $report $CERT_ASKED_MAX]
        $options(-owner) emit setting <CertificateUntrusted> \
            {*}[::tacky_cert::judge [$self CertRecords] $source $report]
    }
}

# The backend-level (per-process, not per-account) setting a client module reads
# through its client's backend object: $default when unset or unreadable.
proc tacky_setting_get {client key {default ""}} {
    if {$::tacky_setting::MemoDepth > 0} {
        # Inside tacky_setting_memo: each installation setting read once.
        set k [list $client $key]
        if {![dict exists $::tacky_setting::Memo $k]} {
            dict set ::tacky_setting::Memo $k \
                [list [catch {[$client cget -owner] setting get -key $key} value] $value]
        }
        lassign [dict get $::tacky_setting::Memo $k] failed value
        if {$failed || $value eq ""} { return $default }
        return $value
    }
    if {[catch {[$client cget -owner] setting get -key $key} value]} {
        return $default
    }
    if {$value eq ""} { return $default }
    return $value
}

# The schema's bounds on a value written with `setting set` (the generated
# ::tacky::core::wire::settings, methods.tcl): a key the schema types takes
# a bool as 0 or 1, an int from its min to its max, an enum one of its
# values; empty (a clear) and a key the schema does not type (a host's own)
# always pass. Anything else is an error (errorcode TACKY SETTING INVALID)
# and nothing is written.
proc tacky_setting_check {key value} {
    if {$value eq "" || ![info exists ::tacky::core::wire::settings]
            || ![dict exists $::tacky::core::wire::settings $key]} return
    set spec [dict get $::tacky::core::wire::settings $key]
    switch -- [dict get $spec type] {
        bool {
            if {$value in {0 1}} return
            set want "0 or 1"
        }
        int {
            set lo [dict get $spec min]
            set hi [dict get $spec max]
            if {[regexp {^-?[0-9]+$} $value] && $value >= $lo && $value <= $hi} return
            set want "an integer from $lo to $hi"
        }
        enum {
            set vals [dict get $spec values]
            if {$value in $vals} return
            set want "one of [join $vals {, }]"
        }
        default return
    }
    return -code error -errorcode [list TACKY SETTING INVALID $key] \
        "setting $key: \"$value\" is not $want"
}

# How long an offer waits for the other side to accept, in ms: a call's
# ring (calls.tcl RingMs: XEP-0353 propose -> missed or unanswered) and a
# direct file's offer (offers.tcl OfferWaitMs: the sender then goes
# by upload). The installation setting `offer_timeout` (since 1.2.21:
# one timeout for both), in
# seconds, ::tacky_offer's MIN to MAX (10 to 600); unset or anything
# else is its DEFAULT (60). Read at each offer.
namespace eval ::tacky_offer {
    variable DEFAULT 60
    variable MIN 10
    variable MAX 600
}
proc tacky_offer_timeout_ms {client} {
    set v [tacky_setting_get $client offer_timeout ""]
    if {![string is entier -strict $v] || $v < $::tacky_offer::MIN
            || $v > $::tacky_offer::MAX} {
        set v $::tacky_offer::DEFAULT
    }
    return [expr {$v * 1000}]
}

# Runs $script in the caller's frame with tacky_setting_get reading each
# installation setting once: `chatlist get` builds a row per chat, and the
# matrix, mtproto and otr modules each ask whether they are on for every
# row, a read of the installation's store each (2.7 ms of a 60-chat list's
# 10.4). Nothing in such a call writes a setting, and a write clears the
# memo all the same (tacky_setting set); it ends with the outermost script.
proc tacky_setting_memo {script} {
    incr ::tacky_setting::MemoDepth
    try {
        uplevel 1 $script
    } finally {
        if {[incr ::tacky_setting::MemoDepth -1] == 0} {
            set ::tacky_setting::Memo {}
        }
    }
}

# An auto-download policy's value as the gates read it (autofetch.tcl
# AutofetchAllowed, http.tcl AutofetchRefusal and StickerRefusal):
# `never`, `anyone`, else `contacts` -- unset, the older `everyone` (which
# MigrateAutofetch rewrites; one left over reads the same) and anything
# unknown alike. `anyone` is the only permissive value: any sender,
# strangers included, makes this device fetch a URL by itself.
proc tacky_autofetch_policy {value} {
    switch -- [string tolower [string trim $value]] {
        never { return never }
        anyone { return anyone }
        default { return contacts }
    }
}
