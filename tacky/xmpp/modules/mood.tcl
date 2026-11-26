# tacky_mood - XEP-0107 User Mood over PEP.
#
# tacky mood set -acc $acc ?-mood VALUE? ?-text TEXT?
#         ?-specific NAME -specific_ns URI? ?-expires US?
#     Publish our mood: one of the XEP's values (MoodValues) and an optional
#     free text. A text with no value goes out as <undefined/> with it (the
#     XEP's value for a mood its list does not name); neither is a clear.
#     -specific and -specific_ns name a more specific mood, the XEP's
#     extension (§2, "a properly-namespaced child of the defined element":
#     <happy><ecstatic xmlns='https://example.org/'/></happy>); NAME an XML
#     name, URI any namespace but the mood's own. -expires (microseconds
#     since the epoch, in the future; 0 or none for no end) ends the mood by
#     itself: https://ns.another.im/pep-expiry/0 (pepexpiry.tcl). Answers "" once the
#     server has it; a refusal is the error.
# tacky mood clear -acc $acc
#     Publish an empty <mood/> (XEP-0107 §4: how a mood is taken back).
# tacky mood get -acc $acc -jid $bareJid
#     -> {jid mood text specific specific_ns expires received}: the last
#        mood a JID published (ours included), mood "" for none (one past
#        its expiry too); received is when we learnt it (us).
# tacky mood list -acc $acc
#     -> the same for every JID with a mood, ours and our contacts', by JID.
#
# tacky listen mood <Changed> -acc $acc $command
#     -jid -mood -text -specific -specific_ns -expires -received
#     (mood "" when it was cleared or expired)
#
# The node is http://jabber.org/protocol/mood, published with the server's
# default access model (presence: who sees our presence sees our mood, as
# the XEP intends), and +notify is in our caps, so the server sends us our
# contacts' moods and our own from our other devices. An event is taken
# from our own account or a roster contact (pubsub.tcl, -contacts), its
# newest item only; an empty <mood/>, a retraction, a purge or a deletion of
# the node all say there is no mood now (one done while we were away is
# learnt after the next sign-in: pubsub.tcl keeps, since 1.2.10). A value
# the list does not name is read as `undefined`, its text kept; the text is
# trimmed and cut at MaxText characters; a specific mood that is not one
# child element of another namespace inside the value, or whose name or
# namespace is past MaxName, is left out. The last mood per bare JID is kept
# in the account's store (pep_items), so it survives a restart, and
# <Changed> goes out only when it changes: our own publish and the server's
# echo of it to this device are one event.
#
# Expiry (pepexpiry.tcl): a mood carrying <expires/> in the past is no
# mood; one kept reads as none once past, and <Changed> says so at that
# moment (a timer per JID, set again for the moods kept when the client is
# built). The device that published it clears the node at that time, or at
# its next sign-in.
#
# Mood is account-wide while presence is per resource: every change of OUR
# mood, published here or arriving from another of our devices, is told to
# the presence module (presencemod.tcl moodChanged), which mirrors it into
# this resource's <status/> unless the user set an explicit status
# (`presence set -follow_mood`). `ownStatus` is the text it mirrors.

