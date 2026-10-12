# tacky_mood - XEP-0107 User Mood over PEP.
#
# tacky mood set -acc $acc ?-mood VALUE? ?-text TEXT?
#     Publish our mood: one of the XEP's values (MoodValues) and an optional
#     free text. A text with no value goes out as <undefined/> with it (the
#     XEP's value for a mood its list does not name); neither is a clear.
#     Answers "" once the server has it; a refusal is the error.
# tacky mood clear -acc $acc
#     Publish an empty <mood/> (XEP-0107 §4: how a mood is taken back).
# tacky mood get -acc $acc -jid $bareJid
#     -> {jid mood text received}: the last mood a JID published (ours
#        included), mood "" for none; received is when we learnt it (us).
# tacky mood list -acc $acc
#     -> the same for every JID with a mood, ours and our contacts', by JID.
#
# tacky listen mood <Changed> -acc $acc $command
#     -jid -mood -text -received   (mood "" when it was cleared)
#
# The node is http://jabber.org/protocol/mood, published with the server's
# default access model (presence: who sees our presence sees our mood, as
# the XEP intends), and +notify is in our caps, so the server sends us our
# contacts' moods and our own from our other devices. An event is taken
# from our own account or a roster contact (pubsub.tcl, -contacts), its
# newest item only; an empty <mood/>, a retraction, a purge or a deletion of
# the node all say there is no mood now. A value the list does not name is
# read as `undefined`, its text kept; the text is trimmed and cut at
# MaxText characters. The last mood per bare JID is kept in the account's
# store (pep_items), so it survives a restart, and <Changed> goes out only
# when it changes: our own publish and the server's echo of it to this
# device are one event.
#
# Mood is account-wide while presence is per resource: every change of OUR
# mood, published here or arriving from another of our devices, is told to
# the presence module (presencemod.tcl moodChanged), which mirrors it into
# this resource's <status/> unless the user set an explicit status
# (`presence set -follow_mood`). `ownStatus` is the text it mirrors.

