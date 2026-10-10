# csi.tcl - XEP-0352 Client State Indication for a session.
#
# The host says whether the user is looking (`active`), whatever the state;
# the session says it to the server on a ready stream whose features offer
# urn:xmpp:csi:0, and again on every Ready that needs it. A nonza: not
# counted, not kept for an ack, and never said to a server that did not
# offer it, since one that did not answers it with
# <unsupported-stanza-type/> and a closed stream.
#
# A fresh stream starts active on the server, or inactive when the Bind 2
# request said <inactive/> inside the bind (bind.tcl asks Inline); a resumed
# one keeps whatever the old stream last said. So Ready says the word when
# the server's idea and the host's differ, and always after a resume.
#
# The hold (R16): after a SASL2 bind or resume the features are the Bind 2
# inline list standing in for the server's own, and a server may list CSI
# there without taking the nonza (Prosody's community mod_sasl2_bind2
# without mod_csi). While they are provisional the word waits R_DELAY; the
# server's own <stream:features/> usually arrive meanwhile and replace them,
# and when the delay is up the word goes only if the features then offer
# CSI. Prosody sends its features right after <success/>, and ejabberd
# after a bind, its inline list leaving CSI out even with mod_client_state.
#
# What the server's own features said is the session's, not the stream's
# (`server`): ejabberd sends none after a resume, and its resumed stream
# starts active again, so the inline list without CSI would keep the
# host's word from it on every resume. Each set of the server's
# own features after authentication records whether they offer CSI
# (Learn); a fresh SASL2 bind, a session new to the server, forgets it
# (Forget). While it is known it stands for CSI in the provisional list
# (session::Features) and the word needs no hold.
#
# The dict, Get $S csi: active (the host's word, 1 until told), due (when a
# held word was held from, or ""), server (1 or 0 as the server's own
# features last offered CSI in this session, "" before any).

namespace eval ::tacky::xmpp::session::csi {
    namespace path ::tacky::xmpp::session
    variable NS urn:xmpp:csi:0
    variable R_DELAY 100
}

proc ::tacky::xmpp::session::csi::Init {S} {
    Set $S csi [dict create active 1 due "" server ""]
}

proc ::tacky::xmpp::session::csi::Reset {S} { Dset $S csi due "" }

proc ::tacky::xmpp::session::csi::IsActive {S} { return [Dget $S csi active 1] }

proc ::tacky::xmpp::session::csi::Word {S} {
    return [expr {[IsActive $S] ? "active" : "inactive"}]
}

# Whether the stream's features offer XEP-0352.
proc ::tacky::xmpp::session::csi::Offered {S} {
    variable NS
    return [expr {$NS in [session::Features $S]}]
}

# The server's own features after authentication, just set: what they say
# of CSI is the session's from now on.
proc ::tacky::xmpp::session::csi::Learn {S} {
    variable NS
    if {[Get $S mode] ne "client"} return
    Dset $S csi server [expr {$NS in [session::Features $S]}]
}

proc ::tacky::xmpp::session::csi::Forget {S} { Dset $S csi server "" }

# The server's word on CSI from its own features in this session, or ""
# when none have been seen.
proc ::tacky::xmpp::session::csi::Known {S} { return [Dget $S csi server ""] }

# Whether a word now waits R_DELAY: the features are the inline list and
# the server's own have not said yet.
proc ::tacky::xmpp::session::csi::Holds {S} {
    return [expr {[Get $S provisional] && [Known $S] eq ""}]
}

# What the Bind 2 request carries: <inactive/> when the host already said
# the user is away, else nothing (the stream starts active).
proc ::tacky::xmpp::session::csi::Inline {S} {
    variable NS
    if {[IsActive $S]} { return "" }
    return [dict create tag inactive ns $NS attrs {} body {} tail {} children {}]
}

# Say the host's word now, to a ready client stream that offers it.
proc ::tacky::xmpp::session::csi::Say {S} {
    variable NS
    if {![Get $S ready] || [Get $S mode] ne "client" || ![Offered $S]} { return 0 }
    session::Send $S [dict create tag [Word $S] ns $NS attrs {} body {} tail {} children {}]
    return 1
}

# Ready: say what differs from what the server holds, or hold it while
# the features are the Bind 2 list and the server's own have not said.
proc ::tacky::xmpp::session::csi::AfterReady {S resumed} {
    variable NS
    set saidInactive [expr {!$resumed && $NS in [Get $S inline]}]
    set say [expr {$resumed || [IsActive $S] == $saidInactive}]
    if {!$say} return
    if {[Holds $S]} {
        Dset $S csi due [liveness::Now]
        return
    }
    Say $S
}

# The host's word. Recorded whatever the state; on a ready stream said at
# once, or held as Ready holds it. A word already held goes as it is when
# the delay is up, so nothing goes now.
proc ::tacky::xmpp::session::csi::Active {S on} {
    Dset $S csi active $on
    if {![Get $S ready] || [Dget $S csi due] ne ""} return
    if {[Holds $S]} {
        Dset $S csi due [liveness::Now]
        return
    }
    Say $S
}

# The held word, when its delay is up: said if the features then offer CSI.
proc ::tacky::xmpp::session::csi::Due {S now} {
    variable R_DELAY
    set t0 [Dget $S csi due]
    if {$t0 eq "" || $now - $t0 < $R_DELAY} return
    Dset $S csi due ""
    Say $S
}

proc ::tacky::xmpp::session::csi::Deadline {S} {
    variable R_DELAY
    set t0 [Dget $S csi due]
    if {$t0 eq ""} { return "" }
    return [expr {$t0 + $R_DELAY}]
}