tacky::type tacky_mood {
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
    # A specific mood's element name and namespace past this are dropped.
    typevariable MaxName 256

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
            -ns $NS -name mood -onexpire [mymethod OnExpired] \
            -parse [myproc ItemExpiry] -clearitem [myproc ItemFor ""]
        set Idle [tacky::clock after idle [list catch [mymethod WatchKept]]]
    }

    destructor {
        catch {tacky::clock after cancel $Idle}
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
        set spec [string trim [dict getdef $args -specific ""]]
        set sns [string trim [dict getdef $args -specific_ns ""]]
        if {$spec ne "" || $sns ne ""} {
            if {![regexp {^[A-Za-z_][A-Za-z0-9._-]*$} $spec] || [string length $spec] > $MaxName} {
                error "mood set: -specific must be an XML element name, got \"$spec\""
            }
            if {$sns eq "" || $sns eq $NS || [string length $sns] > $MaxName
                    || [regexp {\s} $sns]} {
                error "mood set: -specific_ns must be a namespace other than $NS"
            }
        }
        set expires [pep_expiry_check mood [dict getdef $args -expires 0]]
        $self Publish [Status $mood $text $spec $sns $expires] \
            [dict getdef $args -command ""] [tacky_onerror $client mood set \
                    [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    method clear {args} {
        $self Publish "" [dict getdef $args -command ""] [tacky_onerror $client mood clear \
                [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
    }

    method Publish {st command onerror} {
        $client pubsub publishItem $NS [ItemFor $st] {} \
            [mymethod OnPublished $st $command $onerror]
    }

    # The <item/> for a status dict, or for "" the empty <mood/>.
    proc ItemFor {st} {
        j item -id current {
            j mood -ns $::tacky_mood::NS {
                if {$st ne ""} {
                    if {[dict get $st specific] ne ""} {
                        j [dict get $st mood] {
                            j [dict get $st specific] -ns [dict get $st specific_ns]
                        }
                    } else {
                        j [dict get $st mood]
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
            if {$onerror ne ""} { {*}$onerror "Could not publish the mood: $why" }
            return
        }
        $expiry published [expr {$st eq "" ? 0 : [dict get $st expires]}]
        $self Remember [$self Me] $st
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
            $self Remember $from ""
            return
        }
        set item [lindex [xsearch $event items item] end]
        if {$item eq ""} return
        set node [lindex [xsearch $item mood -ns $NS] 0]
        if {$node eq ""} {
            jlog debug "mood: ignoring an item from '$from' with no <mood xmlns='$NS'/>"
            return
        }
        $self Remember $from [ParseMood $node]
    }

    # A status dict {mood text specific specific_ns expires}.
    proc Status {mood text spec sns expires} {
        dict create mood $mood text $text specific $spec specific_ns $sns expires $expires
    }

    # The status a <mood/> carries, "" for an empty one (a clear).
    proc ParseMood {node} {
        set mood ""
        set text ""
        set spec ""
        set sns ""
        foreach child [dict get $node children] {
            if {![pep_own_child $child $NS]} continue
            set tag [dict get $child tag]
            if {$tag eq "text"} {
                set text [string trim [xsearch $child -get body]]
            } elseif {$mood eq ""} {
                set mood [expr {$tag in $MoodValues ? $tag : "undefined"}]
                # The XEP's specific mood: one child of another namespace.
                set kids [dict get $child children]
                if {[llength $kids] == 1} {
                    set k [lindex $kids 0]
                    set kns [dict getdef $k ns ""]
                    set ktag [dict get $k tag]
                    if {$kns ne "" && $kns ne $NS && [string length $kns] <= $MaxName
                            && [string length $ktag] <= $MaxName
                            && [regexp {^[A-Za-z_][A-Za-z0-9._-]*$} $ktag]} {
                        set spec $ktag
                        set sns $kns
                    }
                }
            }
        }
        if {[string length $text] > $MaxText} {
            set text [string range $text 0 [expr {$MaxText - 1}]]
        }
        # A text alone still says something: the XEP's value for a mood its
        # list does not name.
        if {$mood eq "" && $text ne ""} { set mood undefined }
        if {$mood eq ""} { return "" }
        Status $mood $text $spec $sns [pep_expiry_parse $node]
    }

    # The expiry of a fetched <item/>'s mood (pepexpiry.tcl -parse).
    proc ItemExpiry {item} {
        set node [lindex [xsearch $item mood -ns $NS] 0]
        if {$node eq ""} { return 0 }
        pep_expiry_parse $node
    }

    # -- the store ----------------------------------------------------------

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    # Keep a JID's mood ("": none) and announce it when it changed; a change
    # of ours goes to the presence module too. One already past its expiry
    # is none.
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
        $client emit mood <Changed> -jid $jid -mood [dict get $e mood] -text [dict get $e text] \
            -specific [dict get $e specific] -specific_ns [dict get $e specific_ns] \
            -expires [dict get $e expires] -received [dict get $e received]
        if {$jid eq [$self Me]} {
            catch {$client presence moodChanged}
        }
    }

    proc Expired {st} {
        set e [dict get $st expires]
        expr {$e > 0 && $e <= [tacky::clock microseconds]}
    }

    # A timer of tacky_pep_expiry: the mood JID published to end at US is
    # forgotten if it is still the one kept.
    method OnExpired {jid us} {
        set old [$self Stored $jid]
        if {$old eq "" || [dict get $old st expires] != $us} return
        $self Remember $jid ""
    }

    # The client is built: a timer for each mood kept with an expiry, and
    # the ones that passed while we were away forgotten now.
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

    # The stored form: {mood text specific specific_ns expires}; the
    # 1.0 form {mood text} still reads.
    proc Encode {st} {
        list [dict get $st mood] [dict get $st text] [dict get $st specific] \
            [dict get $st specific_ns] [dict get $st expires]
    }

    proc Decode {payload} {
        set raw [encoding convertfrom utf-8 $payload]
        if {[catch {llength $raw} n]} { return "" }
        if {$n == 2} {
            return [Status {*}$raw "" "" 0]
        }
        if {$n != 5 || ![string is entier -strict [lindex $raw 4]]} { return "" }
        Status {*}$raw
    }

    # {st DICT at MS} as stored for a JID, "" for none.
    method Stored {jid} {
        foreach {pub payload at} [[$client store] pep_node_items [$client account_id] $NS current] {
            if {$pub ne $jid} continue
            set st [Decode $payload]
            if {$st eq ""} { return "" }
            return [dict create st $st at $at]
        }
        return ""
    }

    # The wire's Mood: mood "" with empty fields for none.
    proc Entry {jid st at} {
        if {$st eq "" || [Expired $st]} {
            return [dict create jid $jid mood "" text "" specific "" specific_ns "" \
                expires 0 received 0]
        }
        dict create jid $jid mood [dict get $st mood] text [dict get $st text] \
            specific [dict get $st specific] specific_ns [dict get $st specific_ns] \
            expires [dict get $st expires] received [expr {$at * 1000}]
    }

    tackymethod get {args} {
        set jid [jid norm [jid bare [dict get $args -jid]]]
        foreach {pub payload at} [[$client store] pep_node_items [$client account_id] $NS current] {
            if {$pub ne $jid} continue
            return [Entry $jid [Decode $payload] $at]
        }
        return [Entry $jid "" 0]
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

    # The text our own mood puts in our presence <status/>: its free text,
    # else the value in words (in_love -> "in love"), "" for no mood (or
    # one past its expiry) or an `undefined` one without text.
    method ownStatus {} {
        set own [$self Stored [$self Me]]
        if {$own eq ""} { return "" }
        set st [dict get $own st]
        if {[Expired $st]} { return "" }
        if {[dict get $st text] ne ""} { return [dict get $st text] }
        if {[dict get $st mood] eq "undefined"} { return "" }
        return [string map {_ " "} [dict get $st mood]]
    }
}
