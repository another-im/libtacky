# Stand-ins for C extensions that are not part of this build.
#
# The modules that use them (calls, audio, video, file) are still referenced by
# message, messagestore, client, account and storage, so deleting those
# modules would break the tree. Stubbing the *extension* instead keeps every
# reference resolvable and fails only if a feature is actually exercised --
# which is what lets the real extensions drop in later with no code change.
#
# OMEMO is not stubbed any more: `tackyomemo` (_build/ext/tackyomemo, over tacky-omemo)
# is the real extension, and lib/taco/modules/omemo.tcl is written against it.
# tclwuffs is gone (2026-09-29): Tacky decodes no images, thumbnails are the hosts'.
# `mtls` is gone altogether (2026-09-17), and so is the libcurl binding
# (2026-09-25): the XMPP connection's TLS is tacky-xmpp's, and an
# HTTP transfer is the builtin client's (tackyhttp, lib/tackyhttp in Tcl over tackytls) or the
# host's (lib/taco/modules/transfer.tcl).
set dir [file dirname [info script]]
foreach {pkg file} {
    tackymedia::datachannel::video  tackymedia_video.tcl
    tackymedia::datachannel::audio  tackymedia_audio.tcl
    tackymedia::datachannel::rtc    tackymedia_rtc.tcl
} {
    package ifneeded $pkg 0.0 [list source [file join $dir $file]]
}
