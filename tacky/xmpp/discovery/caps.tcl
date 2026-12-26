package require base64

if 0 {
    tacky_caps - XEP-0115 Entity Capabilities support, and XEP-0390's
    beside it since 1.2.0 (-caps2, the hashes tacky::caps2's).

    Generates the verification string and <c/> element for outgoing
    presence. Processes incoming presence <c/> elements, queries and
    validates remote caps, caches in SQLite. Asks the account's server its
    own disco#info once per session (server_features).

    What the entity answers about itself is the disco module's (disco.tcl):
    caps hashes the disco module's answer for the entity itself, so the ver
    always names exactly what a peer is told, and registers node#ver there
    as an alias of it. On a client caps also feeds that answer: the client
    identity (-client-name / -client-form, Tacky on a pc otherwise), the
    features modules add through `caps addFeature` (a forward to `disco
    feature`, kept for its many callers) and the client's own message
    features, and it has the disco module serve ping (XEP-0199), version
    (XEP-0092: refused unless the setting software_version_private is 0,
    and then told to roster contacts and our own resources only) and time
    (XEP-0202: told to roster contacts and our own resources, the audience
    a told version has). The client installs caps before disco, so what
    caps registers waits for the disco module's <DiscoReady>. caps is a
    client module: it logs through jlog and reads the account's store,
    settings and presence, which a component entity
    (tacky/xmpp/services/component/entity.tcl) does not provide, and no component
    loads it. The hash itself (VerificationString, HashDiscoQuery,
    Malformed) is procs that need none of that.

    Peers' caps are asked at most -max-queries (4) at a time; up to
    -max-queued (256) more wait, a roster contact's, a known room's and our
    own resources' before a stranger's, and past that the newcomer is
    dropped (asked again when a later presence names it). The cache keeps
    MaxCached (500) vers, evicting the least recently used, and remembers
    up to MaxMissing (4096) vers found absent so a repeat costs no lookup.
    A ver is asked of one JID at a time; up to MaxOthers (8) others that
    named it meanwhile are kept, and when the one asked does not give an
    answer that hashes to it, the next is asked (a peer that names a
    popular ver and never answers no longer leaves it unresolved for
    everyone else until they send a new presence).
    An answer that comes after its query timed out is taken all the same
    (OnLateAnswer; its hash is checked as any is), and a contact's or our
    own device's ver no one answered in time is asked again RETRY_PAUSES
    later while a device online names it (AskLater).
    A room occupant's presence (one carrying muc#user) is never asked of
    its own: nothing reads an occupant's caps (presencemod keeps contacts
    only), and asking every occupant of a big room whose client is new to
    us is a flood. The occupant is only kept among the others, for at most
    MaxFallbackVers vers no one has asked yet, so a contact naming the
    same ver that does not answer falls back to it.

    Usage:
        Instantiated by Client, not directly.
        $client caps cNode          - get <c/> element dict for inclusion in presence
        $client caps own            - {node ver hash hashes identities features}
        $client caps c2Node         - the XEP-0390 <c xmlns='urn:xmpp:caps'/> for
                                      presence, "" with caps 2.0 off
        $client caps peerKey $stanza
                                    - {node key} a presence names: its caps 2.0
                                      hash as {urn:xmpp:caps ALGO.BASE64}, else
                                      its XEP-0115 {node ver}
        $client caps addFeature VAR - advertise VAR (the disco module's
                                      `feature`, on the entity itself)
        $client caps discoFor $ver ?$fullJid?
                                    - get cached identity + features for a ver
                                      hash (or what $fullJid answered of itself
                                      for a hash we do not do: JidOnly)
        $client caps peerHas $bareJid $wanted
                                    - 1 when one online resource resolved to
                                      caps holding every feature in the list
        $client caps StillAsked $fullJid
                                    - 1 while a device online's features are
                                      unknown and its disco#info query is out
                                      or due again
        $client caps callable $bareJid
                                    - peerHas with CALL_FEATURES: the chat
                                      list's `callable`
        $client caps bot $bareJid   - 1 when the contact is known to be a bot
                                      (the chat list's `bot`, below)

    A contact who is a bot (since 1.2.0): an identity of category
    client and type bot, as a gateway gives its bots (and client/pc its
    people), or any bot on any server. Learnt from what a device online
    resolved to (the presence module's resources, on each presence
    <Changed>, which a resolved hash raises too) and from a disco#info
    answer the host asked of the contact (disco:<Info>); only a client
    identity decides, so a bare JID's account/registered says nothing.
    One device online that is client/bot makes the contact a bot, devices
    resolved to other client identities and none a bot make it a person.
    Kept in the account's store (module state caps_bot, a row per bot) so
    the row says it across restarts before any presence; a later answer
    that says otherwise changes it. Never for a room, a room's occupant
    (their presence is the muc module's) or our own account. A change is
    told on the bus as caps:<Bot> -jid BARE.

    Tacky API:
        tacky caps software_version -acc $acc -to $fullJid -command $cb ?-onerror $ecb?
            -> {name version os source}; a refusal reaches -onerror as text.
            Since 1.3.0 a resource whose resolved caps carry a XEP-0232
            software information form is answered from that form (source
            softwareinfo) without asking; otherwise XEP-0092 is asked
            (source version)
        tacky caps time -acc $acc ?-to $jid? -command $cb ?-onerror $ecb?
            -> {tzo utc offset_ms} (XEP-0202); without -to our server is asked
}

tacky::type tacky_caps {
    variable client

    # What caps registers on the disco module for a client: the identity
    # {category type name lang} and the features (its defaults and what
    # modules added), kept so a module made before disco has them waiting.
    variable Identity ""
    variable features {}
    # 1 once the disco module has them (its <DiscoReady>, or at once when
    # it was made first).
    variable DiscoUp 0

    # The verification string and the disco#info node it hashes (with its
    # node attribute node#ver), rebuilt after the entity's answer changes.
    variable cachedQueryNode ""
    variable cachedVer ""
    # XEP-0390: the Capability Hash Set of the same answer, {ALGO BASE64 ..},
    # built with the ver; {} when caps 2.0 is off or cannot be hashed (a
    # build without tacky::crypto).
    variable cachedHashSet {}
    # The urn:xmpp:caps#ALGO.BASE64 nodes registered as aliases for it.
    variable Aliases2 {}
    # The node#ver alias registered on the disco module, "" for none.
    variable Alias ""
    # What this session said before that: node#ver -> {UNTIL QUERY}, the
    # <query/> it hashes, the oldest first. A question for one of them may be
    # on its way still (a server's own, for the +notify it reads there), and
    # is answered with that ver's features: ours of now would not hash to it.
    # Only for SAID_MS after it stopped being ours, so that a feature turned
    # off is not told of for longer than such a question needs. Wire, the
    # node#ver of our presence on the stream, is ours to its contacts until a
    # presence says another (a locked phone says none), and its time starts
    # then (onWire).
    variable Said {}
    variable Wire ""
    variable SaidDue ""
    typevariable SAID_MS 900000
    typevariable SAID_MAX 8

    # ver hashes with a disco#info query in flight, ver -> the JID asked
    variable Resolving -array {}

    # ver hashes waiting for a free slot, ver -> {node jid} to ask, oldest
    # first: Wanted for one a contact, a room we know or our own account
    # named, Strangers for the rest. A ver is in at most one of these and
    # Resolving.
    variable Wanted {}
    variable Strangers {}
    # ver -> {{node jid} ...}: others that named a ver while it was asked or
    # queued, wanted ones first, at most MaxOthers; asked in turn when the
    # one before gives no answer that hashes to the ver, and told the ver
    # is resolved when one does.
    variable Others -array {}
    typevariable MaxOthers 8
    # The most vers kept in Others with no query in flight or queued: what
    # room occupants named, waiting for a contact to name it too.
    typevariable MaxFallbackVers 256

    # The most verification strings kept; past it the least recently used
    # go. A roster sees tens; only a peer minting feature sets reaches this.
    typevariable MaxCached 500

    # The most verification strings remembered as not stored, so a presence
    # naming one again costs no lookup; past it the oldest is forgotten.
    typevariable MaxMissing 4096

    # The vers whose query ended for want of time, or in an error that says
    # to wait, and that a contact's or our own device named: ver -> {tries
    # node from named timer}, `tries` the times it was asked again, `named`
    # the ver $from's presence carries (another than the key for JidOnly's),
    # `timer` "" while none is due. Asked again after each of RETRY_PAUSES
    # (ms), then no more in this session but by a new presence, whose query
    # counts on from the same tries. So a ver costs 1 + 3 queries at most
    # beside those presences ask, whatever order late answers and timeouts
    # come in: an entry whose ver was resolved stays, its tries used up. At
    # most MaxSlow vers: past it one that had its tries makes room, else
    # the newcomer is asked no more by itself.
    variable Slow [dict create]
    # The vers of Slow due to be asked again, oldest first: asked when a slot
    # is free and no first question waits (Wanted, Strangers), so a roster of
    # silent clients does not hold back a contact who comes online.
    variable Again [dict create]
    typevariable RETRY_PAUSES {30000 120000 600000}
    typevariable MaxSlow 1024

    option -client -readonly yes
    # XEP-0115's node: a URI of the software, the library's home (DOAP).
    option -node -default "https://dev.another.im/another-im/libtacky"

    # How many disco#info queries for peers' caps may be in flight at once,
    # how many more may wait for a slot, and how long one waits for its
    # answer (ms) before the slot goes to the next. A transport can present
    # thousands of resources at login, each with a ver of its own; without
    # a bound each was asked at once.
    option -max-queries -default 4
    option -max-queued -default 256
    option -query-timeout -default 20000

    # XEP-0390 Entity Capabilities 2.0 beside XEP-0115 (since 1.2.0): our
    # presence carries a <c xmlns='urn:xmpp:caps'/> with the hashes of
    # -caps2-algos, urn:xmpp:caps is advertised, the hash nodes are
    # answered, and a peer's caps 2.0 hash is read (before its XEP-0115
    # ver) and verified before it is cached. Off: XEP-0115 alone.
    option -caps2 -default 1 -readonly yes
    option -caps2-algos -default {sha-256 sha3-256} -readonly yes

    # The XEP-0300 functions a peer's caps 2.0 hash is taken in, the
    # first a peer offers of these in this order (sha-1 never, §4.4).
    typevariable Caps2Prefer {sha-256 sha3-256 sha-512 sha3-512 blake2b-256 blake2b-512}
    # Whether tacky::crypto computes the caps 2.0 functions (once).
    typevariable Caps2Can ""

    constructor args {
        $self configurelist $args
        set client $options(-client)

        if {[$client kind] eq "client"} {
            # Our identity: the client's name and form when the host said
            # them (client.tcl's -client-name / -client-form), Tacky on a pc
            # otherwise.
            set name [$client cget -client-name]
            set form [$client cget -client-form]
            if {$name eq ""} { set name Tacky }
            if {$form eq ""} { set form pc }
            set Identity [dict create category client type $form name $name lang ""]

            # The client's own features; disco#info, disco#items, ping,
            # version and time are the disco module's.
            set features [lsort {
                http://jabber.org/protocol/caps
                http://jabber.org/protocol/chatstates
                urn:xmpp:receipts
                urn:xmpp:chat-markers:0
                urn:xmpp:reactions:0
            }]
            if {[$self Caps2On]} {
                lappend features urn:xmpp:caps
                set features [lsort $features]
            }

            # The server's own disco#info, asked once per fresh session, so
            # a settings screen can list what the account's server does and
            # a module can check a feature without a round trip of its own.
            $client bus subscribe $self <Ready> [mymethod OnReady]
            $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
            # What a contact's devices and their disco#info say they are
            # (a bot or a person; the header).
            $client bus subscribe $self presence:<Changed> [mymethod BotFromPresence]
            $client bus subscribe $self disco:<Info> [mymethod BotFromDisco]
        }
        $client bus subscribe $self <DiscoReady> [mymethod OnDiscoReady]
        $client bus subscribe $self <DiscoChanged> [mymethod OnDiscoChanged]
        # A disco module made before caps (a component's) is there already.
        if {![catch {$client disco has ""}]} { $self OnDiscoReady [list $client disco] }
    }

    destructor {
        tacky::clock after cancel $ResendDue
        tacky::clock after cancel $SaidDue
        $self ForgetSlow
        catch {$client bus unsubscribe $self}
        if {$Alias ne ""} { catch {$client disco unalias $Alias} }
        foreach a [concat $Aliases2 [dict keys $Said]] { catch {$client disco unalias $a} }
    }

    # Whether caps 2.0 is spoken: the option, and the hash functions there.
    method Caps2On {} {
        if {!$options(-caps2)} { return 0 }
        if {$Caps2Can eq ""} {
            set Caps2Can [expr {![catch {
                package require tacky::crypto
                ::tacky::crypto::digest sha-256 x
            }]}]
        }
        return $Caps2Can
    }

    # The disco module is there (DISCO its own command: during its
    # constructor the entity's `disco` is not installed yet): what caps
    # holds for it goes in.
    method OnDiscoReady {disco} {
        if {$DiscoUp} return
        set DiscoUp 1
        if {$Identity eq ""} return
        set name [dict get $Identity name]
        $disco identity [dict get $Identity category] [dict get $Identity type] -name $name
        $disco feature {*}$features
        $disco serve ping
        $disco serve version -name $name -allow [mymethod MayTellVersion]
        $disco serve time -allow [mymethod MayKnowVersion]
        if {[$self SoftwareInfoPublic]} { $self PublishSoftwareInfo $disco }
    }

    # -- XEP-0232 software information, our XEP-0128 form ------------------
    #
    # With the installation setting `software_info_public` at 1 (0, unset,
    # by default: since 1.2.0) the client's disco#info carries a XEP-0128
    # extended form, FORM_TYPE urn:xmpp:dataforms:softwareinfo (XEP-0232),
    # naming the software and its version as XEP-0092 would (the client's
    # name, the library's version), never the OS. Unlike XEP-0092's answer
    # it is public: anyone may ask a client's disco#info, and the caps ver
    # (which hashes the form with the rest) changes with it. Turned on or off
    # at once (installation.tcl's SettingChanged, `OnSetting`); peers learn the
    # new ver from our next presence.
    typevariable NS_SOFTWAREINFO urn:xmpp:dataforms:softwareinfo

    method SoftwareInfoPublic {} {
        string is true -strict [tacky_setting_get $client software_info_public 0]
    }

    method SoftwareInfoForm {} {
        # The version XEP-0092's answer gives (disco.tcl's SoftwareVersion).
        set version ""
        catch {set version [::tacky_disco::SoftwareVersion]}
        set fields [list \
            [dict create var FORM_TYPE type hidden value [list $NS_SOFTWAREINFO]] \
            [dict create var software value [list [dict get $Identity name]]]]
        if {$version ne ""} {
            lappend fields [dict create var software_version value [list $version]]
        }
        return [dict create type result fields $fields]
    }

    method PublishSoftwareInfo {{disco ""}} {
        if {$disco eq ""} { set disco [list $client disco] }
        {*}$disco remove form $NS_SOFTWAREINFO
        {*}$disco form [$self SoftwareInfoForm]
    }

    # An installation setting was written (installation.tcl's SettingChanged).
    method OnSetting {key value} {
        if {$key ne "software_info_public" || $Identity eq "" || !$DiscoUp} return
        if {[$self SoftwareInfoPublic]} {
            $self PublishSoftwareInfo
        } else {
            $client disco remove form $NS_SOFTWAREINFO
            # Taken back is taken back: no earlier ver tells it either.
            foreach node [dict keys $Said] { $client disco unalias $node }
            set Said {}
        }
    }

    # The vers this client's stream has said, for the client that takes the
    # stream over (client.tcl HandOver), as Said: the present one's time
    # starts now, the earlier ones' goes on.
    method said {} {
        if {$Alias eq "" || $cachedQueryNode eq ""} { return $Said }
        set until [expr {[tacky::clock milliseconds] + $SAID_MS}]
        return [dict replace $Said $Alias [list $until $cachedQueryNode]]
    }

    # SAID's nodes answer with the <query/> kept for each until its time is
    # up, but the one that is ours now.
    method keepSaid {said} {
        if {$Wire eq ""} { set Wire [$self WireNode] }
        dict for {node kept} $said {
            if {$node eq $Alias} continue
            dict unset Said $node
            dict set Said $node $kept
            $client disco alias $node [lindex $kept 1]
        }
        set nodes [lsearch -all -inline -exact -not [dict keys $Said] $Wire]
        foreach node [lrange $nodes 0 end-$SAID_MAX] {
            dict unset Said $node
            $client disco unalias $node
        }
        $self ForgetSaid
    }

    # The node#ver our presence on the stream says, "" for none.
    method WireNode {} {
        if {[catch {$client wireCaps} wire]} { return "" }
        foreach c $wire {
            set attrs [dict get $c attrs]
            if {[dict exists $attrs ver]} { return "[dict get $attrs node]#[dict get $attrs ver]" }
        }
        return ""
    }

    # A presence of ours went (client.tcl OwnOnWire).
    method onWire {} {
        set node [$self WireNode]
        if {$node eq "" || $node eq $Wire} return
        if {[dict exists $Said $Wire]} {
            set until [expr {[tacky::clock milliseconds] + $SAID_MS}]
            dict set Said $Wire [list $until [lindex [dict get $Said $Wire] 1]]
        }
        set Wire $node
        $self ForgetSaid
    }

    method ForgetSaid {} {
        tacky::clock after cancel $SaidDue
        set SaidDue ""
        set now [tacky::clock milliseconds]
        set next ""
        dict for {node kept} $Said {
            if {$node eq $Wire} continue
            set left [expr {[lindex $kept 0] - $now}]
            if {$left <= 0} {
                dict unset Said $node
                $client disco unalias $node
            } elseif {$next eq "" || $left < $next} {
                set next $left
            }
        }
        if {$next ne ""} { set SaidDue [tacky::clock after $next [mymethod ForgetSaid]] }
    }

    # The entity's own answer changed: the ver is stale, and the old node#ver
    # goes on answering what it hashes for a while (Said). On a client our
    # presence goes out again with the new ver (XEP-0115 §6.1), once for
    # however many changes the turn makes (a setting that adds a form and a
    # feature, a module turning on), so peers and the server's PEP (+notify)
    # learn it. The rooms we are in hear of it from muc's own <DiscoChanged>.
    variable ResendDue ""

    method OnDiscoChanged {node} {
        if {$node ne ""} return
        set said [$self said]
        set cachedVer ""
        set cachedQueryNode ""
        set cachedHashSet {}
        if {[$client kind] eq "client"} {
            set Alias ""
            $self keepSaid $said
        } elseif {$Alias ne ""} {
            # A component's goes at once: no server asks one for its +notify.
            $client disco unalias $Alias
            set Alias ""
        }
        foreach a $Aliases2 { catch {$client disco unalias $a} }
        set Aliases2 {}
        if {$Identity ne "" && $ResendDue eq ""} {
            set ResendDue [tacky::clock after idle [mymethod ResendPresence]]
        }
    }

    # A tier switch is no change to tell (RL30, the rig's test_tier_keep):
    # its new client registers its modules' features anew, the call tier
    # fewer of them, and each turn of that is a <DiscoChanged>. The call
    # tier says no presence of its own, so the full tier's caps on the
    # stream stand for the locked phone; the unlock's full client says ours
    # only where they differ from those on the stream (client.tcl
    # AdoptedReady), and a resend here does the same. So a feature toggled
    # on a live full client still goes out once, with the ver as it is
    # then, and a lock or an unlock says nothing, to contacts or rooms
    # (a call-tier client is in none).
    method ResendPresence {} {
        set ResendDue ""
        # Before the first session (and after a close) there is nothing to
        # resend: the bind says the ver as it then is.
        if {![$client has presence]
                || [catch {$client conn state} state] || $state in {"" disconnected}} return
        if {![catch {$client tier} tier] && $tier eq "call"} return
        if {![catch {$client wireCaps} wire] && $wire ne ""} {
            set now [list [$self cNode]]
            set c2 [$self c2Node]
            if {$c2 ne ""} { lappend now $c2 }
            if {$now eq $wire} return
        }
        if {[catch {$client presence resend} err]} {
            jlog warn "caps: our presence with the new ver was not sent: $err"
        }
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
        # A fresh session: the vers peers named to the last one, and what
        # their full JIDs answered (JidInfo), are of a session that is gone.
        set LastVers {}
        array unset JidInfo
        array unset JidAsked
        $self ForgetSlow
        ::tacky::disco::ask $client [jid domain [$client cget -jid]] [mymethod OnServerDisco]
    }

    method OnDisconnect {args} {
        # What waits was named by the session's presences, which go with
        # it; the next session's presences queue what is still unknown.
        # Queries in flight end on their own (an answer or the iq timeout)
        # and free their slots then.
        set Wanted {}
        set Strangers {}
        set LastVers {}
        array unset JidInfo
        array unset JidAsked
        array unset Others
        $self ForgetSlow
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
    # identities as {category type name}, as the disco module answers them.
    method own {} {
        $self BuildIfNeeded
        return [dict create node $options(-node) ver $cachedVer hash sha-1 \
            hashes $cachedHashSet \
            identities [lmap id [xsearch $cachedQueryNode identity] {
                dict create category [xsearch $id -get @category] \
                    type [xsearch $id -get @type] name [xsearch $id -get @name]
            }] \
            features [xsearch $cachedQueryNode feature -gather @var]]
    }

    # Whether the account's server advertised a feature. {} before the answer.
    method serverHas {var} { return [expr {$var in $ServerFeatures}] }

    # -- what a peer can do -------------------------------------------------

    # What a peer has to advertise before calls.tcl can call it: the Jingle
    # IQs, an RTP audio description and the ICE-UDP transport they ride on.
    # Less than this client advertises: XEP-0353's var is not demanded, since
    # that protocol leaves its discovery out on purpose and a session can be
    # started without it (calls.tcl, "The direct start"; since 1.5.0), video
    # is optional, and the DTLS var is not demanded because jinglesdp
    # treats the fingerprint as optional, so a peer that omits the var but
    # sends one still connects.
    typevariable CALL_FEATURES {
        urn:xmpp:jingle:1 urn:xmpp:jingle:apps:rtp:1 urn:xmpp:jingle:apps:rtp:audio
        urn:xmpp:jingle:transports:ice-udp:1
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
    # out unanswered. A device that does not announce XEP-0353 must announce
    # DTLS-SRTP: without either it may be a client whose calls have only
    # another keying, or none, and never connect with ours.
    method callable {bareJid} {
        foreach one {urn:xmpp:jingle-message:0 urn:xmpp:jingle:apps:dtls:0} {
            if {[$self peerHas $bareJid [list {*}$CALL_FEATURES $one]]} { return 1 }
        }
        return 0
    }

    # -- a contact who is a bot (the header) --------------------------------

    # bare JID -> 1|0 as the store has it, read once.
    variable Bots -array {}

    method bot {bareJid} {
        if {[catch {jid norm [jid bare $bareJid]} bare]} { return 0 }
        if {![info exists Bots($bare)]} {
            set v ""
            catch {set v [[$client store] module_get_text [$client account_id] caps_bot [list $bare]]}
            set Bots($bare) [expr {$v eq "1"}]
        }
        return $Bots($bare)
    }

    # Whether $bare may be judged at all: a contact's (or a stranger's)
    # bare JID, not a room's (one we are in, subscribed to or bookmarked),
    # nor a server's or our own.
    method BotJudged {bare} {
        if {[string first @ $bare] < 0} { return 0 }
        if {[jid matches-bare $bare [$client cget -jid]]} { return 0 }
        if {![catch {$client muc IsKnown $bare} known] && $known} { return 0 }
        if {![catch {$client muc Subscribed $bare} sub] && $sub} { return 0 }
        if {![catch {$client bookmarks get} marks]} {
            foreach item $marks {
                if {[dict getdef $item jid ""] eq $bare} { return 0 }
            }
        }
        return 1
    }

    # 1 for a bot, 0 for a person, "" when no identity is a client's.
    proc BotVerdict {identities} {
        set verdict ""
        foreach identity $identities {
            if {[dict getdef $identity category ""] ne "client"} continue
            if {[dict getdef $identity type ""] eq "bot"} { return 1 }
            set verdict 0
        }
        return $verdict
    }

    # presence <Changed> -jid BARE: the identities its devices online
    # resolved to (one each, the client one: discoFor).
    method BotFromPresence {args} {
        set jid [dict getdef $args -jid ""]
        if {$jid eq "" || [catch {jid norm [jid bare $jid]} bare]} return
        if {[string first @ $bare] < 0} return
        set identities {}
        dict for {res entry} [$client presence resources -jid $bare] {
            set info [dict get $entry client]
            if {$info ne ""} { lappend identities $info }
        }
        $self NoteBot $bare [BotVerdict $identities]
    }

    # disco:<Info> -jid J -identities {...}: the host asked J's disco#info
    # (its own node, not a node of it).
    method BotFromDisco {args} {
        if {[dict getdef $args -node ""] ne ""} return
        set jid [dict getdef $args -jid ""]
        if {$jid eq "" || [catch {jid norm [jid bare $jid]} bare]} return
        $self NoteBot $bare [BotVerdict [dict getdef $args -identities {}]]
    }

    method NoteBot {bare verdict} {
        if {$verdict eq "" || $verdict == [$self bot $bare]} return
        if {![$self BotJudged $bare]} return
        set Bots($bare) $verdict
        catch {
            set acct [$client account_id]
            [$client store] commit [list [expr {$verdict
                ? [::tacky::core::storage::op_module_put_text $acct caps_bot [list $bare] 1]
                : [::tacky::core::storage::op_module_delete $acct caps_bot [list $bare]]}]]
        }
        $client bus publish caps:<Bot> -jid $bare
    }

    # software_version -to jid -command cmd ?-onerror ecmd?
    # An entity's software. -command hears {name N version V os O source S}
    # (os "" when the entity keeps it to itself). A full JID whose presence
    # named caps that resolved with a XEP-0232 form (XEP-0092 is deprecated
    # in its favour) is answered from that form, source softwareinfo, os
    # being its os and os_version; anything else is asked XEP-0092 Software
    # Version, source version, and a refusal, or an answer without a query,
    # reaches -onerror as text.
    method software_version {args} {
        set defaults [dict create -to "" -command "" -onerror ""]
        set opts [dict merge $defaults $args]
        dict set opts -onerror [tacky_onerror $client caps software_version \
                [dict get $opts -command] [dict get $opts -onerror]]
        set form [$self SoftwareInfoFor [dict get $opts -to]]
        if {[dict exists $form software]} {
            set os [string trim "[dict getdef $form os ""] [dict getdef $form os_version ""]"]
            set out [dict create name [dict get $form software] \
                version [dict getdef $form software_version ""] os $os source softwareinfo]
            if {[dict get $opts -command] ne ""} {
                tacky::clock after 0 [list {*}[dict get $opts -command] $out]
            }
            return
        }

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
            if {$onerror ne ""} {
                {*}$onerror [stanza_error_text $stanza -cond 1 -or "The entity did not say its version"]
            }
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
        dict set out source version
        if {$callback ne ""} { {*}$callback $out }
    }

    # The XEP-0232 fields the resolved caps of the full JID $to carry (its
    # presence's, as the presence module keeps it), {} for none: a bare JID,
    # no presence, caps not resolved, or a form without them.
    method SoftwareInfoFor {to} {
        if {$to eq "" || ![jid valid $to] || [jid resource $to] eq ""} { return {} }
        if {[catch {$client presence resources -jid [jid bare $to]} resources]} { return {} }
        set want [::jid::PrepResource [jid resource $to]]
        dict for {res entry} $resources {
            if {[::jid::PrepResource $res] ne $want} continue
            set c [dict getdef $entry client {}]
            set out {}
            foreach k {software software_version os os_version} {
                if {[dict exists $c $k]} { dict set out $k [dict get $c $k] }
            }
            return $out
        }
        return {}
    }

    # Whether $from (a version or time query's sender) is our own account
    # or a roster contact who sees our presence (subscription from or
    # both): one we only follow (to) has not been let in, so it learns no
    # more than a stranger, as with receipts and chat states.
    method MayKnowVersion {from} {
        if {$from eq "" || ![jid valid $from]} { return 0 }
        if {[jid matches-bare $from [$client cget -jid]]} { return 1 }
        set bare [jid norm [jid bare $from]]
        if {[catch {$client roster subscription -jid $bare} sub]} { return 0 }
        expr {$sub in {from both}}
    }

    # XEP-0092's audience: the installation setting
    # `software_version_private`, 1 unless set to 0, keeps it all to
    # ourselves (the disco module refuses with service-unavailable, which
    # §2 allows an entity that does not want to say); at 0 it is told to a
    # roster contact and to our own resources, never to a stranger or a
    # room occupant. The OS is never told (§3 leaves it out freely).
    method MayTellVersion {from} {
        if {![string is false -strict [tacky_setting_get $client software_version_private 1]]} {
            return 0
        }
        $self MayKnowVersion $from
    }

    # -- XEP-0202: entity time, the asking side (the disco module answers) --

    # time ?-to jid? -command cmd ?-onerror ecmd?
    # Asks an entity (our server without -to) its XEP-0202 time. -command
    # hears {tzo T utc U offset_ms N}: tzo and utc as the entity said them,
    # trimmed, and offset_ms its clock less ours, ours read at the round
    # trip's midpoint (positive: the entity is ahead). A refusal, an answer
    # without <time/>, or one whose utc or tzo is no XEP-0082 time reaches
    # -onerror as text.
    method time {args} {
        set opts [dict merge [dict create -to "" -command "" -onerror "" -slack 0] $args]
        dict set opts -onerror [tacky_onerror $client caps time \
                [dict get $opts -command] [dict get $opts -onerror]]
        set iqArgs [list -type get -payload [j time -ns urn:xmpp:time] \
            -command [mymethod OnTime [dict get $opts -command] \
                [dict get $opts -onerror] [dict get $opts -slack] [tacky::clock milliseconds]]]
        # Our server is asked by its domain (XEP-0202 §4 example 1): an iq
        # with no `to` is the account's own, which the server hands to the
        # account's sessions, not to its time module (ejabberd mod_time
        # answers the domain alone).
        set to [dict get $opts -to]
        if {$to eq ""} { catch {set to [jid domain [$client cget -jid]]} }
        if {$to ne ""} { lappend iqArgs -to $to }
        $client iq request {*}$iqArgs
    }

    method OnTime {callback onerror slack sent stanza} {
        set received [tacky::clock milliseconds]
        if {[xsearch $stanza -get @type] eq "error"} {
            if {$onerror ne ""} {
                {*}$onerror [stanza_error_text $stanza -cond 1 -or "The entity did not say its time"]
            }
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
            set answer [dict create tzo $tzo utc $utc offset_ms $offset]
            # Half the round trip, up, for who corrects by it: the answer
            # was written anywhere in it (serverclock settle_offset).
            if {$slack} { dict set answer slack_ms [expr {($received - $sent + 1) / 2}] }
            {*}$callback $answer
        }
    }

    # Advertise an additional feature on the entity itself (e.g.
    # namespace+notify for PEP): the disco module's `feature`, held here
    # until the disco module is made.
    method addFeature {feat} {
        if {$feat in $features} return
        lappend features $feat
        set features [lsort $features]
        if {$DiscoUp} { $client disco feature $feat }
    }

    # Stop advertising a feature addFeature added (a data channel an
    # account's proxy rules out, jinglefile.tcl): from the list held here
    # and from the disco module's answer, which makes the ver anew.
    method removeFeature {feat} {
        if {$feat ni $features} return
        set features [lsearch -all -inline -not -exact $features $feat]
        if {$DiscoUp} { $client disco remove feature $feat }
    }

    # Return <c/> element dict for inclusion in outgoing presence
    method cNode {} {
        $self BuildIfNeeded
        return [j c -ns http://jabber.org/protocol/caps \
                    -hash sha-1 \
                    -node $options(-node) \
                    -ver $cachedVer]
    }

    # XEP-0390 §5: the <c xmlns='urn:xmpp:caps'/> for our presence, beside
    # cNode's; "" when caps 2.0 is off.
    method c2Node {} {
        $self BuildIfNeeded
        if {![llength $cachedHashSet]} { return "" }
        return [::tacky::caps2::element $cachedHashSet]
    }

    # What a peer's presence names for its capabilities, {node key}: its
    # caps 2.0 hash when it carries one in a function we take, as node
    # urn:xmpp:caps and key ALGO.BASE64 (so node#key is the Capability
    # Hash Node to ask, §4.3), else its XEP-0115 node and ver; {"" ""} for
    # neither. A sha-1 ver has no full stop, so the two keys never meet in
    # the cache.
    method peerKey {stanza} {
        if {[$self Caps2On]} {
            set set [::tacky::caps2::parse $stanza]
            foreach algo $Caps2Prefer {
                if {![dict exists $set $algo]} continue
                set value [dict get $set $algo]
                if {![regexp {^[A-Za-z0-9+/]{16,172}={0,2}$} $value]} continue
                return [list urn:xmpp:caps $algo.$value]
            }
        }
        set capsNs http://jabber.org/protocol/caps
        list [xsearch $stanza c -ns $capsNs -get @node] [xsearch $stanza c -ns $capsNs -get @ver]
    }

    # Cached identity and features for a verification hash, or {} if
    # unknown; with $fullJid, what that JID answered of itself for a hash
    # we do not do (JidOnly), when the ver is the one it was asked under.
    # With the XEP-0232 form the answer carried, its fields
    # too: software, software_version, os, os_version.
    method discoFor {ver {fullJid ""}} {
        if {$ver eq ""} {
            return {}
        }
        if {$fullJid ne "" && [info exists JidInfo($fullJid)]
                && [dict get $JidInfo($fullJid) ver] eq $ver} {
            set row $JidInfo($fullJid)
        } elseif {[string match jid:* $ver]} {
            return {}
        } else {
            set row [$self Cached $ver]
        }
        if {$row ne ""} {
            set identity [PreferredIdentity [dict get $row identities]]
            set out [dict merge $identity [dict create features [dict get $row features]]]
            if {[dict exists $row software]} { set out [dict merge $out [dict get $row software]] }
            return $out
        }
        return {}
    }

    # The XEP-0232 software information form of a disco#info answer as
    # {software S software_version V os O os_version OV}, each field only
    # when given, its first value trimmed and cut at SoftwareFieldMax
    # characters; {} when the answer has none. Only a form with a hidden
    # FORM_TYPE is read: that is what the caps hash covers (§5.4 3.6), so
    # a verified answer's form is the peer's own word, while one without
    # could be appended to any popular ver's answer.
    typevariable SoftwareFieldMax 256
    proc SoftwareInfoOf {queryNode} {
        foreach x [xsearch $queryNode x -ns jabber:x:data] {
            if {![HasFormType $x]} continue
            if {[GetFormType $x] ne "urn:xmpp:dataforms:softwareinfo"} continue
            set out {}
            foreach var {software software_version os os_version} {
                set v [string trim [xsearch $x field @var $var value -get body]]
                if {$v ne ""} {
                    dict set out $var [string range $v 0 $::tacky_caps::SoftwareFieldMax-1]
                }
            }
            return $out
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

    # The disco module's answer for the entity itself, hashed; its node
    # attribute is node#ver, which the disco module answers as an alias.
    method BuildQueryNode {} {
        set query [$client disco query]
        set ver [$self HashDiscoQuery $query]
        set node "$options(-node)#$ver"
        if {$Alias ne $node} {
            if {$Alias ne ""} { $client disco unalias $Alias }
            dict unset Said $node
            $client disco alias $node
            set Alias $node
        }
        set hashes {}
        if {[$self Caps2On]} {
            if {[catch {::tacky::caps2::hashset $query $options(-caps2-algos)} hashes]} {
                jlog debug "caps: no caps 2.0 hash of our own answer: $hashes"
                set hashes {}
            }
        }
        set nodes2 [lmap {a v} $hashes { ::tacky::caps2::node $a $v }]
        if {$nodes2 ne $Aliases2} {
            foreach a $Aliases2 { catch {$client disco unalias $a} }
            foreach a $nodes2 { $client disco alias $a }
            set Aliases2 $nodes2
        }
        dict set query attrs node $node
        set cachedQueryNode $query
        set cachedVer $ver
        set cachedHashSet $hashes
        return $cachedQueryNode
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
            list [dict getdef $attrs category ""] \
                 [dict getdef $attrs type ""] \
                 $lang \
                 [dict getdef $attrs name ""]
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
                string compare [::tacky_caps::GetFormType $a] [::tacky_caps::GetFormType $b]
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
                lappend parts [dict getdef $attrs $key ""]
            }
            lassign $parts category type_ lang1 lang2 name
            set lang [if {$lang1 ne ""} {string cat $lang1} else {string cat $lang2}]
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
            # §5.4 needs a var to hash; a bare <feature/> has none, and
            # VerificationString would throw on it.
            if {$var eq ""} { return "a feature with no var" }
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
                if {[xsearch $field -get @var] eq ""} { return "a form field with no var" }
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
        ::base64::encode [::tacky::xmpp::sha1 [encoding convertto utf-8 [VerificationString $queryNode]]]
    }

    # The last caps ver each full JID named this session ({} at the end of
    # a stream), at most MaxLastVers of them, then started again.
    variable LastVers {}
    typevariable MaxLastVers 4096

    method OnPresence {stanza} {
        set from [xsearch $stanza -get @from]
        if {[array size JidInfo] && [xsearch $stanza -get @type] in {unavailable error}} {
            if {[jid valid $from] && [jid resource $from] eq ""} {
                set bare [jid norm $from]
                foreach k [array names JidInfo] {
                    if {[jid norm [jid bare $k]] eq $bare} { unset JidInfo($k) }
                }
            } else {
                unset -nocomplain JidInfo([JidKey $from])
            }
        }
        lassign [$self peerKey $stanza] node ver
        # A ver of "jid:..." is no hash (base64 has no ':') but the key
        # JidOnly's queries go under: taken, a peer would hold another's
        # query until it timed out.
        if {[string match jid:* $ver]} return
        # A room occupant's new ver is the occupant's, not the room's: the
        # bare JID is the room, whose answer stays (the TG5B review of
        # 1.2.14, L6).
        if {![llength [xsearch $stanza x -ns http://jabber.org/protocol/muc#user]]} {
            $self NoteVer $from $ver
        }
        if {$node ne "urn:xmpp:caps"} {
            set cNodes [xsearch $stanza c -ns http://jabber.org/protocol/caps]
            if {[llength $cNodes] == 0} return
            # Only a SHA-1 ver can be checked against the answer (the legacy
            # form has no @hash): another hash is the full JID's to answer
            # for itself (JidOnly).
            if {[xsearch [lindex $cNodes 0] -get @hash] ne "sha-1"} {
                $self JidOnly $stanza $from $ver
                return
            }
        }

        if {$ver eq "" || $from eq ""} return

        # Nothing is cached until the first reply lands, so without this a
        # rosterful of contacts running one client asks each of them.
        if {[info exists Resolving($ver)] || [dict exists $Wanted $ver]} {
            $self NoteOther $ver $node $from
            return
        }

        # Check cache
        if {[$self Cached $ver] ne ""} return

        # What we advertise ourselves (our own presence comes back to us, and
        # so may every contact's on the same version) is known: asked of us
        # on a new store, the answer was 5 kB up the stream of a device that
        # is just signing in.
        if {[$self TakeOwn $ver $from]} return

        # A room occupant is only someone to fall back on (the header).
        if {[llength [xsearch $stanza x -ns http://jabber.org/protocol/muc#user]]} {
            $self NoteOther $ver $node $from
            return
        }

        if {[dict exists $Strangers $ver]} { $self NoteOther $ver $node $from }
        $self Enqueue $ver $node $from
    }

    # XEP-0115 §5.4 step 2: a <c/> whose hash we do not do (the legacy
    # form with no @hash, sha-256, ...) cannot be checked, so its ver names
    # nothing we could cache for others; the full JID is asked its own
    # disco#info instead, with no node, and the answer is kept for that JID
    # for the session (JidInfo, discoFor's second argument): what it says
    # it does, on its own word, as any disco#info answer is. Asked again
    # when it names another ver; dropped when it goes unavailable or the
    # session ends. A room occupant is not asked (the header), nor anyone
    # but a contact, our own account or a room we know (IsWanted): a
    # stranger's presence costs no query here.
    variable JidInfo -array {}
    typevariable MaxJidInfo 1024

    method JidOnly {stanza from ver} {
        if {$from eq "" || $ver eq ""} return
        if {[xsearch $stanza -get @type] in {unavailable error}} return
        if {[llength [xsearch $stanza x -ns http://jabber.org/protocol/muc#user]]} return
        set k [JidKey $from]
        if {[info exists JidInfo($k)] && [dict get $JidInfo($k) ver] eq $ver} return
        if {![$self IsWanted $from]} return
        set key jid:$from
        # Another ver has tries of its own.
        if {[dict exists $Slow $key] && [dict get $Slow $key named] ne $ver} { $self ForgetSlow $key }
        if {[info exists Resolving($key)] || [dict exists $Wanted $key]} {
            # The answer comes after this presence, so it is this ver's.
            set JidAsked($from) $ver
            return
        }
        unset -nocomplain JidInfo($k)
        if {[array size JidInfo] >= $MaxJidInfo} return
        # The ver the answer is to be kept under, read back by TakeJidInfo.
        set JidAsked($from) $ver
        $self Enqueue $key "" $from
    }

    # The ver each full JID was last asked for (JidOnly).
    variable JidAsked -array {}

    # A full JID as presencemod keys it: the bare JID normalised.
    proc JidKey {full} {
        if {![jid valid $full]} { return $full }
        set bare [jid norm [jid bare $full]]
        set res [jid resource $full]
        if {$res eq ""} {string cat $bare} else {string cat "$bare/$res"}
    }

    method TakeJidInfo {from stanza} {
        if {![info exists JidAsked($from)]} { return 0 }
        set ver $JidAsked($from)
        unset JidAsked($from)
        if {[xsearch $stanza -get @type] ne "result"} { return 0 }
        set queryNode [lindex [xsearch $stanza query -ns http://jabber.org/protocol/disco#info] 0]
        if {$queryNode eq ""} { return 0 }
        set JidInfo([JidKey $from]) [dict create ver $ver \
            identities [lmap identityNode [xsearch $queryNode identity] {
                dict create name [xsearch $identityNode -get @name] \
                    category [xsearch $identityNode -get @category] \
                    type [xsearch $identityNode -get @type]
            }] \
            features [lsort [xsearch $queryNode feature -gather @var]]]
        $client bus publish <CapsResolved> -jid $from
        return 1
    }

    # $from now names $ver: a ver other than the one it named before is
    # new capabilities, so what its bare JID answered disco is asked again
    # (disco Forget). A presence with no caps says nothing either way.
    method NoteVer {from ver} {
        if {$from eq "" || $ver eq ""} return
        if {[dict exists $LastVers $from]} {
            if {[dict get $LastVers $from] eq $ver} return
            catch {$client disco Forget [jid bare $from]}
        } elseif {[dict size $LastVers] >= $MaxLastVers} {
            set LastVers {}
        }
        dict set LastVers $from $ver
    }

    # $from named $ver, which is being asked of someone else or waits:
    # kept to ask next should that one not answer, wanted senders first.
    method NoteOther {ver node from} {
        set others [expr {[info exists Others($ver)] ? $Others($ver) : {}}]
        if {[info exists Resolving($ver)] && $Resolving($ver) eq $from} return
        foreach o $others { if {[lindex $o 1] eq $from} return }
        if {[llength $others] >= $MaxOthers} return
        # A ver no one is asked yet holds only fallbacks (an occupant's):
        # those vers are bounded too.
        if {[llength $others] == 0 && ![info exists Resolving($ver)]
                && ![dict exists $Wanted $ver] && ![dict exists $Strangers $ver]
                && [$self FallbackOnlyVers] >= $MaxFallbackVers} return
        if {[$self IsWanted $from]} {
            set others [linsert $others 0 [list $node $from]]
        } else {
            lappend others [list $node $from]
        }
        set Others($ver) $others
    }

    # How many vers in Others have no query in flight or queued.
    method FallbackOnlyVers {} {
        set n 0
        foreach v [array names Others] {
            if {![info exists Resolving($v)] && ![dict exists $Wanted $v]
                    && ![dict exists $Strangers $v]} {
                incr n
            }
        }
        return $n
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
        # A presence's question goes before the retry that waited.
        dict unset Again $ver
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
            } elseif {[dict size $Again]} {
                $self Retry [lindex [dict keys $Again] 0]
                continue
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
        # What the presence named: the ver itself but for a JidOnly key.
        set named $ver
        if {[string match jid:* $ver]} {
            set named [if {[info exists JidAsked($from)]} {string cat $JidAsked($from)}]
            set payload [j query -ns http://jabber.org/protocol/disco#info]
        } else {
            set payload [j query -ns http://jabber.org/protocol/disco#info \
                -node "$node#$ver"]
        }
        $client iq request \
            -to $from \
            -timeout $options(-query-timeout) \
            -payload $payload \
            -command [mymethod OnDiscoInfoResult $ver $from $node $named] \
            -late [mymethod OnLateAnswer $ver $from $named]
    }

    # An answer, an error or the iq module's timeout: each frees the slot
    # and the next queued ver is asked.
    method OnDiscoInfoResult {expectedVer from node named stanza} {
        unset -nocomplain Resolving($expectedVer)
        if {[string match jid:* $expectedVer] && [info exists JidAsked($from)]} {
            set named $JidAsked($from)
        }
        set stored 0
        try {
            set stored [$self TakeDiscoInfo $expectedVer $from $stanza]
        } finally {
            if {$stored} {
                $self Settled $expectedVer $from
            } elseif {[xsearch $stanza error -get @type] eq "wait"} {
                $self AskLater $expectedVer $from $node $named
            }
            set others [expr {[info exists Others($expectedVer)] ? $Others($expectedVer) : {}}]
            unset -nocomplain Others($expectedVer)
            if {$stored} {
                # The others named the same ver: theirs is resolved too.
                foreach o $others {
                    $client bus publish <CapsResolved> -jid [lindex $o 1]
                }
            } elseif {[llength $others] && ![info exists Known($expectedVer)]} {
                # No answer that hashes to it: the next who named it is asked.
                set rest [lassign $others next]
                if {[llength $rest]} { set Others($expectedVer) $rest }
                $self Ask $expectedVer $next
            }
            $self Pump
        }
    }

    # An answer to a query that had timed out: taken as one in time is, its
    # hash checked. For a JidOnly query only while the device still names
    # what it was asked for.
    method OnLateAnswer {expectedVer from named stanza} {
        if {[string match jid:* $expectedVer]} {
            if {[xsearch $stanza -get @type] ne "result" || ![$self Names $from $named]} return
            set JidAsked($from) $named
        } elseif {[info exists Known($expectedVer)]} return
        if {[$self TakeDiscoInfo $expectedVer $from $stanza]} {
            dict unset Wanted $expectedVer
            dict unset Strangers $expectedVer
            unset -nocomplain Others($expectedVer)
            $self Settled $expectedVer $from 1
        }
    }

    # Whether $from is online naming $ver now.
    method Names {from ver} {
        expr {$ver ne "" && ![catch {$client presence capsVer $from} now] && $now eq $ver}
    }

    # A ver was resolved by $from: it is not asked again (a retry still in
    # flight may time out yet, AskLater finds the tries used up), and when
    # that was late ($late, or it had to wait) every other device naming it
    # is resolved too; OnDiscoInfoResult tells the ones waiting otherwise.
    method Settled {ver from {late 0}} {
        if {[dict exists $Slow $ver]} {
            set late 1
            tacky::clock after cancel [dict get $Slow $ver timer]
            dict set Slow $ver timer ""
            dict set Slow $ver tries [llength $RETRY_PAUSES]
            dict unset Again $ver
        }
        if {!$late} return
        dict for {jid named} $LastVers {
            if {$named eq $ver && $jid ne $from} {
                $client bus publish <CapsResolved> -jid $jid
            }
        }
    }

    # $from did not answer for $ver in time: asked again later, when it is
    # a contact's or our own device online (Slow).
    method AskLater {ver from node named} {
        if {[info exists Known($ver)]} return
        # A JidOnly query's answer never enters Known.
        set k [JidKey $from]
        if {[string match jid:* $ver] && [info exists JidInfo($k)]
                && [dict get $JidInfo($k) ver] eq $named} return
        if {![dict exists $Slow $ver]} {
            if {![$self IsWanted $from] || ![$self Names $from $named]} return
            if {[dict size $Slow] >= $MaxSlow} {
                dict for {v entry} $Slow {
                    if {[dict get $entry tries] >= [llength $RETRY_PAUSES] && ![$self Asking $v]} {
                        $self ForgetSlow $v
                        break
                    }
                }
                if {[dict size $Slow] >= $MaxSlow} return
            }
            dict set Slow $ver [dict create tries 0 node $node from $from named $named timer ""]
        }
        $self ArmSlow $ver
    }

    # Whether a query for $ver is in flight or queued.
    method Asking {ver} {
        expr {[info exists Resolving($ver)] || [dict exists $Wanted $ver]
            || [dict exists $Strangers $ver] || [dict exists $Again $ver]}
    }

    # Whether the features of $full, a device online, are unknown and still
    # being asked for: its query is out, queued, or due again (Slow). 0 once
    # they are known, once it was given up, and for one that names no caps.
    method StillAsked {full} {
        set key [JidKey $full]
        if {[catch {$client presence capsVer $key} ver] || $ver eq "" || [$self discoFor $ver $key] ne ""} {
            return 0
        }
        set vers [list $ver]
        # A JidOnly query goes under the JID as its presence wrote it.
        foreach v [concat [array names Resolving jid:*] [dict keys $Wanted jid:*] \
                [dict keys $Strangers jid:*] [dict keys $Slow jid:*]] {
            if {[JidKey [string range $v 4 end]] eq $key} { lappend vers $v }
        }
        foreach v $vers {
            if {[$self Asking $v] || ([dict exists $Slow $v] && [dict get $Slow $v timer] ne "")} { return 1 }
        }
        return 0
    }

    method ArmSlow {ver} {
        dict with Slow $ver {
            if {$timer ne "" || $tries >= [llength $RETRY_PAUSES]} return
            set timer [tacky::clock after [lindex $RETRY_PAUSES $tries] [mymethod AskAgain $ver]]
        }
    }

    method ForgetSlow {{ver ""}} {
        foreach v [if {$ver eq ""} {dict keys $Slow} else {list $ver}] {
            if {![dict exists $Slow $v]} continue
            tacky::clock after cancel [dict get $Slow $v timer]
            dict unset Slow $v
            dict unset Again $v
        }
    }

    method AskAgain {ver} {
        if {![dict exists $Slow $ver]} return
        dict set Slow $ver timer ""
        # Asked or queued already, for another presence: looked at again
        # after the same pause.
        if {[$self Asking $ver]} {
            $self ArmSlow $ver
            return
        }
        dict set Again $ver 1
        $self Pump
    }

    # Ask for $ver of Again now, of the device it waited for or another
    # that names it; nothing when none does any more.
    method Retry {ver} {
        dict unset Again $ver
        if {![dict exists $Slow $ver] || [info exists Known($ver)]} return
        set entry [dict get $Slow $ver]
        set named [dict get $entry named]
        set from [dict get $entry from]
        if {![$self Names $from $named]} {
            # That device is gone or names another: one that names it still.
            set from ""
            if {$named eq $ver} {
                dict for {jid v} $LastVers {
                    if {$v eq $ver && [$self IsWanted $jid] && [$self Names $jid $ver]} {
                        set from $jid
                        break
                    }
                }
            }
            if {$from eq ""} {
                $self ForgetSlow $ver
                return
            }
            dict set Slow $ver from $from
        }
        if {[string match jid:* $ver]} { set JidAsked($from) $named }
        dict set Slow $ver tries [expr {[dict get $entry tries] + 1}]
        $self Ask $ver [list [dict get $entry node] $from]
    }

    # 1 when the answer was the ver's and is stored, else 0.
    method TakeDiscoInfo {expectedVer from stanza} {
        if {[string match jid:* $expectedVer]} { return [$self TakeJidInfo $from $stanza] }
        set type_ [xsearch $stanza -get @type]
        if {$type_ eq "error"} { return 0 }

        set queryNode [lindex [xsearch $stanza query] 0]
        if {$queryNode eq ""} { return 0 }

        if {[string first . $expectedVer] > 0} {
            # XEP-0390 §4.4: the answer hashes to the ALGO.BASE64 asked
            # (caps2 input refuses what §4.1 1-3 refuse; its separators
            # cannot occur in XML, so no delimiter check is needed).
            set dot [string first . $expectedVer]
            set algo [string range $expectedVer 0 $dot-1]
            set value [string range $expectedVer $dot+1 end]
            if {![::tacky::caps2::verify $queryNode $algo $value]} {
                jlog debug "Caps 2.0 hash mismatch from $from for $expectedVer; not cached"
                return 0
            }
        } else {
            set why [Malformed $queryNode]
            if {$why ne ""} {
                jlog debug "Caps answer from $from for $expectedVer has $why; not cached"
                return 0
            }

            # Validate: recompute hash and compare
            set computedVer [HashDiscoQuery $queryNode]
            if {$computedVer ne $expectedVer} {
                jlog debug "Caps hash mismatch from $from: expected $expectedVer got $computedVer"
                return 0
            }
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

        set row [dict create node $node \
            identities $theirIdentities features $featuresStr \
            stored [tacky::clock milliseconds]]
        set software [SoftwareInfoOf $queryNode]
        if {[dict size $software]} { dict set row software $software }
        $self Store $expectedVer $row

        $client bus publish <CapsResolved> -jid $from
        return 1
    }

    # $ver kept as our own answer, when it is the hash of it.
    method TakeOwn {ver from} {
        $self BuildIfNeeded
        if {$ver ne $cachedVer && $ver ni [lmap {algo value} $cachedHashSet { string cat $algo.$value }]} { return 0 }
        return [$self TakeDiscoInfo $ver $from [j iq -type result { j #as-is $cachedQueryNode }]]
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
            lappend ops [::tacky::core::storage::op_module_delete [$client account_id] caps $old]
        }
        lappend ops [::tacky::core::storage::op_module_put_text \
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
