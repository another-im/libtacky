# Public sticker packs as a program of dist/tackyd: `tackyd stickers publish`
# signs in as an account, makes a XEP-0449 pack of a directory's images (each
# uploaded through that account's XEP-0363 service, as `stickers
# create_pack` uploads), and publishes it as an item of node
# urn:xmpp:stickers:0 on a pubsub service, by default pubsub.<the account's
# domain>: the catalogue every client lists with `stickers catalogue`. The
# node is made when it is not there, open to all readers, its publishers
# alone writing, keeping every item. Prints the pack's import URI.
#
#   tackyd stickers publish -acc JID (-password P | -password-file F)
#       -dir DIR -name NAME ?-summary TEXT? ?-jid SERVICE?
#       ?-tls-ca PEM? ?-connect-host HOST? ?-connect-port PORT? ?-timeout SECONDS?
#
# DIR's images are its *.png, *.webp, *.gif, *.jpg, *.jpeg and *.avif files
# in name order (at most 120), each sticker named after its file without the
# extension. A password on the command line is visible to every user of the
# machine: -password-file, or TACKY_STICKERS_PASSWORD in the environment,
# keeps it off it. Exit 0 with the URI on stdout; 1 with the reason on
# stderr; 2 on a usage error. Under plain tclsh it runs too, with the
# tacky/ tree and the built extensions on TCLLIBPATH.

