# XEP-0452 MUC Mention Notifications (version 0.2.2, 2022-01-11): a
# skeleton since 1.1.6. Nothing here is called by the client: no inbound
# notification is read, `message <Mentioned>` is still never emitted, and
# urn:xmpp:mmn:0 is not advertised. These are the builders and parsers of
# the spec's wire shapes, for the implementation to come.
#
# A room whose owner turned muc#roomconfig_forwardmentions on forwards a
# groupchat message that mentions an affiliated user (a XEP-0372 reference)
# to that user's bare JID while they are not joined, the whole message
# inside <mentions xmlns='urn:xmpp:mmn:0'><forwarded xmlns='urn:xmpp:forward:0'/>
# with its <delay/>. Opting in is registering a nick with the room (XEP-0045
# §7.10, muc set_registration); the switch is in the room's configuration
# form (muc get_config / set_config), so neither needs a method of its own.
#
#   ::tacky::mucmention::parse MESSAGE  -> {room R stamp S message M} for a
#                                          notification, M the forwarded
#                                          groupchat <message/> node; "" for
#                                          any other message, for one not from
#                                          a bare JID R, one whose forwarded
#                                          message is not a groupchat message
#                                          from an occupant of R, or a
#                                          notification with no forwarded message
#   ::tacky::mucmention::wrap ROOM TO MESSAGE ?STAMP?
#                                       -> the notification a room sends TO
#                                          (a test peer's side of the exchange)
#   ::tacky::mucmention::config_field ENABLED
#                                       -> the {var value} pair of the room
#                                          configuration's field, for set_config
#
# The hook the implementation will fill, empty now: a notification checked
# and handed over (where the stored row and <Mentioned> will come from).
#
#   ::tacky::mucmention::on_notification ACC NOTIFICATION   no-op

namespace eval ::tacky {}
namespace eval ::tacky::mucmention {
    variable NS urn:xmpp:mmn:0
    variable NS_FORWARD urn:xmpp:forward:0
    variable NS_DELAY urn:xmpp:delay
    variable CONFIG_VAR muc#roomconfig_forwardmentions
}

proc ::tacky::mucmention::parse {message} {
    variable NS
    variable NS_FORWARD
    variable NS_DELAY
    if {[dict get $message tag] ne "message"} { return "" }
    set mentions [lindex [xsearch $message mentions -ns $NS] 0]
    if {$mentions eq ""} { return "" }
    set fwd [lindex [xsearch $mentions forwarded -ns $NS_FORWARD] 0]
    if {$fwd eq ""} { return "" }
    set inner [lindex [xsearch $fwd message] 0]
    if {$inner eq ""} { return "" }
    set outerFrom [dict getdef [dict get $message attrs] from ""]
    set room [jid bare $outerFrom]
    set innerFrom [dict getdef [dict get $inner attrs] from ""]
    if {$room eq "" || [jid resource $outerFrom] ne ""
        || [dict getdef [dict get $inner attrs] type ""] ne "groupchat"
        || ![jid matches-bare $innerFrom $room]
        || [jid resource $innerFrom] eq ""} {
        return ""
    }
    set stamp [xsearch $fwd delay -ns $NS_DELAY -get @stamp]
    dict create room $room stamp $stamp message $inner
}

proc ::tacky::mucmention::wrap {room to message {stamp ""}} {
    variable NS
    variable NS_FORWARD
    variable NS_DELAY
    j message -to $to -from $room {
        j mentions -ns $NS {
            j forwarded -ns $NS_FORWARD {
                if {$stamp ne ""} { j delay -ns $NS_DELAY -stamp $stamp }
                j #as-is $message
            }
        }
    }
}

proc ::tacky::mucmention::config_field {enabled} {
    variable CONFIG_VAR
    list $CONFIG_VAR [expr {$enabled ? 1 : 0}]
}

proc ::tacky::mucmention::on_notification {acc notification} {}
