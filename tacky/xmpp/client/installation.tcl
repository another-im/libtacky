package provide tacky::xmpp::client 0.1

# tcllib's sha1 (and friends) probe for optional C accelerators we don't
# bundle, inside a catch. Tcl's tclPkgUnknown keeps its "already scanned" state
# in proc-local variables, so each miss re-sources every pkgIndex.tcl in
# auto_path - eight full sweeps of ~137 files, for nothing. Record the misses
# once so the probes resolve without searching.
#
# Here rather than in an entry point for two reasons: every entry point reaches
# backend, and `package require tacky::xmpp::client` has already forced the sweep that registers
# everything, which is what makes an empty `package versions` mean "absent"
# rather than "not looked for yet". Running this any earlier would wrongly
# poison an accelerator that is genuinely installed.
foreach _pkg {tcllibc sha1c md5c cryptkit Trf} {
    if {[package versions $_pkg] eq ""} {
        package ifneeded $_pkg 0 [list error "$_pkg is not bundled"]
    }
}
unset -nocomplain _pkg

package require base64
package require tacky::core::type
# The process's clock (clock.tcl): the modules read the time and set their
# timers through `tacky::clock`, which a suite can stop.
package require tacky::core::clock
package require control
package require tacky::xmpp
# The redaction of every log and trace (redact.tcl): jlog and tacky_bg use it.
source [file join [file dirname [info script]] .. base redact.tcl]
# The keyring (tacky-keyring/README.md): the <store>.keys file the vault
# (store/storage.tcl) locks and unlocks, and the profile lock. The typed
# layer, which requires the extension.
package require tacky::core::keyring
# The XML a stanza carries (tacky::core::xml::parse/write): message, omemo, push and
# jlog use it, so it is loaded once here.
package require tacky::core
xsearch_native
# What the build carries: the modules of an end-to-end
# encryption protocol left out answer as a client without it (build.tcl).
package require tacky::core::build

# Pull the condition and optional human text out of a response stanza's
# <error> child. Returns {condition <c> text <t>}: condition is "unknown" when
# absent, text is "" when the server sent no <text>. Keeps stanza parsing in
# the backend so callers can hand the GUI a ready message.
proc stanza_error {stanza} {
    # The defined condition is the <error/> child in the stanzas namespace
    # that is not <text/>, wherever it sits: ejabberd writes <text/> first.
    set condition ""
    foreach child [xsearch $stanza error * -ns urn:ietf:params:xml:ns:xmpp-stanzas] {
        if {[dict get $child tag] ne "text"} { set condition [dict get $child tag]; break }
    }
    if {$condition eq ""} {
        # A sender that left the namespace off: the first child.
        set condition [xsearch $stanza error * -get tag]
    }
    if {$condition eq "" || $condition eq "text"} {
        set condition unknown
    }
    return [dict create \
        condition $condition \
        text [xsearch $stanza error text -get body]]
}

# What a refused request fails with: the server's <text/>, or else the
# defined condition (stanza_error); with -or FALLBACK, FALLBACK instead of
# the condition, and with -cond 1 too "FALLBACK (condition)".
proc stanza_error_text {stanza args} {
    set err [stanza_error $stanza]
    if {[dict get $err text] ne ""} { return [dict get $err text] }
    if {![dict exists $args -or]} { return [dict get $err condition] }
    if {[dict getdef $args -cond 0]} {
        return "[dict get $args -or] ([dict get $err condition])"
    }
    return [dict get $args -or]
}

# `PRAGMA key` is issued by tacky/core/storage.tcl (tacky::core::storage over the sqlite3
# package) as the connection's first statement, before
# anything else touches the file -- which is the only order that works against
# an encrypted database. The key reaches it as `-rawkey` (a DEK, bound as a raw
# key) or a passphrase quoted there once; no module here assembles SQL.

# The key of a throwaway store (an anonymous account's or the call tier's
# temporary file, deleted with its client): 32 random bytes nobody keeps,
# or none where this build's sqlite3 has no codec (the web build's worker),
# which refuses every key -- a guest could not start there at all
# (anotherim-js#172). What such a store holds dies with the session; an
# account's own store is never opened this way.
proc tacky_throwaway_key {} {
    if {![::tacky::core::storage::CodecPresent]} { return "" }
    return [::tacky::core::keyring::random 32]
}

# Finish, or on a fresh launch resume, a storage encrypt/decrypt migration:
# staged files under $configDir/.storage-migrate get renamed over their live
# counterparts (see tacky_storage's Migrate). Call before accounts.db is ever
# opened, so a live file mid-swap is never read stale.
#
# Idempotent: the manifest goes only after the last rename, so a run cut
# short (a crash, a power cut, a rename the platform refused) leaves pairs
# that are already done -- their staged file is gone and the live one is the
# new copy. Those are skipped, and the next run carries on from the first
# pair still staged.
#
# A stage with no manifest is a migration that never reached its commit
# point: nothing live was touched, and what it holds (plaintext copies, when
# it was a decrypt) is deleted.
proc tacky_storage_resume {configDir} {
    set manifestFile [file join $configDir .storage-migrate manifest]
    if {![file exists $manifestFile]} {
        file delete -force -- [file dirname $manifestFile]
        return
    }
    set fh [open $manifestFile r]
    set manifest [read $fh]
    close $fh
    foreach {staged live} $manifest {
        if {[file exists $staged]} {
            file rename -force -- $staged $live
        }
        # A per-account db may have -wal/-shm sidecars left from a session
        # that didn't get a clean checkpoint (crash, force-quit), or a hot
        # -journal. They're tied to the pre-migration page contents; left in
        # place they'd confuse the next open of the just-swapped-in file. A
        # freshly migrated db starts clean - WAL mode gets re-enabled fresh
        # by client.tcl's next open anyway. Done for a skipped pair too: the
        # run before may have stopped between its rename and this, and no
        # connection has opened the new file since, as nothing opens a store
        # before the resume is through.
        file delete -force -- $live-wal $live-shm $live-journal
    }
    file delete -force -- [file dirname $manifestFile]
}

# A background error has no caller to answer: log the trace, then hand the
# frontend the message so it reports it the way it reports its own. Install only
# where backend runs without a frontend in the same interp (the daemon, the backend
# thread); in direct mode the frontend's own bgerror is already the presenter.
namespace eval ::tacky_bg {
    variable reporting 0
    variable lastEmit {}

    proc report {message} {
        variable reporting
        # Snapshot before the catches below overwrite ::errorInfo.
        set info $::errorInfo
        if {$reporting} {
            catch {puts stderr [redact $info $message]}
            return
        }
        set reporting 1
        catch {Report $message $info}
        set reporting 0
    }

    # A trace's secrets, a message's text and an aesgcm:// URL's key,
    # blanked (redact.tcl): where they are named, and wherever else
    # the values named in `text` or in the `context` beside it (the message
    # beside a trace, the failing call's arguments) turn up.
    proc redact {text args} {
        ::tacky::redact::trace $text {*}$args
    }

    proc Report {message info} {
        lassign [list [redact $message $info] [redact $info $message]] message info
        if {[catch {jlog error $info -obj bgerror}]} {
            catch {puts stderr $info}
        }
        if {![Fresh $message]} return
        # tacky is a no-op proc during threaded teardown and the pipe can be
        # gone in process mode; the log above is the record either way.
        catch {tacky emit error <Background> -message $message -errorinfo $info}
    }

    # One event per distinct message per window, so a throwing `after` repeater
    # cannot push one per tick. The log still keeps every occurrence.
    proc Fresh {message} {
        variable lastEmit
        set now [tacky::clock milliseconds]
        if {[dict exists $lastEmit $message]
                && $now - [dict get $lastEmit $message] < 5000} {
            return 0
        }
        if {[dict size $lastEmit] > 64} {
            set lastEmit {}
        }
        dict set lastEmit $message $now
        return 1
    }
}

proc tacky_install_bgerror {} {
    proc ::bgerror {message} {::tacky_bg::report $message}
}

tacky::type::macro tackymethod {name arglist body} {
    method $name $arglist [string map [list %BODY% $body %NAME% $name] {
        set _code [catch {%BODY%} _result _opts]
        # `return -code error` in the body is caught as a return (2) that
        # carries -code 1: it is the method's error all the same.
        if {$_code == 2 && [dict get $_opts -code] == 1} {
            set _code 1
            dict set _opts -code 1
            dict set _opts -level 0
        }
        if {$_code == 1} {
            if {[dict exists $args -command]} {
                if {[dict exists $args -onerror]} {
                    ::tacky::xmpp::refusal::thrown $_opts {*}[dict get $args -onerror] $_result
                } else {
                    set _extra {}
                    if {[dict exists $args -acc]} {
                        lappend _extra -acc [dict get $args -acc]
                    }
                    tacky emit error <MethodError> \
                        -module [regsub {^::tacky_} $type {}] \
                        -method %NAME% \
                        -message [::tacky_bg::redact $_result \
                            [dict get $_opts -errorinfo] $args] \
                        -errorinfo [::tacky_bg::redact [dict get $_opts -errorinfo] \
                            $_result $args] \
                        {*}$_extra
                }
                return
            }
            return -options $_opts $_result
        }
        
        if {[dict exists $args -command]} {
            {*}[dict get $args -command] $_result
            return
        }
        return -options $_opts $_result
    }]
}

