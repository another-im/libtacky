# tacky_library - what this library is: its version and what the build
# carries (since 1.3.0). Pure, per process, no account: the type sits on
# backend itself (`tacky library ...`), as color does.
#
# Tacky API:
#     tacky library version
#         Returns a dict: version (the release, as XEP-0092 answers it:
#         disco.tcl's SoftwareVersion), protocols (the end-to-end encryption
#         protocols built in, a list in known's order: omemo, olm, otr,
#         mtproto, livekit, matrixrtc), known (every protocol a build may carry, the
#         ones not in protocols left out by the build: protocols.mk's WITH_*
#         knobs). The same set as tacky_protocols() (embed/tacky.h) answers.
#         omemo_pq (since 1.4.0): whether OMEMO carries PQ-OMEMO2 (tacky-omemo
#         built with its `pq` feature, protocols.mk's WITH_OMEMO_PQ: off makes
#         a pure-GPL build), asked of the OMEMO binding itself.

tacky::type tacky_library {

    tackymethod version {args} {
        dict create \
            version [tacky_disco::SoftwareVersion] \
            protocols [::tacky::core::build::protocols] \
            known [::tacky::core::build::known] \
            omemo_pq [expr {[::tacky::core::build::has omemo]
                && [llength [info commands ::tacky::omemo::ratchet::pq::*]] > 0}]
    }
}
