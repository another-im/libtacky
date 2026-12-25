
if 0 {
    MAM (XEP-0313) query engine.

    Sends MAM IQ queries, collects streamed <result> messages by queryid,
    processes the <fin> IQ response, and calls back with parsed results.

    Usage:
        set qid [$client mam query -with juliet@capulet.li -before {} -max 50 \
                      -command [list mycallback]]
        $client mam query -with juliet@capulet.li -start 2020-01-01T00:00:00Z \
                   -fulltext "hello" -max 50 -command [list mycallback]
        $client mam query -to room@muc.example.com -ids {id1 id2} -max 2 \
                   -command [list mycallback]
            (-ids, since 1.2.0: the XEP-0313 `ids` field, the archive's
            messages of those ids alone; after 1.2.25 sent only to an
            archive whose disco#info lists urn:xmpp:mam:2#extended, else
            the query fails feature-not-implemented)
        $client mam cancel $qid

    The callback receives a dict:
        messages  - list of raw <result> node dicts (as returned by xsearch)
        complete  - 1 if archive start/end reached
        first     - RSM first stanza-id
        last      - RSM last stanza-id
                    (the edge the query pages on from, `last`, or `first`
                    under -before, is an id further inside the page, and a
                    full page is not `complete`, where the archive stamps no
                    finer than the millisecond: PageEdge, since 1.5.0;
                    not in a host's own `mam query`)
        count     - RSM <count/>, the archive's size for the query ("" when
                    the archive gave none; since 1.2.1)

    For MUC archives, pass -to $roomJid (no -with).
    For DM archives on user's server, omit -to (or pass -with $contactJid).

    XEP-0441 Message Archive Management Preferences, version 0.2.0
    (2020-08-25), since 1.1.9 (a skeleton in 1.1.6): `mam prefs` asks the
    account's archive for its rules and `mam set_prefs` replaces them, both
    answering the MamPrefs the archive holds; the pure procs below build and
    read the <prefs/> they exchange.
        mamprefs::query                -> the empty <prefs xmlns='urn:xmpp:mam:2'/>
                                          of a get
        mamprefs::node default always never
                                       -> <prefs default=..> with <always/> and
                                          <never/> listing bare JIDs (a set, or a
                                          result); default always, never or roster
        mamprefs::parse node           -> {default D always {J ..} never {J ..}},
                                          "" when node is no <prefs/> or its
                                          default is none of the three
}

namespace eval mamprefs {
    variable NS urn:xmpp:mam:2
    variable DEFAULTS {always never roster}
}

proc mamprefs::query {} {
    variable NS
    j prefs -ns $NS
}

proc mamprefs::node {default always never} {
    variable NS
    variable DEFAULTS
    if {$default ni $DEFAULTS} {
        error "MAM default must be always, never or roster: $default"
    }
    set prefs [j prefs -ns $NS -default $default]
    foreach tag {always never} jids [list $always $never] {
        set list [j $tag -ns $NS]
        foreach jid $jids {
            dict lappend list children [j jid -ns $NS -body $jid]
        }
        dict lappend prefs children $list
    }
    return $prefs
}

proc mamprefs::parse {node} {
    variable NS
    variable DEFAULTS
    if {[dict get $node tag] ne "prefs" || [dict get $node ns] ne $NS} { return "" }
    set default [dict getdef [dict get $node attrs] default ""]
    if {$default ni $DEFAULTS} { return "" }
    set out [dict create default $default always {} never {}]
    foreach child [dict getdef $node children {}] {
        set tag [dict get $child tag]
        if {$tag ni {always never} || [dict get $child ns] ne $NS} continue
        foreach j [dict getdef $child children {}] {
            if {[dict get $j tag] ne "jid" || [dict get $j ns] ne $NS} continue
            set jid [string trim [dict get $j body]]
            if {$jid ne ""} { dict lappend out $tag $jid }
        }
    }
    return $out
}