snit::type tacky_mood {
    typevariable NS http://jabber.org/protocol/mood

    # XEP-0107 §11, version 1.2.
    typevariable MoodValues {
        afraid amazed amorous angry annoyed anxious aroused ashamed bored
        brave calm cautious cold confident confused contemplative contented
        cranky crazy creative curious dejected depressed disappointed
        disgusted dismayed distracted embarrassed envious excited flirtatious
        frustrated grateful grieving grumpy guilty happy hopeful hot humbled
        humiliated hungry hurt impressed in_awe in_love indignant interested
        intoxicated invincible jealous lonely lost lucky mean moody nervous
        neutral offended outraged playful proud relaxed relieved remorseful
        restless sad sarcastic satisfied serious shocked shy sick sleepy
        spontaneous stressed strong surprised thankful thirsty tired
        undefined weak worried
    }

    # A peer's text is cut here: it is shown in a list and mirrored into no
    # one's presence but its owner's.
    typevariable MaxText 1024

    variable client
    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client pubsub handler $NS -contacts [mymethod OnNotification]
        $client caps addFeature $NS+notify
    }

    destructor {
        catch {$client pubsub unhandler $NS}
    }

    # -- publishing ---------------------------------------------------------

    method set {args} {
        set mood [string trim [dict getdef $args -mood ""]]
        set text [string trim [dict getdef $args -text ""]]
        if {$mood ne "" && $mood ni $MoodValues} {
            error "mood set: -mood must be one of the XEP-0107 values, got \"$mood\""
        }
        if {$mood eq "" && $text eq ""} {
            error "mood set: give -mood, -text or both (`mood clear` takes a mood back)"
        }
        if {$mood eq ""} { set mood undefined }
        $self Publish $mood $text [dict getdef $args -command ""] [dict getdef $args -onerror ""]
    }

    method clear {args} {
        $self Publish "" "" [dict getdef $args -command ""] [dict getdef $args -onerror ""]
    }

    method Publish {mood text command onerror} {
        set item [j item -id current {
            j mood -ns $::tacky_mood::NS {
                if {$mood ne ""} { j $mood }
                if {$text ne ""} { j text -body $text }
            }
        }]
        $client pubsub publishItem $NS $item {} \
            [mymethod OnPublished $mood $text $command $onerror]
    }

    method OnPublished {mood text command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            set err [stanza_error $stanza]
            set why [dict get $err text]
            if {$why eq ""} { set why [dict get $err condition] }
            if {$onerror ne ""} { {*}$onerror "Could not publish the mood: $why" }
            return
        }
        $self Remember [$self Me] $mood $text
        if {$command ne ""} { {*}$command "" }
    }

    # -- receiving ----------------------------------------------------------

    # pubsub.tcl hands the event on from a bare JID, ours filled in when it
    # had no from.
    method OnNotification {stanza} {
        set from [jid norm [jid bare [xsearch $stanza -get @from]]]
        set event [lindex [xsearch $stanza event] 0]
        if {[llength [xsearch $event purge]] || [llength [xsearch $event delete]]
                || [llength [xsearch $event items retract]]} {
            $self Remember $from "" ""
            return
        }
        set item [lindex [xsearch $event items item] end]
        if {$item eq ""} return
        set node [lindex [xsearch $item mood -ns $NS] 0]
        if {$node eq ""} {
            jlog debug "mood: ignoring an item from '$from' with no <mood xmlns='$NS'/>"
            return
        }
        lassign [ParseMood $node] mood text
        $self Remember $from $mood $text
    }

    # {value text} of a <mood/>: the value "" for an empty one (a clear).
    proc ParseMood {node} {
        set mood ""
        set text ""
        foreach child [dict get $node children] {
            set tag [dict get $child tag]
            if {$tag eq "text"} {
                set text [string trim [xsearch $child -get body]]
            } elseif {$mood eq ""} {
                set mood [expr {$tag in $MoodValues ? $tag : "undefined"}]
            }
        }
        if {[string length $text] > $MaxText} {
            set text [string range $text 0 [expr {$MaxText - 1}]]
        }
        # A text alone still says something: the XEP's value for a mood its
        # list does not name.
        if {$mood eq "" && $text ne ""} { set mood undefined }
        list $mood $text
    }

    # -- the store ----------------------------------------------------------

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    # Keep a JID's mood ("" mood: none) and announce it when it changed; a
    # change of ours goes to the presence module too.
    method Remember {jid mood text} {
        set old [$self Stored $jid]
        if {$old ne "" && [lindex $old 0] eq $mood && [lindex $old 1] eq $text} return
        if {$old eq "" && $mood eq ""} return
        set store [$client store]
        set acc [$client account_id]
        set at [clock milliseconds]
        if {$mood eq ""} {
            $store commit [list [::tacky::core::storage::op_pep_remove $acc $jid $NS current]]
        } else {
            $store commit [list [::tacky::core::storage::op_pep_put $acc $jid $NS current \
                [encoding convertto utf-8 [list $mood $text]] $at]]
        }
        $client emit mood <Changed> -jid $jid -mood $mood -text $text \
            -received [expr {$mood eq "" ? 0 : $at * 1000}]
        if {$jid eq [$self Me]} {
            catch {$client presence moodChanged}
        }
    }

    # {mood text} as stored for a JID, "" for none.
    method Stored {jid} {
        set raw [[$client store] pep_item_text [$client account_id] $jid $NS current]
        if {$raw eq "" || [catch {llength $raw} n] || $n != 2} { return "" }
        return $raw
    }

    proc Entry {jid mood text at} {
        dict create jid $jid mood $mood text $text received [expr {$at * 1000}]
    }

    tackymethod get {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        set store [$client store]
        foreach {pub payload at} [$store pep_node_items [$client account_id] $NS current] {
            if {$pub ne $jid} continue
            set raw [encoding convertfrom utf-8 $payload]
            if {[catch {llength $raw} n] || $n != 2} break
            return [Entry $jid {*}$raw $at]
        }
        return [dict create jid $jid mood "" text "" received 0]
    }

    tackymethod list {args} {
        set out {}
        foreach {pub payload at} [[$client store] pep_node_items [$client account_id] $NS current] {
            set raw [encoding convertfrom utf-8 $payload]
            if {[catch {llength $raw} n] || $n != 2} continue
            lappend out [Entry $pub {*}$raw $at]
        }
        return $out
    }

    # The text our own mood puts in our presence <status/>: its free text,
    # else the value in words (in_love -> "in love"), "" for no mood or an
    # `undefined` one without text.
    method ownStatus {} {
        set own [$self Stored [$self Me]]
        if {$own eq ""} { return "" }
        lassign $own mood text
        if {$text ne ""} { return $text }
        if {$mood eq "undefined"} { return "" }
        return [string map {_ " "} $mood]
    }
}