# The schema's method table (tacky/core/methods.tcl, generated): tacky_call
# reads its jidargs.
source [file join [file dirname [info script]] .. .. core methods.tcl]

# $args (-key value ...) with every JID the schema types jid or list<jid>
# for $module $method as `jid norm` writes it: the localpart and the domain
# compared without case and width-mapped, a final dot dropped (RFC 7622
# 3.2, 3.3), the resource as given. So Ivan@Example.org and ivan@example.org
# are one account and one chat however a host spells them, and the modules
# store and compare one form. A value `jid valid` refuses (a localpart with
# " & ' : < > or a control character, a part over 1023 bytes, a control
# character in the resource) is an error naming the argument: nothing is
# stored under it or sent to it. "" is "not given" and goes as it is.
proc tacky_norm_jids {module method args} {
    if {![dict exists $::tacky::core::wire::jidargs $module/$method]} {
        return $args
    }
    dict for {a kind} [dict get $::tacky::core::wire::jidargs $module/$method] {
        if {![dict exists $args -$a]} continue
        set v [dict get $args -$a]
        if {$kind eq "jid"} {
            if {$v ne ""} {
                dict set args -$a [TackyNormJid $module $method $a $v]
            }
        } elseif {[string is list $v]} {
            dict set args -$a [lmap e $v {
                TackyNormJid $module $method $a $e
            }]
        } else {
            error "$module $method: argument \"$a\" is not a list of JIDs"
        }
    }
    return $args
}

proc TackyNormJid {module method a v} {
    if {![jid valid $v] || [catch {jid norm $v} n]} {
        set why [expr {[::jid::TooLong $v] ? "it is longer than any JID" : [jid why $v]}]
        if {$why eq ""} { set why "it does not prepare" }
        error "$module $method: argument \"$a\" is not a valid JID ($why): $v"
    }
    return $n
}

# Entry point for a transport delivering one request. Routes a synchronous
# error the way tackymethod routes its own, instead of letting it escape into
# a background handler: nothing times out a request, so an escaped error
# leaves the caller with no reply at all.
proc tacky_call {backend module method args} {
    # The JIDs prepared inside the catch: a refused one is the call's
    # error, answered as any other.
    set code [catch {
        if {[catch {dict size $args}] == 0} {
            set args [tacky_norm_jids $module $method {*}$args]
        }
        $backend $module $method {*}$args
    } result opts]
    # Not `return -options` on success: -level 0 evaluates in place instead of
    # unwinding, so the error branches below would run too.
    if {$code == 0} {
        return $result
    }
    if {$code != 1} {
        return -options $opts $result
    }
    if {[dict exists $args -onerror]} {
        return [::tacky::xmpp::refusal::thrown $opts {*}[dict get $args -onerror] $result]
    }
    if {[dict exists $args -command]} {
        set extra {}
        if {[dict exists $args -acc]} {
            lappend extra -acc [dict get $args -acc]
        }
        # The trace names the call with every argument: the password of an
        # `account add`, the key of a `storage unlock` (::tacky_bg::redact).
        tacky emit error <MethodError> \
            -module $module -method $method \
            -message [::tacky_bg::redact $result [dict get $opts -errorinfo] $args] \
            -errorinfo [::tacky_bg::redact [dict get $opts -errorinfo] $result $args] {*}$extra
        return
    }
    return -options $opts $result
}

# The -onerror an asynchronous refusal of $module $method goes to, for a
# module of $client: the caller's own; else, when the caller gave a
# -command, one that raises error <MethodError> naming the method and the
# account, as tacky_call does for a synchronous error, so a caller waiting
# on -command hears of the refusal; else "" (nobody asked, and the module
# logs or drops it). A module takes it at the method's entry and
# hands it on where it handed on the caller's -onerror.
proc tacky_onerror {client module method command onerror} {
    if {$onerror ne "" || $command eq ""} { return $onerror }
    list ::tacky_refused $module $method [jid norm [jid bare [$client cget -jid]]]
}

proc tacky_refused {module method acc text} {
    tacky emit error <MethodError> -module $module -method $method \
        -message $text -errorinfo $text -acc $acc
}

# The XMPP session (tacky/xmpp/session/: the seam tacky::xmpp::session, over the
# stream core's tacky::core::stream) before the modules, whose conn talks to it.
# Its own package now (session_pkg.tcl), so a host with no backend can load it
# alone.
package require tacky::xmpp::session
source [file join [file dirname [info script]] .. modules.tcl]
foreach script [::tacky::xmpp::modules::files] { source $script }

# The storage layer every module writes through. Required after the modules are
# sourced: sourcing a module only defines a snit type, and nothing
# runs until tacky_type is constructed.
package require tacky::core::storage

