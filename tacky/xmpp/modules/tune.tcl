# tacky_tune - XEP-0118 User Tune over PEP.
#
# tacky tune set -acc $acc ?-artist A? ?-length SECONDS? ?-rating 1..10?
#         ?-source ALBUM? ?-title T? ?-track N? ?-uri URI?
#     Publish what we are listening to (at least one field). Nothing is
#     published unless the host calls this: it feeds the tune from its
#     player (MPRIS, a media session). Publishes are rate-limited (XEP-0118
#     §4: a player skipping through tracks): at most one every
#     MinIntervalMs (10 s); a call inside the window waits for its end, a
#     later call (set or clear) replacing it, and the last one wins. Every
#     call answers "" once the publish that carries it or replaced it has
#     reached the server; a refusal is the error of each.
# tacky tune clear -acc $acc
#     Publish an empty <tune/> (XEP-0118 §4: the music stopped). Rate-
#     limited with `set`.
# tacky tune get -acc $acc -jid $bareJid
#     -> {jid active artist length rating source title track uri received}:
#        the last tune a JID published (ours included), active 0 for none.
# tacky tune list -acc $acc
#     -> the same for every JID with a tune, by JID.
#
# tacky listen tune <Changed> -acc $acc $command
#     -jid -active -artist -length -rating -source -title -track -uri
#     -received
#
# The node is http://jabber.org/protocol/tune, at the server's default
# access model (presence). Receiving is on by default (+notify in our
# caps); the account setting `tune_notify` set to 0 takes +notify out of our
# caps (our presence is sent again so the server learns it), forgets the
# contacts' tunes kept and ignores any that still come; any other value, or
# none, turns it back on. An event is taken from our own account or a
# roster contact (pubsub.tcl -contacts), its newest item only; an empty
# <tune/>, one with none of the fields below, a retraction, a purge or a
# deletion say there is none now (one done while we were away is learnt
# after the next sign-in: pubsub.tcl keeps, since 1.2.10). Read: artist,
# length (0..65535 seconds, else 0), rating (1..10, else 0), source, title,
# track and uri, each text trimmed and cut at MaxText characters; the other
# elements of version 1.3 (composer, date, genre, ...) are not read. The
# last tune per bare JID is kept in the account's store (pep_items), and
# <Changed> goes out only when it changes.

