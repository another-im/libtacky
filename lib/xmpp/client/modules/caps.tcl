package require sha1
package require base64

if 0 {
    taco_caps - XEP-0115 Entity Capabilities support.

    Generates verification string and <c/> element for outgoing presence.
    Responds to disco#info queries. Processes incoming presence <c/> elements,
    queries and validates remote caps, caches in SQLite.

    Peers' caps are asked at most -max-queries (4) at a time; up to
    -max-queued (256) more wait, a roster contact's, a known room's and our
    own resources' before a stranger's, and past that the newcomer is
    dropped (asked again when a later presence names it). The cache keeps
    MaxCached (500) vers, evicting the least recently used, and remembers
    up to MaxMissing (4096) vers found absent so a repeat costs no lookup.

    Usage:
        Instantiated by Client, not directly.
        $client caps cNode          - get <c/> element dict for inclusion in presence
        $client caps discoFor $ver  - get cached identity + features for a ver hash
        $client caps peerHas $bareJid $wanted
                                    - 1 when one online resource resolved to
                                      caps holding every feature in the list
        $client caps callable $bareJid
                                    - peerHas with CALL_FEATURES: the chat
                                      list's `callable`

    Tacky API:
        tacky caps software_version -acc $acc -to $fullJid -command $cb ?-onerror $ecb?
            -> {name version os}; a refusal reaches -onerror as text
        tacky caps time -acc $acc ?-to $jid? -command $cb ?-onerror $ecb?
            -> {tzo utc offset_ms} (XEP-0202); without -to our server is asked

    Answered here: disco#info, urn:xmpp:ping (XEP-0199), jabber:iq:version
    (XEP-0092: refused unless the setting software_version_private is 0,
    and then answered to roster contacts and our own resources only) and
    urn:xmpp:time (XEP-0202: answered to roster contacts and our own
    resources, the audience a told version has, and refused to anyone else).
}