tacky::type tacky_type {
    component db
    component account -public account
    component setting -public setting
    component media -public media
    component audio -public audio
    component video -public video
    component register -public register
    # The HTTP transfers (client/httptransfer.tcl, tacky/http/README.md): Tacky's own
    # client (builtin), the host's stack, or none.
    component transfer -public transfer
    # The small HTTP exchanges a host asks for by the wire (client/http.tcl,
    # ROBOTS.md's HTTP): `http request`, over the same transfer object.
    component http -public http
    component debugtap -public debugtap
    component log -public log
    # XEP-0392 colours (people/color.tcl): pure, per process, no account.
    component color -public color
    # What the library is and what the build carries
    # (client/library.tcl): pure, per process.
    component library -public library
    component storage -public storage
    # `storage info` is the lock screen's request; snit keeps `info` for its
    # own introspection on every instance, so the module names the method
    # LockInfo and the wire name is routed here.
    delegate method {storage info} to storage as LockInfo
    # And `destroy` for the same reason: snit's own instance method.
    delegate method {storage destroy} to storage as DestroyStore

    option -transient -default 1 -readonly yes
    # Accepted and ignored, for the hosts that still pass it: whether an
    # OMEMO attachment is kept as ciphertext on disk and decrypted in memory
    # for each view, or decrypted once at download time, is the installation
    # setting `keep_attachments_decrypted` alone (default 0, ciphertext;
    # files/file.tcl). The option once chose it, as the
    # earlier setting `attachment_decrypt_on_the_fly`, ignored as well, did.
    option -decrypt-on-the-fly -default 1 -readonly yes
    # The product that owns the profile (store/appdirs.tcl): with a name the
    # default roots are libtacky's with it as a leaf, ~/.config/libtacky/<name>
    # and so on, so two products on one machine share nothing -- not the account
    # list, not the stores, not the XMPP resource. Empty, libtacky's own roots
    # (`libtacky`). An explicit -config-dir, -data-dir or -cache-dir still wins, and
    # -transient 1 never touches the roots at all.
    option -app-name -readonly yes -default ""
    option -config-dir -readonly yes -default ""
    option -data-dir -readonly yes -default ""
    option -cache-dir -readonly yes -default ""
    # Which media backend calls run on: webrtc, datachannel, host, remote or auto,
    # exactly one: the embedder was built for one of them and names it. A
    # host that names none has auto, whichever of webrtc and datachannel this
    # build carries (required until 1.5.0); nothing here remembers or falls
    # back (tacky/xmpp/calls/media.tcl). A name that is no backend's is an
    # error; a backend that will not open leaves media
    # unavailable (calls off, `media status` says why) and the client starts
    # all the same, so the call engine never keeps the store shut. The datachannel backend's old
    # names (tacky_media's OLD_NAMES: its first name, another-rtc and rtc) are
    # read as datachannel for one release.
    option -media-backend -readonly yes -default ""
    option -webrtc-lib -readonly yes -default ""
    # On the host backend: the app can restart ICE (its `restartIce` verb,
    # tacky/media/media_host.tcl), so a call restarts and follows restarts.
    option -media-ice-restart -readonly yes -default 0
    # On the host backend: the app renegotiates a call's pc, adding or
    # stopping video by an offer of its own and answering the peer's
    # (`renegotiate`, tacky/media/media_host.tcl), so a running call gains
    # and loses video (calls.tcl, "Renegotiation"); unsaid, it does not.
    option -media-renegotiate -readonly yes -default 0
    # On the host and remote backends (since 1.3.0): the frame E2EE modes the
    # app's or page's stack has, `transform` and/or `cryptor`
    # (tacky/media/media.tcl: frameTransform, frameCryptor); none says an
    # encrypted SFU call cannot run there.
    option -media-frame-e2ee -readonly yes -default {}
    # On the host and remote backends (since 1.3.0): what the app's or
    # page's pcs do for an SFU call, any of `multiReceive`, `recvonlyOffer`
    # and `sendonly` (tacky/media/media.tcl's capabilities of those names);
    # unsaid, none. On the remote backend and the native ones also
    # `twoVideos` (since 1.5.0): the host shows a peer's shared screen beside
    # its camera in a call (calls.tcl, "Two videos"). Unsaid, that is neither
    # announced nor done. On the remote backend also `iceRestart` (since
    # 1.5-rc10): the page follows <MediaRestartIce> for a call's pc and answers
    # a peer's restart. Unsaid, none is asked of it in a call.
    option -media-sfu-caps -readonly yes -default {}
    # The browser client's older spelling of the same thing: `-media remote`
    # is `-media-backend remote` (the page holds the peer connection and
    # exchanges SDP over the JSON pipe); `native` says nothing and leaves
    # -media-backend to name the backend.
    option -media -readonly yes -default native \
        -validatemethod ValidateMedia
    # A PEM file of extra trust anchors for every account's connection: a
    # self-hosted server's private CA, or -- the reason it exists -- the
    # CA a test suite generated for the server it just started
    # (tests/servers/). Additive to the machine's store, never instead of it.
    # The host's own way to the same thing is the `tls_ca_file` setting
    # (TlsCaFile below), which a user sets from a client's preferences; the
    # two add up.
    option -tls-ca -readonly yes -default ""
    # Dial this host for every account instead of the account's domain: a
    # server that has no DNS name yet, or the test server on 127.0.0.1
    # (tests/servers/, which is why nothing there touches /etc/hosts). The
    # domain, and the certificate it is checked against, stay the JID's.
    option -connect-host -readonly yes -default ""
    # The port that dial goes to, for every account whose row names none: a
    # test server on another port than 5222 (tests/servers/, XMPP_PORT).
    option -connect-port -readonly yes -default ""
    # Permit SASL on a starttls connection whose server never offers
    # <starttls/> -- normally a fatal downgrade an active MITM could force by
    # stripping the feature. Off by default; the one legitimate use is a
    # domain already known to need no XMPP-level TLS, such as .onion/.i2p,
    # or a test server that never offers TLS at all (tests/servers/,
    # tacky::fakepeer).
    option -allow-plain -readonly yes -default 0
    # XEP-0388 <device/>: what this installation's sessions are called in a
    # session list ("Ann's phone"). The hostname when empty (connection.tcl).
    option -device-name -readonly yes -default ""
    # What this client is: -client-name is the product and host, exactly
    # as the host names itself ("Example (Qt)", "Example (Js)") -- the
    # account's XMPP resource (account.tcl), the XEP-0388 <software/> and
    # the Bind 2 tag, and the disco#info identity's name; -client-form is
    # the XEP-0030 client identity type the caps advertise (pc, phone,
    # tablet or web), how other clients tell a desktop from a phone. Empty,
    # the resource stays tacky.<hex> and the identity Tacky/pc.
    option -client-name -readonly yes -default ""
    option -client-form -readonly yes -default ""
    # The client's home page (https), shown on an OAuth consent page beside
    # -client-name (account oauth_begin); libtacky's own page when empty.
    option -client-uri -readonly yes -default ""
    # Who moves the bytes of an HTTP transfer (ROBOTS.md's HTTP):
    # `builtin`, the default, Tacky itself
    # (tacky::http::*, the Tcl library tacky/http, dialing over
    # tacky::core::net::socket::connect and, for https, wrapping the
    # channel in tacky::core::net::tls: the rustls and the trust of the
    # XMPP connection); `host`,
    # the embedding program, over `file <Transfer>` and the transfer_progress
    # / transfer_done notifies (kept for a host that insists on its own
    # stack); `memory`, the host moves only
    # what is answered in memory and a transfer of a file fails at once
    # (the browser worker: its page fetches OAuth's exchanges and keeps
    # its own seam for files); `none`, every transfer fails at once.
    option -transfer -readonly yes -default builtin
    # Under -transfer memory (since 1.3.0): 1 when the host also moves
    # sealed files, the ciphertext of a Megolm or Matrix file Tacky
    # encrypted or will decrypt itself (client/httptransfer.tcl -sealed): such
    # a transfer comes as `file <Transfer>` naming the file in Tacky's own
    # file system, every other file transfer still failing at once.
    option -transfer-sealed -readonly yes -default 0

    variable TransientRoot ""
    # The profile lock (::tacky::core::keyring::native::lock_profile), held for this instance's life.
    # Empty for a transient session, which has no profile to guard.
    variable ProfileLock ""
    # Guards CompleteUnlock against running twice: the constructor already
    # runs it once for a plaintext/unlocked-at-construction db, but
    # storage encrypt/decrypt also call it (needed when they run from the
    # pre-boot gate, where the constructor deferred it) - re-installing an
    # already-installed component would throw.
    variable CompleteUnlockDone 0

    method ValidateMedia {opt value} {
        if {$value ni {native remote}} {
            error "-media must be native or remote, got \"$value\""
        }
    }

    # -media-backend when it names one; otherwise -media remote is the
    # `remote` backend, and a host that says neither has `auto`.
    method MediaBackendChoice {} {
        if {$options(-media-backend) ne ""} { return $options(-media-backend) }
        if {$options(-media) eq "remote"} { return remote }
        return auto
    }

    constructor args {
        $self configurelist $args
        if {![appdirs_valid_app $options(-app-name)]} {
            error "-app-name must be one plain path component (letters, digits, . _ space -), not \"$options(-app-name)\""
        }
        # -transient only decides whether a database touches disk;
        # attachments still need a real directory to land in.
        if {$options(-transient)} {
            if {$options(-data-dir) eq "" || $options(-cache-dir) eq ""} {
                catch {set TransientRoot [file tempdir tacky-transient]}
            }
            if {$options(-data-dir) eq "" && $TransientRoot ne ""} {
                set options(-data-dir) [file join $TransientRoot data]
            }
            if {$options(-cache-dir) eq "" && $TransientRoot ne ""} {
                set options(-cache-dir) [file join $TransientRoot cache]
            }
        } else {
            foreach {opt which} {-config-dir config -data-dir data -cache-dir cache} {
                if {$options($opt) eq ""} {
                    set options($opt) [appdirs $which $options(-app-name)]
                }
            }
        }
        foreach opt {-config-dir -data-dir -cache-dir} {
            if {$options($opt) ne ""} {
                appdirs_mkprivate $options($opt)
            }
        }
        # One live backend per profile. The directory is shared by every host on
        # the machine by design -- an account added in one is there in the
        # others -- and what it also shares is the account's XMPP resource, so
        # two at once bind the same full JID and the server drops one. backend
        # answers <conflict/> by minting a fresh resource, but persists it to
        # this same store, so the rival reads it and they never diverge: they
        # knock each other offline for as long as both run. keyring.c's profile
        # lock comment has the full account. Prevented, because it cannot be
        # recovered from.
        if {$options(-config-dir) ne ""} {
            set label [file tail [info nameofexecutable]]
            if {$label eq ""} { set label "libtacky" }
            if {[catch {::tacky::core::keyring::native::lock_profile $options(-config-dir) $label} \
                     lock lockOpts]} {
                if {[lindex [dict get $lockOpts -errorcode] 3] eq "LOCK_HELD"} {
                    return -code error -errorcode [dict get $lockOpts -errorcode] \
                        "$lock.\nThis profile is shared, including the XMPP\
                         resource, so two would knock each other offline.\
                         Close the other one, or start this with a profile of\
                         its own: -config-dir DIR."
                }
                return -code error -errorcode [dict get $lockOpts -errorcode] $lock
            }
            set ProfileLock $lock
            $self SweepCallStores
        }
        if {$options(-config-dir) ne ""} {
            tacky_storage_resume $options(-config-dir)
        }
        # The installation-wide store: the account list and the host's own
        # preferences. Per-account history lives in one store per account,
        # opened by tacky_client. An empty -config-dir gives an ephemeral store
        # that vanishes on close, which is what a transient session wants.
        set storePath ""
        if {$options(-config-dir) ne ""} {
            set storePath [file join $options(-config-dir) accounts.db]
        }
        install storage using tacky_storage ${selfns}::storage -owner $self \
            -store-path $storePath \
            -config-dir $options(-config-dir) -data-dir $options(-data-dir) \
            -cache-dir $options(-cache-dir)
        set db [$storage store]
        # The log reads nothing of the store: a host sets and reads its
        # level and file before the unlock too.
        install log using tacky_log ${selfns}::log \
            -cache-dir $options(-cache-dir)
        # An encrypted accounts.db can't run any query until `storage unlock`
        # verifies the passphrase; a pending encrypt request needs a fresh
        # passphrase from the gate before there's anything to unlock. Either
        # way the rest defers to CompleteUnlock, which unlock (or the gate's
        # own storage encrypt call) triggers once resolved. A store in its
        # `call` state (accounts.db open, the per-account stores shut) is
        # not deferred: everything is installed and the clients are built
        # for the call tier (`client`). No store is in it at construction,
        # an unlock being what takes one there, but nothing here needs it
        # not to be.
        if {[$storage status] in {locked pending-encrypt}} {
            return
        }
        $self CompleteUnlock
    }

    # The call tier's throwaway stores (`client`) and an anonymous account's
    # (tacky-guest-*) a crash, a kill or a closed browser
    # tab left in the cache directory: each is deleted with its client, so
    # what is there once this process holds the profile's lock is no live
    # client's. Their key died with them, so nothing in them can be read;
    # they only pile up.
    method SweepCallStores {} {
        set dir $options(-cache-dir)
        if {$dir eq "" || ![file isdirectory $dir]} return
        foreach f [glob -nocomplain -directory $dir -types f tacky-call-*.aps* tacky-guest-*.aps*] {
            if {[catch {file delete $f} err]} {
                jlog debug "a call-tier store left behind was not deleted: $err"
            }
        }
        # And the scratch files of `http` (http.tcl Scratch), which may hold
        # a secret an upload was sending; other names there are the host's.
        foreach f [glob -nocomplain -directory [file join $dir http] -types f xfer*] {
            if {[catch {file delete $f} err]} {
                jlog debug "a transfer's scratch file left behind was not deleted: $err"
            }
        }
    }

    # Run immediately for a plaintext db, or from unlock/encrypt/decrypt
    # once verified - idempotent, since more than one of those can apply in
    # a single process (e.g. a test calling storage encrypt directly on an
    # already-booted instance).
    method CompleteUnlock {} {
        if {$CompleteUnlockDone} return
        set CompleteUnlockDone 1
        set db [$storage store]
        install account using tacky_account ${selfns}::account \
            -store $db -owner $self -data-dir $options(-data-dir) \
            -client-name $options(-client-name) -client-uri $options(-client-uri)
        install setting using tacky_setting ${selfns}::setting -store $db -owner $self \
            -onchange [mymethod SettingChanged]
        # Before the clients: their file modules transfer through it.
        install transfer using tacky_transfer ${selfns}::transfer -owner $self \
            -backend $options(-transfer) -sealed-files $options(-transfer-sealed)
        install http using tacky_http ${selfns}::http -owner $self
        # The user's trust anchor reaches the transfers now and whenever it
        # changes; the XMPP sessions read it as they connect (connOptions).
        $self ApplyTlsCa
        # Before audio/video/any client: they all talk to whichever backend
        # this picks, and a call can start as soon as a client connects.
        set frameDir [if {$options(-cache-dir) ne ""} {file join $options(-cache-dir) frames}]
        install media using tacky_media ${selfns}::media -owner $self \
            -backend [$self MediaBackendChoice] -webrtc-lib $options(-webrtc-lib) \
            -ice-restart $options(-media-ice-restart) -renegotiate $options(-media-renegotiate) \
            -frame-dir $frameDir \
            -frame-e2ee $options(-media-frame-e2ee) -sfu-caps $options(-media-sfu-caps)
        install audio using tacky_audio ${selfns}::audio -owner $self
        install video using tacky_video ${selfns}::video -owner $self
        install register using tacky_register ${selfns}::register -owner $self
        install debugtap using tacky_debugtap ${selfns}::debugtap -owner $self
        install color using tacky_color ${selfns}::color
        install library using tacky_library ${selfns}::library
        # The old chat-list tags' installation settings, deleted once
        # (store/cleanup.tcl).
        ::tacky_cleanup::installation $db
        foreach jid [$self account list] {
            $self emit account <Added> -acc $jid
        }
        $self connect
    }

    destructor {
        catch {$self DropPromotions}
        catch {$self DropHandovers}
        # Detach native log callbacks before teardown so no queued line
        # dispatches onto a dead thread.
        foreach src {libdatachannel rtcma rtcmv webrtc} {
            catch {::tacky::media::native::set-log-level $src none}
        }
        catch {
            set clients {}
            foreach jid [$self account list] {
                set client $self.client($jid)
                if {[info commands $client] ne ""} {
                    # A transient session's OMEMO identity goes with it, so
                    # its device leaves the account's lists first; the
                    # publish is written ahead of the close on the same
                    # stream. A profile keeps its device for next time.
                    if {$options(-transient)} {
                        catch {$client omemo retireDevice}
                    }
                    # Its calls hang up and its transfers end before the
                    # link drops (tacky_client shutdown).
                    catch {$client shutdown "shutting down"}
                    lappend clients $client
                }
            }
            # Every account's close is under way before the first client
            # goes, and their destroys share one bound (session.tcl's
            # CLOSE_WAIT_MS): each lets its close finish -- the footer and
            # the close_notify out, not cut behind the teardown's last
            # stanzas -- and the quit waits that long at most in all.
            ::tacky::xmpp::session::finishing {
                foreach client $clients { catch {$client destroy} }
            }
        }
        # After the clients: their calls hold peer connections on it.
        catch {::tacky::media close}
        # The store is owned by tacky_storage and closed with it.
        # Last, so nothing is still writing under it.
        if {$TransientRoot ne ""} {
            catch {file delete -force -- $TransientRoot}
        }
        # The profile lock goes last of all, and tacky_storage is destroyed by
        # hand first rather than left to the instance namespace, because the
        # order is the point: release while the database is still closing and
        # the next process can take the lock and open a store this one has not
        # finished checkpointing.
        catch {$storage destroy}
        if {$ProfileLock ne ""} {
            catch {::tacky::core::keyring::native::unlock_profile $ProfileLock}
            set ProfileLock ""
        }
    }

    method emit {module event args} {
        tacky emit $module $event {*}$args
    }

    # Whether OMEMO attachments are kept decrypted on disk (files/file.tcl):
    # the installation setting `keep_attachments_decrypted`, 0 unless set
    # to 1. Readable before the setting module exists (the pre-boot
    # migration) straight from the store.
    method keepAttachmentsDecrypted {} {
        set v ""
        catch {set v [$setting Get keep_attachments_decrypted]}
        if {$v eq ""} {
            catch {
                set v [encoding convertfrom utf-8 \
                    [[$storage store] app_get_bytes setting keep_attachments_decrypted]]
            }
        }
        return [expr {$v eq "1"}]
    }

    # The cached attachment files are the installation's, one per url hash,
    # while each account keeps its own key row for one (atrest.tcl,
    # `attachment_key`). attachKeyRows answers every other account's row for
    # a hash, as {jid {iv key} ...}: a built client's from its file module,
    # an account with no client from its store on disk. atrest.tcl's Seal asks
    # before it encrypts a file that does not open under its url's own key,
    # since another account may have sealed it under a key of its own (an
    # alpha1 on-the-fly seal); its Unseal drops the rows that matched the
    # file it decrypted in place (attachKeyDrop), as those accounts' rows
    # no longer open it either.
    method attachKeyRows {hash {except ""}} {
        set out {}
        if {$account eq ""} { return {} }
        foreach jid [$self account list] {
            if {$jid eq $except} continue
            set row {}
            set client $self.client($jid)
            if {[info commands $client] ne ""} {
                catch {set row [$client file AttachKeyRow $hash]}
            } else {
                catch {
                    set text [$self AccountStoreKeyRow $jid $hash get]
                    if {$text ne ""} {
                        lassign $text ivB64 keyB64
                        set row [list [binary decode base64 $ivB64] \
                            [binary decode base64 $keyB64]]
                    }
                }
            }
            if {$row ne {}} { lappend out $jid $row }
        }
        return $out
    }

    # Whether a built client other than $except's has a live row showing
    # $url (atrest.tcl HeldElsewhere, before a purge drops a shared file).
    method urlShown {url {except ""}} {
        foreach jid [$self account list] {
            if {$jid eq $except} continue
            set client $self.client($jid)
            if {[info commands $client] eq ""} continue
            if {![catch {$client message messagestore showsUrl $url} shown] && $shown} { return 1 }
        }
        return 0
    }

    method attachKeyDrop {hash row {except ""}} {
        foreach {jid theirs} [$self attachKeyRows $hash $except] {
            if {$theirs ne $row} continue
            set client $self.client($jid)
            if {[info commands $client] ne ""} {
                catch {$client file DropAttachKey $hash}
                catch {$client file ReadCacheDrop $hash}
            } else {
                catch {$self AccountStoreKeyRow $jid $hash drop}
            }
        }
    }

    # The files under attachments/p2p the accounts but $except hold
    # (sessions.tcl SweepP2pCache): a built client's own word, else the
    # starts its store on disk names. An error when one cannot be read.
    method p2pHeld {{except ""}} {
        set out {}
        if {$account eq ""} { return {} }
        foreach jid [$self account list] {
            if {$jid eq $except} continue
            set client $self.client($jid)
            if {[info commands $client] ne "" && [$client has jinglefile]} {
                lappend out {*}[$client jinglefile HeldFiles]
                continue
            }
            if {$options(-transient) || ![file exists [$storage AccountStorePath $jid]]} continue
            set s [$storage OpenAccountStore $jid]
            try {
                foreach {key path} [$s module_prefix [$s account_id $jid] p2p_partial] {
                    lappend out [file normalize [encoding convertfrom utf-8 $path]]
                }
            } finally {
                $s destroy
            }
        }
        return $out
    }

    # The key row text of an account that has no client built, read
    # (`get`) or deleted (`drop`) through its store on disk, opened for the
    # call and closed after. "" for a transient backend, whose clients keep
    # their stores in memory, or an account with no store on disk yet.
    method AccountStoreKeyRow {jid hash op} {
        if {$options(-transient)} { return "" }
        if {![file exists [$storage AccountStorePath $jid]]} { return "" }
        set s [$storage OpenAccountStore $jid]
        try {
            set acc [$s account_id $jid]
            if {$op eq "drop"} {
                $s commit [list [::tacky::core::storage::op_module_delete $acc attachment_key $hash]]
                return ""
            }
            return [$s module_get_text $acc attachment_key $hash]
        } finally {
            $s destroy
        }
    }

    # Called where the store closes (storage lock, destroy, import; PauseClients
    # while one is swapped): a real client is destroyed outright, not just
    # disconnected - its db handle has to actually close so WAL mode fully
    # checkpoints and drops its -wal/-shm sidecar files, or they'd be left on
    # disk still tied to the pre-migration (plaintext) page contents once the
    # main file is swapped for the encrypted one, corrupting the next open.
    method DisconnectAllAccounts {} {
        # A promotion waiting on a call (PromoteClients) waits on a client
        # that goes now; the next unlock decides afresh.
        $self DropPromotions
        $self DropHandovers
        # Before CompleteUnlock (the pre-boot gate) no account module exists
        # and no client can have been built, so there is nothing to disconnect.
        if {$account eq ""} return
        foreach jid [$self account list] {
            set client $self.client($jid)
            if {[info commands $client] ne ""} {
                catch {$client destroy}
            }
        }
    }

    # The same for a store that is back in a moment (storage encrypt, split
    # and decrypt, which a host may run right after a sign-in): each stream is
    # kept for the client that `connect` builds next (HandOverClient), where
    # closing it dialled the account again and lost what the server had just
    # asked on it. A call or a transfer going on ends with its stream, as
    # DisconnectAllAccounts ends it. `connect` or DropHandovers follows.
    method PauseClients {} {
        if {[$self MainTierBusy] ne ""} {
            $self DisconnectAllAccounts
            return
        }
        $self DropPromotions
        $self DropHandovers
        if {$account eq ""} return
        foreach jid [$self account list] {
            set client $self.client($jid)
            if {[info commands $client] eq ""} continue
            # An anonymous account's store goes with its client.
            if {![$account IsAnonymous $jid]} {
                catch {$client Durable}
                $self HandOverClient $jid $client
            }
            catch {$client destroy}
        }
    }

    # -- the call tier ---------------------------------------------------
    #
    # The two-tier store: accounts.db is the call tier, under a
    # key the device holds with nobody present, and every <jid>.aps the main
    # tier, under one the person's presence releases. While storage is in its
    # `call` state -- a lock-screen call on a phone, a desktop in its tray
    # before anyone unlocked -- only the first is open, and `client` builds
    # each account a call-tier client (tacky_client -tier call): signed in
    # from the account row, with the modules a call needs and a throwaway
    # store. Once the person opens the main tier, storage calls
    # PromoteClients, and the call tier's calls leave their rows through
    # NoteCallRecord.
    #
    # Why a promotion rebuilds rather than upgrades in place: the modules a
    # call-tier client lacks would each need the <Ready> they missed (the
    # roster fetch, the archive walk, OMEMO's device lists), and calls.tcl
    # ends every call on a fresh <Ready>, so there is no in-place upgrade
    # that keeps a call. A client with no call is destroyed and built full
    # at once (it files what the call tier kept sealed, notify/lockedinbox.tcl,
    # and its new session's archive walk catches up on the rest); one with a call up keeps its call-tier session until
    # the last of its calls is over, and is built full then. The person
    # sees the messages of every other account at once, and those of the
    # account on the call when the call ends.

    # Accounts whose call-tier client waits for its calls to end before it
    # is built full: jid -> the `after idle` that looks again, "" while none
    # is armed.
    variable PromotePending {}

    # The rows of the calls the call tier saw, per account: acc -> list of
    # {chat call at}, `at` when the call ended (microseconds). In memory
    # only, across locks: written into the account's history by its next
    # full client (ReplayCallLedger), lost with the process -- the call
    # record is the call tier's only write, and the call tier has nowhere
    # durable to put it. At most CALL_LEDGER_MAX an account, the newest.
    variable CallLedger {}
    typevariable CALL_LEDGER_MAX 100

    # calls.tcl Finish's word, from a client with no message module.
    method NoteCallRecord {acc chat call} {
        set acc [jid norm [jid bare $acc]]
        set rows [expr {[dict exists $CallLedger $acc] ? [dict get $CallLedger $acc] : {}}]
        lappend rows [list $chat $call [tacky::clock microseconds]]
        if {[llength $rows] > $CALL_LEDGER_MAX} {
            set rows [lrange $rows end-[expr {$CALL_LEDGER_MAX - 1}] end]
        }
        dict set CallLedger $acc $rows
    }

    # The ledger's rows for $jid into the history of $client, a full client
    # of that account, then forgotten. A row that will not write is logged
    # and dropped with the rest: kept, it would be written again beside the
    # rows that did.
    method ReplayCallLedger {jid client} {
        set acc [jid norm [jid bare $jid]]
        if {![dict exists $CallLedger $acc]} return
        set rows [dict get $CallLedger $acc]
        dict unset CallLedger $acc
        foreach row $rows {
            lassign $row chat call at
            if {[catch {$client message LogCall $chat $call $at} err]} {
                jlog warn "a call the call tier saw was not logged: $err" -acc $acc
            }
            # The call tier's Settled dies with it: the full client knows
            # the call as finished too, so the archive's propose, read
            # again on its walk, never rings or logs it twice (the r14
            # review's M2).
            if {[dict exists $call sid] && [dict get $call sid] ne "" && [$client has calls]} {
                catch {$client calls NoteSettled [dict get $call sid]}
            }
        }
    }

    # Storage went from `call` to `unlocked` (tacky_storage Resume): every
    # account's call-tier client is built full, at once or, when it has a
    # call up, once its calls are over; an enabled account with no client
    # yet is built and connected as `connect` would.
    method PromoteClients {} {
        if {$account eq ""} return
        set enabled [$self account list -enabled 1]
        foreach jid [$self account list] {
            set client $self.client($jid)
            if {[info commands $client] eq ""} {
                if {$jid in $enabled} { [$self client $jid] connect }
                continue
            }
            if {[$client tier] ne "call"} continue
            if {[$self PromoteWaits $jid $client]} continue
            $self Promote $jid
        }
    }

    # Whether $client, a call-tier client, has a call up: then it is left on
    # its session and promoted when its calls have ended (OnCallTierCallOver).
    method PromoteWaits {jid client} {
        if {[catch {$client calls live_count} live] || $live == 0} { return 0 }
        if {![dict exists $PromotePending $jid]} {
            dict set PromotePending $jid ""
            $client bus subscribe $self calls:<Ended> [mymethod OnCallTierCallOver $jid]
            $client bus subscribe $self calls:<Failed> [mymethod OnCallTierCallOver $jid]
        }
        return 1
    }

    # A call of a client waiting for promotion ended. calls.tcl tells the
    # bus before it drops the call and writes its row (Finish), and the
    # client is not to be destroyed inside its own emit: the count is read
    # again once the event loop is idle.
    method OnCallTierCallOver {jid args} {
        if {![dict exists $PromotePending $jid]} return
        if {[dict get $PromotePending $jid] ne ""} return
        dict set PromotePending $jid [tacky::clock after idle [mymethod PromoteIfOver $jid]]
    }

    method PromoteIfOver {jid} {
        if {![dict exists $PromotePending $jid]} return
        dict set PromotePending $jid ""
        set client $self.client($jid)
        if {[info commands $client] eq "" || [$client tier] ne "call"
                || [$storage state] ne "unlocked"} {
            dict unset PromotePending $jid
            return
        }
        if {![catch {$client calls live_count} live] && $live > 0} return
        $self Promote $jid
    }

    # $jid's call-tier client destroyed and built full; an enabled account
    # connects -- on the call tier's stream, handed over (HandOverClient) --
    # and the calls its call tier saw go into its history.
    method Promote {jid} {
        dict unset PromotePending $jid
        set client $self.client($jid)
        catch {$client bus unsubscribe $self}
        catch {$client Durable}
        $self HandOverClient $jid $client
        catch {$client destroy}
        if {$jid ni [$self account list]} {
            $self DropHandovers
            return
        }
        set client [$self client $jid]
        if {$jid in [$self account list -enabled 1]} { $client connect }
        $self DropHandovers
    }

    # -- the stream across a tier switch ---------------------------------
    #
    # A client replaced by one of the other tier (Promote, DemoteClients)
    # hands its stream to the next (tacky_client HandOver, "the stream
    # across a tier switch" there): the socket, the XEP-0198 session, the
    # bound resource, a dial or resume under way. The next client of the
    # account, built by `client`, adopts it and takes it over at its
    # `connect` instead of dialling. Until 2026-11-03 each switch closed
    # the stream and the next client bound afresh.

    # Streams handed over and not adopted yet: jid -> the handover.
    variable Handovers {}
    # What each account's full client knew of the XEP-0490 node as the main
    # tier closed (message readPointsKnown), for its call-tier client
    # (tacky_client CallReadPointsSeed): jid -> points. Taken whether or not
    # the stream was handed over, since a stream down at the lock is the
    # case it is for.
    variable ReadBaselines {}

    method HandOverClient {jid client} {
        if {[catch {$client HandOver} h]} {
            jlog warn "the stream was not handed over, the next client dials: $h" -acc $jid
            return
        }
        if {$h ne ""} { dict set Handovers $jid $h }
    }

    # Every stream handed over that no client took (an account removed or
    # disabled in between, a switch cut short): closed as the client's
    # destructor would have closed it.
    method DropHandovers {} {
        dict for {jid h} $Handovers {
            set c [dict get $h conn]
            unset -nocomplain ::tacky_client::Held($c) ::tacky_client::HeldFresh($c)
            catch {$c close}
            catch {$c destroy}
        }
        set Handovers {}
    }

    # -- closing the main tier again ------------------------------------
    #
    # `storage close_main` (the messages'
    # key is dropped whenever the device locks, and asked for again at the
    # next show): the reverse of PromoteClients. Every client goes the way
    # `lock` takes it -- its burst committed and acked first, so what the
    # server was told is stored is -- and once the storage module has
    # dropped the main tier's key each account is built again in its call
    # tier and connected (`connect`), where what comes is sealed for the
    # next full client (notify/lockedinbox.tcl). Not while anything would be
    # cut: a call, ringing ones included, on any client of either tier,
    # or a file on its way in either direction (MainTierBusy); the storage
    # module looks again until nothing is.

    # Why the main tier cannot be closed now: `call`, `transfer`, or "" for
    # nothing in the way. A transfer is an HTTP upload or download of the
    # file module (its live entries) or a direct one (jinglefile's sessions,
    # an offer not yet answered included); a call is any calls.tcl holds, or a
    # group call we are in or enter, whoever else is there (groupcall).
    method MainTierBusy {} {
        if {$account eq ""} { return "" }
        set busy ""
        foreach jid [$self account list] {
            set client $self.client($jid)
            if {[info commands $client] eq ""} continue
            if {![catch {$client calls live_count} n] && $n > 0} { return call }
            if {[$client tier] ne "full"} continue
            if {![catch {$client groupcall live_count} n] && $n > 0} { return call }
            if {![catch {$client file live_count} n] && $n > 0} { set busy transfer }
            if {![catch {$client jinglefile live_count} n] && $n > 0} { set busy transfer }
        }
        return $busy
    }

    # Every client gone, its handled stanzas committed and acked first; the
    # storage module then drops the key and calls `connect`, which builds
    # each enabled account's client in the call tier.
    method DemoteClients {} {
        $self DropPromotions
        if {$account eq ""} return
        foreach jid [$self account list] {
            set client $self.client($jid)
            if {[info commands $client] eq ""} continue
            # An anonymous account's client keeps nothing in the main tier's
            # store: it goes on as it is (its store a temporary file).
            if {[$account IsAnonymous $jid]} continue
            catch {$client Durable}
            # Where the call tier's archive walk starts, the newest message
            # this client filed (tacky_client CallCursorNext), and what it needs
            # of the shut main tier to tell only what the full tier would
            # alert for (CallInboxHints).
            catch {$client CallInboxLeave}
            # What it knew of where the chats were read, for the call tier.
            if {![catch {$client message readPointsKnown} known]
                    && [lindex $known 0]} {
                dict set ReadBaselines $jid [lindex $known 1]
            }
            # Its stream goes on in the call tier (HandOverClient).
            $self HandOverClient $jid $client
            catch {$client destroy}
        }
    }

    # Every promotion still waiting, dropped: the clients it waited on are
    # going (DisconnectAllAccounts, the destructor).
    method DropPromotions {} {
        dict for {jid timer} $PromotePending {
            if {$timer ne ""} { tacky::clock after cancel $timer }
            catch {$self.client($jid) bus unsubscribe $self}
        }
        set PromotePending {}
    }

    method connect {} {
        foreach jid [$self account list -enabled 1] {
            [$self client $jid] connect
        }
        $self DropHandovers
    }

    method client {jid} {
        # One client per account whatever the spelling asked by: the
        # account's key, its store file and its events' -acc are the bare
        # JID as `jid norm` writes it.
        if {$jid ne "" && ![catch {jid norm $jid} n]} { set jid $n }
        if {![$self account exists -acc $jid]} {
            error "Account does not exist: $jid"
        }

        set client $self.client($jid)
        if {[info commands $client] eq ""} {
            set row [$account get -acc $jid]
            set username [dict get $row username]
            set password [dict get $row password]
            set domain   [dict get $row domain]
            set resource [$account resource -acc $jid]
            set extra [list -data-dir $options(-data-dir) \
                            -cache-dir $options(-cache-dir)]
            set tier full
            # An anonymous account (account.tcl's, since 1.3.0-rc1) keeps
            # nothing: in either tier its store is a temporary file under a
            # random key, as the call tier's, deleted with the client, and
            # it signs in with SASL ANONYMOUS under the nick it was added with.
            set anonymous [$account IsAnonymous $jid]
            set anonOpts {}
            if {$anonymous} {
                set template tacky-guest-.aps
                if {$options(-cache-dir) ne "" && [file isdirectory $options(-cache-dir)]} {
                    set template [file join $options(-cache-dir) $template]
                }
                close [file tempfile tmp $template]
                lappend extra -store-path $tmp -store-throwaway 1 \
                    -rawkey [tacky_throwaway_key]
                set anonOpts [list -anonymous 1 -nick [dict get $row nick]]
            } elseif {[$storage state] eq "call"} {
                # The call tier (see "the call tier" above): the account's
                # own store is shut, so the client gets a store of its own
                # that dies with it. Not `-store-path ""`: that is no store
                # in memory but a temporary file on disk (tacky::core::storage
                # TempPath), written in the clear, and tacky_store takes no
                # key for one. So a temporary file of our own, born 0600 and
                # keyed with 32 random bytes nobody keeps -- what a call
                # writes there (a setting, a caps row) cannot be read from
                # what a crash leaves of it -- and deleted with the client
                # (-store-throwaway).
                set tier call
                # In the cache directory when there is one: the system's
                # temporary directory is not always the app's to write
                # (an Android app has no TMPDIR, and Tcl's fallback is
                # not writable there).
                set template tacky-call-.aps
                if {$options(-cache-dir) ne "" && [file isdirectory $options(-cache-dir)]} {
                    set template [file join $options(-cache-dir) $template]
                }
                close [file tempfile tmp $template]
                lappend extra -tier call -store-path $tmp -store-throwaway 1 \
                    -rawkey [tacky_throwaway_key]
            } elseif {!$options(-transient)} {
                # One store file (tacky::core::storage over the sqlite3 package)
                # per account, keyed with the same DEK as accounts.db -- or,
                # once the store is split, the main tier's -- handed out by
                # the storage module while the store is unlocked and dropped
                # at `storage lock`. (Upstream Tacky's $jid.db, a sqlite
                # history, is not read.)
                lappend extra -store-path [$storage AccountStorePath $jid] \
                    -rawkey [$storage rawkey]
            }
            # accounts.db, where the call tier seals what it cannot read and
            # a full client finds it (notify/lockedinbox.tcl).
            if {[$storage store] ne "" && !$anonymous} {
                lappend extra -call-store [$storage store]
            }
            lappend extra -account $jid {*}[$self connOptions]
            # The row's endpoint comes after connOptions: an account that
            # names its host outranks the process-wide -connect-host.
            lappend extra {*}[$account endpointOptions $row]
            # Which SASL the account signs in with (account.tcl `sasl2`) and
            # its pin, from the stored row (`get` reads NULL as 1 and holds
            # no pin).
            if {!$anonymous} { lappend extra {*}[$account SignInOptions [$account Row $jid]] }
            # The certificates the user accepted for the account (account.tcl's
            # CERTPIN), from accounts.db, which the call tier has open too:
            # every client dials with them, not only one an `enable` or an
            # answer configured, so a pin outlives the process it was taken in.
            lappend extra -tls-overrides [$account TlsOverrides $jid]
            # The resource the user chose, as the Bind 2 tag.
            set chosen [$account ChosenResource $jid]
            if {$chosen ne ""} { lappend extra -bind-tag $chosen }
            # The stream the account's previous client handed over.
            set adopted [dict exists $Handovers $jid]
            if {$adopted} {
                lappend extra -adopt [dict get $Handovers $jid]
                dict unset Handovers $jid
            }
            tacky_client $client \
                -username $username \
                -password $password \
                -host $domain \
                -resource $resource \
                -user-agent-id [$account user_agent_id -acc $jid] \
                -fast-token [dict get $row fast_token] \
                -fast-token-mechanism [dict get $row fast_token_mechanism] \
                -fast-token-count [dict get $row fast_token_count] \
                -fast-token-expiry [dict get $row fast_token_expiry] \
                -fast-token-invalidate [$account InvalidatePending $jid] \
                -oauth-token [dict get $row oauth_token] \
                -enabled [expr {[dict get $row enabled] && ![$account disconnected -acc $jid]}] \
                -owner $self \
                {*}$anonOpts \
                {*}$extra
            # A client built while the app is in the background inherits
            # what `conn set_active` last said; the session says it at ready.
            # An adopted stream's session was told already (and a second
            # `online 0` would probe it again): only the client hears it.
            if {$adopted} {
                if {!$Active} { $client NoteActive 0 }
            } else {
                if {!$Active} { $client set_active 0 }
                # And one built while the host has no network is told so, so
                # its first dial is the network's return, not a failure.
                if {!$Online} { $client set_online 0 }
            }
            # What the host said for this account alone while the store was
            # locked (`conn`).
            if {[dict exists $LockedWords $jid]} {
                set words [dict get $LockedWords $jid]
                dict unset LockedWords $jid
                dict for {word on} $words { $client $word $on }
            }
            # A full client is where the calls the call tier saw are written.
            if {$tier eq "full" && !$anonymous} { $self ReplayCallLedger $jid $client }
            # A call-tier client starts from what the full one knew of the
            # read points (DemoteClients); a full one makes its own.
            if {[dict exists $ReadBaselines $jid]} {
                if {$tier eq "call"} {
                    catch {$client CallReadPointsSeed [dict get $ReadBaselines $jid]}
                }
                dict unset ReadBaselines $jid
            }
        }
        return $client
    }

    # The connection options every session this process opens shares: the
    # trust anchors, the dial override, the plaintext allowance and the
    # device name. For the account clients above and for the short-lived
    # session account.tcl's link_device opens beside one.
    # The trust anchors every session dials with: -tls-ca's file and the
    # user's tls_ca_file (TlsCaFile), as one list conn's -tls-ca takes.
    # Read again at every connect (account.tcl's enable) and pushed to every
    # built client when the setting changes (SettingChanged), so a
    # certificate trusted or withdrawn while an account is enabled counts
    # from its next connect, not from the next start.
    method tlsCaFiles {} {
        set cas {}
        if {$options(-tls-ca) ne ""} { lappend cas $options(-tls-ca) }
        set userCa [$self TlsCaFile]
        if {$userCa ne ""} { lappend cas $userCa }
        return $cas
    }

    # The installation settings a session dials by, 0 or 1 each, read from
    # this object's own setting module (tacky_setting_get asks a client's
    # -owner, which the backend has not): XEP-0495's `happy_eyeballs` races
    # the targets of each SRV priority together, on unless it is `0` (since
    # 1.3.0; it was on only at `1`); XEP-0509's `iap` sends a redial's
    # authentication with the stream open where the server advertised a
    # config version, on only at `1`. Both at once, so a change reaches a
    # built client too: read at every connect (account.tcl's enable) and
    # pushed to every built client when either changes (SettingChanged).
    method connSettings {} {
        set out {}
        foreach {key opt on} {happy_eyeballs -happy-eyeballs 1 iap -iap 0} {
            if {[catch {$self setting get -key $key} v]} { set v "" }
            if {$on} {
                lappend out $opt [expr {$v ne "0"}]
            } else {
                lappend out $opt [expr {$v eq "1"}]
            }
        }
        return $out
    }

    method connOptions {} {
        set extra {}
        set cas [$self tlsCaFiles]
        if {[llength $cas]} {
            lappend extra -tls-ca $cas
        }
        if {$options(-connect-host) ne ""} {
            lappend extra -connect-host $options(-connect-host)
        }
        if {$options(-connect-port) ne ""} {
            lappend extra -port $options(-connect-port)
        }
        if {$options(-allow-plain)} {
            lappend extra -allow-plain 1
        }
        # Both always: happy_eyeballs `0` must reach a conn whose default is 1.
        lappend extra {*}[$self connSettings]
        if {$options(-device-name) ne ""} {
            lappend extra -device-name $options(-device-name)
        }
        if {$options(-client-name) ne ""} {
            lappend extra -client-name $options(-client-name) -software $options(-client-name)
        }
        if {$options(-client-form) ne ""} {
            lappend extra -client-form $options(-client-form)
        }
        return $extra
    }

    # The `tls_ca_file` setting: a PEM file of the user's own trust anchors --
    # a company's or a self-hosted server's CA -- trusted beside the system's
    # root store by every account's connection and, through the transfer
    # object, every https transfer. The path is the client's: it copies the
    # file somewhere of its own and stores that. A path that no longer reads (a data
    # directory wiped under a setting that survived) is logged and left out
    # rather than failing every connect, unlike -tls-ca, whose wrong path is
    # a launch mistake and should fail loudly.
    method TlsCaFile {} {
        if {[catch {$self setting get -key tls_ca_file} path] || $path eq ""} {
            return ""
        }
        if {![file readable $path]} {
            jlog warn "tls_ca_file is not readable; the system's roots alone" -path $path
            return ""
        }
        return $path
    }

    # Privacy choice $key written as each account's own value: the clients
    # that exist, and with the main store open (plaintext or unlocked, not
    # locked nor the call tier) the others' (built for it,
    # as `setting set -acc` builds one); an anonymous account not built
    # keeps nothing and starts from the installation's value anyway.
    method PrivacyToAccounts {key value} {
        foreach n [$self WritableAccounts] {
            if {[catch {[$self client $n] setting set -key $key -value $value} err]} {
                jlog inform "privacy: $key not written for $n: $err"
            }
        }
    }

    # The accounts of PrivacyToAccounts.
    method WritableAccounts {} {
        set full [expr {![catch {$storage state} st] && $st in {plaintext unlocked}}]
        set out {}
        foreach jid [$self account list] {
            if {[catch {jid norm $jid} n]} { set n $jid }
            if {[info commands $self.client($n)] ne ""
                    || ($full && ![$account IsAnonymous $n])} { lappend out $n }
        }
        return $out
    }

    # An installation-wide setting was written (tacky_setting -onchange): the
    # one that names a file this process holds open state for is re-read,
    # the file modules react to `keep_attachments_decrypted` by sweeping
    # their files (files/file.tcl), `preserve_history` turned off purges
    # the messages' kept history, `otr_enabled` turned to 0 ends the secret
    # chats' sessions, `mtproto_enabled` advertises MTProto secret chats or
    # withdraws them, and the sessions take a new
    # `xml_console_backlog`, `software_info_public` publishes our XEP-0232
    # form or withdraws it, `muc_legacy_mentions` re-enables the apush
    # targets, `profile_styles` takes in or leaves alone others' avatars,
    # mood, activity, tune and shared items -- the clients that exist; one
    # built later reads the setting itself.
    method SettingChanged {key value} {
        if {$key eq "keep_attachments_decrypted"} {
            # (A disabled account's files too.)
            foreach n [$self WritableAccounts] {
                if {[catch {[$self client $n] file OnSetting $key $value} err]} {
                    jlog inform "files: $key not carried out for $n: $err"
                }
            }
        }
        # A privacy choice (privacy.tcl) written for the installation, as a
        # host of before 1.4.0 writes it: the starting value of an account
        # added later, and every account's own value now (each synced to
        # that account's devices), the accounts whose client is not built
        # (a disabled one) too. Only when the installation's value moved:
        # a host that writes the same value again at every start does not
        # undo a choice another device made since.
        if {[tacky_privacy_key $key] && [$setting previous] ne $value} {
            $self PrivacyToAccounts $key $value
        }
        # A module the core does not name hears its own setting on its
        # client's bus: `otr_enabled` 0, every secret chat's live session
        # ends; `mtproto_enabled` and `olm_enabled` (unset is 1 since
        # 1.3.0), the feature advertised or withdrawn.
        foreach client [info commands "$self.client(*)"] {
            catch {$client bus publish installation:<Setting> -key $key -value $value}
        }
        # `room_presence_status`: the rooms hear our presence with or
        # without our status text and idle time (muc.tcl).
        if {$key eq "room_presence_status"} {
            foreach client [info commands "$self.client(*)"] {
                catch {$client muc OnSetting $key $value}
            }
        }
        # `software_info_public`: our XEP-0232 form published or withdrawn
        # (caps.tcl).
        if {$key eq "software_info_public"} {
            foreach client [info commands "$self.client(*)"] {
                catch {$client caps OnSetting $key $value}
            }
        }
        # `muc_legacy_mentions`: every apush target is enabled again with
        # apushNickMentions or without it (push.tcl).
        if {$key eq "muc_legacy_mentions"} {
            foreach client [info commands "$self.client(*)"] {
                catch {$client push MuteChanged}
            }
        }
        # `profile_styles`: others' avatars, mood, activity, tune and
        # shared items received or left alone (tacky_client
        # ProfileStylesChanged), our presence sent once per account.
        if {$key eq "profile_styles"} {
            foreach client [info commands "$self.client(*)"] {
                catch {$client ProfileStylesChanged}
            }
        }
        # The XML console's backlog (serverinfo.tcl): every client's session
        # keeps the new count from now on.
        if {$key eq "xml_console_backlog"} {
            foreach client [info commands "$self.client(*)"] {
                catch {$client serverinfo backlog $value}
            }
        }
        # `preserve_history` off (`0`; unset or anything else is on): what
        # it kept goes, from every account's store (messagestore
        # "Revisions"); a client built later sweeps its own as it starts.
        # On again, the next patch or clear keeps from then.
        if {$key eq "preserve_history" && $value eq "0"} {
            foreach client [info commands "$self.client(*)"] {
                catch {$client message PurgeKept}
            }
        }
        if {$key in {happy_eyeballs iap}} {
            set dial [$self connSettings]
            foreach client [info commands "$self.client(*)"] {
                catch {$client configure {*}$dial}
            }
        }
        if {$key eq "tls_ca_file"} {
            $self ApplyTlsCa
            # Every client built so far: its conn holds the list it was made
            # with, and a withdrawn file left there would fail its next connect.
            set cas [$self tlsCaFiles]
            foreach client [info commands "$self.client(*)"] {
                catch {$client configure -tls-ca $cas}
            }
        }
    }

    # The transfer object's copy of the same setting: the builtin client adds
    # the file to its pool, a host gets it as ca_file on every <Transfer>.
    method ApplyTlsCa {} {
        if {$transfer eq ""} return
        $transfer configure -ca-file [$self TlsCaFile]
    }

    # The host process's lifecycle, as the JSON `conn` module: the four
    # methods a phone's app delegate calls, with -acc naming one account or
    # absent for every account that is enabled and built. Everything else on
    # `conn` (pull, state, ...) is per account and routes as before.
    #
    #   conn suspend        ?-acc A?    the OS is about to freeze us: every
    #                                   live session drops its socket without
    #                                   a footer and waits to be resumed
    #   conn resume         ?-acc A?    we are back: resume what was suspended
    #   conn network_changed ?-acc A?    an interface came or went
    #   conn set_active -active 0|1 ?-acc A?   XEP-0352; remembered for
    #                                   accounts built later in this process
    #   conn set_online -online 0|1 ?-acc A?   whether the host has a network
    #                                   (session/liveness.tcl); remembered likewise.
    #                                   A word about the network, no lock: a
    #                                   first dial goes at once all the same;
    #                                   what must not dial is disabled
    #
    # Each replies with the number of accounts it did something to. While the
    # store is locked there is no account to do it to: 0, and what set_active
    # and set_online said is kept for the clients the unlock builds, also
    # what they said for one account.
    variable Active 1
    variable Online 1
    # What set_active and set_online said with -acc while the store was
    # locked: {bare JID {method 0|1 ...} ...}, until that client is built, a
    # later word for every account outranks it or the account is removed.
    variable LockedWords {}

    method ForgetLockedWords {jid} {
        catch {dict unset LockedWords [jid norm $jid]}
    }

    method conn {method args} {
        # Before CompleteUnlock there is no account module either.
        set locked [expr {$account eq "" || [$storage state] eq "locked"}]
        if {$locked && $method in {set_active set_online} && [dict exists $args -acc]} {
            set flag [expr {$method eq "set_active" ? "-active" : "-online"}]
            set on [dict getdef $args $flag ""]
            if {![string is boolean -strict $on]} {
                error "conn $method: $flag must be a boolean, got \"$on\""
            }
            dict set LockedWords [jid norm [dict get $args -acc]] $method [expr {!!$on}]
            return 0
        }
        # One account's set_active goes through its client, which keeps the
        # word for `chats looking` beside telling the session.
        if {$method eq "set_active" && [dict exists $args -acc]
                && [dict exists $args -active]} {
            set on [dict get $args -active]
            if {![string is boolean -strict $on]} {
                error "conn set_active: -active must be a boolean, got \"$on\""
            }
            [$self client [dict get $args -acc]] set_active $on
            return 1
        }
        # One account's resume goes through its client too, which keeps a
        # disabled account off the network.
        if {$method eq "resume" && [dict exists $args -acc]} {
            return [[$self client [dict get $args -acc]] resume]
        }
        if {$method ni {suspend resume network_changed set_active set_online}
                || [dict exists $args -acc]} {
            return [$self _routeToClient conn $method {*}$args]
        }
        set on 1
        if {$method in {set_active set_online}} {
            set flag [expr {$method eq "set_active" ? "-active" : "-online"}]
            if {![dict exists $args $flag]} {
                error "conn $method: $flag is required"
            }
            set on [dict get $args $flag]
            if {![string is boolean -strict $on]} {
                error "conn $method: $flag must be a boolean, got \"$on\""
            }
            if {$method eq "set_active"} {
                set Active [expr {!!$on}]
            } else {
                set Online [expr {!!$on}]
            }
            # It outranks an earlier word for one account.
            foreach jid [dict keys $LockedWords] { dict unset LockedWords $jid $method }
        }
        if {$locked} { return 0 }
        set n 0
        # The word on the network is told to a disabled account's client too,
        # if it is built: enabled later, its session knows it.
        set which [expr {$method eq "set_online" ? {} : {-enabled 1}}]
        foreach jid [$self account list {*}$which] {
            set client [$account live_client -acc $jid]
            if {$client eq ""} continue
            switch -- $method {
                set_active { $client set_active $on; incr n }
                set_online { incr n [expr {!![$client set_online $on]}] }
                default   { incr n [expr {!![$client $method]}] }
            }
        }
        return $n
    }

    # Whether this host says what it showed of each `notify <Sealed>`
    # (`notify told`): its word for this process alone (`notify confirms`).
    # Kept over a restart it would speak for a host that says nothing.
    variable Confirms 0
    method confirms {} { return $Confirms }

    # `notify confirms`, which is no account's, and `notify told` while the
    # account's main tier is shut and its client has no notify module.
    method notify {method args} {
        if {$method eq "confirms"} {
            set on [dict getdef $args -value 1]
            if {![string is boolean -strict $on]} {
                error "notify confirms: -value must be a boolean, got \"$on\""
            }
            set Confirms [expr {!!$on}]
            return $Confirms
        }
        if {$method eq "told" && [dict exists $args -acc]
                && ![catch {$self client [dict get $args -acc]} client] && [$client tier] eq "call"} {
            lassign [::tacky_notify::ToldArgs $args] chat ids shown
            return [$client CallShown $chat $ids $shown]
        }
        $self _routeToClient notify $method {*}$args
    }

    # What `conn set_active` last said, for a client built afterwards.
    method active {} { return $Active }
    # And what `conn set_online` last said.
    method online {} { return $Online }

    delegate method * using {%s _routeToClient %m}

    # The wire modules of an end-to-end encryption protocol, which a build
    # may leave out (protocols.mk's WITH_*, tacky::core::build): every method of
    # one whose protocol is not built is refused with errorcode {TACKY
    # NOT_BUILT <protocol>} before any account is looked at (since 1.3.0).
    typevariable PROTOCOL_MODULES {
        omemo omemo otr otr mtproto mtproto matrix olm ox openpgp chatmail chatmail
    }

    method _routeToClient {module method args} {
        # mtproto's web apps (networks/telegram/webapps.tcl) need nothing of the
        # secret chats: answered in a build without MTProto and by a
        # client without the mtproto component (the browser worker) alike.
        set webapp [expr {$module eq "mtproto" && [string match webapp_* $method]}]
        # Nor does whether a gateway's Matrix chat is encrypted need Olm.
        set told [expr {$module eq "matrix" && $method eq "state"}]
        if {!$webapp && !$told && [dict exists $PROTOCOL_MODULES $module]
                && ![::tacky::core::build::has [dict get $PROTOCOL_MODULES $module]]} {
            ::tacky::core::build::refuse "$module $method" [dict get $PROTOCOL_MODULES $module]
        }
        # The host's answers to `file <Transfer>` carry no account: the
        # transfer object is the backend's (client/httptransfer.tcl).
        if {$module eq "file" && $method in {transfer_progress transfer_done}
                && ![dict exists $args -acc]} {
            return [$transfer [string range $method [string length transfer_] end] {*}$args]
        }
        set client [$self client [dict get $args -acc]]
        # A module the client was built without is refused as such, with
        # errorcode TACKY TIER <tier> <module>: the page goes on asking while
        # the tier switches under it (`storage close_main` builds the call
        # tier as the phone locks; its `chats hide`, its `chats show` and
        # `avatar visible` before the reopen, an Android log of 2026-11-08),
        # and the wire drops a notify refused so (dispatch) where snit's
        # "delegates method ... to undefined component" reached bgerror.
        set mod [expr {$webapp ? [$client lacks mtprotoapps] : [$client lacks $module]}]
        # An optional module this account has not turned on, by its own
        # name: the host shows its switch.
        if {$mod ne "" && [$client tier] eq "full" && [$client optional $mod] ne ""} {
            return -code error -errorcode [list TACKY MODULE_OFF $mod] \
                "$module $method: off for this account (setting [$client optional $mod])"
        }
        if {$mod ne ""} {
            set tier [$client tier]
            if {$tier eq "call"} {
                set why "the main tier is closed (storage `call`): this account's client has no $mod module until it opens"
            } else {
                set why "this account's client is built without the $mod module"
            }
            return -code error -errorcode [list TACKY TIER $tier $mod] "$module $method: $why"
        }
        $client $module $method {*}$args
    }
}

