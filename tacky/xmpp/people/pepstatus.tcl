# tacky_pep_status - the last PEP item per contact, kept and announced.
#
# What the personal-eventing status modules (mood.tcl, activity.tcl,
# tune.tcl, geoloc.tcl) share: the node's notifications from our own
# account and our roster contacts (pubsub.tcl -contacts), the newest item
# only, a purge, a deletion or a retraction read as no status; the last
# status per bare JID in the account's store (pep_items, item id
# `current`), and <Changed> only when it changes. Each module keeps its
# own payload: how it is read, stored and shown on the wire.
#
#   tacky_pep_status NAME -client C -ns NODE -module MOD -tag TAG
#           -parse CMD -decode CMD -entry CMD -emit CMD ?-encode CMD? ?-same CMD?
#           ?-invalid FMT? ?-accept CMD? ?-onown CMD?
#           ?-expiry 0|1 -clearitem CMD? ?-styles 0|1?
#       -parse   {*}CMD NODE      -> the status a <TAG/> carries, "" for a
#                                 clear, "invalid" for one to ignore
#                                 (logged as "MOD: ignoring [format FMT
#                                 FROM]")
#       -decode  {*}CMD PAYLOAD   -> a stored status, "" for an unreadable
#       -encode  {*}CMD STATUS    -> its stored form (default: as is)
#       -entry   {*}CMD JID STATUS AT
#                                 -> the wire's dict ("" status: none)
#       -emit    {*}CMD -k v ...  a change, the entry's keys as options
#                                 (the module's `$client emit MOD <Changed>`)
#       -same    {*}CMD OLD NEW   -> 1 when two statuses are one (default eq)
#       -accept  {*}CMD FROM EVENT
#                                 -> 0 to drop a notification unread
#       -onown   {*}CMD           our own status changed
#       -expiry 1                 statuses carry `expires` (pepexpiry.tcl):
#                                 one past it is none, a timer per JID
#                                 says <Changed> when it passes, and the
#                                 ones kept get timers once the client is
#                                 built; -clearitem is tacky_pep_expiry's
#       -styles 1                 a profile style (mood, activity, tune):
#                                 with profile_styles 0 (client.tcl) our
#                                 own node is read after a fresh sign-in
#                                 when none of ours is kept (OnReady)
#   $s remember JID STATUS   keep JID's status ("": none), announce a change
#   $s published STATUS      ours went out: remember it (and its expiry)
#   $s stored JID            -> {st STATUS at MS}, "" for none
#   $s get JID               -> the wire's entry for JID
#   $s list                  -> the entries of every JID with a status
#   $s forgetOthers          every JID's status but our own forgotten (a
#                            <Changed> with none for each): the receiving
#                            turned off (tune_notify, profile_styles)