namespace eval ::tacky::stickers_tool {
    variable usage {usage: tackyd stickers publish -acc JID (-password P | -password-file F)
       -dir DIR -name NAME [-summary TEXT] [-jid SERVICE]
       [-tls-ca PEM] [-connect-host HOST] [-connect-port PORT] [-timeout SECONDS]
  Publishes DIR's images (png, webp, gif, jpg, avif) as one public XEP-0449
  sticker pack on SERVICE (default pubsub.<the account's domain>), node
  urn:xmpp:stickers:0, uploading them through the account's upload service,
  and prints the pack's xmpp: URI.}
    variable done ""
    variable acc ""
    variable stage signin
}

proc ::tacky::stickers_tool::Usage {{why ""}} {
    variable usage
    if {$why ne ""} { puts stderr "stickers: $why" }
    puts stderr $usage
    exit 2
}

proc ::tacky::stickers_tool::Finish {code text} {
    variable done
    if {$done ne ""} return
    set done [list $code $text]
}

# The wire's sink: the events that end a sign-in.
proc ::tacky::stickers_tool::Sink {json} {
    variable acc
    variable stage
    if {[catch {::tacky::core::json::parse $json} frame]} return
    if {[lindex $frame 0] ne "event"} return
    lassign $frame - module event data
    if {[catch {dict get $data acc} who] || $who ne $acc} return
    switch -- $module/$event {
        conn/State {
            set state [dict getdef $data state ""]
            if {$state eq "connected" && $stage eq "signin"} {
                set stage publish
                tacky::clock after idle ::tacky::stickers_tool::Publish
            } elseif {$state eq "waiting" && $stage eq "signin"} {
                Finish 1 "could not sign in as $acc (the connection failed; retrying in [dict getdef $data retry_in ?] s)"
            }
        }
        conn/AuthError {
            Finish 1 "$acc: the server refused the sign-in: [dict getdef $data message [dict getdef $data reason {}]]"
        }
        conn/ConnError {
            if {$stage eq "signin"} {
                Finish 1 "could not connect as $acc: [dict getdef $data message [dict getdef $data reason {}]]"
            }
        }
        conn/CertificateUntrusted - account/CertificateUntrusted {
            Finish 1 "the server's certificate is not trusted ([dict getdef $data reason ?]); give -tls-ca"
        }
    }
}

proc ::tacky::stickers_tool::Publish {} {
    variable opts
    variable acc
    set files [lmap path $opts(files) { dict create path $path }]
    ::tacky::backend stickers create_pack -acc $acc -name $opts(-name) \
        -summary $opts(-summary) -files $files -catalogue $opts(-jid) \
        -command [list apply {{service id} {
            ::tacky::stickers_tool::Finish 0 [StickerPackUri $service urn:xmpp:stickers:0 $id]
        }} $opts(-jid)] \
        -onerror [list apply {{why} { ::tacky::stickers_tool::Finish 1 $why }}]
}

proc ::tacky::stickers_tool::main {argv} {
    variable opts
    variable acc
    variable done
    if {[lindex $argv 0] ne "publish"} {
        Usage [expr {[llength $argv] ? "unknown command \"[lindex $argv 0]\"" : ""}]
    }
    array set opts {-acc "" -password "" -password-file "" -dir "" -name "" -summary ""
                    -jid "" -tls-ca "" -connect-host "" -connect-port "" -timeout 300}
    set rest [lrange $argv 1 end]
    if {[llength $rest] % 2} { Usage "every option takes a value" }
    foreach {k v} $rest {
        if {![info exists opts($k)]} { Usage "unknown option $k" }
        set opts($k) $v
    }
    set acc [string tolower [string trim $opts(-acc)]]
    if {$acc eq "" || ![regexp {^[^@/\s]+@[^@/\s]+$} $acc]} { Usage "-acc must be a bare JID" }
    if {$opts(-dir) eq "" || $opts(-name) eq ""} { Usage "-dir and -name are required" }
    if {![string is entier -strict $opts(-timeout)] || $opts(-timeout) <= 0} {
        Usage "-timeout is a number of seconds"
    }
    set password $opts(-password)
    if {$opts(-password-file) ne ""} {
        if {[catch {
            set f [open $opts(-password-file) r]
            set password [string trimright [read $f] "\r\n"]
            close $f
        } err]} {
            puts stderr "stickers: cannot read the password file: $err"
            return 1
        }
    } elseif {$password eq "" && [info exists ::env(TACKY_STICKERS_PASSWORD)]} {
        set password $::env(TACKY_STICKERS_PASSWORD)
        unset ::env(TACKY_STICKERS_PASSWORD)
    }
    if {$password eq ""} { Usage "give -password, -password-file or TACKY_STICKERS_PASSWORD" }
    if {![file isdirectory $opts(-dir)]} {
        puts stderr "stickers: not a directory: $opts(-dir)"
        return 1
    }
    set files {}
    foreach path [lsort [glob -nocomplain -types f -directory $opts(-dir) *]] {
        if {[string tolower [file extension $path]] in {.png .webp .gif .jpg .jpeg .avif}} {
            lappend files [file normalize $path]
        }
    }
    if {[llength $files] == 0} {
        puts stderr "stickers: no images (png, webp, gif, jpg, avif) in $opts(-dir)"
        return 1
    }
    set opts(files) $files
    set domain [lindex [split $acc @] 1]
    if {$opts(-jid) eq ""} { set opts(-jid) pubsub.$domain }

    package require tacky::core::wire
    # No calls here: the media backend that needs nothing native.
    set backend {-transient 1 -media-backend remote -debug-level warning}
    foreach k {-tls-ca -connect-host -connect-port} {
        if {$opts($k) ne ""} { lappend backend $k $opts($k) }
    }
    ::tacky::core::wire::boot ::tacky::stickers_tool::Sink {*}$backend
    # -tls-ca is the sessions' anchor; the uploads' is the tls_ca_file
    # setting (this profile's own, gone with it).
    if {$opts(-tls-ca) ne ""} {
        ::tacky::backend setting set -key tls_ca_file -value [file normalize $opts(-tls-ca)]
    }
    set timer [tacky::clock after [expr {$opts(-timeout) * 1000}] \
        [list ::tacky::stickers_tool::Finish 1 "timed out after $opts(-timeout) s"]]
    if {[catch {
        ::tacky::backend account add -acc $acc -password $password \
            -domain $domain -username [lindex [split $acc @] 0]
        ::tacky::backend account enable -acc $acc
    } err]} {
        Finish 1 "cannot sign in as $acc: $err"
    }
    if {$done eq ""} { vwait ::tacky::stickers_tool::done }
    tacky::clock after cancel $timer
    lassign $done code text
    if {$code == 0} {
        puts $text
    } else {
        puts stderr "stickers: $text"
    }
    catch {::tacky::backend destroy}
    return $code
}

exit [::tacky::stickers_tool::main $argv]
