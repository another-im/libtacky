# build.tcl - the package `tacky::core::build`: what this build of libtacky
# carries, as the modules ask it and `library version` answers it (since
# 1.3.0). The end-to-end encryption protocols are build options (protocols.mk's
# WITH_OMEMO, WITH_OLM, WITH_OTR, WITH_MTPROTO, WITH_LIVEKIT, WITH_MATRIXRTC and
# WITH_OPENPGP): one left out has no crate and no binding in the build, and the
# modules over it answer as a client without it would. livekit (since 1.3.0)
# is the LiveKit client calls on a LiveKit SFU run on (MatrixRTC's, MUC2 voice
# channels'); matrixrtc has no crate of its own but the LiveKit binding's second
# package, tacky::matrixrtc, which only a build with it registers.
#
#   ::tacky::core::build::known           -> {omemo olm otr mtproto livekit matrixrtc mls openpgp}, every
#                                            protocol a build may carry, in this order
#   ::tacky::core::build::protocols       -> the ones this build carries, in that order
#   ::tacky::core::build::has PROTOCOL    -> 0|1
#   ::tacky::core::build::binding PROTOCOL -> its binding's package (tacky::omemo, ...)
#   ::tacky::core::build::refuse WHAT PROTOCOL
#                                         raises "WHAT: this build has no <name> ..."
#                                         with errorcode {TACKY NOT_BUILT PROTOCOL}
#
# libtacky.a says which (embed/tacky.c sets ::tacky::core::build::compiled
# from what it was compiled with, before anything loads). A Tcl program over
# the shared extensions in _build/ext/ (the suites, tclsh) has no such word:
# there a protocol is built when its binding loads, which a build without
# it leaves out of _build/ext/ (deps.mk prune-off-exts). OpenPGP is no
# binding of its own but tacky-crypto's feature in tacky::crypto (since
# 1.3.0, WITH_OPENPGP): there it is built when the ensemble says so.

package provide tacky::core::build 0.1

namespace eval ::tacky::core::build {
    variable KNOWN {omemo olm otr mtproto livekit matrixrtc mls openpgp}
    variable BINDING {
        omemo     tacky::omemo
        olm       tacky::olm
        otr       tacky::otr
        mtproto   tacky::mtproto
        livekit   tacky::livekit
        matrixrtc tacky::matrixrtc
        mls       tacky::mls
        openpgp   tacky::crypto
    }
    variable NAME {
        omemo     OMEMO
        olm       {Matrix end-to-end encryption (Olm)}
        otr       OTR
        mtproto   {MTProto secret chats}
        livekit   {LiveKit calls}
        matrixrtc MatrixRTC
        mls       {MLS group encryption}
        openpgp   OpenPGP
    }
    # protocol -> 0|1, worked out once per interpreter (Detect).
    variable Have {}
}

proc ::tacky::core::build::known {} {
    variable KNOWN
    return $KNOWN
}

proc ::tacky::core::build::binding {protocol} {
    variable BINDING
    if {![dict exists $BINDING $protocol]} {
        error "tacky::core::build: no protocol \"$protocol\" (one of [join [known] {, }])"
    }
    dict get $BINDING $protocol
}

proc ::tacky::core::build::protocols {} {
    lmap p [known] {
        if {![has $p]} continue
        set p
    }
}

proc ::tacky::core::build::has {protocol} {
    variable Have
    binding $protocol
    if {![dict exists $Have $protocol]} {
        dict set Have $protocol [Detect $protocol]
    }
    dict get $Have $protocol
}

proc ::tacky::core::build::refuse {what protocol} {
    variable NAME
    binding $protocol
    return -code error -errorcode [list TACKY NOT_BUILT $protocol] \
        "$what: this build has no [dict get $NAME $protocol] (libtacky built with WITH_[string toupper $protocol]=0)"
}

# Whether the build carries PROTOCOL: the compiled set when the shim gave
# one; else whether its binding loads (asked once per protocol, so a
# program that never asks for one loads nothing of it).
proc ::tacky::core::build::Detect {protocol} {
    if {[info exists ::tacky::core::build::compiled]} {
        return [expr {$protocol in $::tacky::core::build::compiled}]
    }
    if {[catch {package require [binding $protocol]}]} { return 0 }
    if {$protocol eq "openpgp"} {
        return [expr {![catch {::tacky::crypto::openpgp available} a] && $a == 1}]
    }
    return 1
}
