# XEP-0452 MUC Mention Notifications (version 0.2.2, 2022-01-11), since
# 1.2.0 (a skeleton since 1.1.6): the parser muc.tcl's OnMentionNotification
# reads a room's notification with, told as `message <Mentioned>`; the
# builder for a test peer's side and the configuration field. Nothing is
# advertised (urn:xmpp:mmn:0 is the room's).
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
#                                          from an occupant of R (a valid JID
#                                          R/nick), or a
#                                          notification with no forwarded message
#   ::tacky::mucmention::wrap ROOM TO MESSAGE ?STAMP?
#                                       -> the notification a room sends TO
#                                          (a test peer's side of the exchange)
#   ::tacky::mucmention::config_field ENABLED
#                                       -> the {var value} pair of the room
#                                          configuration's field, for set_config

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
        || ![jid valid $innerFrom] || ![jid matches-bare $innerFrom $room]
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
    # The forwarded stanza keeps jabber:client (XEP-0297 §3.2), said on it,
    # or it would be in urn:xmpp:forward:0.
    if {[dict get $message ns] eq ""} { dict set message ns jabber:client }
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

# The room module's part `mentions`: a notification told, once.

tacky::type tacky_muc_mentions {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # XEP-0452 notifications told already (room|id|body), the latest 256.
    variable MentionsTold {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    # -- XEP-0452 MUC Mention Notifications (since 1.2.0) ------------------
    #
    # A room whose owner turned muc#roomconfig_forwardmentions on (opting in
    # is registering a nick with it, muc set_registration) forwards a
    # groupchat message mentioning us to our bare JID while we are not in
    # it: <mentions xmlns='urn:xmpp:mmn:0'><forwarded/></mentions>
    # (mentionnotice.tcl reads it, checking the forwarded message is a
    # groupchat one of the room's occupants). Told as message <Mentioned>
    # with the room, the message's id (the room's stanza-id, else its own),
    # the sender's nick, the text (at most 1024 characters) and the room's
    # stamp; only from a room we know (joined, bookmarked or followed), not
    # for a room we are in (its message reaches us anyway; Prosody's module
    # sends them regardless), a hidden room, or one already told. Nothing is
    # stored: the message itself comes with the room's history. Only a copy
    # from a channel of a MUX room of ours is filed and told as a message is
    # (since 1.5.0): nobody joins such a channel to read it.

    method OnMentionNotification {stanza} {
        set n [::tacky::mucmention::parse $stanza]
        if {$n eq ""} {
            jlog debug "muc: a mention notification that is none dropped"
            return
        }
        set room [jid norm [dict get $n room]]
        if {[$muc MarkedHidden $room]} return
        if {[$muc Has $room]} return
        # A room no history of which comes at a join, for nobody joins it: this
        # copy is the message itself, and whoever knows such rooms files it.
        if {[$client ask of takesMention $room $stanza $n]} return
        if {[catch {$client message IsKnownRoom $room} known] || !$known} {
            $muc Stranger [xsearch $stanza -get @from] $stanza
            return
        }
        $self TellMention $room $n
    }

    # <Mentioned> for the notification N (mentionnotice.tcl's parse) of ROOM,
    # once. mux.tcl's too, for a copy it could not file.
    method TellMention {room n} {
        set inner [dict get $n message]
        set id ""
        foreach sid [xsearch $inner stanza-id -ns urn:xmpp:sid:0] {
            set by [xsearch $sid -get @by]
            if {$by ne "" && [jid valid $by] && [jid norm [jid bare $by]] eq $room} {
                set id [xsearch $sid -get @id]
                break
            }
        }
        set archived $id
        if {$id eq ""} { set id [xsearch $inner -get @id] }
        set author [jid resource [xsearch $inner -get @from]]
        set key $room|$id|$author|[xsearch $inner body -get body]
        if {$key in $MentionsTold} return
        lappend MentionsTold $key
        if {[llength $MentionsTold] > 256} { set MentionsTold [lrange $MentionsTold end-127 end] }
        set now [tacky::clock microseconds]
        set ts [ParseTimestamp [dict get $n stamp]]
        # The room's stamp on our clock (message.tcl "One clock").
        catch {set ts [$client message FromServerClock $ts]}
        if {$ts eq "" || $ts > $now} { set ts $now }
        # Told already, by a push, the call tier or an earlier run.
        set alert [dict create jid $room ts $ts mention 1 id [xsearch $inner -get @id] \
            server_id $archived nick $author rowless 1]
        if {![catch {$client notify ToldBefore $alert} told] && $told} return
        catch {$client notify ToldAdd $alert}
        set body [string range [xsearch $inner body -get body] 0 1023]
        $muc emit message <Mentioned> -jid $room -id $id -nick $author -body $body -timestamp $ts
    }
}

namespace eval ::tacky_muc_mentions { namespace path [list ::tacky_muc {*}[namespace path]] }
