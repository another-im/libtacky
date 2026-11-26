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
# is learnt after the next sign-in: pubsub.tcl keeps, since 1.2.10). An
# activity whose general category the XEP does not name is ignored (the XEP
# has no `undefined`); a specific activity not listed under its category, or
# one of another namespace (the XEP's extension, which we do not read), is
# left out and the general kept; the text is trimmed and cut at MaxText
# characters. The last activity per bare JID is kept in the account's store
# (pep_items), and <Changed> goes out only when it changes. Expiry as
# mood.tcl's.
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
    variable Idle ""
    component expiry
    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS -contacts [mymethod OnNotification]
        $client pubsub keeps $NS
        $client caps addFeature $NS+notify
        install expiry using tacky_pep_expiry ${selfns}::expiry -client $client \
            -ns $NS -name activity -onexpire [mymethod OnExpired] \
            -parse [myproc ItemExpiry] -clearitem [myproc ItemFor ""]
        set Idle [tacky::clock after idle [list catch [mymethod WatchKept]]]
    }

    destructor {
        catch {tacky::clock after cancel $Idle}
        catch {$client pubsub unhandler $NS}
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
            set err [stanza_error $stanza]
            set why [dict get $err text]
            if {$why eq ""} { set why [dict get $err condition] }
            if {$onerror ne ""} { {*}$onerror "Could not publish the activity: $why" }
            return
        }
        $expiry published [expr {$st eq "" ? 0 : [dict get $st expires]}]
        $self Remember [$self Me] $st
        if {$command ne ""} { {*}$command "" }
    }

    # -- receiving ----------------------------------------------------------

    method OnNotification {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        set event [lindex [xsearch $stanza event] 0]
        if {[llength [xsearch $event purge]] || [llength [xsearch $event delete]]
                || [llength [xsearch $event items retract]]} {
            $self Remember $from ""
            return
        }
        set item [lindex [xsearch $event items item] end]
        if {$item eq ""} return
        set node [lindex [xsearch $item activity -ns $NS] 0]
        if {$node eq ""} {
            jlog debug "activity: ignoring an item from '$from' with no <activity xmlns='$NS'/>"
            return
        }
        set st [ParseActivity $node]
        if {$st eq "invalid"} {
            jlog debug "activity: ignoring an activity from '$from' with no XEP-0108 category"
            return
        }
        $self Remember $from $st
    }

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

    proc ItemExpiry {item} {
        set node [lindex [xsearch $item activity -ns $NS] 0]
        if {$node eq ""} { return 0 }
        pep_expiry_parse $node
    }

    # -- the store ----------------------------------------------------------

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    method Remember {jid st} {
        if {$st ne "" && [Expired $st]} { set st "" }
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
                [encoding convertto utf-8 [Encode $st]] $at]]
        }
        $expiry watch $jid [expr {$st eq "" ? 0 : [dict get $st expires]}]
        set e [Entry $jid $st $at]
        $client emit activity <Changed> -jid $jid -activity [dict get $e activity] \
            -specific [dict get $e specific] -text [dict get $e text] \
            -expires [dict get $e expires] -received [dict get $e received]
        if {$jid eq [$self Me]} {
            catch {$client presence moodChanged}
        }
    }

    proc Expired {st} {
        set e [dict get $st expires]
        expr {$e > 0 && $e <= [tacky::clock microseconds]}
    }

    method OnExpired {jid us} {
        set old [$self Stored $jid]
        if {$old eq "" || [dict get $old st expires] != $us} return
        $self Remember $jid ""
    }

    method WatchKept {} {
        if {[catch {[$client store] pep_node_items [$client account_id] $NS current} rows]} return
        foreach {pub payload at} $rows {
            set st [Decode $payload]
            if {$st eq ""} continue
            if {[Expired $st]} {
                $self Remember $pub ""
            } else {
                $expiry watch $pub [dict get $st expires]
            }
        }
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

    method Stored {jid} {
        foreach {pub payload at} [[$client store] pep_node_items [$client account_id] $NS current] {
            if {$pub ne $jid} continue
            set st [Decode $payload]
            if {$st eq ""} { return "" }
            return [dict create st $st at $at]
        }
        return ""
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
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set s [$self Stored $jid]
        if {$s eq ""} { return [Entry $jid "" 0] }
        Entry $jid [dict get $s st] [dict get $s at]
    }

    tackymethod list {args} {
        set out {}
        foreach {pub payload at} [[$client store] pep_node_items [$client account_id] $NS current] {
            set st [Decode $payload]
            if {$st eq "" || [Expired $st]} continue
            lappend out [Entry $pub $st $at]
        }
        return $out
    }

    # The text our own activity puts in our presence <status/> when there
    # is no mood to show: its text, else the specific activity in words,
    # else the general one; "" for none.
    method ownStatus {} {
        set own [$self Stored [$self Me]]
        if {$own eq ""} { return "" }
        set st [dict get $own st]
        if {[Expired $st]} { return "" }
        if {[dict get $st text] ne ""} { return [dict get $st text] }
        set word [dict get $st specific]
        if {$word in {"" other}} { set word [dict get $st activity] }
        return [string map {_ " "} $word]
    }
}