tacky::type tacky_mam {
    option -client -readonly yes

    variable client
    variable Results     ;# array: Results($queryId) = list of <result> node dicts
    variable Callbacks   ;# array: Callbacks($queryId) = command prefix
    variable Archives    ;# array: Archives($queryId) = bare archive JID ("" = own archive)
    # Limits($queryId): the most <result/>s a query's page takes, its -max
    # plus RESULT_MARGIN (DEFAULT_RESULT_CAP without one): an archive that
    # streams more for a query id it knows is not buffered without bound
    # until the <fin/> (or the IQ timeout); the rest are dropped.
    variable Limits -array {}
    typevariable RESULT_MARGIN 10
    typevariable DEFAULT_RESULT_CAP 1000
    # Paged($queryId): {direction max} of a query whose page's edge is a
    # cursor to go on from (PageEdge); Coarse($archive) 1 once the archive's
    # pages were seen stamped no finer than the millisecond.
    variable Paged -array {}
    variable Coarse -array {}
    # A page whose edge is one run of messages RUN_US apart at most over
    # half of it is asked again twice as long, up to WIDEST messages.
    typevariable RUN_US 2000
    typevariable WIDEST 4000
    # Two messages this far apart are in one order by any archive's account.
    typevariable EDGE_US 1000000
    variable FieldCache  ;# array: FieldCache($target) = fulltext field name or ""

    # The resource is persisted (account.tcl `resource`), so a later run or a
    # second tacky answers to the same full JID and receives whatever the
    # archives queued for it. A bare counter restarts at 1 each run, so the
    # Nth query of two sessions names different archives under one id, and a
    # room's page arrives against another room's query, where it is refused
    # and lost. Minted once, not per session: a resumed query is answered
    # with the id we already sent.
    variable idTag ""
    variable idCounter 0

    typevariable KnownFulltextFields [list withtext {{urn:xmpp:fulltext:0}fulltext}]

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        array set Results {}
        array set Callbacks {}
        array set Archives {}
        array set FieldCache {}
        binary scan [tacky::omemo::random 8] H* idTag
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        # An interruption the session retries by itself (LIVENESS.md §4) is
        # a disconnect as far as the cache goes: the next stream may be a
        # fresh bind to a server that answers the form differently.
        $client bus subscribe $self <Interrupted> [mymethod OnDisconnect]
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    # Only the field cache is session state. A query has to outlive the drop:
    # iq keeps its handler and re-arms the timer on connect, so either
    # resumption replays it or the timeout answers it - and OnFin bails on a
    # missing Callbacks entry, so dropping one here loses both.
    method OnDisconnect {args} {
        array unset FieldCache
    }

    # =================================================================
    # Public API
    # =================================================================

    # query ?-with jid? ?-to jid? ?-start ts? ?-end ts? ?-fulltext str?
    #        ?-before sid? ?-after sid? ?-max n? -command cmd
    # Returns queryId (use as cancellation token)
    # -start/-end are XEP-0082 timestamps (e.g. 2020-01-01T00:00:00Z)
    method query {args} {
        set defaults [dict create -with "" -to "" -start "" -end "" -fulltext "" \
                  -after "" -max "" -field-var "" -ids {} -command ""]
        set opts [dict merge $defaults $args]

        set queryId mam-$idTag-[incr idCounter]

        # Track -before presence (special: empty string = "before end")
        dict set opts -has-before [dict exists $opts -before]
        if {![dict exists $opts -before]} {
            dict set opts -before ""
        }

        set Results($queryId) {}
        set maxAsked [dict get $opts -max]
        set Limits($queryId) [expr {[::tacky::xmpp::isint $maxAsked] && $maxAsked >= 0
            ? $maxAsked + $RESULT_MARGIN : $DEFAULT_RESULT_CAP}]
        set Callbacks($queryId) [dict get $opts -command]
        # A search's cursor is the host's, and named ids are no page. Nor
        # is a page the host asked for itself (`mam query`, which alone
        # names its -acc) moved: it pages on from the archive's own first
        # and last, and would read each page's last message again.
        if {[dict get $opts -fulltext] eq "" && ![llength [dict get $opts -ids]]
                && ![dict exists $opts -acc]} {
            set Paged($queryId) [list \
                [expr {[dict get $opts -has-before] ? "older" : "newer"}] $maxAsked $opts]
        }
        set archiveTo [dict get $opts -to]
        set Archives($queryId) [if {$archiveTo ne ""} {jid norm [jid bare $archiveTo]}]

        set ftVal [dict get $opts -fulltext]
        set cacheKey [dict get $opts -to]
        set fieldVar [dict get $opts -field-var]

        if {$fieldVar ne ""} {
            # Explicit field var — skip discovery
            $self SendQuery $queryId $opts
        } elseif {$ftVal ne "" && ![info exists FieldCache($cacheKey)]} {
            # Discover fulltext field before sending query
            $self RequestFields $cacheKey \
                [mymethod OnFieldsThenQuery $queryId $opts] ""
        } else {
            $self SendQuery $queryId $opts
        }

        return $queryId
    }

    # discover_fields ?-to jid?
    # Eagerly discover fulltext field name for a target.
    # No-op if already cached. A tokened call hears -command with "" once
    # the fields are known (at once when they were).
    method discover_fields {args} {
        set defaults [dict create -to "" -command ""]
        set opts [dict merge $defaults $args]
        set toJid [dict get $opts -to]
        set callback [dict get $opts -command]

        if {[info exists FieldCache($toJid)]} {
            if {$callback ne ""} { {*}$callback "" }
            return
        }

        $self RequestFields $toJid [mymethod OnDiscoverFields $toJid $callback] ""
    }

    # fulltextVar ?target?
    # Returns cached fulltext field name for target, or "" if not cached.
    method fulltextVar {{target ""}} {
        if {[info exists FieldCache($target)]} {
            return $FieldCache($target)
        }
        return ""
    }

    # fulltext_supported -chat $jid -command cb ?-onerror ecb?
    # Whether this chat's archive advertises a fulltext field, discovering
    # and caching it first when unknown. Routes like queryChat: a room asks
    # its own archive, a DM the user's. Callback receives a boolean; a
    # refused form request reaches -onerror (the server's text, else its
    # condition) and is not cached.
    method fulltext_supported {args} {
        set defaults [dict create -chat "" -command "" -onerror ""]
        set opts [dict merge $defaults $args]
        dict set opts -onerror [tacky_onerror $client mam fulltext_supported \
                [dict get $opts -command] [dict get $opts -onerror]]
        set callback [dict get $opts -command]
        if {![regexp {(.*)\?join$} [dict get $opts -chat] -> target]} {
            set target ""
        }

        if {[info exists FieldCache($target)]} {
            {*}$callback [expr {$FieldCache($target) ne ""}]
            return
        }

        $self RequestFields $target \
            [mymethod OnSupportedFields $target $callback] \
            [dict get $opts -onerror]
    }

    method OnSupportedFields {target callback fields} {
        $self CacheFields $target $fields [list apply {{self target callback} {
            {*}$callback [expr {[$self fulltextVar $target] ne ""}]
        }} $self $target $callback]
    }

    # queryChat $chatJid ?extra-args...?
    # Convenience: routes to MUC or DM based on ?join suffix
    method queryChat {chatJid args} {
        if {[regexp {(.*)\?join$} $chatJid -> mucjid]} {
            $self query -to $mucjid {*}$args
        } else {
            $self query -with $chatJid {*}$args
        }
    }

    # The cursor a page is followed from, and whether the page was the
    # archive's last. An archive that stamps its messages no finer than the
    # millisecond may put those of one stamp in any order: Openfire
    # (monitoring plugin 2.8.0) answers `id > cursor ORDER BY time LIMIT n`,
    # so of a burst within one millisecond a page can end on the later id
    # and leave out an earlier one, which "after the last" then never
    # brings, nor its `complete`, which counts the ids after the last (a
    # room's message lost, 2026-12-24). Its page is followed from further
    # inside, so the next one brings the edge again, known rows but for
    # what was left out: from the nearest message EDGE_US from the edge in
    # the half towards it, else (a burst) from the middle, else from the
    # nearest of another stamp or the middle. Every message of a page is
    # past the cursor it was asked with, so each page goes on past the one
    # before, wherever inside it is left. A full page that says complete is
    # followed once more. Where one run of a millisecond or two reaches
    # further in than half the page (a stalled server stamped 60 and more
    # alike), nothing inside it is a safe place: "" here, and the page is
    # asked again twice as long (Widen). The messages of one stamp are put in the order of
    # their ids where those are numbers.
    # Any other archive's page is as it came. {first last complete messages}.
    method PageEdge {queryId archive messages first last complete} {
        set asItCame [list $first $last $complete $messages]
        if {![info exists Paged($queryId)]} { return $asItCame }
        lassign $Paged($queryId) dir max opts
        if {$dir eq "older"} { set edge $first } else { set edge $last }
        set n [llength $messages]
        if {$n < 2 || $edge eq ""} { return $asItCame }
        set ids {}
        set stamps {}
        set milli 0
        foreach m $messages {
            set raw [xsearch $m forwarded -ns urn:xmpp:forward:0 \
                delay -ns urn:xmpp:delay -get @stamp]
            # A whole second may be one with its zeros left out.
            if {![regexp {T[0-9:]+(?:[.]([0-9]{1,3}))?(?:Z|[-+][0-9:]+)$} $raw -> fraction]} {
                return $asItCame
            }
            if {$fraction ne ""} { set milli 1 }
            lappend ids [xsearch $m -get @id]
            lappend stamps [ParseTimestamp $raw]
        }
        if {!$milli || "" in $stamps} { return $asItCame }
        set Coarse($archive) 1
        set numbers [expr {![llength [lsearch -all -not -regexp $ids {^[0-9]{1,19}$}]]}]
        if {$numbers} {
            set rows [lsort -integer -index 0 [lsort -dictionary -index 1 \
                [lmap m $messages id $ids us $stamps { list $us $id $m }]]]
            set stamps [lmap r $rows { lindex $r 0 }]
            set ids [lmap r $rows { lindex $r 1 }]
            set messages [lmap r $rows { lindex $r 2 }]
        }
        if {$dir eq "newer"} {
            set ids [lreverse $ids]
            set stamps [lreverse $stamps]
        }
        if {[::tacky::xmpp::isint $max] && $max > 1 && $n >= $max && $n < $WIDEST
                && abs([lindex $stamps [expr {$n / 2}]] - [lindex $stamps 0]) <= $RUN_US} {
            return ""
        }
        set at [overlap $stamps [expr {$n / 2}] $EDGE_US]
        if {[lindex $ids $at] eq ""} { return $asItCame }
        set edge [lindex $ids $at]
        # Of numbered ones the outermost on that stretch: one numbered
        # before its stamp's neighbours says others may be too.
        if {$numbers} {
            set edge [lindex [lsort -dictionary [expr {$dir eq "older" ? "-decreasing" : "-increasing"}] \
                [lrange $ids 0 $at]] 0]
        }
        if {$complete && [::tacky::xmpp::isint $max] && $n >= $max} { set complete 0 }
        if {$dir eq "older"} { set first $edge } else { set last $edge }
        list $first $last $complete $messages
    }

    # Ask the page of $queryId again, twice as long (PageEdge); its caller
    # hears the longer one's answer alone.
    method Widen {queryId callback archive} {
        lassign $Paged($queryId) dir max opts
        set max [expr {$max * 2}]
        dict set opts -max $max
        set Paged($queryId) [list $dir $max $opts]
        set Results($queryId) {}
        set Callbacks($queryId) $callback
        set Archives($queryId) $archive
        set Limits($queryId) [expr {$max + $RESULT_MARGIN}]
        $self SendQuery $queryId $opts
    }

    # How far inside a run of messages, STAMPS from its edge inwards, to go
    # on from (PageEdge): the index, 0 for the edge itself.
    proc overlap {stamps half apart} {
        set t [lindex $stamps 0]
        for {set i 1} {$i <= $half} {incr i} {
            if {abs([lindex $stamps $i] - $t) >= $apart} { return $i }
        }
        for {set i $half} {$i < [llength $stamps]} {incr i} {
            if {$i > 0 && [lindex $stamps $i] != $t} { return $i }
        }
        return $half
    }

    # The same for a cursor read off the store: rows, a flat {id stamp ...}
    # from the edge inwards, of $archive ("" ours); the id to ask with.
    method EdgeOf {archive rows} {
        set at 0
        if {[info exists Coarse([if {$archive ne ""} {jid norm [jid bare $archive]}])]} {
            set at [overlap [lmap {id ts} $rows { expr {$ts / 1000 * 1000} }] \
                [expr {[llength $rows] / 2 - 1}] $EDGE_US]
        }
        lindex $rows [expr {2 * $at}]
    }

    method cancel {queryId} {
        unset -nocomplain Paged($queryId)
        unset -nocomplain Results($queryId)
        unset -nocomplain Callbacks($queryId)
        unset -nocomplain Archives($queryId)
        unset -nocomplain Limits($queryId)
    }

    # =================================================================
    # Private: Field Discovery & Query Sending
    # =================================================================

    method SendQuery {queryId opts} {
        if {![info exists Callbacks($queryId)]} return

        set withJid  [dict get $opts -with]
        set startVal [dict get $opts -start]
        set endVal   [dict get $opts -end]
        set ftVal    [dict get $opts -fulltext]
        set hasBefore [dict get $opts -has-before]
        set beforeVal [dict get $opts -before]
        set afterVal [dict get $opts -after]
        set maxVal   [dict get $opts -max]
        set idsVal   [dict get $opts -ids]

        # Resolve fulltext field name
        set cacheKey [dict get $opts -to]
        set fieldVar [dict get $opts -field-var]
        if {$fieldVar ne ""} {
            set ftVar $fieldVar
        } elseif {[info exists FieldCache($cacheKey)]} {
            set ftVar $FieldCache($cacheKey)
        } else {
            set ftVar [lindex $KnownFulltextFields 0]
        }

        # A search the archive can't run must not degrade into an unfiltered
        # one: dropping the term here would return the tail of the archive as
        # if every message matched.
        if {$ftVal ne "" && $ftVar eq ""} {
            $self FailQuery $queryId fulltext-unsupported
            return
        }

        # XEP-0313 §4.1: the `ids` field is the extended query's, which an
        # archive that takes it advertises as urn:xmpp:mam:2#extended. One
        # that does not would refuse the form (ejabberd's bad-request for a
        # field it does not know) or ignore it and answer its tail, so the
        # archive's disco#info is asked first (once a stream, disco ask)
        # and a query by id to one without the feature fails at once,
        # feature-not-implemented.
        if {[llength $idsVal] && ![dict exists $opts -extended]} {
            set to [if {$cacheKey eq ""} {jid bare [$client cget -jid]} else {string cat $cacheKey}]
            ::tacky::disco::ask $client $to [mymethod OnExtendedDisco $queryId $opts]
            return
        }

        set payload [j query -queryid $queryId -ns urn:xmpp:mam:2 {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE -type hidden {
                    j value -body urn:xmpp:mam:2
                }
                if {$withJid ne ""} {
                    j field -var with {
                        j value -body $withJid
                    }
                }
                if {$startVal ne ""} {
                    j field -var start {
                        j value -body $startVal
                    }
                }
                if {$endVal ne ""} {
                    j field -var end {
                        j value -body $endVal
                    }
                }
                if {$ftVal ne "" && $ftVar ne ""} {
                    j field -var $ftVar {
                        j value -body $ftVal
                    }
                }
                # XEP-0313 (1.1) §4.1.3: the archive's messages of these ids,
                # in the field `ids` (Example 11). Through 1.2.25 it went as
                # `{urn:xmpp:mam:2}ids`, which no archive knows.
                if {[llength $idsVal]} {
                    j field -var ids {
                        foreach id $idsVal { j value -body $id }
                    }
                }
            }
            if {$maxVal ne "" || $hasBefore || $afterVal ne ""} {
                j set -ns http://jabber.org/protocol/rsm {
                    if {$maxVal ne ""} {
                        j max -body $maxVal
                    }
                    if {$hasBefore} {
                        j before -body $beforeVal
                    }
                    if {$afterVal ne ""} {
                        j after -body $afterVal
                    }
                }
            }
        }]

        set iqArgs [list -type set \
                        -payload $payload \
                        -command [mymethod OnFin $queryId]]
        if {$cacheKey ne ""} {
            lappend iqArgs -to $cacheKey
        }

        $client iq request {*}$iqArgs
    }

    # The archive's disco#info for a query by id (SendQuery): sent with the
    # field where it lists urn:xmpp:mam:2#extended, failed otherwise, an
    # error answer included (nothing is sent the archive could take for a
    # plain query of its tail).
    method OnExtendedDisco {queryId opts stanza} {
        if {![info exists Callbacks($queryId)]} return
        set feats {}
        if {[xsearch $stanza -get @type] eq "result"} {
            set feats [xsearch $stanza query -ns http://jabber.org/protocol/disco#info \
                feature -gather @var]
        }
        if {"urn:xmpp:mam:2#extended" ni $feats} {
            $self FailQuery $queryId feature-not-implemented
            return
        }
        dict set opts -extended 1
        $self SendQuery $queryId $opts
    }

    # A query ended before anything went out: its callback hears the error
    # condition, and <QueryEnd> is told as for one the archive answered.
    method FailQuery {queryId condition} {
        set callback $Callbacks($queryId)
        unset -nocomplain Results($queryId)
        unset -nocomplain Callbacks($queryId)
        unset -nocomplain Archives($queryId)
        unset -nocomplain Limits($queryId)
        unset -nocomplain Paged($queryId)
        {*}$callback [dict create messages {} complete 0 first "" last "" \
            error 1 error_condition $condition]
        $client emit mam <QueryEnd> -id $queryId
    }

    method OnFieldsThenQuery {queryId opts fields} {
        set cacheKey [dict get $opts -to]
        $self CacheFields $cacheKey $fields [mymethod FieldsThenQuery $queryId $opts]
    }

    method FieldsThenQuery {queryId opts} {
        if {![info exists Callbacks($queryId)]} {
            return
        }

        $self SendQuery $queryId $opts
    }

    method OnDiscoverFields {cacheKey callback fields} {
        $self CacheFields $cacheKey $fields \
            [list apply {{callback} { if {$callback ne ""} { {*}$callback "" } }} $callback]
    }

    # Cache the archive's fulltext field from its form, then run $then. A form
    # naming one we know settles it. One naming neither is asked the XEP-0431
    # way as well: an archive advertising urn:xmpp:fulltext:0 in its
    # disco#info takes the XEP's {urn:xmpp:fulltext:0}fulltext field whether
    # or not its form lists it (XEP-0431 §3); one that does not has no
    # fulltext search, and a search there answers `unsupported`.
    method CacheFields {cacheKey fields {then ""}} {
        foreach f $fields {
            if {$f in $KnownFulltextFields} {
                set FieldCache($cacheKey) $f
                if {$then ne ""} { {*}$then }
                return
            }
        }
        if {$then eq ""} {
            set FieldCache($cacheKey) ""
            return
        }
        set to [if {$cacheKey eq ""} {jid bare [$client cget -jid]} else {string cat $cacheKey}]
        ::tacky::disco::ask $client $to [mymethod OnFulltextDisco $cacheKey $then]
    }

    # An error reply (offline, the account disabled, the server refusing)
    # is not "no fulltext": nothing is cached, and a search then goes out
    # with the usual field for the archive to answer for itself.
    method OnFulltextDisco {cacheKey then stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            set feats [xsearch $stanza query -ns http://jabber.org/protocol/disco#info \
                feature -gather @var]
            set FieldCache($cacheKey) [expr {"urn:xmpp:fulltext:0" in $feats
                ? "{urn:xmpp:fulltext:0}fulltext" : ""}]
        }
        {*}$then
    }

    # metadata ?-to jid? -command cmd ?-onerror ecb?
    # Queries the MAM archive metadata (oldest/newest message info).
    # Callback receives dict: start_id start_timestamp end_id end_timestamp
    # Empty archive: all values are empty strings.
    # IQ error: -onerror, with the server's text or else its condition.
    # XEP-0441 MAM Preferences (since 1.1.9): the account's own archive's
    # rules, asked (`prefs`) or replaced whole (`set_prefs`) by an IQ to our
    # bare JID; each answers the MamPrefs the archive then holds. A server
    # that does not let them be configured answers an error, passed on with
    # its text. Nothing is kept here: the archive is the only copy.
    #   prefs -acc A -command cb ?-onerror ecb?
    #   set_prefs -acc A -default D ?-always {J ..}? ?-never {J ..}? -command cb ?-onerror ecb?
    method prefs {args} {
        set opts [dict merge {-command "" -onerror ""} $args]
        dict set opts -onerror [tacky_onerror $client mam prefs \
                [dict get $opts -command] [dict get $opts -onerror]]
        $client iq request -type get -payload [mamprefs::query] \
            -command [mymethod OnPrefs "" [dict get $opts -command] [dict get $opts -onerror]]
        return
    }

    method set_prefs {args} {
        set opts [dict merge {-command "" -onerror "" -always {} -never {}} $args]
        dict set opts -onerror [tacky_onerror $client mam set_prefs \
                [dict get $opts -command] [dict get $opts -onerror]]
        if {![dict exists $opts -default]} { error "mam set_prefs: -default is required" }
        set lists {}
        foreach k {-always -never} {
            set out {}
            foreach jid [dict get $opts $k] {
                if {![jid valid $jid] || [jid resource $jid] ne ""} {
                    error "mam set_prefs: $k takes bare JIDs: $jid"
                }
                set b [jid norm $jid]
                if {$b ni $out} { lappend out $b }
            }
            lappend lists $out
        }
        lassign $lists always never
        foreach b $always {
            if {$b in $never} { error "mam set_prefs: $b is in both -always and -never" }
        }
        # mamprefs::node refuses a default that is none of the three.
        set node [mamprefs::node [dict get $opts -default] $always $never]
        $client iq request -type set -payload $node \
            -command [mymethod OnPrefs [dict create default [dict get $opts -default] \
                always $always never $never] [dict get $opts -command] [dict get $opts -onerror]]
        return
    }

    # The archive's answer to a get or a set: its <prefs/>; a set's result
    # may be empty (XEP-0441 lets the server echo or not), and then what was
    # set is what it holds. Only an answer from our own bare JID (or the
    # server, which the iq layer checks the from of) counts.
    method OnPrefs {sent command onerror stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            if {$onerror ne ""} { {*}$onerror [stanza_error_text $stanza] }
            return
        }
        set got ""
        set node [lindex [xsearch $stanza prefs -ns $::mamprefs::NS] 0]
        if {$node ne ""} { set got [mamprefs::parse $node] }
        if {$got eq ""} {
            if {$sent eq ""} {
                if {$onerror ne ""} { {*}$onerror "the archive answered no preferences" }
                return
            }
            set got $sent
        }
        if {$command ne ""} { {*}$command $got }
    }

    method metadata {args} {
        set defaults [dict create -to "" -command "" -onerror ""]
        set opts [dict merge $defaults $args]
        dict set opts -onerror [tacky_onerror $client mam metadata \
                [dict get $opts -command] [dict get $opts -onerror]]

        set payload [j metadata -ns urn:xmpp:mam:2]

        set iqArgs [list -type get \
                        -payload $payload \
                        -command [mymethod OnMetadataResponse \
                            [dict get $opts -command] [dict get $opts -onerror]]]
        set toJid [dict get $opts -to]
        if {$toJid ne ""} {
            lappend iqArgs -to $toJid
        }

        $client iq request {*}$iqArgs
    }

    method OnMetadataResponse {callback onerror stanza} {
        set iqType [xsearch $stanza -get @type]
        if {$iqType eq "error"} {
            if {$onerror ne ""} { {*}$onerror [stanza_error_text $stanza] }
            return
        }
        if {$callback eq ""} return

        set startId ""
        set startTs ""
        set endId ""
        set endTs ""

        set metaNode [xsearch $stanza metadata -ns urn:xmpp:mam:2]
        if {$metaNode ne ""} {
            set metaNode [lindex $metaNode 0]

            set startStamp [xsearch $metaNode start -get @timestamp]
            if {$startStamp ne ""} {
                set startId [xsearch $metaNode start -get @id]
                set startTs [ParseTimestamp $startStamp]
            }

            set endStamp [xsearch $metaNode end -get @timestamp]
            if {$endStamp ne ""} {
                set endId [xsearch $metaNode end -get @id]
                set endTs [ParseTimestamp $endStamp]
            }
        }

        {*}$callback [dict create \
            start_id $startId start_timestamp $startTs \
            end_id $endId end_timestamp $endTs]
    }

    # form_fields ?-to jid? -command cmd ?-onerror ecb?
    # Queries the MAM archive for supported query filter fields.
    # Callback receives a list of field var names
    # (e.g. {with start end {{urn:xmpp:fulltext:0}fulltext}}).
    # IQ error: -onerror, with the server's text or else its condition.
    method form_fields {args} {
        set defaults [dict create -to "" -command "" -onerror ""]
        set opts [dict merge $defaults $args]
        dict set opts -onerror [tacky_onerror $client mam form_fields \
                [dict get $opts -command] [dict get $opts -onerror]]
        $self RequestFields [dict get $opts -to] \
            [dict get $opts -command] [dict get $opts -onerror]
    }

    # The field list of $toJid's archive ("" = ours). With no $onerror an
    # IQ error answers {} -- "no fulltext field" to our own callers (a
    # search's discovery, discover_fields); a host's request fails instead.
    method RequestFields {toJid command onerror} {
        set iqArgs [list -type get \
                        -payload [j query -ns urn:xmpp:mam:2] \
                        -command [mymethod OnFormFields $command $onerror]]
        if {$toJid ne ""} {
            lappend iqArgs -to $toJid
        }
        $client iq request {*}$iqArgs
    }

    method OnFormFields {callback onerror stanza} {
        set iqType [xsearch $stanza -get @type]
        if {$iqType eq "error"} {
            if {$onerror ne ""} {
                {*}$onerror [stanza_error_text $stanza]
            } elseif {$callback ne ""} {
                {*}$callback {}
            }
            return
        }

        if {$callback eq ""} return
        set queryNode [xsearch $stanza query -ns urn:xmpp:mam:2]
        if {$queryNode eq ""} {
            {*}$callback {}
            return
        }
        set queryNode [lindex $queryNode 0]

        set fields {}
        set formNodes [xsearch $queryNode x -ns jabber:x:data]
        if {[llength $formNodes] > 0} {
            set formNode [lindex $formNodes 0]
            xsearch $formNode field -script fieldNode {
                set var [xsearch $fieldNode -get @var]
                if {$var ne "" && $var ne "FORM_TYPE"} {
                    lappend fields $var
                }
            }
        }

        {*}$callback $fields
    }

    # =================================================================
    # Message Collection (called by messagemod for result stanzas)
    # =================================================================

    # Called when a <message> containing <result xmlns='urn:xmpp:mam:2'> arrives
    method onResultMessage {stanza} {
        set resultNode [xsearch $stanza result -ns urn:xmpp:mam:2]
        if {$resultNode eq ""} { return 0 }
        set resultNode [lindex $resultNode 0]
        set queryId [xsearch $resultNode -get @queryid]
        # A <result/> is an archive's answer to a query of ours and nothing
        # else: one naming no query we have open (an answer to a query we
        # cancelled or never sent, a peer's forgery) is dropped here rather
        # than handed down the chain, where the <forwarded/> inside it would
        # read as a message from whoever it names (XEP-0313 §5.1.2).
        if {![info exists Results($queryId)]} {
            jlog debug "Dropping MAM result for unknown query '$queryId'" -stanza $stanza
            return 1
        }

        # XEP-0313 6: only accept results from the archive we queried.
        # Own-archive results arrive with no from or our own bare JID.
        # Another archive's (a room's) come from its bare JID alone (§8.2:
        # the 'from' is the entity queried): room@service/nick is an
        # occupant, whose private message may carry a <result/> naming a
        # query of ours, and is never the room's archive.
        set from [xsearch $stanza -get @from]
        set archive ""
        if {[info exists Archives($queryId)]} {
            set archive $Archives($queryId)
        }
        if {$archive eq ""} {
            set ok [jid fromMe $from [$client cget -jid]]
        } else {
            set ok [expr {[jid valid $from] && [jid resource $from] eq ""
                && [jid matches-bare $from $archive]}]
        }
        if {!$ok} {
            jlog error "Dropping MAM result from '$from' for archive '$archive'" \
                -stanza $stanza
            return 1
        }

        if {[info exists Limits($queryId)] && [llength $Results($queryId)] >= $Limits($queryId)} {
            # Said once a query: the limit is lowered past what it holds.
            if {$Limits($queryId) > 0} {
                jlog warn "MAM query $queryId: more than $Limits($queryId) results; the rest dropped"
                set Limits($queryId) [expr {-[llength $Results($queryId)]}]
            }
            return 1
        }
        lappend Results($queryId) $resultNode
        return 1
    }

    # === A page a call waits on ===
    #
    # The store may fail on a page (a locked file, a full disk): the error goes
    # up, what the page wrote is taken back, and when the server delivers the
    # answer again its query is gone. A walk is asked anew on the next stream; a
    # host's call would wait for ever. So the -command of a query one waits on
    # is `answering`: when the store fails it before the call was answered, it
    # hears the page again as an error, `store-failed`, once the stanza is over
    # and its writes are taken back; and when the store fails it then too,
    # ONERROR hears the words.
    # The call's own -command and -onerror go through `telling`, from where the
    # archive is asked on: what the host does with its answer is no failure of
    # the page's, and is answered no second time. A call answered at once, from
    # the store, does not: it may be made inside another one's page.
    variable Told 0
    method answering {command onerror} { mymethod Answering $command $onerror }
    method telling {command} { if {$command ne ""} { mymethod Tell $command } }

    method Tell {command args} {
        set Told 1
        uplevel #0 [list {*}$command {*}$args]
    }

    method Answering {command onerror result} {
        set was $Told
        set Told 0
        try {
            uplevel #0 [list {*}$command $result]
        } on error {err opts} {
            if {!$Told && [::tacky_messagestore::StorageError $err $opts]} {
                if {[dict getdef $result error_condition ""] ne "store-failed"} {
                    $client after 0 [mymethod Answering $command $onerror [dict create messages {} \
                        complete 0 first "" last "" error 1 error_condition store-failed]]
                } elseif {$onerror ne ""} {
                    $client after 0 [list {*}$onerror [$client message ArchiveErrorText store-failed]]
                }
            }
            return -options $opts $err
        } finally {
            set Told $was
        }
    }

    # =================================================================
    # IQ Response (fin)
    # =================================================================

    method OnFin {queryId stanza} {
        if {![info exists Callbacks($queryId)]} return

        set callback $Callbacks($queryId)
        set archive $Archives($queryId)
        set messages {}
        if {[info exists Results($queryId)]} {
            set messages $Results($queryId)
        }

        # Parse <fin>
        set finNode [xsearch $stanza query -ns urn:xmpp:mam:2]
        if {$finNode eq ""} {
            set finNode [xsearch $stanza fin -ns urn:xmpp:mam:2]
        }
        set complete 0
        set first ""
        set last ""
        set count ""

        if {$finNode ne ""} {
            set finNode [lindex $finNode 0]
            # xs:boolean: "true" or "1" (XEP-0313 §4.3's <fin complete/>).
            set completeAttr [xsearch $finNode -get @complete]
            if {$completeAttr in {true 1}} {
                set complete 1
            }
            set first [xsearch $finNode set -ns http://jabber.org/protocol/rsm first -get body]
            set last [xsearch $finNode set -ns http://jabber.org/protocol/rsm last -get body]
            set count [dict getdef [::tacky::rsm::parse $finNode] count ""]
        }

        # Check IQ type for errors
        set iqType [xsearch $stanza -get @type]

        # Cleanup
        unset -nocomplain Results($queryId)
        unset -nocomplain Callbacks($queryId)
        unset -nocomplain Archives($queryId)
        unset -nocomplain Limits($queryId)

        if {$iqType eq "error"} {
            set errCond ""
            set condNode [xsearch $stanza error 0 -get node]
            if {$condNode ne ""} {
                set errCond [dict get $condNode tag]
            }
            {*}$callback [dict create messages {} complete 0 first "" last "" \
                error 1 error_condition $errCond error_type [xsearch $stanza error -get @type]]
            unset -nocomplain Paged($queryId)
            $client emit mam <QueryEnd> -id $queryId
            return
        }

        set page [$self PageEdge $queryId $archive $messages $first $last $complete]
        if {$page eq ""} {
            $self Widen $queryId $callback $archive
            return
        }
        lassign $page first last complete messages
        unset -nocomplain Paged($queryId)
        {*}$callback [dict create \
            messages $messages \
            complete $complete \
            first $first \
            last $last \
            count $count]
        # Fires AFTER the callback so consumers (e.g. tacky_omemo's
        # post-MAM flush) see whatever state the callback's per-result
        # processing left behind. One emit per query — including the
        # initial catchup query — so omemo's mamHadOmemo / Postponed
        # bookkeeping closes the window at the right moment.
        $client emit mam <QueryEnd> -id $queryId
    }
}

if {[info commands ::tacky::rsm::parse] eq ""} {
    source [file join [file dirname [info script]] rsm.tcl]
}

# Parse XEP-0203 delay timestamp (ISO 8601) to epoch microseconds. Digits
# are 0-9 alone: `string is digit` and the regexp's \d take any Unicode
# digit (Arabic-Indic, fullwidth), which scan then cannot read.
proc ParseTimestamp {stamp} {
    # XEP-0082 DateTime: 2002-09-10T23:08:25Z, with optional fractional
    # seconds (.123456) and a zone of Z or +hh:mm / -hh:mm (a stamp with no
    # zone is read as UTC, as before). An offset is the local time's
    # distance ahead of UTC, so it is taken off.
    # The form servers write, UTC with a Z and maybe a fraction, read by
    # position: the general pattern below is some 11 us of the regexp
    # engine's time, and every archived result has a stamp.
    if {[string length $stamp] >= 20 && [string index $stamp end] eq "Z"
            && [string index $stamp 4] eq "-" && [string index $stamp 7] eq "-"
            && [string index $stamp 10] eq "T" && [string index $stamp 13] eq ":"
            && [string index $stamp 16] eq ":"
            && [regexp {^[0-9]{12}$} [string range $stamp 0 3][string range $stamp 5 6][string range $stamp 8 9][string range $stamp 11 12][string range $stamp 14 15][string range $stamp 17 18]]
            && ([string length $stamp] == 20 || ([string index $stamp 19] eq "."
                && [regexp {^[0-9]+$} [string range $stamp 20 end-1]]))} {
        set base [string range $stamp 0 18]
        set frac [string range $stamp 20 end-1]
        set sign ""
    } elseif {![regexp {^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?:\.([0-9]+))?(Z|([+-])([0-9]{2}):([0-9]{2}))?$} \
            $stamp -> base frac zone sign oh om]} {
        return ""
    }
    # Pad or truncate to 6 digits (microseconds)
    set fracUs 0
    if {$frac ne ""} {
        set fracUs [scan [string range "${frac}000000" 0 5] %d]
    }
    set result [CivilSeconds $base]
    if {$result eq ""} { return "" }
    if {$sign ne ""} {
        scan $oh %d oh
        scan $om %d om
        if {$oh > 23 || $om > 59} { return "" }
        set offset [expr {($oh * 3600 + $om * 60) * ($sign eq "-" ? -1 : 1)}]
        set result [expr {$result - $offset}]
    }
    return [expr {$result * 1000000 + $fracUs}]
}

