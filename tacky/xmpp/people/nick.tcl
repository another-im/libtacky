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
#
# A nick a stanza carries (XEP-0172 §4.2, §4.3): a person who is not our
# contact yet, or whom the roster leaves unnamed, may say who they are on a
# presence subscribe or on the messages they send (a gateway may
# put its user's name on every message it relays). Such a nick
# is kept beside the published one, as an item of its own (item id
# `carried`, its `at` the stanza's time) under the same node in the same
# SQLite table, and names the person only when nothing better does:
#
#   roster name  >  published nick (PEP)  >  carried nick  >  the address
#
# (author.tcl, chatlist.tcl). Only a 1:1 stanza from the peer's own bare
# JID is heard (message.tcl, roster.tcl): never a room's groupchat, a MUC
# PM, a stanza a room relays or a copy of our own. A JID that has a roster
# name never takes one, so nobody renames a contact by writing; the newest
# stanza's nick wins, so an archive page read after a live message does not
# undo it. A change of the name it gives is told as <Changed> -jid, as a
# published nick's is. A subscribe's nick is anybody's to send, so that of a
# person not in the roster and with no message in the history goes with the
# request declined (roster deny) and with the JID blocked, and CarriedLoose
# of them are kept, the oldest going first.

tacky::type tacky_nick {
    typevariable NS http://jabber.org/protocol/nick

    # A carried nick as it may name a row: C0 and C1 controls made spaces, and
    # the invisible format characters (Unicode Cf: bidi embeddings, overrides
    # and isolates, the marks, zero-width spaces and joiners, the soft hyphen,
    # the BOM, tags) taken out, so a stranger's name cannot reverse or hide
    # what the list shows; trimmed.
    proc CleanCarried {nick} {
        set nick [regsub -all {[\x00-\x1f\x7f-\x9f]+} $nick " "]
        set nick [regsub -all {[\u00ad\u0600-\u0605\u061c\u06dd\u070f\u08e2\u180e\u200b-\u200f\u202a-\u202e\u2060-\u2064\u2066-\u206f\ufeff\ufff9-\ufffb\U000110bd\U000110cd\U0001bca0-\U0001bca3\U0001d173-\U0001d17a\U000e0001\U000e0020-\U000e007f]+} $nick ""]
        string trim $nick
    }
    variable client

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        # A stranger's nick is not taken (pubsub.tcl, -contacts).
        $client pubsub handler http://jabber.org/protocol/nick -contacts \
            [mymethod OnNotification]
        $client pubsub old http://jabber.org/protocol/nick ask
        $client caps addFeature http://jabber.org/protocol/nick+notify
        $client bus subscribe $self roster:<Refused> [mymethod OnRefused]
        $client bus subscribe $self blocking:<Changed> [mymethod OnBlocked]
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
        set opts(-onerror) [tacky_onerror $client nick set $opts(-command) $opts(-onerror)]
        $client vcard set_nick -nick $opts(-nick)
        if {[dict getdef $args -bookmarks ""] eq "skip"} {
            $client bookmarks default_nick -nick $opts(-nick)
        } else {
            $client bookmarks set_nick_all -nick $opts(-nick)
        }
        $self publish -nick $opts(-nick) \
            -command $opts(-command) -onerror $opts(-onerror)
    }

    # The item id a carried nick is kept under (see the header).
    typevariable CARRIED carried
    # The longest carried nick kept, in characters: a stranger's name is
    # one line on a row, not a payload.
    typevariable CarriedMax 256
    # The most carried nicks kept of people not in the roster and with no
    # message in the history.
    typevariable CarriedLoose 500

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
        $client RefuseAnonymous "publish a nick"
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client nick publish $opts(-command) $opts(-onerror)]
        set nick $opts(-nick)
        $client pubsub publishItem $NS [j item {
            j nick -ns $::tacky_nick::NS -body $nick
        }] [expr {[catch {$client vcard PictureFields} f] ? {} : $f}] [mymethod OnPublishResult $nick $opts(-command) $opts(-onerror)]
    }

    # Fetch nick from server (IQ get on the PEP node).
    method fetch {args} {
        set jid [jid norm [dict get $args -jid]]
        $client iq request -to $jid -payload \
            [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node "http://jabber.org/protocol/nick"
            }] -command [mymethod OnFetchResult $jid [dict getdef $args -command ""] \
                [tacky_onerror $client nick fetch \
                        [dict getdef $args -command ""] [dict getdef $args -onerror ""]]]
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
        set jid [$client bare]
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
                {*}$onerror "Could not fetch the nick of $jid: [stanza_error_text $stanza]"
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

    # The nick $jid's latest 1:1 stanza carried ("" for none), whatever
    # outranks it.
    method Carried {jid} {
        set jid [jid norm [jid bare $jid]]
        [$client store] pep_item_text [$client account_id] $jid $NS $CARRIED
    }

    # What names $jid when the roster does not: the published nick, else the
    # carried one, else "".
    method Name {jid} {
        set jid [jid norm [jid bare $jid]]
        set nick [$self get -jid $jid]
        if {$nick ne ""} { return $nick }
        return [$self Carried $jid]
    }

    # bare JID -> {name source}, for everyone Name names: source `pep`
    # (published) or `carried`.
    method Names {} {
        set out {}
        foreach {item source} [list $CARRIED carried current pep] {
            foreach {jid payload at} [[$client store] pep_node_items [$client account_id] $NS $item] {
                if {$payload eq ""} continue
                dict set out $jid [list [encoding convertfrom utf-8 $payload] $source]
            }
        }
        return $out
    }

    # A 1:1 stanza from $jid's bare JID carried <nick/> $nick at $ts
    # (microseconds; now when ""). The caller has judged the stanza (see the
    # header); here a JID with a roster name, our own, an empty nick and an
    # older stanza than the one kept are refused. <Changed> goes out when the
    # name the nick gives moved: not while a published nick outranks it.
    method Heard {jid nick {ts ""}} {
        set jid [jid norm [jid bare $jid]]
        set nick [CleanCarried $nick]
        set nick [string range $nick 0 [expr {$CarriedMax - 1}]]
        if {$nick eq ""} return
        if {$jid eq [$client bare]} return
        if {[$client roster nameOf $jid] ne ""} return
        if {$ts eq ""} { set ts [tacky::clock microseconds] }
        set at [expr {entier($ts) / 1000}]
        set store [$client store]
        set acc [$client account_id]
        set keptAt [$store pep_item_at $acc $jid $NS $CARRIED]
        if {$keptAt ne "" && $at < $keptAt} return
        set old [$self Carried $jid]
        $store commit [list [::tacky::core::storage::op_pep_put $acc \
            $jid $NS $CARRIED [encoding convertto utf-8 $nick] $at]]
        if {$keptAt eq ""} {
            set loose [lsearch -all -inline -not -exact [$store pep_loose $acc $NS $CARRIED] $jid]
            $self DropCarried [lrange $loose [expr {$CarriedLoose - 1}] end]
        }
        if {$old ne $nick && [$self get -jid $jid] eq ""} {
            $client emit nick <Changed> -jid $jid
        }
    }

    # The carried nicks of JIDS forgotten.
    method DropCarried {jids} {
        if {![llength $jids]} return
        set acc [$client account_id]
        [$client store] commit [lmap jid $jids {
            ::tacky::core::storage::op_pep_remove $acc $jid $NS $CARRIED
        }]
        foreach jid $jids {
            if {[$self get -jid $jid] eq ""} { $client emit nick <Changed> -jid $jid }
        }
    }

    method OnRefused {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        if {[$self Carried $jid] eq ""} return
        if {$jid in [[$client store] pep_loose [$client account_id] $NS $CARRIED]} {
            $self DropCarried [list $jid]
        }
    }

    # A blocked entry is a full JID, a bare one or a domain.
    method OnBlocked {args} {
        set blocked [dict create]
        foreach entry [dict getdef $args -list {}] { dict set blocked $entry 1 }
        if {![dict size $blocked]} return
        $self DropCarried [lmap jid [[$client store] pep_loose [$client account_id] $NS $CARRIED] {
            if {![dict exists $blocked $jid] && ![dict exists $blocked [jid domain $jid]]} continue
            set jid
        }]
    }

    # The body of an item's <nick/> in the nick namespace, trimmed; "" for
    # none.
    proc NickOf {item} {
        if {$item eq ""} { return "" }
        # As it may name a row: cleaned and cut as a carried one (Heard).
        set nick [CleanCarried [xsearch $item nick -ns $::tacky_nick::NS -get body]]
        string range $nick 0 [expr {$CarriedMax - 1}]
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
