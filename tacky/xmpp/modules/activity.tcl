# tacky_activity - XEP-0108 User Activity over PEP.
#
# tacky activity set -acc $acc -activity GENERAL ?-specific SPECIFIC?
#         ?-text TEXT? ?-expires US?
#     Publish what we are doing: one of the XEP's general categories
#     (Activities' keys), optionally one of the specific activities the XEP
#     lists under it or `other`, and a free text. -expires (microseconds
#     since the epoch, in the future; 0 or none for no end) ends it by
#     itself: https://ns.another.im/pep-expiry/0 (pepexpiry.tcl). Answers "" once the
#     server has it; a refusal is the error.
# tacky activity clear -acc $acc
#     Publish an empty <activity/> (XEP-0108 §4: how an activity ends).
# tacky activity get -acc $acc -jid $bareJid
#     -> {jid activity specific text expires received}: the last activity a
#        JID published (ours included), activity "" for none (one past its
#        expiry too); received is when we learnt it (us).
# tacky activity list -acc $acc
#     -> the same for every JID with an activity, by JID.
#
# tacky listen activity <Changed> -acc $acc $command
#     -jid -activity -specific -text -expires -received
#     (activity "" when it was cleared or expired)
#
# The node is http://jabber.org/protocol/activity, published with the
# server's default access model (presence), and +notify is in our caps. An
# event is taken from our own account or a roster contact (pubsub.tcl
# -contacts), its newest item only; an empty <activity/>, a retraction, a
# purge or a deletion say there is none now (one done while we were away
# is learnt after the next sign-in: pubsub.tcl keeps). An
# activity whose general category the XEP does not name is ignored (the XEP
# has no `undefined`); a specific activity not listed under its category, or
# one of another namespace (the XEP's extension, which we do not read), is
# left out and the general kept; the text is trimmed and cut at MaxText
# characters. The last activity per bare JID is kept in the account's store
# (pep_items), and <Changed> goes out only when it changes. Expiry as
# mood.tcl's.
#
# Profile styles: with the installation setting profile_styles at 0
# (client.tcl ProfileStylesChanged) +notify leaves our caps, a contact's
# activity is dropped unread and turning it off forgets the contacts' kept
# (each a <Changed> with none); ours is as ever, our own node read once
# after a fresh sign-in when none is kept (pepstatus.tcl -styles).
#
# Our presence <status/> follows our activity when it follows the mood and
# there is no mood to show (presencemod.tcl StatusSent): `ownStatus` is its
# text, else the specific activity in words ("on a train"), else the
# general one ("having appointment").