# "CCYY-MM-DDThh:mm:ss" (digits where the letters are, as ParseTimestamp
# has checked) -> unix seconds, in the proleptic Gregorian calendar that
# XML Schema's dateTime and so XEP-0082 use, or "" when it names no
# instant: year 0000 (XML Schema 1.0 has none), a month or day the
# calendar lacks (02-30, 04-31), an hour past 23, a minute or second past
# 59. clock scan read a date before 1582 in the Julian calendar (0000-03-01
# came out two days early) and rolled 02-31 into March; this is the
# days-from-civil count instead, with nothing to look up.
proc CivilSeconds {base} {
    if {[scan $base "%4d-%2d-%2dT%2d:%2d:%2d" y mo d h mi sec] != 6} { return "" }
    if {$y < 1 || $mo < 1 || $mo > 12 || $d < 1 || $h > 23 || $mi > 59 || $sec > 59} {
        return ""
    }
    set leap [expr {$y % 4 == 0 && ($y % 100 != 0 || $y % 400 == 0)}]
    set dim [lindex {31 28 31 30 31 30 31 31 30 31 30 31} [expr {$mo - 1}]]
    if {$mo == 2 && $leap} { set dim 29 }
    if {$d > $dim} { return "" }
    # Days since 1970-01-01 (H. Hinnant's days_from_civil, years from March).
    if {$mo <= 2} { incr y -1 }
    set era [expr {$y / 400}]
    set yoe [expr {$y - $era * 400}]
    set doy [expr {(153 * ($mo + ($mo > 2 ? -3 : 9)) + 2) / 5 + $d - 1}]
    set doe [expr {$yoe * 365 + $yoe / 4 - $yoe / 100 + $doy}]
    set days [expr {$era * 146097 + $doe - 719468}]
    return [expr {$days * 86400 + $h * 3600 + $mi * 60 + $sec}]
}

# Inverse of ParseTimestamp: epoch microseconds → ISO 8601 string
proc FormatTimestampISO {us} {
    set secs [expr {$us / 1000000}]
    set fracUs [expr {$us % 1000000}]
    set base [clock format $secs -format "%Y-%m-%dT%H:%M:%S" -gmt 1]
    if {$fracUs != 0} {
        return "${base}.[format %06d $fracUs]Z"
    }
    return "${base}Z"
}
