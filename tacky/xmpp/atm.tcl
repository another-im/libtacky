# atm.tcl - XEP-0450 Automatic Trust Management (version 0.4.0, 2021-10-04,
# Experimental), over XEP-0434 trust messages (tm.tcl). A skeleton since
# 1.1.6: the usage namespace, the trust message ATM sends (OMEMO 2 keys
# under usage urn:xmpp:atm:1), the question whether a parsed one is ATM's,
# and the hooks the omemo module will call, all empty. Nothing calls them:
# no trust message is sent or read, `omemo set_auto_trust`, `omemo
# auto_trust` and `omemo <TrustSynced>` stay reserved (omemo.tcl), and
# urn:xmpp:atm:1 is not advertised.
#
#   ::tacky::atm::message OWNERS ?ENCRYPTION?
#                                    -> the <trust-message/> ATM sends (tm.tcl's
#                                       element, usage urn:xmpp:atm:1,
#                                       encryption urn:xmpp:omemo:2 unless given)
#   ::tacky::atm::is_atm PARSED      -> 1 when a tm::parse result is ATM's
#                                       (usage urn:xmpp:atm:1), else 0
#
# What the implementation will do (§5): a key the user authenticates by hand
# (a fingerprint compared, a Trust Message URI scanned) makes this device
# send, sealed in an OMEMO 2 SCE envelope (tm.tcl's header), an
# authentication message for that key to each own device whose key is
# authenticated, and one naming every authenticated own key to the device
# just authenticated; a distrusted key the same with <distrust/>. A trust
# message is acted on only from a device whose key is authenticated; one
# from a device not yet authenticated is kept (Postpone) and acted on once
# it is. With auto trust off (`omemo set_auto_trust -enabled 0`) none is
# sent and none acted on.
#
# The hooks (empty; documented for the implementation):
#
#   ::tacky::atm::Authenticated ACC JID KEYS TRUSTED
#       the user authenticated (TRUSTED 1) or distrusted (0) KEYS of JID by
#       hand: send the messages above
#   ::tacky::atm::Received ACC FROM DEVICE PARSED
#       a trust message (tm::parse) came sealed from FROM's DEVICE: act on it,
#       or Postpone it while DEVICE's key is not authenticated
#   ::tacky::atm::Postpone ACC FROM DEVICE PARSED
#       keep it in the omemo store until DEVICE's key is authenticated
#   ::tacky::atm::Postponed ACC FROM DEVICE   -> the kept ones, {} now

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

# -- hooks, empty until XEP-0450 is spoken ---------------------------------------

proc ::tacky::atm::Authenticated {acc jid keys trusted} { return }
proc ::tacky::atm::Received {acc from device parsed} { return }
proc ::tacky::atm::Postpone {acc from device parsed} { return }
proc ::tacky::atm::Postponed {acc from device} { return {} }
