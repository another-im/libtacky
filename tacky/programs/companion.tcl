# The Delta Chat companion as a program of dist/tackyd: `tackyd companion
# run` signs in as the user beside their OpenPGP client (Gajim and
# Profanity speak XEP-0374, Dino XEP-0027) with the installation setting
# chatmail_companion on, so this device translates between the domain's
# Delta Chat gateway and that client (docs/protocol/mail-0.md
# "Companion", tacky/xmpp/modules/chatmail.tcl). It has no UI: it runs
# until it is stopped, logging to stderr.
#
#   tackyd companion run -acc JID (-password P | -password-file F)
#       ?-mode ox|legacy|both? ?-data-dir DIR?
#       ?-backup-code CODE | -backup-code-file F?
#       ?-tls-ca PEM? ?-connect-host HOST? ?-connect-port PORT?
#
# The account's OpenPGP key must be on this device: with -backup-code (the
# code `ox backup` gave) it is restored from the account's XEP-0373 backup
# node whenever this device has none; else a verified device of the user
# hands it over. -data-dir keeps the device (its key, what it relayed)
# across restarts; without it every start is a new device, which needs
# the backup code each time and relays nothing that came while it was
# away. Secrets on the command line are visible to every user of the
# machine: -password-file and -backup-code-file, or TACKY_COMPANION_PASSWORD
# and TACKY_COMPANION_BACKUP_CODE in the environment, keep them off it.
# Exit 2 on a usage error, 1 when the sign-in fails for good.

namespace eval ::tacky::companion_tool {
    variable usage {usage: tackyd companion run -acc JID (-password P | -password-file F)
       [-mode ox|legacy|both] [-data-dir DIR]
       [-backup-code CODE | -backup-code-file F]
       [-tls-ca PEM] [-connect-host HOST] [-connect-port PORT]
  Signs in as JID beside the user's OpenPGP client and translates between
  the domain's Delta Chat gateway and it: XEP-0374 (ox, the default),
  XEP-0027 (legacy) or both. Runs until stopped.}
    variable done ""
    variable acc ""
    variable code ""
    variable restored 0
}

proc ::tacky::companion_tool::Usage {{why ""}} {
    variable usage
    if {$why ne ""} { puts stderr "companion: $why" }
    puts stderr $usage
    exit 2
}

proc ::tacky::companion_tool::Say {text} { puts stderr "companion: $text" }

proc ::tacky::companion_tool::Sink {json} {
    variable acc
    if {[catch {::tacky::core::json::parse $json} frame]} return
    if {[lindex $frame 0] ne "event"} return
    lassign $frame - module event data
    if {[catch {dict get $data acc} who] || $who ne $acc} return
    switch -- $module/$event {
        conn/State {
            if {[dict getdef $data state ""] eq "connected"} {
                Say "signed in as $acc"
                after idle ::tacky::companion_tool::Key
            }
        }
        conn/AuthError {
            set ::tacky::companion_tool::done [list 1 "$acc: the server refused the sign-in: [dict getdef $data message [dict getdef $data reason {}]]"]
        }
        conn/CertificateUntrusted - account/CertificateUntrusted {
            set ::tacky::companion_tool::done [list 1 "the server's certificate is not trusted ([dict getdef $data reason ?]); give -tls-ca"]
        }
        ox/State {
            if {[dict getdef $data state ""] eq "ready"} { Say "the account's OpenPGP key [dict getdef $data fpr ""] is here" }
        }
    }
}

# The key on this device, or restored with the backup code.
proc ::tacky::companion_tool::Key {} {
    variable acc
    variable code
    variable restored
    if {[catch {::tacky::backend ox status -acc $acc} st]} return
    if {[dict get $st state] in {ready unpublished}} return
    if {$code eq "" || $restored} {
        Say "no OpenPGP key on this device yet: give -backup-code, or verify this device from another"
        return
    }
    set restored 1
    ::tacky::backend ox restore -acc $acc -code $code \
        -command [list apply {{fpr} { ::tacky::companion_tool::Say "restored the account's OpenPGP key $fpr" }}] \
        -onerror [list apply {{why} { ::tacky::companion_tool::Say "the key was not restored: $why" }}]
}

proc ::tacky::companion_tool::Secret {opts name file env} {
    upvar $opts o
    if {$o($file) ne ""} {
        if {[catch {
            set f [open $o($file) r]
            set v [string trimright [read $f] "\r\n"]
            close $f
        } err]} {
            puts stderr "companion: cannot read $file: $err"
            exit 1
        }
        return $v
    }
    if {$o($name) eq "" && [info exists ::env($env)]} {
        set v $::env($env)
        unset ::env($env)
        return $v
    }
    return $o($name)
}

proc ::tacky::companion_tool::main {argv} {
    variable acc
    variable code
    variable done
    if {[lindex $argv 0] ne "run"} {
        Usage [expr {[llength $argv] ? "unknown command \"[lindex $argv 0]\"" : ""}]
    }
    array set opts {-acc "" -password "" -password-file "" -mode ox -data-dir ""
                    -backup-code "" -backup-code-file "" -tls-ca "" -connect-host "" -connect-port ""}
    set rest [lrange $argv 1 end]
    if {[llength $rest] % 2} { Usage "every option takes a value" }
    foreach {k v} $rest {
        if {![info exists opts($k)]} { Usage "unknown option $k" }
        set opts($k) $v
    }
    set acc [string tolower [string trim $opts(-acc)]]
    if {$acc eq "" || ![regexp {^[^@/\s]+@[^@/\s]+$} $acc]} { Usage "-acc must be a bare JID" }
    if {$opts(-mode) ni {ox legacy both}} { Usage "-mode is ox, legacy or both" }
    set password [Secret opts -password -password-file TACKY_COMPANION_PASSWORD]
    if {$password eq ""} { Usage "give -password, -password-file or TACKY_COMPANION_PASSWORD" }
    set code [Secret opts -backup-code -backup-code-file TACKY_COMPANION_BACKUP_CODE]
    set domain [lindex [split $acc @] 1]

    package require tacky::core::wire
    # No calls: the media backend that needs nothing native.
    set backend {-media-backend remote -debug-level warning}
    if {$opts(-data-dir) ne ""} {
        file mkdir $opts(-data-dir)
        set d [file normalize $opts(-data-dir)]
        lappend backend -transient 0 -data-dir [file join $d data] -config-dir [file join $d config] \
            -cache-dir [file join $d cache]
    } else {
        lappend backend -transient 1
    }
    foreach k {-tls-ca -connect-host -connect-port} {
        if {$opts($k) ne ""} { lappend backend $k $opts($k) }
    }
    ::tacky::core::wire::boot ::tacky::companion_tool::Sink {*}$backend
    if {$opts(-tls-ca) ne ""} {
        ::tacky::backend setting set -key tls_ca_file -value [file normalize $opts(-tls-ca)]
    }
    ::tacky::backend setting set -key chatmail_companion -value $opts(-mode)
    if {[catch {
        if {![::tacky::backend account exists -acc $acc]} {
            ::tacky::backend account add -acc $acc -password $password \
                -domain $domain -username [lindex [split $acc @] 0]
        }
        ::tacky::backend account enable -acc $acc
    } err]} {
        set done [list 1 "cannot sign in as $acc: $err"]
    }
    if {$done eq ""} { vwait ::tacky::companion_tool::done }
    lassign $done status text
    puts stderr "companion: $text"
    catch {::tacky::backend destroy}
    return $status
}

exit [::tacky::companion_tool::main $argv]
