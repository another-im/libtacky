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
# none, turns it back on. The installation setting `profile_styles` at 0
# does the same for every account (client.tcl ProfileStylesChanged). An
# event is taken from our own account or a roster contact (pubsub.tcl
# -contacts), its newest item only; an empty <tune/>, one with none of
# the fields below, a retraction, a purge or a deletion say there is
# none now (one done while we were away is learnt after the next sign-in:
# pubsub.tcl keeps). Read: artist, length (0..65535 seconds, else 0),
# rating (1..10, else 0), source, title,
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
    component pep
    option -client -readonly yes

    # The rate limit: when the last publish went, the one waiting
    # ({st commands onerrors}, "" for none) and its timer.
    variable LastSent 0
    variable Pending ""
    variable Timer ""

    constructor args {
        $self configurelist $args
        set client $options(-client)
        install pep using tacky_pep_status ${selfns}::pep -client $client \
            -ns $NS -module tune -tag tune -parse [myproc ParseTune] \
            -decode [myproc Decode] -entry [myproc Entry] -accept [mymethod Accept] \
            -styles 1 -emit [list $client emit tune <Changed>]
        if {[$self Notify]} { $client caps addFeature $NS+notify }
        $client bus subscribe $self setting:<Changed> [mymethod OnSetting]
    }

    destructor {
        catch {tacky::clock after cancel $Timer}
        catch {$client bus unsubscribe $self}
    }

    # -- receiving on or off ------------------------------------------------

    # Contacts' tunes are received while the account's `tune_notify` is not
    # 0 and the installation's profile styles are shown (profile_styles,
    # client.tcl ProfileStylesChanged).
    method Notify {} {
        set v ""
        catch {set v [$client setting get -key tune_notify]}
        expr {$v ne "0" && [$client profileStyles]}
    }

    method OnSetting {args} {
        if {[dict getdef $args -key ""] ne "tune_notify"} return
        $self Apply
        # The server learns the interest from our caps, in our presence.
        if {[$client conn state] eq "connected"} {
            catch {$client presence SendOwn}
        }
    }

    # profile_styles flipped: the caller sends our presence once.
    method ProfileStyles {on} { $self Apply }

    method Apply {} {
        if {[$self Notify]} {
            $client caps addFeature $NS+notify
        } else {
            $client caps removeFeature $NS+notify
            $pep forgetOthers
        }
    }

    # -- publishing ---------------------------------------------------------

    method set {args} {
        set st [dict create]
        foreach k $FIELDS {
            set v [string trim [dict getdef $args -$k ""]]
            switch -- $k {
                length {
                    if {$v ne "" && (![::tacky::xmpp::isint $v] || $v < 0 || $v > 65535)} {
                        error "tune set: -length must be seconds, 0..65535"
                    }
                    if {$v eq ""} { set v 0 }
                }
                rating {
                    if {$v ne "" && (![::tacky::xmpp::isint $v] || $v < 1 || $v > 10)} {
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
            dict set st $k [if {$k in {length rating}} {expr {int($v)}} else {string cat $v}]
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
            set why [stanza_error_text $stanza]
            foreach onerror $onerrors { {*}$onerror "Could not publish the tune: $why" }
            return
        }
        $pep published $st
        foreach command $commands { {*}$command "" }
    }

    # -- receiving ----------------------------------------------------------

    # A contact's tune is read only while receiving is on.
    method Accept {from event} {
        expr {$from eq [$self Me] || [$self Notify]}
    }

    # A tune's uri as a host may be given it: a web page's, else "". A
    # javascript:, file: or data: one, which a host's link view could run or
    # open, is none.
    proc WebUri {uri} {
        if {[regexp -nocase {^https?://\S+$} $uri]} { return $uri }
        return ""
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
                    if {![::tacky::xmpp::isint $v] || $v < 0 || $v > 65535} { set v 0 }
                    set v [expr {int($v)}]
                }
                rating {
                    if {![::tacky::xmpp::isint $v] || $v < 1 || $v > 10} { set v 0 }
                    set v [expr {int($v)}]
                }
                default {
                    set v [string range $v 0 [expr {$MaxText - 1}]]
                    if {$k eq "uri"} { set v [WebUri $v] }
                }
            }
            dict set st $k $v
        }
        if {[Empty $st]} { return "" }
        return $st
    }

    # -- the store ----------------------------------------------------------

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    proc Decode {payload} {
        set st [encoding convertfrom utf-8 $payload]
        if {[catch {dict size $st}]} { return "" }
        foreach k $FIELDS { if {![dict exists $st $k]} { return "" } }
        return $st
    }

    # The wire's Tune: active 0 with empty fields for none.
    proc Entry {jid st at} {
        set e [dict create jid $jid active 0 artist "" length 0 rating 0 source "" \
            title "" track "" uri "" received 0]
        if {$st eq ""} { return $e }
        dict set e active 1
        foreach k $FIELDS { dict set e $k [dict get $st $k] }
        # (One kept by an earlier version, or our own, too.)
        dict set e uri [WebUri [dict get $st uri]]
        dict set e received [expr {$at * 1000}]
        return $e
    }

    tackymethod get {args} {
        $pep get [jid norm [jid bare [dict get $args -jid]]]
    }

    tackymethod list {args} {
        $pep list
    }
}
