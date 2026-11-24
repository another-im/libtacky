if 0 {
    tacky_blocking - XEP-0191 Blocking Command.

    Reads urn:xmpp:blocking off the server's disco#info that caps asks for
    on every connect (caps serverHas; no query of its own); if it's there,
    fetches the full blocklist. Also answers the
    server's own <block/>/<unblock/> pushes (another resource of ours, or an
    admin, changed the list) by acking and folding the change into our copy.

    Tacky API:
        tacky blocking supported -acc $acc
            -> 0|1, whether the server has ever confirmed urn:xmpp:blocking
        tacky blocking list -acc $acc
            -> cached list of blocked bare JIDs
        tacky blocking block -acc $acc -jid {j1 j2 ...} ?-command $cb? ?-onerror $ecb?
            Each entry as given: a full JID blocks that resource only, a
            bare JID the account, a domain the domain (XEP-0191 3.1).
        tacky blocking unblock -acc $acc -jid {j1 j2 ...} ?-command $cb? ?-onerror $ecb?
        tacky blocking unblock_all -acc $acc ?-command $cb? ?-onerror $ecb?
            Callback: {*}$cb | {*}$ecb $message
        tacky blocking report -acc $acc -jid $jid -reason spam|abuse ?-text $t?
                ?-ids {id ...}? ?-report_origin 0|1? ?-third_party 0|1?
                ?-command $cb? ?-onerror $ecb?
            Since 1.1.9 (XEP-0377 Spam Reporting 0.4.1): blocks $jid as
            `block` does, with a <report xmlns='urn:xmpp:reporting:1'/> in
            its <item/> naming the reason (urn:xmpp:reporting:spam or
            :abuse), the user's text, a <stanza-id/> per id (XEP-0359, the
            reported messages' server ids, Message.server_id; `by` the
            reported JID's bare JID, as the XEP's example and Conversations
            write it: in a room the room) and the processing opt-ins
            <report-origin/> and <third-party/> when asked (both off by
            default). The report rides along only when the server's
            disco#info names urn:xmpp:reporting:1 (XEP-0377 §2); otherwise
            the JID is blocked alone. Answers `reported` or `blocked`
            (which of the two went), after the server took the block; a
            refusal is the error, as for block. At most 64 ids are named;
            -text is cut to 2000 characters.

    XEP-0377, version 0.4.1 (2026-02-25): the <report/> as pure procs over
    nodes (since 1.1.6; sent by `report` since 1.1.9).
        reporting::node reason ?-text T? ?-lang L? ?-ids {id ..}? ?-by JID?
                ?-report_origin 0|1? ?-third_party 0|1?
            -> <report xmlns='urn:xmpp:reporting:1' reason='urn:xmpp:reporting:REASON'>
               with a <stanza-id by id/> (urn:xmpp:sid:0) per id, the <text/>
               and the opt-ins; REASON spam or abuse
        reporting::item jid report
            -> the XEP-0191 <item jid/> carrying it, for a <block/>
        reporting::parse node
            -> {reason spam|abuse|URI text T lang L ids {{by B id I} ..}
                report_origin 0|1 third_party 0|1}, "" when node is no report

    A gateway's copy (since 1.1.9). The account's server keeps the block
    list and tells nobody else of it, so a gateway (XEP-0100) bridging the
    blocked JID never learns of a block made here. block, unblock and report
    therefore also send the same XEP-0191 <block/> or <unblock/> (a report's
    <report/> in its item, ids passed through as given) to the domain of
    each JID named, when that domain's disco#info has an identity of
    category gateway and lists urn:xmpp:blocking (block, unblock) or
    urn:xmpp:reporting:1 (report). Its disco#info is taken from what the
    search module found on the account's domain, else from this module's
    own answers of this session (kept until the stream goes, a refusal or
    a timeout kept as "no"), else asked once, with the iq's own timeout; the
    copy goes when it answers. Never for the account's own domain, a bare
    domain entry (blocking the gateway itself) or unblock_all. The reply to
    the caller is the account's server's alone; a gateway's refusal is
    logged and said as blocking <GatewayError>.

    Events:
        tacky listen blocking <Changed> -acc $acc $cmd
            Payload: -list $blockedJids (the full, current list)
        tacky listen blocking <GatewayError> -acc $acc $cmd   (since 1.1.9)
            Payload: -gateway $domain -op block|unblock|report
                     -jids {j ...} -error $text

    A message the server refuses because we block its addressee
    (urn:xmpp:blocking:errors, 3.5) fails with fail_reason blocked
    (message.tcl asks BlockedError of the bounce).
}