tacky::type tacky_pep_status {
    option -client -readonly yes
    option -ns -readonly yes
    option -module -readonly yes
    option -tag -readonly yes
    option -parse -readonly yes
    option -decode -readonly yes
    option -entry -readonly yes
    option -emit -readonly yes
    option -encode -readonly yes -default ""
    option -same -readonly yes -default ""
    option -invalid -readonly yes -default ""
    option -accept -readonly yes -default ""
    option -onown -readonly yes -default ""
    option -expiry -readonly yes -default 0
    option -clearitem -readonly yes -default ""
    option -styles -readonly yes -default 0

    variable client
    variable ns
    variable Idle ""
    component expiry

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set ns $options(-ns)
        $client pubsub handler $ns -contacts [mymethod OnNotification]
        $client pubsub keeps $ns
        if {$options(-styles)} {
            $client bus subscribe $self <Ready> [mymethod OnReady]
        }
        if {$options(-expiry)} {
            install expiry using tacky_pep_expiry ${selfns}::expiry -client $client \
                -ns $ns -name $options(-module) -onexpire [mymethod OnExpired] \
                -parse [mymethod ItemExpiry] -clearitem $options(-clearitem)
            set Idle [tacky::clock after idle [list catch [mymethod WatchKept]]]
        }
    }

    destructor {
        catch {tacky::clock after cancel $Idle}
        catch {$client bus unsubscribe $self}
        catch {$client pubsub unhandler $ns}
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    # pubsub.tcl hands the event on from a bare JID, ours filled in when it
    # had no from.
    method OnNotification {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        set event [lindex [xsearch $stanza event] 0]
        if {$options(-accept) ne "" && ![{*}$options(-accept) $from $event]} return
        if {[llength [xsearch $event purge]] || [llength [xsearch $event delete]]
                || [llength [xsearch $event items retract]]} {
            $self remember $from ""
            return
        }
        set item [lindex [xsearch $event items item] end]
        if {$item eq ""} return
        set tag $options(-tag)
        set node [lindex [xsearch $item $tag -ns $ns] 0]
        if {$node eq ""} {
            jlog debug "$options(-module): ignoring an item from '$from' with no <$tag xmlns='$ns'/>"
            return
        }
        set st [{*}$options(-parse) $node]
        if {$st eq "invalid"} {
            jlog debug "$options(-module): ignoring [format $options(-invalid) $from]"
            return
        }
        $self remember $from $st
    }

    # With profile styles off (client.tcl profileStyles) our +notify is
    # gone, and the server tells this device nothing of our own node
    # either: a fresh session with no status of ours kept asks the node
    # once (one kept is pubsub.tcl's Recheck's).
    method OnReady {args} {
        if {[catch {$client profileStyles} on] || $on} return
        if {[catch {$client readyAdopted} adopted] == 0 && $adopted} return
        if {[$self stored [$self Me]] ne ""} return
        $client iq request -type get -payload [j pubsub -ns http://jabber.org/protocol/pubsub \
            [list j items -node $ns -max_items 1]] -command [mymethod OnOwnRead]
    }

    method OnOwnRead {stanza} {
        if {[xsearch $stanza -get @type] eq "error"} return
        set item [lindex [xsearch $stanza pubsub items item] end]
        if {$item eq ""} return
        $self OnNotification [j message -from [$self Me] {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $ns { j #as-is $item }
            }
        }]
    }

    method forgetOthers {} {
        set me [$self Me]
        foreach {pub payload at} [$self Rows] {
            if {$pub ne $me} { $self remember $pub "" }
        }
    }

    method published {st} {
        if {$options(-expiry)} {
            $expiry published [expr {$st eq "" ? 0 : [dict get $st expires]}]
        }
        $self remember [$self Me] $st
    }

    method remember {jid st} {
        if {$st ne "" && [$self Expired $st]} { set st "" }
        set old [$self stored $jid]
        if {$old eq "" && $st eq ""} return
        if {$old ne "" && $st ne "" && [$self Same [dict get $old st] $st]} return
        set store [$client store]
        set acc [$client account_id]
        set at [tacky::clock milliseconds]
        if {$st eq ""} {
            $store commit [list [::tacky::core::storage::op_pep_remove $acc $jid $ns current]]
        } else {
            set raw [if {$options(-encode) eq ""} {string cat $st} else {{*}$options(-encode) $st}]
            $store commit [list [::tacky::core::storage::op_pep_put $acc $jid $ns current \
                [encoding convertto utf-8 $raw] $at]]
        }
        if {$options(-expiry)} {
            $expiry watch $jid [expr {$st eq "" ? 0 : [dict get $st expires]}]
        }
        {*}$options(-emit) {*}[concat {*}[lmap {k v} \
            [{*}$options(-entry) $jid $st $at] { list -$k $v }]]
        if {$options(-onown) ne "" && $jid eq [$self Me]} {
            {*}$options(-onown)
        }
    }

    method Same {old new} {
        if {$options(-same) eq ""} { return [expr {$old eq $new}] }
        {*}$options(-same) $old $new
    }

    method Expired {st} {
        if {!$options(-expiry)} { return 0 }
        set e [dict get $st expires]
        expr {$e > 0 && $e <= [tacky::clock microseconds]}
    }

    method Rows {} {
        [$client store] pep_node_items [$client account_id] $ns current
    }

    # The JIDs a status is kept of, one that has expired among them.
    method Holders {} {
        lmap {pub payload at} [$self Rows] { string cat $pub }
    }

    method stored {jid} {
        set row [[$client store] pep_item_row [$client account_id] $jid $ns current]
        if {![llength $row]} { return "" }
        lassign $row payload at
        set st [{*}$options(-decode) $payload]
        if {$st eq ""} { return "" }
        return [dict create st $st at $at]
    }

    method get {jid} {
        set s [$self stored $jid]
        if {$s eq "" || [$self Expired [dict get $s st]]} {
            return [{*}$options(-entry) $jid "" 0]
        }
        {*}$options(-entry) $jid [dict get $s st] [dict get $s at]
    }

    method list {} {
        set out {}
        foreach {pub payload at} [$self Rows] {
            set st [{*}$options(-decode) $payload]
            if {$st eq "" || [$self Expired $st]} continue
            lappend out [{*}$options(-entry) $pub $st $at]
        }
        return $out
    }

    # -- expiry (pepexpiry.tcl) -------------------------------------------------

    # The expiry of a fetched <item/>'s payload.
    method ItemExpiry {item} {
        set node [lindex [xsearch $item $options(-tag) -ns $ns] 0]
        if {$node eq ""} { return 0 }
        pep_expiry_parse $node
    }

    # The status JID published to end at US is forgotten if it is still
    # the one kept.
    method OnExpired {jid us} {
        set old [$self stored $jid]
        if {$old eq "" || [dict get $old st expires] != $us} return
        $self remember $jid ""
    }

    # The client is built: a timer for each status kept with an expiry, and
    # the ones that passed while we were away forgotten now.
    method WatchKept {} {
        if {[catch {$self Rows} rows]} return
        foreach {pub payload at} $rows {
            set st [{*}$options(-decode) $payload]
            if {$st eq ""} continue
            if {[$self Expired $st]} {
                $self remember $pub ""
            } else {
                $expiry watch $pub [dict get $st expires]
            }
        }
    }
}
