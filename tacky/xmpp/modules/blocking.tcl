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
        tacky blocking report -acc $acc -jid $jid -reason spam|abuse ?-text $t? ?-ids {id ...}?
            RESERVED (0.9.9-alpha6), not implemented: answers "not
            implemented: blocking report (XEP-0377; reserved in the API at
            0.9.9-alpha6)" and sends nothing. It will block the JID with a
            XEP-0377 <report/> inside the <item/> (urn:xmpp:reporting:1),
            naming the reason, the user's text and the reported messages'
            stanza ids.

    Events:
        tacky listen blocking <Changed> -acc $acc $cmd
            Payload: -list $blockedJids (the full, current list)

    A message the server refuses because we block its addressee
    (urn:xmpp:blocking:errors, 3.5) fails with fail_reason blocked
    (message.tcl asks BlockedError of the bounce).
}

snit::type tacky_blocking {
    typevariable NS urn:xmpp:blocking

    variable client
    variable BlockedList {}
    variable Supported 0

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
    }

    # Empty -jid unblocks everyone (XEP-0191 §3.4).
    method unblock {args} {
        array set opts {-jid {} -command "" -onerror ""}
        array set opts $args
        set jids {}
        foreach j_ $opts(-jid) { lappend jids [Entry $j_] }
        $client iq request -type set \
            -payload [j unblock -ns $NS {
                foreach j_ $jids { j item -jid $j_ }
            }] \
            -command [mymethod OnOperationResult $opts(-command) $opts(-onerror)]
    }

    method unblock_all {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        $self unblock -command $opts(-command) -onerror $opts(-onerror)
    }

    # XEP-0377 Spam Reporting, reserved at 0.9.9-alpha6 (reserved.tcl):
    # nothing is sent and urn:xmpp:reporting:1 is not advertised.
    tackymethod report {args} {
        tacky_not_implemented "blocking report" XEP-0377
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