namespace eval reporting {
    variable NS urn:xmpp:reporting:1
    variable NS_SID urn:xmpp:sid:0
    variable NS_XML http://www.w3.org/XML/1998/namespace
    # The reasons XEP-0377 defines, by Tacky's short name (ReportReason).
    variable REASONS {spam urn:xmpp:reporting:spam abuse urn:xmpp:reporting:abuse}
}

# The <report/> of a block (XEP-0377 3, 4): REASON spam or abuse, the
# reported messages' stanza ids (each named by -by, the archive that
# stamped them, as the spec's example has it), the user's -text in -lang,
# and the processing opt-ins of 0.4.
proc reporting::node {reason args} {
    variable NS
    variable NS_SID
    variable NS_XML
    variable REASONS
    set o [dict merge {-text "" -lang "" -ids {} -by "" -report_origin 0 -third_party 0} $args]
    if {![dict exists $REASONS $reason]} {
        error "report reason must be spam or abuse: $reason"
    }
    set report [j report -ns $NS -reason [dict get $REASONS $reason]]
    foreach id [dict get $o -ids] {
        set sid [j stanza-id -ns $NS_SID -id $id]
        if {[dict get $o -by] ne ""} { dict set sid attrs by [dict get $o -by] }
        dict lappend report children $sid
    }
    if {[dict get $o -text] ne ""} {
        set text [j text -ns $NS -body [dict get $o -text]]
        if {[dict get $o -lang] ne ""} {
            dict set text attrs [list $NS_XML lang] [dict get $o -lang]
        }
        dict lappend report children $text
    }
    foreach opt {report_origin third_party} tag {report-origin third-party} {
        if {[string is true -strict [dict get $o -$opt]]} {
            dict lappend report children [j $tag -ns $NS]
        }
    }
    return $report
}

# The block <item/> a report rides in (XEP-0377 5).
proc reporting::item {jid report} {
    set item [j item -ns urn:xmpp:blocking -jid $jid]
    dict lappend item children $report
    return $item
}

# A <report/> read back: the reason as Tacky's short name when it is one of
# XEP-0377's (else the URI as written), the text trimmed, the stanza ids and
# the opt-ins. "" when NODE is not a report or names no reason.
proc reporting::parse {node} {
    variable NS
    variable NS_SID
    variable NS_XML
    variable REASONS
    if {[dict get $node tag] ne "report" || [dict get $node ns] ne $NS} { return "" }
    set uri [dict getdef [dict get $node attrs] reason ""]
    if {$uri eq ""} { return "" }
    set reason $uri
    dict for {short full} $REASONS {
        if {$full eq $uri} { set reason $short }
    }
    set out [dict create reason $reason text "" lang "" ids {} report_origin 0 third_party 0]
    foreach child [dict getdef $node children {}] {
        set tag [dict get $child tag]
        set ns [dict get $child ns]
        if {$tag eq "stanza-id" && $ns eq $NS_SID} {
            set a [dict get $child attrs]
            dict lappend out ids [dict create by [dict getdef $a by ""] id [dict getdef $a id ""]]
        } elseif {$ns ne $NS} {
            continue
        } elseif {$tag eq "text"} {
            dict set out text [string trim [dict get $child body]]
            dict set out lang [dict getdef [dict get $child attrs] [list $NS_XML lang] ""]
        } elseif {$tag eq "report-origin"} {
            dict set out report_origin 1
        } elseif {$tag eq "third-party"} {
            dict set out third_party 1
        }
    }
    return $out
}

