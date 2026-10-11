# tacky_nick - manages XEP-0172 User Nickname via PEP.

# Publishes and receives nicknames via PubSub node
# http://jabber.org/protocol/nick.  Caches nicknames in SQLite and
# fires events on change.

# tacky nick set -acc $acc -nick $nick ?-command $cb?
#     Set own nick via PEP and vcard-temp
# tacky nick get -acc $acc -jid $bareJid
#     Returns cached nick string or ""
# tacky nick publish -acc $acc -nick $nick ?-command $cb?
#     Publish own nick via PEP only
# tacky nick fetch -acc $acc -jid $bareJid
#     Fetch nick from server and cache it
#
# tacky listen nick <Changed> -acc $acc $command
#   -jid $bareJid

#
# A notification is read for the <nick xmlns='http://jabber.org/protocol/nick'/>
# of its newest item only; a <nick/> in another namespace is no nick. An
# item whose nick is empty, a retraction of the item, and a purge or
# deletion of the node all say the person has no nick now: the cached one
# is dropped and <Changed> goes out (XEP-0172 publishes an empty
# <nick/> to clear it).

snit::type tacky_nick {
    typevariable NS http://jabber.org/protocol/nick
    variable client

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # A stranger's nick is not taken (pubsub.tcl, -contacts).
        $client pubsub handler http://jabber.org/protocol/nick -contacts \
            [mymethod OnNotification]
        $client caps addFeature http://jabber.org/protocol/nick+notify
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler http://jabber.org/protocol/nick}
    }

    # Set own nick via PEP, vcard-temp, and bookmarks.
    # Updates all existing bookmarks and joined rooms unless -bookmarks skip.
    # The PEP publish answers the caller, so it goes last: a step above that
    # throws is answered as the error by tacky_call, and nothing is
    # published to answer the same caller a second time.
    method set {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        $client vcard set_nick -nick $opts(-nick)
        if {[dict getdef $args -bookmarks ""] eq "skip"} {
            $client bookmarks default_nick -nick $opts(-nick)
        } else {
            $client bookmarks set_nick_all -nick $opts(-nick)
        }
        $self publish -nick $opts(-nick) \
            -command $opts(-command) -onerror $opts(-onerror)
    }

    # Get cached nick for a JID.  Returns the nick string or "".
    tackymethod get {args} {
        set jid [jid norm [dict get $args -jid]]
        [$client store] pep_item_text [$client account_id] $jid \
            http://jabber.org/protocol/nick current
    }

    # Publish own nick via PubSub (refused without a write once the server
    # is known to have no PEP). An empty -nick clears it (XEP-0172).
    # -command hears "" once the server has it; a refusal reaches -onerror
    # with the server's text.
    method publish {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set nick $opts(-nick)
        $client pubsub publishItem $NS [j item {
            j nick -ns $::tacky_nick::NS -body $nick
        }] {} [mymethod OnPublishResult $nick $opts(-command) $opts(-onerror)]
    }

    # Fetch nick from server (IQ get on the PEP node).
    method fetch {args} {
        set jid [jid norm [dict get $args -jid]]
        $client iq request -to $jid -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node "http://jabber.org/protocol/nick"
            }] -command [mymethod OnFetchResult $jid [dict getdef $args -command ""] \
                [dict getdef $args -onerror ""]]
    }

    method OnPublishResult {nick userCmd onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            if {$onerror ne ""} {
                set text [dict get [stanza_error $stanza] text]
                if {$text eq ""} { set text "Could not update nickname" }
                {*}$onerror $text
            }
            return
        }
        set jid [jid norm [jid bare [$client cget -jid]]]
        if {$nick eq ""} {
            $self Forget $jid
        } else {
            $self Remember $jid $nick
            $client emit nick <Changed> -jid $jid
        }
        if {$userCmd ne ""} {
            {*}$userCmd ""
        }
    }

    # A tokened `fetch` hears $command with the nick fetched ("" when none is
    # published) or $onerror with the refusal.
    method OnFetchResult {jid command onerror stanza} {
        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "error"} {
            if {$onerror ne ""} {
                set err [stanza_error $stanza]
                set text [dict get $err text]
                if {$text eq ""} { set text [dict get $err condition] }
                {*}$onerror "Could not fetch the nick of $jid: $text"
            }
            return
        }

        set nick [NickOf [lindex [xsearch $stanza pubsub items item] end]]

        # An empty fetch means nothing is published, not that the nick was
        # cleared; only a notification carries a retraction.
        if {$nick ne ""} {
            $self Remember $jid $nick
            $client emit nick <Changed> -jid $jid
        }
        if {$command ne ""} { {*}$command $nick }
    }

    # pubsub.tcl fills in our own bare JID for an event with no from.
    method OnNotification {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        set event [lindex [xsearch $stanza event] 0]

        if {[llength [xsearch $event purge]] || [llength [xsearch $event delete]]
                || [llength [xsearch $event items retract]]} {
            # Nothing published any more: no nick.
            $self Forget $from
            return
        }
        set items [xsearch $event items item]
        if {[llength $items] == 0} return
        set item [lindex $items end]
        if {![llength [xsearch $item nick -ns $NS]]} {
            jlog debug "nick: ignoring an item from '$from' with no <nick xmlns='$NS'/>"
            return
        }
        set nick [NickOf $item]
        if {$nick eq ""} {
            $self Forget $from
            return
        }
        $self Remember $from $nick
        $client emit nick <Changed> -jid $from
    }

    # The body of an item's <nick/> in the nick namespace, trimmed; "" for
    # none.
    proc NickOf {item} {
        if {$item eq ""} { return "" }
        string trim [xsearch $item nick -ns $::tacky_nick::NS -get body]
    }

    # Cache a JID's nick as the PEP item it is: publisher, the nick node, one
    # item. Committed, so the next `get` sees it.
    method Remember {jid nick} {
        [$client store] commit [list [::tacky::core::storage::op_pep_put [$client account_id] \
            $jid $NS current [encoding convertto utf-8 $nick]]]
    }

    # Drop a JID's cached nick, announcing it only when there was one.
    method Forget {jid} {
        if {[$self get -jid $jid] eq ""} return
        [$client store] commit [list [::tacky::core::storage::op_pep_remove [$client account_id] \
            $jid $NS current]]
        $client emit nick <Changed> -jid $jid
    }
}
