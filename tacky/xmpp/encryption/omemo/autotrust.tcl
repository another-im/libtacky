# autotrust.tcl - XEP-0450 Automatic Trust Management (version 0.4.0, 2021-10-04,
# Experimental), over XEP-0434 trust messages (trustmessages.tcl): the usage
# namespace, the trust message ATM sends (OMEMO 2 keys under usage
# urn:xmpp:atm:1) and the question whether a parsed one is ATM's. Spoken
# since 1.2.0 by the omemo module (encryption/omemo/omemo.tcl, its ATM section:
# `omemo set_auto_trust`, `auto_trust`, `trust_uri`, `apply_trust_uri`,
# `<TrustSynced>`), which seals these in OMEMO 2 envelopes, decides whom
# they go to and acts on the ones it reads.
#
#   ::tacky::atm::message OWNERS ?ENCRYPTION?
#                                    -> the <trust-message/> ATM sends (trustmessages.tcl's
#                                       element, usage urn:xmpp:atm:1,
#                                       encryption urn:xmpp:omemo:2 unless given)
#   ::tacky::atm::is_atm PARSED      -> 1 when a tm::parse result is ATM's
#                                       (usage urn:xmpp:atm:1), else 0

namespace eval ::tacky {}
namespace eval ::tacky::atm {
    variable NS urn:xmpp:atm:1
    variable NS_OMEMO2 urn:xmpp:omemo:2
}

proc ::tacky::atm::message {owners {encryption ""}} {
    variable NS
    variable NS_OMEMO2
    if {$encryption eq ""} { set encryption $NS_OMEMO2 }
    return [::tacky::tm::element $NS $encryption $owners]
}

proc ::tacky::atm::is_atm {parsed} {
    variable NS
    expr {[dict getdef $parsed usage ""] eq $NS}
}