tacky::type tacky_tune {
    typevariable NS http://jabber.org/protocol/tune
    # The text fields, in the XEP's order with length and rating.
    typevariable FIELDS {artist length rating source title track uri}
    typevariable TEXTS {artist source title track uri}
    typevariable MaxText 1024
    # The least time between two publishes of ours.
    typevariable MinIntervalMs 10000

    variable client
    option -client -readonly yes

    # The rate limit: when the last publish went, the one waiting
    # ({st commands onerrors}, "" for none) and its timer.
    variable LastSent 0
    variable Pending ""
    variable Timer ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS -contacts [mymethod OnNotification]
        $client pubsub keeps $NS
        if {[$self Notify]} { $client caps addFeature $NS+notify }
        $client bus subscribe $self setting:<Changed> [mymethod OnSetting]
    }

    destructor {
        catch {tacky::clock after cancel $Timer}
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler $NS}
    }

    # -- receiving on or off ------------------------------------------------

    method Notify {} {
        set v ""
        catch {set v [$client setting get -key tune_notify]}
        expr {$v ne "0"}
    }

    method OnSetting {args} {
        if {[dict getdef $args -key ""] ne "tune_notify"} return
        if {[$self Notify]} {
            $client caps addFeature $NS+notify
        } else {
            $client caps removeFeature $NS+notify
            set me [$self Me]
            foreach e [$self list] {
                if {[dict get $e jid] ne $me} { $self Remember [dict get $e jid] "" }
            }
        }
        # The server learns the interest from our caps, in our presence.
        if {[$client conn state] eq "connected"} {
            catch {$client presence SendOwn}
        }
    }

    # -- publishing ---------------------------------------------------------

    method set {args} {
        set st [dict create]
        foreach k $FIELDS {
            set v [string trim [dict getdef $args -$k ""]]
            switch -- $k {
                length {
                    if {$v ne "" && (![string is entier -strict $v] || $v < 0 || $v > 65535)} {
                        error "tune set: -length must be seconds, 0..65535"
                    }
                    if {$v eq ""} { set v 0 }
                }
                rating {
                    if {$v ne "" && (![string is entier -strict $v] || $v < 1 || $v > 10)} {
                        error "tune set: -rating must be 1..10"
                    }
                    if {$v eq ""} { set v 0 }
                }
                default {
                    if {[string length $v] > $MaxText} {
                        error "tune set: -$k is longer than $MaxText characters"
                    }
                }
            }
            dict set st $k [expr {$k in {length rating} ? int($v) : $v}]
        }
        if {[Empty $st]} {
            error "tune set: give at least one of -[join $FIELDS {, -}] (`tune clear` ends a tune)"
        }
        $self Queue $st [dict getdef $args -command ""] [tacky_onerror $client tune set \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    method clear {args} {
        $self Queue "" [dict getdef $args -command ""] [tacky_onerror $client tune clear \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    proc Empty {st} {
        foreach k $TEXTS { if {[dict get $st $k] ne ""} { return 0 } }
        expr {[dict get $st length] == 0 && [dict get $st rating] == 0}
    }

    # The rate limit (the header): the newest call waits for the window's
    # end, taking the place of one that waited, whose answer it carries.
    method Queue {st command onerror} {
        if {$Pending eq ""} {
            set Pending [list $st {} {}]
        } else {
            lset Pending 0 $st
        }
        if {$command ne ""} { lset Pending 1 [linsert [lindex $Pending 1] end $command] }
        if {$onerror ne ""} { lset Pending 2 [linsert [lindex $Pending 2] end $onerror] }
        if {$Timer ne ""} return
        set delay [expr {$LastSent + $MinIntervalMs - [tacky::clock milliseconds]}]
        if {$delay <= 0} {
            $self Flush
        } else {
            set Timer [tacky::clock after $delay [mymethod Flush]]
        }
    }

    method Flush {} {
        set Timer ""
        if {$Pending eq ""} return
        lassign $Pending st commands onerrors
        set Pending ""
        set LastSent [tacky::clock milliseconds]
        $client pubsub publishItem $NS [ItemFor $st] {} \
            [mymethod OnPublished $st $commands $onerrors]
    }

    # The <item/> for a tune dict, or for "" the empty <tune/>.
    proc ItemFor {st} {
        j item -id current {
            j tune -ns $::tacky_tune::NS {
                if {$st ne ""} {
                    foreach k $::tacky_tune::FIELDS {
                        set v [dict get $st $k]
                        if {$k in {length rating} ? $v == 0 : $v eq ""} continue
                        j $k -body $v
                    }
                }
            }
        }
    }

    method OnPublished {st commands onerrors stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            set err [stanza_error $stanza]
            set why [dict get $err text]
            if {$why eq ""} { set why [dict get $err condition] }
            foreach onerror $onerrors { {*}$onerror "Could not publish the tune: $why" }
            return
        }
        $self Remember [$self Me] $st
        foreach command $commands { {*}$command "" }
    }

    # -- receiving ----------------------------------------------------------

    method OnNotification {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        if {$from ne [$self Me] && ![$self Notify]} return
        set event [lindex [xsearch $stanza event] 0]
        if {[llength [xsearch $event purge]] || [llength [xsearch $event delete]]
                || [llength [xsearch $event items retract]]} {
            $self Remember $from ""
            return
        }
        set item [lindex [xsearch $event items item] end]
        if {$item eq ""} return
        set node [lindex [xsearch $item tune -ns $NS] 0]
        if {$node eq ""} {
            jlog debug "tune: ignoring an item from '$from' with no <tune xmlns='$NS'/>"
            return
        }
        $self Remember $from [ParseTune $node]
    }

    # The tune dict a <tune/> carries, "" for none.
    proc ParseTune {node} {
        set st [dict create artist "" length 0 rating 0 source "" title "" track "" uri ""]
        foreach child [dict get $node children] {
            if {![pep_own_child $child $NS]} continue
            set k [dict get $child tag]
            if {$k ni $FIELDS} continue
            set v [string trim [xsearch $child -get body]]
            switch -- $k {
                length {
                    if {![string is entier -strict $v] || $v < 0 || $v > 65535} { set v 0 }
                    set v [expr {int($v)}]
                }
                rating {
                    if {![string is entier -strict $v] || $v < 1 || $v > 10} { set v 0 }
                    set v [expr {int($v)}]
                }
                default {
                    set v [string range $v 0 [expr {$MaxText - 1}]]
                }
            }
            dict set st $k $v
        }
        if {[Empty $st]} { return "" }
        return $st
    }

    # -- the store ----------------------------------------------------------

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    method Remember {jid st} {
        set old [$self Stored $jid]
        if {$old eq "" && $st eq ""} return
        if {$old ne "" && $st ne "" && [dict get $old st] eq $st} return
        set store [$client store]
        set acc [$client account_id]
        set at [tacky::clock milliseconds]
        if {$st eq ""} {
            $store commit [list [::tacky::core::storage::op_pep_remove $acc $jid $NS current]]
        } else {
            $store commit [list [::tacky::core::storage::op_pep_put $acc $jid $NS current \
                [encoding convertto utf-8 $st] $at]]
        }
        $client emit tune <Changed> {*}[concat {*}[lmap {k v} [Entry $jid $st $at] {
            list -$k $v
        }]]
    }

    proc Decode {payload} {
        set st [encoding convertfrom utf-8 $payload]
        if {[catch {dict size $st}]} { return "" }
        foreach k $FIELDS { if {![dict exists $st $k]} { return "" } }
        return $st
    }

    method Stored {jid} {
        foreach {pub payload at} [[$client store] pep_node_items [$client account_id] $NS current] {
            if {$pub ne $jid} continue
            set st [Decode $payload]
            if {$st eq ""} { return "" }
            return [dict create st $st at $at]
        }
        return ""
    }

    # The wire's Tune: active 0 with empty fields for none.
    proc Entry {jid st at} {
        set e [dict create jid $jid active 0 artist "" length 0 rating 0 source "" \
            title "" track "" uri "" received 0]
        if {$st eq ""} { return $e }
        dict set e active 1
        foreach k $FIELDS { dict set e $k [dict get $st $k] }
        dict set e received [expr {$at * 1000}]
        return $e
    }

    tackymethod get {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set s [$self Stored $jid]
        if {$s eq ""} { return [Entry $jid "" 0] }
        Entry $jid [dict get $s st] [dict get $s at]
    }

    tackymethod list {args} {
        set out {}
        foreach {pub payload at} [[$client store] pep_node_items [$client account_id] $NS current] {
            set st [Decode $payload]
            if {$st eq ""} continue
            lappend out [Entry $pub $st $at]
        }
        return $out
    }
}
