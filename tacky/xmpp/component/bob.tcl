# bob.tcl - `tacky::xmpp::component bob H ...`: the component's XEP-0231
# Bits of Binary part, wiring over the shared bob module
# (tacky/xmpp/modules/bob.tcl, taco_bob), which serves blobs by cid for the
# component as it does for a client.
#
# New loads the module on the handle's entity when the handle is made, so a
# component whose host never calls `bob` still answers an inbound
# <iq type='get'><data xmlns='urn:xmpp:bob'/></iq> with item-not-found.
# Everything the module keeps (the served store) is the module's; this file
# only checks the public ensemble's arguments in the component's words
# (TACKY COMPONENT ARG) and turns its calls into the module's:
#
#   bob H put TYPE BYTES ?-max-age S?   -> put TYPE BYTES ?-max-age S?, the
#                                          cid; tackygram's QR code
#                                          (`bob $H put image/png $bytes -max-age 30`)
#   bob H get CID                       -> get CID, {mime base64} or {}
#   bob H drop CID                      -> drop CID
#   bob H data CID                      -> data CID, the <data/> node a
#                                          served cid answers with -- W3's
#                                          STAGE `data {CID ..}` writes this
#                                          inline after an ad-hoc form's.
#
# A component has no persistent store (no account, no keyring), so what
# `put` serves lives for the handle's session alone, as the served store
# always did; nothing on a component ever calls the module's `keep` or
# `fetch` (a client's receiving side), so this file offers none of those.

namespace eval ::tacky::xmpp::component::bob {
    namespace path ::tacky::xmpp::component
}

# The handle's bob module (made by New).
proc ::tacky::xmpp::component::bob::Mod {H} {
    return [component::LoadModule $H bob]
}

proc ::tacky::xmpp::component::bob::New {H} {
    Mod $H
}

# -- the public ensemble: `tacky::xmpp::component bob H ...` ------------------------

proc ::tacky::xmpp::component::bob::Cmd {H args} {
    if {![llength $args]} { Arg "bob: expected a subcommand" }
    set sub [lindex $args 0]
    set rest [lrange $args 1 end]
    switch -- $sub {
        put  { Put $H {*}$rest }
        get  { Get $H {*}$rest }
        drop { Drop $H {*}$rest }
        data { Data $H {*}$rest }
        default { Arg "bob: unknown subcommand \"$sub\"" }
    }
}

proc ::tacky::xmpp::component::bob::Put {H args} {
    if {[llength $args] < 2} {
        Arg "wrong # args: should be \"bob H put TYPE BYTES ?-max-age S?\""
    }
    set mime [lindex $args 0]
    set bytes [lindex $args 1]
    set rest [lrange $args 2 end]
    if {[llength $rest] % 2} {
        Arg "wrong # args: should be \"bob H put TYPE BYTES ?-max-age S?\""
    }
    foreach {k v} $rest {
        if {$k ne "-max-age"} { Arg "put: unknown option $k" }
    }
    return [[Mod $H] put $mime $bytes {*}$rest]
}

proc ::tacky::xmpp::component::bob::Get {H args} {
    if {[llength $args] != 1} { Arg "wrong # args: should be \"bob H get CID\"" }
    return [[Mod $H] get [lindex $args 0]]
}

proc ::tacky::xmpp::component::bob::Drop {H args} {
    if {[llength $args] != 1} { Arg "wrong # args: should be \"bob H drop CID\"" }
    [Mod $H] drop [lindex $args 0]
    return
}

proc ::tacky::xmpp::component::bob::Data {H args} {
    if {[llength $args] != 1} { Arg "wrong # args: should be \"bob H data CID\"" }
    return [[Mod $H] data [lindex $args 0]]
}
