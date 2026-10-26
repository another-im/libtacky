# libtacky's own message content (since 1.1.5): contact cards, dice,
# service messages, live locations, hidden links and spoilers, and the push
# hint, as pure procs over message nodes -- the wire forms of
# docs/protocol/contact-0.md, dice-0.md, service-0.md, live-location-0.md,
# spans-0.md and push-hint-0.md. The message module calls them where it
# builds and parses a message; nothing here touches a client or a store.
#
# Public procs:
#   content::no_push_node kind        -> <no-push xmlns='urn:tacky:push-hint:0'/>
#                                        (push-hint-0.md), for beside a
#                                        message's encryption
#   content::contact_node card        -> <contact/> of a card {jid name tel}
#   content::contact_body card        -> the card's fallback body
#   content::parse_contact msgNode    -> {jid name tel} or ""
#   content::dice_range emoji         -> the die's highest value, 0 for none
#   content::dice_node emoji value    -> <dice/>
#   content::dice_body emoji value    -> "🎲 4"
#   content::parse_dice msgNode       -> {emoji value} or ""
#   content::roll emoji               -> a secure roll in the die's range
#   content::parse_live geolocParent  -> {live_until T heading H live_stopped S}
#                                        or "" (the <live/> beside a geoloc)
#   content::parse_service msgNode    -> {kind actor attrs} or ""
#   content::service_body service     -> the notice's English line
#   content::parse_spans msgNode body fbRanges
#                                     -> the spans of a body as kept
#   content::fallback_node ns         -> the XEP-0428 whole-body fallback for ns

namespace eval content {
    variable NS_PUSH urn:tacky:push-hint:0
    variable NS_CONTACT urn:tacky:contact:0
    variable NS_DICE urn:tacky:dice:0
    variable NS_LIVE urn:tacky:live-location:0
    variable NS_SERVICE urn:tacky:service:0
    variable NS_SPANS urn:tacky:spans:0
    # Telegram's dice and their ranges (dice-0.md §3).
    variable DICE [dict create 🎲 6 🎯 6 🎳 6 🏀 5 ⚽ 5 🎰 64]
}

# <no-push/>: the push service skips the message (push-hint-0.md). Always
# written outside any encryption.
proc content::no_push_node {kind} {
    variable NS_PUSH
    j no-push -ns $NS_PUSH -kind $kind
}

# XEP-0428: the whole body stands in for the element of namespace $ns.
proc content::fallback_node {ns} {
    j fallback -ns urn:xmpp:fallback:0 -for $ns
}