snit::type taco_caps {
    variable client

    # Our identity and features (hardcoded, updated manually as XEPs are added)
    variable identities {}
    variable features {}

    # Cached values (invalidated when identity/features change)
    variable cachedQueryNode ""
    variable cachedVer ""

    # ver hashes with a disco#info query in flight, ver -> the JID asked
    variable Resolving -array {}

    # ver hashes waiting for a free slot, ver -> {node jid} to ask, oldest
    # first: Wanted for one a contact, a room we know or our own account
    # named, Strangers for the rest. A ver is in at most one of these and
    # Resolving.
    variable Wanted {}
    variable Strangers {}

    # The most verification strings kept; past it the least recently used
    # go. A roster sees tens; only a peer minting feature sets reaches this.
    typevariable MaxCached 500

    # The most verification strings remembered as not stored, so a presence
    # naming one again costs no lookup; past it the oldest is forgotten.
    typevariable MaxMissing 4096

    option -client -readonly yes
    option -node -default "https://tacky.example"

    # How many disco#info queries for peers' caps may be in flight at once,
    # how many more may wait for a slot, and how long one waits for its
    # answer (ms) before the slot goes to the next. A transport can present
    # thousands of resources at login, each with a ver of its own; without
    # a bound each was asked at once.
    option -max-queries -default 4
    option -max-queued -default 256
    option -query-timeout -default 20000

    constructor args {
        $self configurelist $args
        set client $options(-client)

        # Our identity: the client's name and form when the host said them
        # (client.tcl's -client-name / -client-form), Tacky on a pc otherwise.
        set name [$client cget -client-name]
        set form [$client cget -client-form]
        if {$name eq ""} { set name Tacky }
        if {$form eq ""} { set form pc }
        set identities [list [dict create category client type $form name $name lang ""]]

        # Default features
        set features [lsort {
            http://jabber.org/protocol/caps
            http://jabber.org/protocol/disco#info
            http://jabber.org/protocol/disco#items
            http://jabber.org/protocol/chatstates
            urn:xmpp:receipts
            urn:xmpp:chat-markers:0
            urn:xmpp:reactions:0
            urn:xmpp:ping
            urn:xmpp:time
            jabber:iq:version
        }]

        # Register disco#info IQ handler
        $client iq handler get http://jabber.org/protocol/disco#info \
            [mymethod OnDiscoInfoGet]
        # XEP-0199: a ping is answered with an empty result, from anyone
        # (a server checking the link, a room checking we are still in it,
        # a contact); it carries nothing to trust or keep.
        $client iq handler get http://jabber.org/protocol/disco#items \
            [mymethod OnDiscoItemsGet]
        $client iq handler get urn:xmpp:ping [mymethod OnPing]
        $client iq handler get jabber:iq:version [mymethod OnVersionGet]
        $client iq handler get urn:xmpp:time [mymethod OnTimeGet]

        # The server's own disco#info, asked once per fresh session, so a
        # settings screen can list what the account's server does and a
        # module can check a feature without a round trip of its own.
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
    }

    destructor {
        catch {$client iq unhandler get http://jabber.org/protocol/disco#info}
        catch {$client iq unhandler get http://jabber.org/protocol/disco#items}
        catch {$client iq unhandler get urn:xmpp:ping}
        catch {$client iq unhandler get jabber:iq:version}
        catch {$client iq unhandler get urn:xmpp:time}
        catch {$client bus unsubscribe $self}
    }

    # -- the server's features (its own disco#info) -----------------------
    #
    #   $client caps server_features    -> the feature vars, sorted; {} before
    #                                      the answer or between sessions
    #   $client caps server_identities  -> list of {category type name}
    #   $client caps server_query       -> the answer's <query/> node itself
    #                                      (its XEP-0128 forms with it), ""
    #                                      before the answer
    #   emits caps <ServerFeatures> -features {...} -identities {...} when
    #   the answer arrives, and with both empty on disconnect
    variable ServerFeatures {}
    variable ServerIdentities {}
    variable ServerQuery ""

    method OnReady {args} {
        $client iq request -type get \
            -to [jid domain [$client cget -jid]] \
            -payload [j query -ns http://jabber.org/protocol/disco#info] \
            -command [mymethod OnServerDisco]
    }

    method OnDisconnect {args} {
        # What waits was named by the session's presences, which go with
        # it; the next session's presences queue what is still unknown.
        # Queries in flight end on their own (an answer or the iq timeout)
        # and free their slots then.
        set Wanted {}
        set Strangers {}
        set ServerQuery ""
        if {[llength $ServerFeatures] == 0 && [llength $ServerIdentities] == 0} return
        set ServerFeatures {}
        set ServerIdentities {}
        $client emit caps <ServerFeatures> -features {} -identities {}
    }

    method OnServerDisco {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} return
        set feats {}
        set ids {}
        xsearch $stanza query -ns http://jabber.org/protocol/disco#info feature -script f {
            set var [xsearch $f -get @var]
            if {$var ne ""} { lappend feats $var }
        }
        xsearch $stanza query -ns http://jabber.org/protocol/disco#info identity -script i {
            lappend ids [dict create category [xsearch $i -get @category] \
                type [xsearch $i -get @type] name [xsearch $i -get @name]]
        }
        set ServerFeatures [lsort -unique $feats]
        set ServerIdentities $ids
        set ServerQuery [xsearch $stanza query -ns http://jabber.org/protocol/disco#info -get node]
        $client emit caps <ServerFeatures> -features $ServerFeatures -identities $ServerIdentities
    }

    tackymethod server_features {args} { return $ServerFeatures }
    tackymethod server_identities {args} { return $ServerIdentities }
    method server_query {} { return $ServerQuery }

    # What we advertise (XEP-0115): {node ver hash identities features},
    # identities as {category type name}.
    method own {} {
        $self BuildIfNeeded
        return [dict create node $options(-node) ver $cachedVer hash sha-1 \
            identities [lmap id $identities {
                dict create category [dict get $id category] \
                    type [dict get $id type] name [dict get $id name]
            }] \
            features $features]
    }

    # Whether the account's server advertised a feature. {} before the answer.
    method serverHas {var} { return [expr {$var in $ServerFeatures}] }

    # -- what a peer can do -------------------------------------------------

    # What a peer has to advertise before calls.tcl can ring it: the JMI
    # propose to the bare JID, the Jingle IQs, an RTP audio description and
    # the ICE-UDP transport they ride on. Less than this client advertises:
    # video is optional, and the DTLS var is not demanded because jinglesdp
    # treats the fingerprint as optional, so a peer that omits the var but
    # sends one still connects.
    typevariable CALL_FEATURES {
        urn:xmpp:jingle:1 urn:xmpp:jingle:apps:rtp:1 urn:xmpp:jingle:apps:rtp:audio
        urn:xmpp:jingle:transports:ice-udp:1 urn:xmpp:jingle-message:0
    }

    # Whether one online resource of a bare JID resolved to caps holding
    # every feature in the list. Per resource, not the union: whatever is
    # addressed to the bare JID (a XEP-0353 ring, say) is answered by one
    # device, which has to have the lot. A resource whose hash has not
    # resolved counts for nothing, as does a contact with nothing online:
    # nothing is known of either, and the answer is a claim, not a guess.
    method peerHas {bareJid wanted} {
        dict for {res entry} [$client presence resources -jid $bareJid] {
            set info [dict get $entry client]
            if {$info eq ""} continue
            set have [dict get $info features]
            set all 1
            foreach f $wanted {
                if {$f ni $have} { set all 0; break }
            }
            if {$all} { return 1 }
        }
        return 0
    }

    # Whether a bare JID can be rung; a call to a peer that is not rings
    # out unanswered.
    method callable {bareJid} { $self peerHas $bareJid $CALL_FEATURES }

    # software_version -to jid -command cmd ?-onerror ecmd?
    # Queries XEP-0092 Software Version of a target entity. -command hears
    # {name N version V os O} (os "" when the entity keeps it to itself);
    # a refusal, or an answer without a query, reaches -onerror as text.
    method software_version {args} {
        set defaults [dict create -to "" -command "" -onerror ""]
        set opts [dict merge $defaults $args]

        set payload [j query -ns jabber:iq:version]
        set iqArgs [list -type get -payload $payload \
            -command [mymethod OnSoftwareVersion [dict get $opts -command] \
                [dict get $opts -onerror]]]
        set toJid [dict get $opts -to]
        if {$toJid ne ""} {
            lappend iqArgs -to $toJid
        }
        $client iq request {*}$iqArgs
    }

    method OnSoftwareVersion {callback onerror stanza} {
        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "error"} {
            set err [stanza_error $stanza]
            set text [dict get $err text]
            if {$text eq ""} { set text "The entity did not say its version ([dict get $err condition])" }
            if {$onerror ne ""} { {*}$onerror $text }
            return
        }
        set queryNode [xsearch $stanza query -ns jabber:iq:version -get node]
        if {$queryNode eq ""} {
            if {$onerror ne ""} { {*}$onerror "The entity answered without a version" }
            return
        }
        set out {}
        foreach k {name version os} {
            dict set out $k [string trim [xsearch $queryNode $k -get body]]
        }
        if {$callback ne ""} { {*}$callback $out }
    }

    # XEP-0092, the answering side: our name (the identity's) and the
    # library's version, never the operating system (§3 leaves it out
    # freely, and it says too much). The installation setting
    # `software_version_private`, 1 unless set to 0, keeps it all to
    # ourselves: the query is refused with service-unavailable, which §2
    # allows an entity that does not want to say. At 0 it is told to a
    # roster contact and to our own resources, never to a stranger or a
    # room occupant.
    method OnVersionGet {stanza} {
        set from [xsearch $stanza -get @from]
        if {![string is false -strict [taco_setting_get $client software_version_private 1]]
                || ![$self MayKnowVersion $from]} {
            $client iq respond -type error -for $stanza -payload [j error -type cancel {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }]
            return
        }
        set name [dict get [lindex $identities 0] name]
        $client iq respond -for $stanza -payload [j query -ns jabber:iq:version {
            j name -body $name
            j version -body [SoftwareVersion]
        }]
    }

    # Whether $from (a version query's sender) is our own account or a
    # roster contact with a subscription either way.
    method MayKnowVersion {from} {
        if {$from eq "" || ![jid valid $from]} { return 0 }
        if {[jid matches-bare $from [$client cget -jid]]} { return 1 }
        set bare [jid norm [jid bare $from]]
        if {[catch {$client roster subscription -jid $bare} sub]} { return 0 }
        expr {$sub in {to from both}}
    }

    # The library's version: a build that stamps one sets ::tacky::version;
    # otherwise the taco package's.
    proc SoftwareVersion {} {
        if {[info exists ::tacky::version] && $::tacky::version ne ""} {
            return $::tacky::version
        }
        return [package present tacky::xmpp::client]
    }

    # -- XEP-0202: entity time, both ways ------------------------------------

    # The clock and the zone an answer reads, as seams: Now "" is the system
    # clock (seconds), Zone "" the device's own zone; a test sets either
    # (Zone takes what `clock format -timezone` does: +0530, :Europe/Paris).
    typevariable Now ""
    typevariable Zone ""

    # The device's offset from UTC at $secs as XEP-0082's TZD, always signed
    # hours and minutes (+00:00 for UTC itself, the form §3 shows).
    proc Tzo {secs} {
        upvar ::taco_caps::Zone Zone
        # Not expr's ?: -- it would read +0530 as the number 530.
        set tz :localtime
        if {$Zone ne ""} { set tz $Zone }
        set z [clock format $secs -format %z -timezone $tz]
        return "[string range $z 0 2]:[string range $z 3 4]"
    }

    # {tzo utc} now: the offset, and UTC as RFC 3339 with no fractions.
    proc TimeNow {} {
        upvar ::taco_caps::Now Now
        set secs [expr {$Now eq "" ? [clock seconds] : $Now}]
        return [list [Tzo $secs] \
            [clock format $secs -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]]
    }

    # The answering side. The zone says where a person is, so it goes where
    # a told version goes (MayKnowVersion): our own resources and roster
    # contacts with a subscription either way; a stranger, a room occupant
    # or a server is refused service-unavailable, as XEP-0092's stranger
    # is. No setting holds it back from those: unlike the software, the
    # zone is what a contact's client shows beside their name.
    method OnTimeGet {stanza} {
        if {![$self MayKnowVersion [xsearch $stanza -get @from]]} {
            $client iq respond -type error -for $stanza -payload [j error -type cancel {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }]
            return
        }
        lassign [TimeNow] tzo utc
        $client iq respond -for $stanza -payload [j time -ns urn:xmpp:time {
            j tzo -body $tzo
            j utc -body $utc
        }]
    }

    # time ?-to jid? -command cmd ?-onerror ecmd?
    # Asks an entity (our server without -to) its XEP-0202 time. -command
    # hears {tzo T utc U offset_ms N}: tzo and utc as the entity said them,
    # trimmed, and offset_ms its clock less ours, ours read at the round
    # trip's midpoint (positive: the entity is ahead). A refusal, an answer
    # without <time/>, or one whose utc or tzo is no XEP-0082 time reaches
    # -onerror as text.
    method time {args} {
        set opts [dict merge [dict create -to "" -command "" -onerror ""] $args]
        set iqArgs [list -type get -payload [j time -ns urn:xmpp:time] \
            -command [mymethod OnTime [dict get $opts -command] \
                [dict get $opts -onerror] [clock milliseconds]]]
        if {[dict get $opts -to] ne ""} {
            lappend iqArgs -to [dict get $opts -to]
        }
        $client iq request {*}$iqArgs
    }

    method OnTime {callback onerror sent stanza} {
        set received [clock milliseconds]
        if {[xsearch $stanza -get @type] eq "error"} {
            set err [stanza_error $stanza]
            set text [dict get $err text]
            if {$text eq ""} { set text "The entity did not say its time ([dict get $err condition])" }
            if {$onerror ne ""} { {*}$onerror $text }
            return
        }
        set node [xsearch $stanza time -ns urn:xmpp:time -get node]
        if {$node eq ""} {
            if {$onerror ne ""} { {*}$onerror "The entity answered without a time" }
            return
        }
        set tzo [string trim [xsearch $node tzo -get body]]
        set utc [string trim [xsearch $node utc -get body]]
        set us [expr {$utc eq "" ? "" : [ParseTimestamp $utc]}]
        if {$us eq "" || ![regexp {^(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$} $tzo]} {
            if {$onerror ne ""} {
                {*}$onerror "The entity answered with a malformed time (tzo \"$tzo\", utc \"$utc\")"
            }
            return
        }
        set offset [expr {$us / 1000 - ($sent + $received) / 2}]
        if {$callback ne ""} {
            {*}$callback [dict create tzo $tzo utc $utc offset_ms $offset]
        }
    }

    # Register an additional disco feature (e.g. namespace+notify for PEP)
    method addFeature {feat} {
        if {$feat ni $features} {
            lappend features $feat
            set features [lsort $features]
            # Invalidate cached ver/query so they get rebuilt
            set cachedVer ""
            set cachedQueryNode ""
        }
    }

    # Return <c/> element dict for inclusion in outgoing presence
    method cNode {} {
        $self BuildIfNeeded
        return [j c -ns http://jabber.org/protocol/caps \
                    -hash sha-1 \
                    -node $options(-node) \
                    -ver $cachedVer]
    }

    # Cached identity and features for a verification hash, or {} if unknown.
    method discoFor {ver} {
        if {$ver eq ""} {
            return {}
        }
        set row [$self Cached $ver]
        if {$row ne ""} {
            set identity [PreferredIdentity [dict get $row identities]]
            return [dict merge $identity [dict create features [dict get $row features]]]
        }
        return {}
    }

    # Of several identities, the client one names the software.
    proc PreferredIdentity {identities} {
        set chosen [lindex $identities 0]
        foreach identity $identities {
            if {[dict get $identity category] eq "client"} {
                set chosen $identity
                break
            }
        }
        if {$chosen eq ""} {
            return {name "" category "" type ""}
        }
        return $chosen
    }

    method BuildIfNeeded {} {
        if {$cachedVer ne ""} return
        $self BuildQueryNode
    }

    method BuildQueryNode {} {
        set cachedQueryNode [j query -ns http://jabber.org/protocol/disco#info \
                                 -node PLACEHOLDER {
            foreach id $identities {
                set idArgs {}
                foreach key {category type name} {
                    set val [dict get $id $key]
                    if {$val ne ""} {
                        lappend idArgs -$key $val
                    }
                }
                set lang [dict get $id lang]
                if {$lang ne ""} {
                    lappend idArgs -xml:lang $lang
                }
                j identity {*}$idArgs
            }
            foreach feat $features {
                j feature -var $feat
            }
        }]
        set cachedVer [$self HashDiscoQuery $cachedQueryNode]
        dict set cachedQueryNode attrs node "$options(-node)#$cachedVer"
    }

    # The hash side of XEP-0115 is stateless, so it is procs: a caller with
    # no caps module (a test, a component) can hash a query too.
    method VerificationString {queryNode} { VerificationString $queryNode }
    method HashDiscoQuery {queryNode} { HashDiscoQuery $queryNode }

    proc VerificationString {queryNode} {
        set s_parts {}

        # 1. Identities sorted by category, then type, then xml:lang (then
        # name, for two that differ only there), field by field: sorting the
        # joined strings would put "client/pc-x" before "client/pc/", since
        # '-' sorts before '/'. Stable sorts from the last key to the first.
        set ids [lmap identity_node [xsearch $queryNode identity] {
            set attrs [dict get $identity_node attrs]
            set lang ""
            foreach langKey {{http://www.w3.org/XML/1998/namespace lang} xml:lang} {
                if {[dict exists $attrs $langKey]} {
                    set lang [dict get $attrs $langKey]
                    break
                }
            }
            list [expr {[dict exists $attrs category] ? [dict get $attrs category] : ""}] \
                 [expr {[dict exists $attrs type] ? [dict get $attrs type] : ""}] \
                 $lang \
                 [expr {[dict exists $attrs name] ? [dict get $attrs name] : ""}]
        }]
        foreach i {3 2 1 0} { set ids [lsort -index $i $ids] }
        foreach id $ids { lappend s_parts [join $id /] }

        # 2. Features sorted
        lappend s_parts {*}[lsort [lmap n [xsearch $queryNode feature] {
            dict get $n attrs var
        }]]

        # 3. Data forms sorted by FORM_TYPE; a form with no hidden
        # FORM_TYPE is ignored (§5.4 3.6)
        set forms [lmap form [xsearch $queryNode x -ns jabber:x:data] {
            if {![HasFormType $form]} continue
            set form
        }]
        set forms [lsort -command {
            apply {{a b} {
                string compare [::taco_caps::GetFormType $a] [::taco_caps::GetFormType $b]
            }}
        } $forms]
        foreach form $forms {
            lappend s_parts [GetFormType $form]
            # Get all fields except FORM_TYPE, sorted by var
            set fields {}
            xsearch $form field -script fieldNode {
                set var [xsearch $fieldNode -get @var]
                if {$var ne "FORM_TYPE"} {
                    lappend fields $fieldNode
                }
            }
            set fields [lsort -command {
                apply {{a b} {
                    string compare [dict get $a attrs var] [dict get $b attrs var]
                }}
            } $fields]
            foreach field $fields {
                lappend s_parts [dict get $field attrs var]
                lappend s_parts {*}[lsort [lmap valueNode [xsearch $field value] {
                    dict get $valueNode body
                }]]
            }
        }

        # Build the string with '<' delimiter
        set s ""
        foreach part $s_parts {
            append s $part<
        }
        return $s
    }

    proc HasFormType {form} {
        set ft [xsearch $form field @var FORM_TYPE]
        expr {[llength $ft] > 0 && [xsearch [lindex $ft 0] -get @type] eq "hidden"}
    }

    # Why a disco#info answer cannot be hashed and trusted, or "" when it
    # can.  §5.4 3.3-3.5: a repeated identity, feature or FORM_TYPE.  And the
    # verification string has no escaping, so a '<' anywhere, or a '/' in an
    # identity's category, type or lang, lets one set of fields spell
    # another's string - an identity named 'X<f1<f2' with no features hashes
    # like 'X' with features f1 and f2, and would be stored under that ver.
    proc Malformed {queryNode} {
        set seen {}
        foreach identity [xsearch $queryNode identity] {
            set attrs [dict get $identity attrs]
            set parts {}
            foreach key {category type {http://www.w3.org/XML/1998/namespace lang} xml:lang name} {
                lappend parts [expr {[dict exists $attrs $key] ? [dict get $attrs $key] : ""}]
            }
            lassign $parts category type_ lang1 lang2 name
            set lang [expr {$lang1 ne "" ? $lang1 : $lang2}]
            foreach v [list $category $type_ $lang] {
                if {[string first / $v] >= 0 || [string first < $v] >= 0} {
                    return "a delimiter in an identity"
                }
            }
            if {[string first < $name] >= 0} { return "a delimiter in an identity" }
            set key [list $category $type_ $lang $name]
            if {[dict exists $seen $key]} { return "a repeated identity" }
            dict set seen $key 1
        }
        set seen {}
        foreach n [xsearch $queryNode feature] {
            set var [xsearch $n -get @var]
            if {[string first < $var] >= 0} { return "a delimiter in a feature" }
            if {[dict exists $seen $var]} { return "a repeated feature" }
            dict set seen $var 1
        }
        set seen {}
        foreach form [xsearch $queryNode x -ns jabber:x:data] {
            if {![HasFormType $form]} continue
            set ft [GetFormType $form]
            # §5.4 3.5: a FORM_TYPE with more than one value is ill-formed
            # (only the first would be hashed, so the rest could say anything).
            set ftValues [lsort -unique [lmap v [xsearch $form field @var FORM_TYPE value] { dict get $v body }]]
            if {[llength $ftValues] > 1} { return "a FORM_TYPE with several values" }
            if {[dict exists $seen $ft]} { return "a repeated FORM_TYPE" }
            dict set seen $ft 1
            foreach field [xsearch $form field] {
                set parts [list [xsearch $field -get @var]]
                foreach v [xsearch $field value] { lappend parts [dict get $v body] }
                foreach v $parts {
                    if {[string first < $v] >= 0} { return "a delimiter in a form" }
                }
            }
        }
        return ""
    }

    proc GetFormType {form} {
        set valNodes [xsearch $form field @var FORM_TYPE value]
        if {[llength $valNodes] > 0} {
            return [dict get [lindex $valNodes 0] body]
        }
        return ""
    }

    proc HashDiscoQuery {queryNode} {
        ::base64::encode [::sha1::sha1 -bin [encoding convertto utf-8 [VerificationString $queryNode]]]
    }

    # Our features, for no node or for our caps node; any other node is not
    # ours to describe (XEP-0030 §3.1, item-not-found). The answer carries
    # the node the query named, and none when it named none (§3.1: the
    # node is echoed, not invented).
    method OnDiscoInfoGet {stanza} {
        $self BuildIfNeeded
        set node [xsearch $stanza query -ns http://jabber.org/protocol/disco#info -get @node]
        if {$node ne "" && $node ne [dict get $cachedQueryNode attrs node]} {
            $self NotFound $stanza
            return
        }
        set answer $cachedQueryNode
        if {$node eq ""} { dict unset answer attrs node }
        $client iq respond -for $stanza -payload $answer
    }

    # XEP-0030 §4: a client has no items to list. The entity itself answers
    # an empty list; a node it does not have is item-not-found.
    method OnDiscoItemsGet {stanza} {
        set node [xsearch $stanza query -ns http://jabber.org/protocol/disco#items -get @node]
        if {$node ne ""} {
            $self NotFound $stanza
            return
        }
        $client iq respond -for $stanza -payload [j query -ns http://jabber.org/protocol/disco#items]
    }

    method NotFound {stanza} {
        $client iq respond -type error -for $stanza -payload [j error -type cancel {
            j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }]
    }

    method OnPing {stanza} {
        $client iq respond -for $stanza -payload ""
    }

    method OnPresence {stanza} {
        set cNodes [xsearch $stanza c -ns http://jabber.org/protocol/caps]
        if {[llength $cNodes] == 0} return

        set cNode [lindex $cNodes 0]
        set hash [xsearch $cNode -get @hash]
        set node [xsearch $cNode -get @node]
        set ver  [xsearch $cNode -get @ver]
        set from [xsearch $stanza -get @from]

        if {$ver eq "" || $from eq ""} return
        # Only a SHA-1 ver can be checked against the answer (the legacy
        # form has no @hash); asking for any other would be asked again on
        # every presence, the answer never matching.
        if {$hash ne "sha-1"} return

        # Nothing is cached until the first reply lands, so without this a
        # roomful of occupants running one client asks each of them.
        if {[info exists Resolving($ver)] || [dict exists $Wanted $ver]} return

        # Check cache
        if {[$self Cached $ver] ne ""} return

        $self Enqueue $ver $node $from
    }

    # Whether a presence from $from is worth asking before a stranger's:
    # our own resources, an occupant of a room we know, a roster contact.
    # In memory but for the roster, one row by its key.
    method IsWanted {from} {
        if {![jid valid $from]} { return 0 }
        set bare [jid norm [jid bare $from]]
        if {[jid matches-bare $bare [$client cget -jid]]} { return 1 }
        if {[catch {$client muc IsKnown $bare} known] == 0 && $known} { return 1 }
        if {[catch {$client roster subscription -jid $bare} sub] == 0 && $sub ne ""} { return 1 }
        return 0
    }

    # Ask for $ver now when a slot is free, or queue it. The queue holds
    # -max-queued vers between both lists. When it is full the newcomer is
    # what goes: a stranger's ver is dropped, and a wanted one takes the
    # place of the newest stranger's, or is dropped when there is none. The
    # oldest are kept since a flood's later presences say no more than its
    # earlier ones, and dropping the newest leaves the order of what was
    # already queued alone. A dropped ver is forgotten outright: the next
    # presence naming it queues it again.
    method Enqueue {ver node from} {
        set query [list $node $from]
        if {[array size Resolving] < $options(-max-queries)
                && [dict size $Wanted] == 0 && [dict size $Strangers] == 0} {
            $self Ask $ver $query
            return
        }
        set wanted [$self IsWanted $from]
        if {[dict exists $Strangers $ver]} {
            # A contact names a ver a stranger queued: it moves up, and is
            # asked of the contact.
            if {!$wanted} return
            dict unset Strangers $ver
            dict set Wanted $ver $query
            return
        }
        if {[dict size $Wanted] + [dict size $Strangers] >= $options(-max-queued)} {
            if {!$wanted || [dict size $Strangers] == 0} {
                jlog debug "caps: queue full, $ver from $from not asked"
                return
            }
            set Strangers [dict remove $Strangers [lindex [dict keys $Strangers] end]]
        }
        if {$wanted} {
            dict set Wanted $ver $query
        } else {
            dict set Strangers $ver $query
        }
    }

    # Fill the free slots from the queue, wanted vers first.
    method Pump {} {
        while {[array size Resolving] < $options(-max-queries)} {
            if {[dict size $Wanted]} {
                set q Wanted
            } elseif {[dict size $Strangers]} {
                set q Strangers
            } else {
                return
            }
            dict for {ver query} [set $q] break
            dict unset $q $ver
            if {[info exists Known($ver)]} continue
            $self Ask $ver $query
        }
    }

    method Ask {ver query} {
        lassign $query node from
        set Resolving($ver) $from
        $client iq request \
            -to $from \
            -timeout $options(-query-timeout) \
            -payload [j query -ns http://jabber.org/protocol/disco#info \
                          -node "$node#$ver"] \
            -command [mymethod OnDiscoInfoResult $ver $from]
    }

    # An answer, an error or the iq module's timeout: each frees the slot
    # and the next queued ver is asked.
    method OnDiscoInfoResult {expectedVer from stanza} {
        unset -nocomplain Resolving($expectedVer)
        try {
            $self TakeDiscoInfo $expectedVer $from $stanza
        } finally {
            $self Pump
        }
    }

    method TakeDiscoInfo {expectedVer from stanza} {
        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "error"} return

        set queryNode [lindex [xsearch $stanza query] 0]
        if {$queryNode eq ""} return

        set why [Malformed $queryNode]
        if {$why ne ""} {
            jlog debug "Caps answer from $from for $expectedVer has $why; not cached"
            return
        }

        # Validate: recompute hash and compare
        set computedVer [HashDiscoQuery $queryNode]
        if {$computedVer ne $expectedVer} {
            jlog debug "Caps hash mismatch from $from: expected $expectedVer got $computedVer"
            return
        }

        # Extract and store
        set featureList [lsort [xsearch $queryNode feature -gather @var]]
        set featuresStr [join $featureList " "]
        set node [xsearch $queryNode -get @node]
        set theirIdentities [lmap identityNode [xsearch $queryNode identity] {
            dict create name [xsearch $identityNode -get @name] \
                category [xsearch $identityNode -get @category] \
                type [xsearch $identityNode -get @type]
        }]

        $self Store $expectedVer [dict create node $node \
            identities $theirIdentities features $featuresStr \
            stored [clock milliseconds]]

        $client bus publish <CapsResolved> -jid $from
    }

    # The cached disco#info for a verification string, as a dict
    # {node identities features stored}, or "" when never resolved. A pure
    # cache in the account's module state, keyed by ver. A row read once
    # is kept in memory: a hash names its disco#info for good, and the chat
    # list asks for every online resource each time it builds an entry. A
    # ver found missing is remembered too (Missing), until it is stored or
    # MaxMissing newer misses push it out, so a presence flood naming
    # unknown vers again and again costs one lookup each.
    variable Known -array {}
    variable Missing {}

    # The stored vers, least recently used first, once Store has needed
    # them: read once from the store, ordered by when each was stored (a
    # row from before `stored` was kept counts as oldest), and kept here
    # after. Only Store writes the caps rows, so this is all of them.
    variable Order {}
    variable OrderLoaded 0

    method LoadOrder {} {
        set rows {}
        foreach {key value} [[$client store] module_prefix [$client account_id] caps] {
            set value [encoding convertfrom utf-8 $value]
            set stamp 0
            if {[catch {dict get $value stored} stamp] || ![string is wide -strict $stamp]} {
                set stamp 0
            }
            lappend rows [list $stamp $key $value]
        }
        set Order {}
        foreach row [lsort -index 0 -integer [lsort -index 1 $rows]] {
            lassign $row _ key value
            dict set Order $key 1
            set Known($key) $value
        }
        set OrderLoaded 1
    }

    # Store a resolved ver, evicting the least recently used past
    # MaxCached, in one commit.
    method Store {ver row} {
        if {!$OrderLoaded} { $self LoadOrder }
        dict unset Order $ver
        set ops {}
        while {[dict size $Order] > 0 && [dict size $Order] >= $MaxCached} {
            dict for {old _} $Order break
            dict unset Order $old
            unset -nocomplain Known($old)
            lappend ops [::tacky::storage::op_module_delete [$client account_id] caps $old]
        }
        lappend ops [::tacky::storage::op_module_put_text \
            [$client account_id] caps $ver $row]
        [$client store] commit $ops
        dict set Order $ver 1
        set Known($ver) $row
        dict unset Missing $ver
    }

    method Cached {ver} {
        if {[info exists Known($ver)]} {
            if {$OrderLoaded && [dict exists $Order $ver]} {
                dict unset Order $ver
                dict set Order $ver 1
            }
            return $Known($ver)
        }
        if {[dict exists $Missing $ver]} { return "" }
        set row [[$client store] module_get_text [$client account_id] caps $ver]
        if {$row ne ""} {
            set Known($ver) $row
        } else {
            if {[dict size $Missing] >= $MaxMissing} {
                dict for {old _} $Missing break
                dict unset Missing $old
            }
            dict set Missing $ver 1
        }
        return $row
    }
}
