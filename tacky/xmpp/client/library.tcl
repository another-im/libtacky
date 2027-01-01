# tacky_library - what this library is: its version and what the build
# carries (since 1.3.0). Pure, per process, no account: the type sits on
# backend itself (`tacky library ...`), as color does.
#
# Tacky API:
#     tacky library version
#         Returns a dict: version (the release, as XEP-0092 answers it:
#         disco.tcl's SoftwareVersion), protocols (the end-to-end encryption
#         protocols built in, a list in known's order: omemo, olm, otr,
#         mtproto, livekit, matrixrtc, openpgp, chatmail), known (every protocol a build may carry, the
#         ones not in protocols left out by the build: protocols.mk's WITH_*
#         knobs). The same set as tacky_protocols() (embed/tacky.h) answers.
#         features (since 1.3.6): the optional APIs this library has,
#         for a host built against several releases to offer only what is
#         there: conversations_backup (account inspect_ and
#         import_conversations_backup, conversations-import.tcl),
#         trust_room_voice (file trust_sender keeps a room that speaks
#         itself, a gateway's channel, by its occupant id, and
#         untrust_sender takes a room's JID).

tacky::type tacky_library {

    tackymethod version {args} {
        dict create \
            version [tacky_disco::SoftwareVersion] \
            protocols [::tacky::core::build::protocols] \
            known [::tacky::core::build::known] \
            features [list conversations_backup trust_room_voice]
    }
}