tacky::type tacky_activity {
    typevariable NS http://jabber.org/protocol/activity

    # XEP-0108 §10, version 1.3: general -> its specific activities.
    # `other` is allowed under each (§2.2).
    typevariable Activities {
        doing_chores {buying_groceries cleaning cooking doing_maintenance
            doing_the_dishes doing_the_laundry gardening running_an_errand
            walking_the_dog}
        drinking {having_a_beer having_coffee having_tea}
        eating {having_a_snack having_breakfast having_dinner having_lunch}
        exercising {cycling dancing hiking jogging playing_sports running
            skiing swimming working_out}
        grooming {at_the_spa brushing_teeth getting_a_haircut shaving
            taking_a_bath taking_a_shower}
        having_appointment {}
        inactive {day_off hanging_out hiding on_vacation praying
            scheduled_holiday sleeping thinking}
        relaxing {fishing gaming going_out partying reading rehearsing
            shopping smoking socializing sunbathing watching_tv
            watching_a_movie}
        talking {in_real_life on_the_phone on_video_phone}
        traveling {commuting cycling driving in_a_car on_a_bus on_a_plane
            on_a_train on_a_trip walking}
        working {coding in_a_meeting studying writing}
    }

    typevariable MaxText 1024

    variable client
    component pep
    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        install pep using tacky_pep_status ${selfns}::pep -client $client \
            -ns $NS -module activity -tag activity -parse [myproc ParseActivity] \
            -invalid {an activity from '%s' with no XEP-0108 category} \
            -encode [myproc Encode] -decode [myproc Decode] -entry [myproc Entry] \
            -onown [list catch [list $client presence moodChanged]] \
            -expiry 1 -clearitem [myproc ItemFor ""] \
            -accept [mymethod Accept] \
            -styles 1 -emit [list $client emit activity <Changed>]
        if {[$client profileStyles]} { $client caps addFeature $NS+notify }
    }

    # -- profile_styles (client.tcl ProfileStylesChanged) -------------------

    # A contact's activity is read only while the installation's profile
    # styles are shown; ours always.
    method Accept {from event} {
        expr {$from eq [jid norm [jid bare [$client cget -jid]]] || [$client profileStyles]}
    }

    # Off: +notify out of our caps and the contacts' activitys forgotten; on:
    # +notify back (the caller sends our presence once).
    method ProfileStyles {on} {
        if {$on} {
            $client caps addFeature $NS+notify
        } else {
            $client caps removeFeature $NS+notify
            $pep forgetOthers
        }
    }

    # Whether SPECIFIC may go under GENERAL.
    proc Allowed {general specific} {
        expr {$specific eq "other" || $specific in [dict get $Activities $general]}
    }

    # -- publishing ---------------------------------------------------------

    method set {args} {
        set general [string trim [dict getdef $args -activity ""]]
        set specific [string trim [dict getdef $args -specific ""]]
        set text [string trim [dict getdef $args -text ""]]
        if {$general eq ""} {
            error "activity set: -activity is required (`activity clear` ends an activity)"
        }
        if {![dict exists $Activities $general]} {
            error "activity set: -activity must be one of the XEP-0108 categories, got \"$general\""
        }
        if {$specific ne "" && ![Allowed $general $specific]} {
            error "activity set: -specific \"$specific\" is not a XEP-0108 activity under $general"
        }
        set expires [pep_expiry_check activity [dict getdef $args -expires 0]]
        $self Publish [Status $general $specific $text $expires] \
            [dict getdef $args -command ""] [tacky_onerror $client activity set \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    method clear {args} {
        $self Publish "" [dict getdef $args -command ""] [tacky_onerror $client activity clear \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    method Publish {st command onerror} {
        $client pubsub publishItem $NS [ItemFor $st] {} \
            [mymethod OnPublished $st $command $onerror]
    }

    # The <item/> for a status dict, or for "" the empty <activity/>.
    proc ItemFor {st} {
        j item -id current {
            j activity -ns $::tacky_activity::NS {
                if {$st ne ""} {
                    if {[dict get $st specific] ne ""} {
                        j [dict get $st activity] { j [dict get $st specific] }
                    } else {
                        j [dict get $st activity]
                    }
                    if {[dict get $st text] ne ""} { j text -body [dict get $st text] }
                    if {[dict get $st expires] > 0} {
                        j #as-is [pep_expiry_node [dict get $st expires]]
                    }
                }
            }
        }
    }

    method OnPublished {st command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            set why [stanza_error_text $stanza]
            if {$onerror ne ""} { {*}$onerror "Could not publish the activity: $why" }
            return
        }
        $pep published $st
        if {$command ne ""} { {*}$command "" }
    }

    # -- receiving ----------------------------------------------------------

    proc Status {general specific text expires} {
        dict create activity $general specific $specific text $text expires $expires
    }

    # The status an <activity/> carries: "" for an empty one (a clear),
    # "invalid" for one with no category the XEP names.
    proc ParseActivity {node} {
        set general ""
        set specific ""
        set text ""
        set any 0
        foreach child [dict get $node children] {
            if {![pep_own_child $child $NS]} continue
            set any 1
            set tag [dict get $child tag]
            if {$tag eq "text"} {
                set text [string trim [xsearch $child -get body]]
            } elseif {$general eq "" && [dict exists $Activities $tag]} {
                set general $tag
                foreach k [dict get $child children] {
                    if {[pep_own_child $k $NS] && [Allowed $general [dict get $k tag]]} {
                        set specific [dict get $k tag]
                        break
                    }
                }
            }
        }
        if {!$any} { return "" }
        if {$general eq ""} { return invalid }
        if {[string length $text] > $MaxText} {
            set text [string range $text 0 [expr {$MaxText - 1}]]
        }
        Status $general $specific $text [pep_expiry_parse $node]
    }

    # -- the store ----------------------------------------------------------

    proc Expired {st} {
        set e [dict get $st expires]
        expr {$e > 0 && $e <= [tacky::clock microseconds]}
    }

    # The stored form: {activity specific text expires}.
    proc Encode {st} {
        list [dict get $st activity] [dict get $st specific] [dict get $st text] \
            [dict get $st expires]
    }

    proc Decode {payload} {
        set raw [encoding convertfrom utf-8 $payload]
        if {[catch {llength $raw} n] || $n != 4
                || ![string is entier -strict [lindex $raw 3]]} { return "" }
        Status {*}$raw
    }

    # The wire's Activity: activity "" with empty fields for none.
    proc Entry {jid st at} {
        if {$st eq "" || [Expired $st]} {
            return [dict create jid $jid activity "" specific "" text "" expires 0 received 0]
        }
        dict create jid $jid activity [dict get $st activity] \
            specific [dict get $st specific] text [dict get $st text] \
            expires [dict get $st expires] received [expr {$at * 1000}]
    }

    tackymethod get {args} {
        $pep get [jid norm [jid bare [dict get $args -jid]]]
    }

    # The JIDs one is kept of (status.tcl Holders).
    method Holders {} { $pep Holders }

    tackymethod list {args} {
        $pep list
    }

    # The text our own activity puts in our presence <status/> when there
    # is no mood to show: its text, else the specific activity in words,
    # else the general one; "" for none.
    method ownStatus {} {
        set own [$pep stored [jid norm [jid bare [$client cget -jid]]]]
        if {$own eq ""} { return "" }
        set st [dict get $own st]
        if {[Expired $st]} { return "" }
        if {[dict get $st text] ne ""} { return [dict get $st text] }
        set word [dict get $st specific]
        if {$word in {"" other}} { set word [dict get $st activity] }
        return [string map {_ " "} $word]
    }
}