tacky::type tacky_blocking {
    typevariable NS urn:xmpp:blocking

    variable client
    variable BlockedList {}
    variable Supported 0
    # A gateway's copy: domain -> {gateway 0|1 features {...}} as its
    # disco#info answered this session; domain -> list of copies waiting
    # for that answer.
    variable GwInfo {}
    variable GwWaiting {}

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client iq handler set $NS [mymethod OnPush]
        $client bus subscribe $self caps:<ServerFeatures> [mymethod OnServerFeatures]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$client iq unhandler set $NS}
    }

    method OnDisconnect {args} {
        set BlockedList {}
        set Supported 0
        set GwInfo {}
        set GwWaiting {}
    }

    # Re-checked every connect rather than cached across sessions: this is a
    # server capability, but nothing prevents a server migration or config
    # change between sessions. caps asks the server once per fresh session
    # and publishes the answer (empty again on disconnect).
    method OnServerFeatures {args} {
        if {![$client caps serverHas $NS]} return
        set Supported 1
        $client iq request -type get \
            -payload [j blocklist -ns $NS] \
            -command [mymethod OnRefreshResult]
    }

    method OnRefreshResult {stanza} {
        if {[xsearch $stanza -get @type] ne "result"} return
        set jids {}
        xsearch $stanza blocklist -ns $NS item -script it {
            set j_ [xsearch $it -get @jid]
            if {[jid valid $j_]} { lappend jids [Entry $j_] }
        }
        set BlockedList [Unique [lsort -unique $jids]]
        $client emit blocking <Changed> -list $BlockedList
    }

    # A blocklist entry as the server holds it: a full JID, a bare one or a
    # domain (XEP-0191 §3.1), case-folded where JIDs fold. Stripping it to a
    # bare JID would leave a full-JID entry nothing could unblock.
    proc Entry {j_} { jid norm [jid noquery $j_] }

    # Entries are told apart as every JID comparison tells them (jid
    # compared): an IDN domain written as its A-label (xn--) and as its
    # U-label is one entry, so a push in the other spelling than the list's
    # unblocks it, and a block in it does not list it twice.
    proc Same {a b} { string equal [jid compared $a] [jid compared $b] }

    proc Has {list j_} {
        foreach have $list { if {[Same $have $j_]} { return 1 } }
        return 0
    }

    # $list without later spellings of an entry already in it.
    proc Unique {list} {
        set out {}
        foreach j_ $list { if {![Has $out $j_]} { lappend out $j_ } }
        return $out
    }

    tackymethod supported {args} { return $Supported }
    tackymethod list {args} { return $BlockedList }

    # Whether the list blocks what $j_ sends: an entry naming it as it is,
    # its bare JID, its domain with its resource, or its domain (XEP-0191
    # 3.1 on XEP-0016's order). Not a JID: not blocked.
    method covers {j_} {
        if {![llength $BlockedList]} { return 0 }
        if {[catch {
            set full [Entry $j_]
            set bare [jid bare $full]
            set domain [jid domain $full]
            set res [jid resource $full]
        }]} { return 0 }
        set cands [list $full $bare $domain]
        if {$res ne ""} { lappend cands $domain/$res }
        foreach c $cands {
            if {[Has $BlockedList $c]} { return 1 }
        }
        return 0
    }

    # Plain methods, not tackymethod: these are async (the answer arrives
    # with the IQ result, not synchronously), and tackymethod's -command
    # handling assumes the opposite -- it invokes -command itself with the
    # method body's synchronous return value, which would fire before the
    # request even reaches the wire. -command/-onerror are handled by hand
    # in OnOperationResult instead, same as tacky_avatar's publish/disable.
    method block {args} {
        array set opts {-jid {} -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client blocking block $opts(-command) $opts(-onerror)]
        if {[llength $opts(-jid)] == 0} {
            error "blocking block: -jid must name at least one JID"
        }
        # Entries as given: a full JID, a bare one or a domain (3.1); each
        # blocks what it names and no more.
        set jids {}
        foreach j_ $opts(-jid) {
            if {![jid valid $j_]} { error "blocking block: \"$j_\" is not a JID" }
            lappend jids [Entry $j_]
        }
        $client iq request -type set \
            -payload [j block -ns $NS {
                foreach j_ $jids { j item -jid $j_ }
            }] \
            -command [mymethod OnOperationResult $opts(-command) $opts(-onerror)]
        $self GatewayCopies block $NS [lmap j_ $jids { j item -ns $NS -jid $j_ }]
    }

    # Empty -jid unblocks everyone (XEP-0191 §3.4).
    method unblock {args} {
        array set opts {-jid {} -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client blocking unblock $opts(-command) $opts(-onerror)]
        set jids {}
        foreach j_ $opts(-jid) { lappend jids [Entry $j_] }
        $client iq request -type set \
            -payload [j unblock -ns $NS {
                foreach j_ $jids { j item -jid $j_ }
            }] \
            -command [mymethod OnOperationResult $opts(-command) $opts(-onerror)]
        $self GatewayCopies unblock $NS [lmap j_ $jids { j item -ns $NS -jid $j_ }]
    }

    method unblock_all {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client blocking unblock_all \
                $opts(-command) $opts(-onerror)]
        $self unblock -command $opts(-command) -onerror $opts(-onerror)
    }

    # XEP-0377 Spam Reporting (since 1.1.9; reserved at 0.9.9-alpha6): the
    # block, with the <report/> in its item when the server reads reports.
    # Plain method for the reason block is one.
    method report {args} {
        array set opts {-jid "" -reason "" -text "" -ids {} -report_origin 0
                        -third_party 0 -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client blocking report $opts(-command) $opts(-onerror)]
        if {![jid valid $opts(-jid)]} {
            error "blocking report: \"$opts(-jid)\" is not a JID"
        }
        if {$opts(-reason) ni {spam abuse}} {
            error "blocking report: -reason must be spam or abuse: $opts(-reason)"
        }
        foreach opt {-report_origin -third_party} {
            if {$opts($opt) eq ""} { set opts($opt) 0 }
            if {![string is boolean -strict $opts($opt)]} {
                error "blocking report: $opt must be a boolean"
            }
        }
        set target [Entry $opts(-jid)]
        set ids {}
        foreach id $opts(-ids) {
            set id [string trim $id]
            if {$id ne "" && $id ni $ids} { lappend ids $id }
        }
        set ids [lrange $ids 0 63]
        set text [string range [string trim $opts(-text)] 0 1999]
        set reported [$client caps serverHas urn:xmpp:reporting:1]
        set reportItem [reporting::item $target [reporting::node $opts(-reason) \
            -text $text -ids $ids -by [jid bare $target] \
            -report_origin [string is true -strict $opts(-report_origin)] \
            -third_party [string is true -strict $opts(-third_party)]]]
        if {$reported} {
            set item $reportItem
        } else {
            set item [j item -ns $NS -jid $target]
        }
        set block [j block -ns $NS]
        dict lappend block children $item
        set answer [expr {$reported ? "reported" : "blocked"}]
        set command [expr {$opts(-command) eq "" ? "" : [list apply {{cmd answer args} {
            {*}$cmd $answer
        }} $opts(-command) $answer]}]
        $client iq request -type set -payload $block \
            -command [mymethod OnOperationResult $command $opts(-onerror)]
        $self GatewayCopies report urn:xmpp:reporting:1 [list $reportItem]
    }

    # -- a gateway's copy (since 1.1.9) ---------------------------------------

    # The items of a block, unblock or report ($op) sent again to each
    # gateway they name whose disco#info lists $feature, grouped by domain.
    # Only a gateway the account is registered with (XEP-0100: the
    # transport's bare domain in the roster at subscription to or both, as
    # registration leaves it; roster transportUser) is asked or told: a
    # domain that merely says it is a gateway is the blocked party's own
    # server as often as not, and would learn of the block (XEP-0191 means
    # it to be invisible), read the report's text and see the disco probe
    # (audit M3, 2026-10-27). A registered transport already has our
    # presence, so its probe tells it nothing new.
    method GatewayCopies {op feature items} {
        set own [$client cget -jid]
        set ownDomain [expr {$own eq "" ? "" : [jid compared [jid domain $own]]}]
        set byDomain {}
        foreach item $items {
            set j_ [dict get $item attrs jid]
            if {[catch {jid domain $j_} dom] || [jid username $j_] eq ""} continue
            set dom [jid compared $dom]
            if {$dom eq $ownDomain} continue
            if {![$client has roster]
                    || [catch {$client roster transportUser [jid norm [jid bare $j_]]} reg] || !$reg} continue
            dict lappend byDomain $dom $item
        }
        dict for {dom its} $byDomain {
            $self WithGateway $dom [mymethod SendCopy $op $feature $dom $its]
        }
    }

    # Run $then with {gateway 0|1 features {...}} for $dom: what the search
    # module found on our domain, else this session's answer, else asked.
    method WithGateway {dom then} {
        if {[dict exists $GwInfo $dom]} {
            {*}$then [dict get $GwInfo $dom]
            return
        }
        if {[$client has search]
                && ![catch {$client search Service $dom} svc] && $svc ne ""} {
            set gw 0
            foreach id [dict get $svc identities] {
                if {[dict get $id category] eq "gateway"} { set gw 1 }
            }
            {*}$then [dict create gateway $gw features [dict get $svc features]]
            return
        }
        set first [expr {![dict exists $GwWaiting $dom]}]
        dict lappend GwWaiting $dom $then
        if {!$first} return
        ::tacky::disco::ask $client $dom [mymethod OnGatewayInfo $dom]
    }

    method OnGatewayInfo {dom stanza} {
        set info [dict create gateway 0 features {}]
        if {[xsearch $stanza -get @type] eq "result"} {
            set gw 0
            foreach c [xsearch $stanza query identity -gather @category] {
                if {$c eq "gateway"} { set gw 1 }
            }
            set info [dict create gateway $gw \
                features [lsort -unique [xsearch $stanza query feature -gather @var]]]
        }
        dict set GwInfo $dom $info
        set waiting [dict getdef $GwWaiting $dom {}]
        dict unset GwWaiting $dom
        foreach then $waiting { {*}$then $info }
    }

    method SendCopy {op feature dom items info} {
        if {![dict get $info gateway] || $feature ni [dict get $info features]} return
        set tag [expr {$op eq "unblock" ? "unblock" : "block"}]
        set payload [j $tag -ns $NS]
        dict set payload children $items
        set jids [lmap it $items { dict get $it attrs jid }]
        $client iq request -type set -to $dom -payload $payload \
            -command [mymethod OnCopyResult $op $dom $jids]
    }

    method OnCopyResult {op dom jids stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        set text [$self ErrorText $stanza "the gateway refused it"]
        jlog warn "blocking: $dom refused the $op of $jids: $text"
        $client emit blocking <GatewayError> -gateway $dom -op $op -jids $jids -error $text
    }

    method OnOperationResult {command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            if {$onerror ne ""} {
                {*}$onerror [$self ErrorText $stanza "Blocking request failed"]
            }
            return
        }
        # A server is not required to also push the change back to the
        # resource that asked for it, so re-fetch instead of guessing at
        # the merge -- one extra round trip, but never out of sync.
        $client iq request -type get \
            -payload [j blocklist -ns $NS] \
            -command [mymethod OnRefreshResult]
        # An empty result: the JSON dispatcher's -command is a prefix that
        # takes one (`... -result`), and without it the reply never forms.
        if {$command ne ""} { {*}$command {} }
    }

    # The server's <text>, or $fallback when it sent none.
    method ErrorText {stanza fallback} {
        set text [dict get [stanza_error $stanza] text]
        if {$text eq ""} { return $fallback }
        return $text
    }

    # The server (or, in principle, another authorized entity) telling us
    # our list changed elsewhere. XEP-0191 requires acking every one of
    # these, valid or not.
    method OnPush {stanza} {
        set from [xsearch $stanza -get @from]
        set own [$client cget -jid]
        set fromOk [expr {
            [jid fromMe $from $own] ||
            ($own ne "" && [jid valid $from]
                && [jid resource $from] eq ""
                && [jid matches-bare $from [jid domain $own]])
        }]
        if {!$fromOk} {
            $self PushError $stanza cancel service-unavailable
            return
        }

        # Only <block/> and <unblock/> are pushes (3.3, 3.4); anything else
        # in the namespace -- a <blocklist/>, an element of our own making --
        # is a bad request, not an unblock.
        set payload [lindex [xsearch $stanza 0] 0]
        set tag [dict get $payload tag]
        if {$tag ni {block unblock} || [dict get $payload ns] ne $NS} {
            $self PushError $stanza modify bad-request
            return
        }
        set jids {}
        set validJid 1
        xsearch $payload item -script it {
            set j_ [xsearch $it -get @jid]
            if {![jid valid $j_]} {
                set validJid 0
            } else {
                lappend jids [Entry $j_]
            }
        }
        # A <block/> names at least one JID (3.2); an empty <unblock/> is
        # "everyone" (3.4).
        if {!$validJid || ($tag eq "block" && [llength $jids] == 0)} {
            $self PushError $stanza modify bad-request
            return
        }

        $self AckIq $stanza
        if {$tag eq "block"} {
            foreach j_ $jids {
                if {![Has $BlockedList $j_]} { lappend BlockedList $j_ }
            }
        } elseif {[llength $jids] == 0} {
            set BlockedList {}
        } else {
            set keep {}
            foreach have $BlockedList {
                if {![Has $jids $have]} { lappend keep $have }
            }
            set BlockedList $keep
        }
        $client emit blocking <Changed> -list $BlockedList
    }

    # Whether an error stanza is the server refusing a stanza of ours
    # because we block its addressee (3.5: <not-acceptable/> with
    # <blocked xmlns='urn:xmpp:blocking:errors'/>). A proc: message.tcl asks
    # it of a bounce, which then fails with reason blocked.
    proc BlockedError {stanza} {
        if {[xsearch $stanza -get @type] ne "error"} { return 0 }
        expr {[llength [xsearch $stanza error blocked -ns urn:xmpp:blocking:errors]] > 0}
    }

    method AckIq {stanza} {
        lassign [xsearch $stanza -get {@from @id}] from id
        set ackArgs [list -type result -id $id]
        if {$from ne ""} { lappend ackArgs -to $from }
        $client write [j iq {*}$ackArgs]
    }

    method PushError {stanza type_ condition} {
        set payload [j error -type $type_ {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
        }]
        $client iq respond -type error -for $stanza -payload $payload
    }
}
