# tacky roster get -acc $jid
# tacky roster request -acc $jid
# tacky roster item -acc $jid -jid $contactJid ?-name ...? ?-groups ...?
#   -groups changing a gateway's contact's groups is told to the gateway
#   too where it announces https://ns.another.im/folders/0 (TellFolders)
# tacky roster remove -acc $jid -jid $contactJid
# tacky roster subscription -acc $jid -jid $contactJid
# tacky roster subscribe -acc $jid -jid $contact
# tacky roster approve -acc $jid -jid $contact ?-reciprocate 0|1?
#   subscribed, and (since 1.2.22, unless -reciprocate 0) subscribe back
#   when we neither see them nor asked
# tacky roster preapprove -acc $jid -jid $contact   (RFC 6121 3.4; errors
#   when the server did not offer urn:xmpp:features:pre-approval)
# tacky roster unsubscribe -acc $jid -jid $contact
# tacky roster deny -acc $jid -jid $contact
# tacky roster add -acc $jid -jid $contact ?-name ...? ?-groups ...? ?-nick ...? ?-status ...?
#   item + subscribe, and (since 1.2.22) a pre-approval ahead where the
#   server offers urn:xmpp:features:pre-approval; since 1.3.0-rc7 an
#   address with a space, a resource, an empty localpart or a part `jid
#   why` refuses is an error, nothing sent
# tacky roster identify -acc $jid -address $text ?-refresh 0|1? -command $cb
#   What an address is before it is added or opened (identify.tcl): kind
#   invalid | user | gateway | room | service | unreachable | unknown, from
#   the domain's and the bare JID's disco#info, kept a while
#
# XEP-0379 pre-authenticated roster subscription (docs/discovery.md): an
# invitation is a token the account hands out in person -- shown as a QR code
# or sent by any channel -- and a subscribe carrying it is answered without
# asking. No server support is needed; the token lives in the account's
# module state.
# tacky roster invite -acc $jid ?-reusable 0|1? ?-ttl seconds?
#   -> xmpp:me@domain?roster;preauth=TOKEN   (XEP-0147 URI). The token
#   expires after -ttl (7 days by default, 0 never).
# tacky roster invites -acc $jid   -> {{token T reusable 0|1 expires E} ...}
# tacky roster revoke_invite -acc $jid -token T
# tacky roster accept_invite -acc $jid -uri $uri ?-name ...? ?-nick ...?
#   Adds the inviter to the roster and sends subscribe with the token, and
#   approves the inviter's own subscribe when it arrives (-preauth 1 on
#   <Subscribe>).
#   Returns the inviter's bare JID. Errors on a URI that is not a roster
#   query, names no account, or does not decode.
#
# tacky listen roster <Changed> -acc $jid $command
#   -action clear | add | update | remove
#   -jid $contactJid  (present when action is add/update/remove)
#   clear follows every successful fetch: the whole roster stored anew, or
#   (XEP-0237 roster versioning) the server's empty answer that the stored
#   one is current, so a host rereads `roster get` the same way either time.
#
# tacky listen roster <Subscribe> -acc $jid $command
#   -jid $contactJid
#   -type subscribe | subscribed | unsubscribe | unsubscribed
#   -nick $nick      the XEP-0172 nick the stanza carried, or ""; a
#                    subscribe's is also kept as the person's carried nick
#                    (nick.tcl), which names their chat row while the
#                    roster has no name for them
#   -status $text    the <status/> line, or ""
#   -preauth 0|1     1 when a subscribe was approved (and reciprocated)
#                    here without asking: it carried one of our tokens,
#                    came from an inviter whose invitation we accepted, or
#                    from a user of a transport we are subscribed to
#                    (XEP-0100: its domain a bare domain JID in the roster
#                    at to or both; not one the account blocks), answered
#                    with subscribed and, unless we have or asked for their
#                    presence, a subscribe back
#   -reason $why     why a subscribe came pre-approved (since 1.2.1):
#                    `expected` (an inviter whose invitation we accepted),
#                    `token` (one of our invitation tokens), `transport` (a
#                    transport's user), `asked` (since 1.2.22: someone we
#                    see, asked first or pre-approved, asking back; never
#                    one the account blocks), `room` (since 1.3.0-rc7: a
#                    room or channel of ours, never a contact request: a
#                    MUX one's approved unasked, another room's left
#                    unanswered); "" with -preauth 0
#   A subscribe repeated with the same nick and status inside 60 s is the
#   same question and is said once (a transport repeats its contacts'
#   pending requests at every login); approve, deny or any other type from
#   the JID lets the next one through.

namespace eval ::tacky {}
# Percent-decoding for the xmpp: URIs invitations and device links travel as
# (RFC 5122 over RFC 3986 2.1): every %XX is the byte it names, the bytes are
# UTF-8, and nothing else changes -- a + is a +, a backslash a backslash
# (the text is data, never run through subst). A % not followed by two hex
# digits, or bytes that are not UTF-8, is an error: a URI that does not
# decode is not guessed at.
proc ::tacky::UriDecode {s} {
    set bytes [encoding convertto utf-8 $s]
    set out ""
    set at 0
    while {[set pct [string first % $bytes $at]] >= 0} {
        append out [string range $bytes $at [expr {$pct - 1}]]
        set hex [string range $bytes [expr {$pct + 1}] [expr {$pct + 2}]]
        if {![regexp {^[0-9A-Fa-f]{2}$} $hex]} {
            error "malformed percent-encoding in \"$s\""
        }
        append out [binary format c [scan $hex %x]]
        set at [expr {$pct + 3}]
    }
    append out [string range $bytes $at end]
    if {[catch {encoding convertfrom -profile strict utf-8 $out} text]} {
        error "percent-encoding in \"$s\" is not UTF-8"
    }
    return $text
}

# The inverse, for building one: everything but RFC 3986's unreserved
# characters is escaped, so a base64 token's + / = and a JID's @ survive
# any reader of the query, however it treats them.
proc ::tacky::UriEncode {s} {
    set out ""
    foreach byte [split [encoding convertto utf-8 $s] ""] {
        if {[regexp {^[A-Za-z0-9._~-]$} $byte]} {
            append out $byte
        } else {
            binary scan $byte cu n
            append out [format %%%02X $n]
        }
    }
    return $out
}

# A JID as the path of an xmpp: URI (RFC 5122 2.2): in the localpart and the
# resourcepart every ASCII character the RFC's nodeid does not take is
# percent-encoded (`#`, `%`, `\`, `/`, a space ..), the rest, a letter outside
# ASCII too (an IRI), stands, as does the domain. An ordinary JID is itself; a
# room's or a user's at a Matrix gateway (`#x%srv@G`, megolm-0 1.1) is not.
proc ::tacky::XmppUriPath {jid} {
    variable UriPathMap
    if {![info exists UriPathMap]} {
        set UriPathMap {}
        for {set i 0} {$i < 128} {incr i} {
            set c [format %c $i]
            if {![regexp {^[A-Za-z0-9._~!$()*+,;=-]$} $c]} { lappend UriPathMap $c [format %%%02X $i] }
        }
    }
    set slash [string first / $jid]
    set bare [if {$slash >= 0} {string range $jid 0 $slash-1} else {string cat $jid}]
    set out ""
    set at [string first @ $bare]
    if {$at >= 0} { append out [string map $UriPathMap [string range $bare 0 $at-1]] @ }
    append out [string range $bare $at+1 end]
    if {$slash >= 0} { append out / [string map $UriPathMap [string range $jid $slash+1 end]] }
    return $out
}

# The JID of such a path, for a reader that also meets the raw form earlier
# versions wrote: one that does not decode is the JID as it is.
proc ::tacky::XmppUriPathJid {path} {
    if {[catch {::tacky::UriDecode $path} jid]} { return $path }
    return $jid
}

# The address a link, a QR code or an invitation names (percent-decoded), as
# the prepared JID it is, or an error: these are a stranger's words shown to
# the user, so they are held to `jid why` (PRECIS: no bidi override, nothing
# invisible), as a typed address is, and not to `jid valid` alone, which is
# for what a server let through. With BARE 1 the resource is let go first.
# Refused too (RFC 5122 2.8.1, it must conform once decoded): a %3F after
# the domain, which would read as Tacky's own ?query (jid.tcl), and a port
# (5.2; RFC 7622 3.2 has a `:` only inside an IPv6 literal).
proc ::tacky::LinkJid {raw {bare 0}} {
    if {[jid valid $raw] && [jid query $raw] eq ""} {
        if {$bare} { set raw [jid bare $raw] }
        if {[jid why $raw] eq "" && ![catch {jid norm $raw} address] && [jid valid $address]} {
            set domain [jid domain $address]
            if {[string first : $domain] < 0 || [regexp {^\[[0-9A-Fa-f:.]+\]$} $domain]} {
                return $address
            }
        }
    }
    error "not an address: \"$raw\""
}

# The room an invitation received names, prepared, or an error. Rooms are named
# by servers that go by stringprep, whose names PRECIS may refuse (a heart, a
# snowman): an invitation to one stands. Refused is what makes one address look
# like another: an invisible or a direction-changing character.
proc ::tacky::InvitedRoom {raw} {
    if {![jid valid $raw] || [jid query $raw] ne "" || [catch {jid norm [jid bare $raw]} room] || ![jid valid $room]
            || [string first : [jid domain $room]] >= 0
            || [regexp {[\u00AD\u034F\u061C\u115F\u1160\u17B4\u17B5\u180B-\u180F\u200B-\u200F\u202A-\u202E\u2060-\u206F\u3164\uFE00-\uFE0F\uFEFF\uFFA0]} $room]} {
        error "not an address: \"$raw\""
    }
    return $room
}

# An RFC 5122 xmpp: URI, parsed the one way every reader here uses (roster
# invitations, account.tcl's device links):
#
#   xmpp:[//authority/]path[?querytype[;key=value]*][#fragment]
#
# -> {authority A jid J action Q params {key value ...} fragment F}, each
# part percent-decoded; jid is the path as it is (LinkJid checks and prepares it),
# action the query type, "" without a query. The scheme is case-blind; a
# pair splits at its first =, so an unescaped base64 = stays in the value;
# a pair without = is a key with an empty value; an empty pair is skipped.
# Errors on anything that is not such a URI, or that does not decode.
proc ::tacky::XmppUri {uri} {
    set uri [string trim $uri]
    set fragment ""
    set hash [string first # $uri]
    if {$hash >= 0} {
        set fragment [::tacky::UriDecode [string range $uri [expr {$hash + 1}] end]]
        set uri [string range $uri 0 [expr {$hash - 1}]]
    }
    if {![regexp -nocase {^xmpp:(.*)$} $uri -> rest]} {
        error "not an xmpp: URI"
    }
    set authority ""
    if {[string range $rest 0 1] eq "//"} {
        # xmpp://authority/path: the authority is the account to act from.
        set slash [string first / $rest 2]
        if {$slash < 0} { error "not an xmpp: URI" }
        set authority [::tacky::UriDecode [string range $rest 2 [expr {$slash - 1}]]]
        set rest [string range $rest [expr {$slash + 1}] end]
    }
    set q [string first ? $rest]
    if {$q < 0} {
        set path $rest
        set query ""
    } else {
        set path [string range $rest 0 [expr {$q - 1}]]
        set query [string range $rest [expr {$q + 1}] end]
    }
    set pairs [split $query ";"]
    set action [::tacky::UriDecode [lindex $pairs 0]]
    set params {}
    foreach pair [lrange $pairs 1 end] {
        if {$pair eq ""} continue
        set eq [string first = $pair]
        if {$eq < 0} {
            set k [::tacky::UriDecode $pair]
            set v ""
        } else {
            set k [::tacky::UriDecode [string range $pair 0 [expr {$eq - 1}]]]
            set v [::tacky::UriDecode [string range $pair [expr {$eq + 1}] end]]
        }
        if {![dict exists $params $k]} { dict set params $k $v }
    }
    dict create authority $authority jid [::tacky::UriDecode $path] \
        action $action params $params fragment $fragment
}

if 0 {
    tacky_roster - manages XMPP roster (contact list).

    Writes the stanza's own fields to storage (no intermediary item dicts);
    it reads them off the node with xsearch and never sees XML.
    Fires events via $client emit for change notification.

    Usage:
        Instantiated by Client, not directly.
        $client roster get                                  - return full roster from local store
        $client roster request                              - request roster from server
        $client roster item -jid $jid ?-name ...? ?-groups ...? - add or update contact
        $client roster remove -jid $jid                     - remove contact
        $client roster subscription -jid $jid               - query subscription state

    Events (via $client emit roster ...):
        <Changed> -action clear                     - full roster replaced, or
                                                      confirmed current (XEP-0237)
        <Changed> -action add -jid <jid>            - item added
        <Changed> -action update -jid <jid>         - item updated
        <Changed> -action remove -jid <jid>         - item removed
}

tacky::type tacky_roster {
    variable client
    # The timer of a get held for the server's own features (OnReady), "".
    variable FeaturesWait ""
    # 1 when an interruption cut that wait short: the get is owed to the
    # resumed stream, which no <Ready> announces.
    variable Owed 0
    # How long a get at Ready waits for the server's own post-auth features
    # when they may still be coming (PostAuthFeaturesUnknown).
    typevariable FEATURES_WAIT_MS 1500

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client iq handler set jabber:iq:roster [mymethod OnPush]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self conn:<Features> [mymethod OnFeatures]
        $client bus subscribe $self <Disconnect> [mymethod Forget]
        $client bus subscribe $self <Interrupted> [mymethod OnInterrupted]
        $client bus subscribe $self <Resumed> [mymethod OnResumed]
    }

    destructor {
        catch {tacky::clock after cancel $FeaturesWait}
        catch {$client bus unsubscribe $self}
    }

    # The roster get of a new session. RFC 6121 §2.6.1: `ver` MUST NOT go to
    # a server that did not advertise roster versioning. A session bound
    # inside SASL2 (XEP-0386 Bind 2) is ready before the server's own
    # post-authentication features, which Prosody sends right behind the
    # <success/> and ejabberd after the bind (ejabberd also lists rosterver
    # before authentication, which the session carries: StreamHas knows at
    # once). Where it cannot know yet, the get waits for those features, up
    # to FEATURES_WAIT_MS, and then goes with `ver` when they name
    # versioning: a get sent at once without it would fetch, clear and
    # re-announce the whole roster on every Prosody login, and one with it
    # would go to a server that may not version.
    method OnReady {args} {
        $self StopWaiting
        set Owed 0
        # An anonymous account has no roster to read.
        if {![catch {$client anonymous} anon] && $anon} return
        if {[$self StreamHas urn:xmpp:features:rosterver] || ![$self PostAuthFeaturesUnknown]} {
            $self request
            return
        }
        set FeaturesWait [tacky::clock after $FEATURES_WAIT_MS [mymethod FeaturesCame]]
    }

    method OnFeatures {args} {
        if {$FeaturesWait ne ""} { $self FeaturesCame }
    }

    method FeaturesCame {} {
        $self StopWaiting
        $self request
    }

    method OnInterrupted {args} {
        if {$FeaturesWait ne ""} { set Owed 1 }
        $self StopWaiting
    }

    method OnResumed {args} {
        if {!$Owed} return
        set Owed 0
        $self request
    }

    method Forget {args} {
        set Owed 0
        $self StopWaiting
        set Identified {}
    }

    method StopWaiting {args} {
        if {$FeaturesWait ne ""} {
            tacky::clock after cancel $FeaturesWait
            set FeaturesWait ""
        }
    }

    # The account's store and storage id, where the roster lives as typed rows.
    method S {} { $client store }
    method A {} { $client account_id }

    # Return full roster from local store
    tackymethod get {args} {
        set results {}
        foreach item [[$self S] roster_items [$self A]] {
            lappend results [Shape $item]
        }
        return $results
    }

    # One contact's item in the shape `get` lists it, "" for a stranger:
    # a lookup by the table's key, for a caller that holds one JID (the
    # chat list's row on every presence change) and must not walk the
    # whole roster for it.
    method itemOf {jid} {
        set item [[$self S] roster_item [$self A] [jid norm $jid]]
        if {$item eq ""} { return "" }
        return [Shape $item]
    }

    proc Shape {item} {
        list jid [dict get $item jid] name [dict get $item name] \
            subscription [dict get $item subscription] ask [dict get $item ask] \
            approved [dict get $item approved] \
            groups [lsort [dict get $item groups]]
    }

    # The display name of one contact, "" for a stranger or an item that has
    # none. For a caller holding a bare JID that wants what the chat list
    # would show beside it -- a forward's header names its author this way --
    # without walking the whole list.
    method nameOf {jid} {
        set item [[$self S] roster_item [$self A] [jid norm $jid]]
        if {$item eq ""} { return "" }
        return [dict get $item name]
    }

    # The groups of one stored item, sorted; empty for a stranger.
    method Groups {jid} {
        set item [[$self S] roster_item [$self A] $jid]
        if {$item eq ""} { return {} }
        return [lsort [dict get $item groups]]
    }

    # Whether the server's post-authentication stream features named $ns
    # (urn:xmpp:features:rosterver, urn:xmpp:features:pre-approval).
    method StreamHas {ns} {
        if {[catch {$client conn features} have]} { return 0 }
        expr {$ns in $have}
    }

    # Whether the server's own post-authentication features may not be
    # known yet: a session bound inside SASL2 (XEP-0386 Bind 2), whose
    # features after the bind come after Ready if at all, or a list that is
    # the pre-authentication one (a SASL offer among them).
    method PostAuthFeaturesUnknown {} {
        if {![catch {$client conn status} st] && [dict exists $st link bind2]
                && [string is true -strict [dict get $st link bind2]]} {
            return 1
        }
        if {[catch {$client conn features} have]} { return 0 }
        foreach ns {urn:xmpp:sasl:2 urn:ietf:params:xml:ns:xmpp-sasl} {
            if {$ns in $have} { return 1 }
        }
        return 0
    }

    # Request roster from server. RFC 6121 2.6.1: `ver` goes only to a
    # server that advertised roster versioning, and it is "" when nothing
    # is stored yet (2.6.2), which asks for the whole roster and a version.
    # The get at a new session's Ready waits for the server's own features
    # when they may still be coming (OnReady).
    method request {args} {
        set verAttr {}
        if {[$self StreamHas urn:xmpp:features:rosterver]} {
            dict set verAttr -ver [[$self S] roster_version [$self A]]
        }
        $client iq request \
            -payload [j query -ns jabber:iq:roster {*}$verAttr] \
            -command [mymethod OnResult [dict getdef $args -command ""] \
                [tacky_onerror $client roster request \
                        [dict getdef $args -command ""] [dict getdef $args -onerror ""]]]
    }

    # Add or update a roster item (atomic replace per RFC 6121 2.4): what the
    # call leaves out is what the stored item has, so -groups alone keeps the
    # name and -name alone keeps the groups; -name "" clears the name.
    method item {args} {
        set jid [jid norm [dict get $args -jid]]
        array set opts [dict remove $args -jid]
        set before [$self Groups $jid]
        set told [info exists opts(-groups)]
        if {!$told} {
            set opts(-groups) $before
        }
        if {![info exists opts(-name)]} {
            set opts(-name) [$self nameOf $jid]
        }

        set itemAttrs [list -jid $jid]
        if {$opts(-name) ne ""} {
            lappend itemAttrs -name $opts(-name)
        }

        $client iq request -type set -payload [j query -ns jabber:iq:roster {
            j item {*}$itemAttrs {
                foreach group $opts(-groups) {
                    j group -body $group
                }
            }
        }]
        if {$told && [lsort -unique $opts(-groups)] ne $before} {
            $self TellFolders $jid [lsort -unique $opts(-groups)]
        }
    }

    # A gateway's chat put in other groups by the user (roster item
    # -groups, bookmarks set_groups) is told to its gateway, when the
    # gateway announces https://ns.another.im/folders/0, so the folders on
    # the other network follow (docs/protocol/folders-0.md): <folders
    # jid/> with the chat's whole list of groups, one <folder/> each. Only
    # a gateway the account is registered with (transportUser, as the
    # blocklist's copies) is asked or told. A refusal is logged; the
    # gateway's next sync puts the groups back as the other network has
    # them.
    typevariable FOLDERS_NS https://ns.another.im/folders/0
    method TellFolders {jid groups} {
        set bare [jid norm [jid bare $jid]]
        if {[string first @ $bare] < 0 || ![$self transportUser $bare]} return
        set dom [jid domain $bare]
        if {[catch {::tacky::disco::ask $client $dom \
                [mymethod OnFoldersInfo $dom $bare $groups]} err]} {
            jlog warn "roster: the groups of $bare not told to $dom: $err"
        }
    }

    method OnFoldersInfo {dom bare groups stanza} {
        if {[xsearch $stanza -get @type] ne "result"} return
        if {$FOLDERS_NS ni [xsearch $stanza query feature -gather @var]} return
        $client iq request -type set -to $dom \
            -payload [j folders -ns $FOLDERS_NS -jid $bare {
                foreach g $groups { j folder -body $g }
            }] \
            -command [mymethod OnFoldersResult $dom $bare]
    }

    method OnFoldersResult {dom bare stanza} {
        if {[xsearch $stanza -get @type] ne "error"} return
        set text [xsearch $stanza error text -get body]
        if {$text eq ""} { set text [lindex [xsearch $stanza error * -gather tag] 0] }
        jlog warn "roster: $dom refused the groups of $bare: $text"
    }

    # Return subscription state for a JID (none/to/from/both or "" if absent)
    tackymethod subscription {args} {
        set jid [jid norm [dict get $args -jid]]
        set item [[$self S] roster_item [$self A] $jid]
        expr {$item eq "" ? "" : [dict get $item subscription]}
    }

    # Whether $bare is a user of a transport we are subscribed to
    # (XEP-0100), as mod_block_strangers's allow_transports: it has a node,
    # and its domain is a bare domain JID in the roster at subscription to
    # or both, the account being registered with and subscribed to that
    # gateway. The user itself need not be a roster item: a gateway pushing
    # its contacts by XEP-0356 roster privilege leaves them at none. A
    # gateway at from or none vouches for nobody. The stranger rule
    # (message StrangerBlocked) and the subscription auto-approval
    # (OnSubscription) both ask this.
    method transportUser {bare} {
        set at [string first @ $bare]
        if {$at < 0} { return 0 }
        set domain [string range $bare [expr {$at + 1}] end]
        if {$domain eq "" || [string first / $domain] >= 0} { return 0 }
        if {[catch {$self subscription -jid $domain} sub]} { return 0 }
        expr {$sub in {to both}}
    }

    # Whether this account asked for $bare's presence and has no answer
    # yet: a roster item at ask="subscribe" (RFC 6121 2.1.2.2), whatever its
    # subscription. The stranger rule (message IsStranger) admits it: the
    # account reached out.
    method askedFor {bare} {
        if {[catch {[$self S] roster_item [$self A] [jid norm $bare]} item]} { return 0 }
        expr {$item ne "" && [dict getdef $item ask ""] eq "subscribe"}
    }

    # Remove a roster item
    method remove {args} {
        set jid [jid norm [dict get $args -jid]]
        $client iq request -type set -payload [j query -ns jabber:iq:roster {
            j item -jid $jid -subscription remove
        }]
    }

    # The answer to `request`: a tokened call hears $command with "" once the
    # roster is stored (or the server said nothing changed), or $onerror
    # with the refusal.
    #
    # A fetch that fails (an error, the IQ layer's timeout, a store that
    # will not take the answer) publishes roster:<Unavailable> on the bus
    # (bus only: nothing changed for a host to reread): a module waiting for
    # this session's roster (pubsub's held -contacts events) stops waiting
    # and judges by the stored one, which is all there is.
    method OnResult {command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            $client bus publish roster:<Unavailable>
            if {$onerror ne ""} {
                {*}$onerror "Could not fetch the roster: [stanza_error_text $stanza]"
            }
            return
        }
        if {[catch {$self StoreResult $stanza} err opts]} {
            $client bus publish roster:<Unavailable>
            return -options $opts $err
        }
        if {$command ne ""} { {*}$command "" }
    }

    # Whether a roster fetch ever answered for this account (module state
    # `roster filed`): an empty roster is then known to be one (message.tcl
    # DomainsTold).
    method filed {} {
        expr {![catch {[$self S] module_get_text [$self A] roster filed} v] && $v eq "1"}
    }
    method FiledOp {} { ::tacky::core::storage::op_module_put_text [$self A] roster filed 1 }

    # Handle roster query result (full roster)
    method StoreResult {stanza} {
        set type_ [xsearch $stanza -get @type]

        # Server returned an error (e.g. item-not-found, internal-server-error)
        if {$type_ eq "error"} {
            return
        }

        # XEP-0237 / RFC 6121 2.6.3: an empty IQ-result (no query child)
        # to a versioned fetch means the stored roster is current, or that
        # what changed follows as pushes; the rows and the version stay.
        # It is announced as a full fetch is, so a host that rebuilds its
        # contact list on clear does so after every successful fetch.
        if {[llength [xsearch $stanza query]] == 0} {
            if {![$self filed]} { [$self S] commit [list [$self FiledOp]] }
            $client emit roster <Changed> -action clear
            return
        }

        # One group: the old roster goes and the new one lands together.
        set ops [list [$self FiledOp] [::tacky::core::storage::op_roster_clear [$self A]] \
                      [::tacky::core::storage::op_roster_version [$self A] [xsearch $stanza query -get @ver]]]

        xsearch $stanza query item -script itemNode {
            set raw [xsearch $itemNode -get @jid]
            if {![jid valid $raw]} {
                jlog error "Ignoring roster item with JID '$raw'" -stanza $itemNode
                continue
            }
            set subscription [xsearch $itemNode -get @subscription]
            if {$subscription eq ""} {
                dict set itemNode attrs subscription none
            }

            # In a roster result, ignore invalid subscription values
            if {$subscription ni {none to from both ""}} {
                jlog error "Ignoring subscription='$subscription' for [xsearch $itemNode -get @jid]" -stanza $itemNode
                dict set itemNode attrs subscription none
            }

            lappend ops [$self ItemOp $itemNode]
        }
        [$self S] commit $ops

        $client emit roster <Changed> -action clear
    }

    # Handle roster push (single item update from server)
    method OnPush {stanza} {
        # RFC 6121 2.1.6: MUST ignore unless from is absent or matches
        # the user's bare JID. Ignored, but a get or set is still answered
        # (RFC 6120 8.2.3): service-unavailable, as for a namespace nobody
        # here handles, so it learns nothing of the roster.
        set from [xsearch $stanza -get @from]
        if {![jid fromMe $from [$client cget -jid]]} {
            $client iq respond -for $stanza -type error \
                -payload [::tacky::xmpp::fail::error_node service-unavailable]
            return
        }

        # Respond to the push with an empty result (RFC 6121 2.1.6)
        $client iq respond -for $stanza

        xsearch $stanza query item -script itemNode {
            # An item we cannot parse is skipped like one with a bad
            # subscription: a throw here would abandon the rest of the push.
            set raw [xsearch $itemNode -get @jid]
            if {![jid valid $raw]} {
                jlog error "Ignoring roster item with JID '$raw'" -stanza $itemNode
                continue
            }
            set jid [jid norm $raw]
            set subscription [xsearch $itemNode -get @subscription]
            if {$subscription eq ""} {
                set subscription none
            }

            # In a roster push, skip items with an invalid subscription. A
            # return here would abandon the rest of a multi-item push.
            if {$subscription ni {none to from both remove}} {
                jlog error "Ignoring subscription='$subscription' for $jid" -stanza $itemNode
                continue
            }

            if {$subscription eq "remove"} {
                [$self S] commit [list [::tacky::core::storage::op_roster_remove [$self A] $jid]]
                $client emit roster <Changed> -action remove -jid $jid
            } else {
                set old [[$self S] roster_item [$self A] $jid]
                $self StoreItem $itemNode
                if {$old ne ""} {
                    $client emit roster <Changed> -action update -jid $jid
                } else {
                    $client emit roster <Changed> -action add -jid $jid
                }
                if {$subscription eq "both" && $old ne ""
                        && [dict get $old subscription] in {to from}} {
                    $self PresenceOnMutual $jid
                }
            }
        }

        # The version last: it claims the items above are applied.
        [$self S] commit [list [::tacky::core::storage::op_roster_version [$self A] \
            [xsearch $stanza query -get @ver]]]
    }

    # The subscribe stanza, with what the other side's request card shows:
    # our nick (XEP-0172 §4.1: a subscription request SHOULD carry it) and
    # a line of text, when given. -nick left empty is our own nick, the
    # published one, else our vCard's NICKNAME (Conversations, Gajim and
    # Dino cannot read our PEP nick before approving). Only a
    # subscribe carries it, never a broadcast presence (§4.4 MUST NOT).
    # -preauth adds the XEP-0379 token.
    method SubscribeStanza {jid args} {
        array set opts {-nick "" -status "" -preauth ""}
        array set opts $args
        if {$opts(-nick) eq ""} { set opts(-nick) [$self OwnNick] }
        j presence -type subscribe -to $jid {
            if {$opts(-status) ne ""} { j status -body $opts(-status) }
            if {$opts(-nick) ne ""} { j nick -ns http://jabber.org/protocol/nick -body $opts(-nick) }
            if {$opts(-preauth) ne ""} { j preauth -ns urn:xmpp:pars:0 -token $opts(-preauth) }
        }
    }

    # The nick we go by: our published PEP nick, else our vCard NICKNAME,
    # else "".
    method OwnNick {} {
        set own [$client bare]
        if {[catch {$client nick get -jid $own} nick]} { set nick "" }
        if {[string trim $nick] eq "" && [catch {$client vcard nick} nick]} { set nick "" }
        string trim $nick
    }

    method subscribe {args} {
        set jid [jid norm [dict get $args -jid]]
        $client write [$self SubscribeStanza $jid {*}[dict remove $args -jid -acc]]
    }

    # Accepting a request is one action (since 1.2.22; docs.modernxmpp.org,
    # as Conversations and Dino do): we
    # let them see us, and ask to see them back unless we already do or
    # have asked (RFC 6121 3.1), so the subscription ends at both with no
    # second question on either side -- their client answers our subscribe
    # unasked (OnSubscription's `asked`, or their server's pre-approval).
    # -reciprocate 0 only grants: the one-way "share my status".
    method approve {args} {
        set jid [jid norm [dict get $args -jid]]
        $self Grant $jid
        # Their request answered: the chat says so (Notice), where it holds
        # the request unanswered.
        if {[dict getdef [$self LastNotice $jid] type ""] eq "subscription_request"} {
            $self Notice $jid subscription_approved
        }
        if {[string is false -strict [dict getdef $args -reciprocate 1]]} return
        if {![$self SeesOrAsked $jid]} {
            $client write [$self SubscribeStanza $jid]
        }
    }

    # subscribed to $jid, and the question forgotten: what every approval
    # sends, the module's own unasked ones (expected, token, transport,
    # asked) with no notice and no subscribe back of approve's.
    method Grant {jid} {
        unset -nocomplain AskedAt($jid)
        $client write [j presence -type subscribed -to $jid]
    }

    # -- Subscription notices (since 1.2.22) ---------------------------------
    #
    # A contact request is a row of the
    # chat, not a pseudo-row that goes once answered, so the chat stays with
    # the request in its history. Notices (message.tcl "Notices") of type
    #   subscription_request  {status S nick N}: their request, asked of the
    #                          host (not one answered unasked), with its line
    #   subscription_approved {}: we accepted it (`approve` while the chat's
    #                          newest such notice is the request)
    #   subscription_accepted {}: they accepted ours (their subscribed while
    #                          we have an item for them), unless we accepted
    #                          theirs first (the newest is approved)
    # stored with `type` first, which messagestore's tail reads: these date
    # and preview a chat (lastMessage), unlike other notices; never unread
    # or notified. Not for a JID without a localpart or a transport's user,
    # whose gateway adds its contacts in hundreds (but the request of a mail
    # gateway's stranger, TransportJudged). A request the server
    # repeats at each login (RFC 6121 3.1.3) is one row: not stored again
    # while the newest is that request with the same line.
    method LastNotice {jid} {
        if {[catch {$client message messagestore lastSubscriptionNotice $jid} n]} { return "" }
        return $n
    }

    method Notice {jid kind args} {
        if {[string first @ $jid] < 0} return
        if {[$self transportUser $jid] && !($kind eq "subscription_request"
                && [$self MailDomain [jid domain $jid]])} return
        set notice [dict create type $kind {*}$args]
        set msg [dict create timestamp [tacky::clock microseconds] chat_jid $jid \
            from_jid "" body "" server_status "" notice $notice]
        if {[catch {
            set inserted [dict get [$client message messagestore store [list $msg]] inserted]
            if {[llength $inserted]} {
                $client emit message <New> -jid $jid \
                    -message [lindex [$client message messagestore get ids $jid $inserted] 0]
                $client message EmitTail $jid
            }
        } err]} {
            jlog warn "roster: the $kind notice for $jid was not stored: $err"
        }
    }

    # Their request, as a notice, unless it is the one the chat holds.
    method RequestNotice {jid status nick} {
        set last [$self LastNotice $jid]
        if {[dict getdef $last type ""] eq "subscription_request"
                && [dict getdef $last status ""] eq $status} return
        $self Notice $jid subscription_request status $status nick $nick
    }

    # They accepted our request: said once, and not after we accepted theirs.
    method AcceptedNotice {jid} {
        if {[[$self S] roster_item [$self A] $jid] eq ""} return
        set last [dict getdef [$self LastNotice $jid] type ""]
        if {$last in {subscription_approved subscription_accepted}} return
        $self Notice $jid subscription_accepted
    }

    # Whether we have $jid's presence or asked for it: a roster item at to
    # or both, or at ask="subscribe" (RFC 6121 2.1.2.2).
    method SeesOrAsked {jid} {
        set item [[$self S] roster_item [$self A] $jid]
        expr {$item ne "" && ([dict get $item subscription] in {to both}
            || [dict get $item ask] eq "subscribe")}
    }

    # Whether a subscribe from $bare is one we expect, answered here
    # without a question: we have their presence or asked
    # for it (subscription to or both, ask="subscribe"), or pre-approved
    # them (approved='true', which a server that holds pre-approvals
    # answers itself and should not deliver at all). Someone the account
    # blocks never is; a stranger -- no such item -- stays a question.
    method ExpectsAsk {bare} {
        set item [[$self S] roster_item [$self A] $bare]
        if {$item eq ""} { return 0 }
        if {[dict get $item subscription] ni {to both}
                && [dict get $item ask] ne "subscribe"
                && ![dict get $item approved]} {
            return 0
        }
        if {[catch {$client blocking covers $bare} blocked] || $blocked} { return 0 }
        return 1
    }

    # RFC 6121 3.4: approve a subscription before it is asked for, so the
    # contact's subscribe is answered by the server without a question.
    # Only a server that advertised urn:xmpp:features:pre-approval holds
    # one (3.4.1: a client MUST NOT send it otherwise); the roster item
    # then carries approved='true'. `deny` cancels it (3.4.2).
    tackymethod preapprove {args} {
        set jid [jid norm [dict get $args -jid]]
        if {![$self StreamHas urn:xmpp:features:pre-approval]} {
            error "the server does not support subscription pre-approval"
        }
        $client write [j presence -type subscribed -to $jid]
        return ""
    }

    method unsubscribe {args} {
        set jid [jid norm [dict get $args -jid]]
        $client write [j presence -type unsubscribe -to $jid]
    }

    method deny {args} {
        set jid [jid norm [dict get $args -jid]]
        unset -nocomplain AskedAt($jid)
        if {[$client has chatmail]} { catch {$client chatmail Refused $jid} }
        $client write [j presence -type unsubscribed -to $jid]
    }

    # Adding a contact is one action (since 1.2.22): the item, our request
    # for their presence, and -- where the server holds pre-approvals
    # (urn:xmpp:features:pre-approval, RFC 6121 3.4) -- our approval of
    # theirs ahead, so their accepting ends the subscription at both with
    # no question here; without it OnSubscription answers their subscribe
    # unasked (`asked`: we asked first). Not ahead for a JID without a
    # localpart (a gateway or service, approved when its own subscribe
    # comes: see Expect), a transport's user (approved as one), one we
    # already let see us, or one that is expected anyway.
    method add {args} {
        $self AddableOrError [dict get $args -jid]
        set jid [jid norm [dict get $args -jid]]
        $self item {*}[dict remove $args -nick -status -preauth]
        if {[$self PreapproveOnAdd $jid]} {
            $client write [j presence -type subscribed -to $jid]
        } elseif {[info exists AskedAt($jid)]} {
            # Their request, told to the host, waits for our answer, and a
            # server without pre-approvals has no other way to hear it.
            $self Grant $jid
        }
        $self subscribe -jid $jid {*}[dict remove $args -jid -acc -name -groups]
    }

    method PreapproveOnAdd {jid} {
        if {![$self StreamHas urn:xmpp:features:pre-approval]} { return 0 }
        if {[string first @ $jid] < 0} { return 0 }
        if {[$self transportUser $jid]} { return 0 }
        if {[dict exists [$self Expected] $jid]} { return 0 }
        set item [[$self S] roster_item [$self A] $jid]
        if {$item ne "" && ([dict get $item subscription] in {from both}
                || [dict get $item approved])} {
            return 0
        }
        return 1
    }

    # Handle incoming subscription presence (called from client OnStanza)
    method OnSubscription {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from eq ""} return
        set type_ [xsearch $stanza -get @type]
        set bare [jid norm [jid bare $from]]
        set nick [string trim [xsearch $stanza nick -ns http://jabber.org/protocol/nick -get body]]
        set status [string trim [xsearch $stanza status -get body]]
        set preauth ""
        # XEP-0172 §4.2: the nick a subscribe carries names the person while
        # the roster does not (nick.tcl's carried nick), whoever answers it
        # and however: approved here unasked (a token, a transport's user)
        # or by the host with or without a name of its own.
        if {$type_ eq "subscribe" && $nick ne ""
                && [catch {$client nick Heard $bare $nick} err]} {
            jlog warn "nick: the nick $bare's subscribe carried was not kept: $err"
        }
        if {$type_ eq "subscribe"} {
            set token [xsearch $stanza preauth -ns urn:xmpp:pars:0 -get @token]
            # A mail gateway says of a request too whether it is a contact's
            # (mail-0.md; CarrierSays goes by it).
            set mail [xsearch $stanza mail -ns https://ns.another.im/mail/0 -get node]
            if {$mail ne "" && [$client has chatmail]} { catch {$client chatmail NoteContact $stanza $mail} }
            set room [$self RoomAsks $bare]
            if {$room ne ""} {
                # A room or channel we are in is no person: never a contact
                # request, nor its notice. A MUX
                # one is approved unasked (RFC 6121 3.1.3: it ends the
                # server's pending request, else repeated at every sign-in),
                # a plain MUC room left unanswered.
                if {$room eq "mux"} { $self Grant $bare }
                $client emit roster <Subscribe> -jid $bare -type $type_ \
                    -nick $nick -status $status -preauth 1 -reason room
                return
            } elseif {[$self TakeExpected $bare]} {
                # An inviter whose invitation we accepted asks back.
                set preauth expected
                $self Grant $bare
            } elseif {$token ne "" && [$self TakeInvite $token]} {
                # Ours: they were invited, so approve, add them, and ask for
                # their presence back, all without a question.
                set preauth token
                $self Grant $bare
                set nameArgs {}
                if {$nick ne ""} { lappend nameArgs -name $nick }
                $self item -jid $bare {*}$nameArgs
                $self subscribe -jid $bare
            } elseif {[set word [$self CarrierSays $bare]] eq "approve"} {
                # A contact a module that carries its chats vouches for (a
                # mail gateway's contact whose SecureJoin with this account
                # is finished): the gateway asks on its behalf, as a
                # subscribed transport's does.
                $self TransportApprove $bare $nick $status
                return
            } elseif {$word eq "wait"} {
                # The exchange that would vouch for them still runs: the
                # question waits for its end (Reconsider).
                dict set Waiting $bare [list $nick $status]
                return
            } elseif {[$self ExpectsAsk $bare]} {
                # Asked back by someone we asked first (or see, or
                # pre-approved): the other half of a contact both sides
                # want, answered without a second question.
                set preauth asked
                $self Grant $bare
            } elseif {[$self TransportAsks $bare]} {
                # A subscribed transport's user (XEP-0100): approved without a
                # question only once the domain says it is a gateway (disco
                # identity category gateway), which a plain server we happen
                # to be subscribed to does not (otherwise anyone on that server
                # would become a contact, and a contact's file offer is fetched
                # unasked). Asked as usual
                # when it is not, or does not answer.
                set domain [string range $bare [expr {[string first @ $bare] + 1}] end]
                $self IfGateway $domain \
                    [mymethod TransportJudged $bare $nick $status] \
                    [mymethod Asked $bare $type_ $nick $status ""]
                return
            }
        }
        $self Asked $bare $type_ $nick $status $preauth
    }

    # What a carrier (message.tcl "Carriers") says of a subscribe from
    # $bare: approve, wait, or "" for no word.
    method CarrierSays {bare} {
        if {[catch {$client message carriers} mods]} { return "" }
        foreach m $mods {
            if {![catch {$client $m SubscribeWord $bare} w] && $w in {approve wait}} { return $w }
        }
        return ""
    }

    # bare -> {nick status}: subscribes that wait for a carrier's word.
    variable Waiting {}

    # A carrier's word may have changed: every subscribe that waited is
    # approved, waits on, or is asked of the user as any request.
    method Reconsider {} {
        dict for {bare ns} $Waiting {
            lassign $ns nick status
            switch -- [$self CarrierSays $bare] {
                approve { dict unset Waiting $bare; $self TransportApprove $bare $nick $status }
                wait {}
                default { dict unset Waiting $bare; $self Asked $bare subscribe $nick $status "" }
            }
        }
    }

    # Whether $bare is a room or channel of ours rather than a person:
    # "mux" for a MUX room's or channel's JID this account learnt (mux
    # ChannelOf, kept across restarts), "muc" for another room we are in,
    # joining or subscribed to (MUC/Sub), "" otherwise.
    method RoomAsks {bare} {
        if {![catch {$client mux ChannelOf $bare} c] && $c ne ""} { return mux }
        if {![catch {$client muc IsKnown $bare} k] && $k} { return muc }
        if {![catch {$client muc Subscribed $bare} s] && $s} { return muc }
        return ""
    }

    # The same of a user of a mail gateway whom the stranger rule keeps out
    # (message.tcl IsStranger; since 1.5.0-rc2) is a question as anybody's:
    # approved unasked it would make a contact of whoever wrote us a mail.
    method TransportJudged {bare nick status} {
        if {![catch {$client message StrangerBlocked $bare [j message -type chat -from $bare]} b] && $b} {
            $self Asked $bare subscribe $nick $status ""
        } else {
            $self TransportApprove $bare $nick $status
        }
    }

    # The first mail of a stranger's at a mail gateway (chatmail AskAbout):
    # the gateway sends no request on their behalf, so theirs is this.
    method StrangerAsks {bare nick} {
        set MailSaid([jid domain $bare]) 1
        $self Asked $bare subscribe $nick "" ""
    }

    # Whether DOMAIN said, when a request of a user of it was judged, that it
    # is a mail gateway (docs/protocol/mail-0.md).
    method MailDomain {domain} { info exists MailSaid($domain) }

    # A subscribed gateway's user asks (OnSubscription, IfGateway said
    # yes): the gateway asks on its users' behalf, so approve, and ask back
    # unless we already have or asked for their presence, so it ends at both.
    method TransportApprove {bare nick status} {
        $self Grant $bare
        set item [[$self S] roster_item [$self A] $bare]
        if {$item eq "" || ([dict get $item subscription] ni {to both}
                && [dict get $item ask] ne "subscribe")} {
            $self subscribe -jid $bare
        }
        $self Asked $bare subscribe $nick $status transport
    }

    # Whether $domain is a gateway (XEP-0100: a disco identity of category
    # gateway), asked of it once a session and remembered: {*}$yes or
    # {*}$no. No answer, or an error, is no. The question is the disco
    # module's shared one (disco ask), so the chats, rooms and modules
    # asking about one domain at a connect ask it once between them.
    variable Gateway -array {}
    # The domains among them that are mail gateways (MailDomain).
    variable MailSaid -array {}
    method IfGateway {domain yes no} {
        if {[info exists Gateway($domain)]} {
            {*}[expr {$Gateway($domain) ? $yes : $no}]
            return
        }
        if {[catch {::tacky::disco::ask $client $domain \
                [mymethod OnGatewayInfo $domain $yes $no]}]} {
            {*}$no
        }
    }

    method OnGatewayInfo {domain yes no stanza} {
        set gw 0
        if {[xsearch $stanza -get @type] eq "result"} {
            foreach c [xsearch $stanza query -ns http://jabber.org/protocol/disco#info \
                    identity -gather @category] {
                if {$c eq "gateway"} { set gw 1; break }
            }
            if {"https://ns.another.im/mail/0" in [xsearch $stanza query feature -gather @var]} { set MailSaid($domain) 1 }
        }
        set Gateway($domain) $gw
        {*}[expr {$gw ? $yes : $no}]
    }

    # The rest of a subscription's handling once it is decided: a question
    # asked again the same way within SubscribeRepeatMs is not said twice,
    # then roster <Subscribe>. $preauth says why a subscribe was approved
    # unasked (expected, token, transport: -reason), "" when it was not.
    method Asked {bare type_ nick status preauth} {
        # A subscribe asked again the same way, as a transport repeats
        # its contacts' pending requests on every login, is the same
        # question: said once per SubscribeRepeatMs.
        if {$type_ eq "subscribe" && $preauth eq ""} {
            set now [tacky::clock milliseconds]
            set sig [list $nick $status]
            if {[info exists AskedAt($bare)]
                    && [lindex $AskedAt($bare) 0] eq $sig
                    && $now - [lindex $AskedAt($bare) 1] < $SubscribeRepeatMs} {
                return
            }
            set AskedAt($bare) [list $sig $now]
            if {[array size AskedAt] > $AskedMax} { $self PruneAsked $now $bare }
            $self RequestNotice $bare $status $nick
        } else {
            unset -nocomplain AskedAt($bare)
            if {$type_ eq "subscribed"} { $self AcceptedNotice $bare }
        }
        $client emit roster <Subscribe> -jid $bare -type $type_ \
            -nick $nick -status $status -preauth [expr {$preauth ne ""}] -reason $preauth
    }

    # Whether $bare's subscribe is approved without asking as a subscribed
    # transport's user: one the account blocks (XEP-0191) never is.
    method TransportAsks {bare} {
        if {![$self transportUser $bare]} { return 0 }
        if {[catch {$client blocking covers $bare} blocked] || $blocked} { return 0 }
        return 1
    }

    # bare JID -> {{nick status} ms} of the last subscribe said for it.
    variable AskedAt -array {}
    typevariable SubscribeRepeatMs 60000
    # Entries kept before the map is pruned. Subscribes come from any JID,
    # and an entry would stay until that JID was answered or wrote again.
    # Past this many, the ones whose window
    # has passed go, and if the flood is still inside its window only the
    # newest half stay: a forgotten one is at worst one repeated question.
    # 1024 is far past the requests a transport repeats at a login.
    typevariable AskedMax 1024

    method PruneAsked {now keep} {
        set kept $AskedAt($keep)
        foreach jid [array names AskedAt] {
            if {$now - [lindex $AskedAt($jid) 1] >= $SubscribeRepeatMs} {
                unset AskedAt($jid)
            }
        }
        if {[array size AskedAt] <= $AskedMax} return
        set byAge [lsort -integer -decreasing -index 1 \
            [lmap jid [array names AskedAt] { list $jid [lindex $AskedAt($jid) 1] }]]
        foreach pair [lrange $byAge [expr {$AskedMax / 2}] end] {
            unset AskedAt([lindex $pair 0])
        }
        # The one just said stays, whatever the order among equal stamps.
        set AskedAt($keep) $kept
    }

    # -- XEP-0379 invitations -----------------------------------------------

    # A token lasts this long unless `invite -ttl` says otherwise (0: until
    # revoked). It auto-approves whoever presents it, so one that was shown
    # once and forgotten should not do so for ever.
    typevariable INVITE_TTL 604800

    # The tokens this account has handed out: a dict token -> {reusable R
    # expires E} (E seconds since the epoch, 0 never), in the account's
    # module state; the expired ones are dropped as they are read. An older
    # store held token -> reusable flag, read as never expiring.
    method Invites {} {
        set text [[$self S] module_get_text [$self A] roster preauth]
        if {$text eq ""} { return {} }
        set now [tacky::clock seconds]
        set out {}
        set dropped 0
        dict for {token v} $text {
            if {[llength $v] == 1} { set v [dict create reusable $v expires 0] }
            set e [dict get $v expires]
            if {$e != 0 && $e <= $now} { set dropped 1; continue }
            dict set out $token $v
        }
        if {$dropped} { $self SaveInvites $out }
        return $out
    }

    method SaveInvites {invites} {
        [$self S] commit [list [::tacky::core::storage::op_module_put_text [$self A] roster preauth $invites]]
    }

    # True, and the token spent (unless reusable), when it is one of ours
    # and has not expired.
    method TakeInvite {token} {
        set invites [$self Invites]
        if {![dict exists $invites $token]} { return 0 }
        if {![dict get $invites $token reusable]} {
            $self SaveInvites [dict remove $invites $token]
        }
        return 1
    }

    tackymethod invite {args} {
        array set opts [list -reusable 0 -ttl $INVITE_TTL]
        array set opts $args
        if {![string is entier -strict $opts(-ttl)] || $opts(-ttl) < 0} {
            error "invite: -ttl must be seconds, 0 for no expiry"
        }
        # 20 bytes from the CSPRNG (a token auto-approves whoever presents
        # it, and rand() is a clock-seeded LCG one token predicts the next
        # from), base64url: 27 characters that survive a URI and a QR code's
        # alphanumeric mode alike.
        set bytes [tacky::omemo::random 20]
        set token [string map {+ - / _ = ""} [binary encode base64 $bytes]]
        set invites [$self Invites]
        set expires [expr {$opts(-ttl) == 0 ? 0 : [tacky::clock seconds] + $opts(-ttl)}]
        dict set invites $token [dict create reusable [expr {$opts(-reusable) ? 1 : 0}] expires $expires]
        $self SaveInvites $invites
        return "xmpp:[::tacky::XmppUriPath [jid bare [$client cget -jid]]]?roster;preauth=$token"
    }

    tackymethod invites {args} {
        set out {}
        dict for {token v} [$self Invites] {
            lappend out [dict create token $token reusable [dict get $v reusable] \
                expires [dict get $v expires]]
        }
        return $out
    }

    tackymethod revoke_invite {args} {
        set token [dict get $args -token]
        $self SaveInvites [dict remove [$self Invites] $token]
        return ""
    }

    # xmpp:bob@example.org?roster;preauth=TOKEN;name=Bob -> {jid token name}
    # (XEP-0379 3, XEP-0147's roster query type). Anything but a roster
    # query is not an invitation.
    proc ParseInviteUri {uri} {
        set u [::tacky::XmppUri $uri]
        if {[dict get $u action] ne "roster"} {
            error "not a roster invitation (query type is \"[dict get $u action]\", not roster)"
        }
        if {[catch {::tacky::LinkJid [dict get $u jid] 1} address] || ![jid valid-account $address]} {
            error "the invitation names no account"
        }
        set params [dict get $u params]
        dict create jid $address token [dict getdef $params preauth ""] \
            name [dict getdef $params name ""] action roster
    }

    # The inviters whose invitation we accepted, whose own subscribe back
    # (XEP-0379 3: the inviter asks for ours in return) is approved without
    # asking: bare JID -> when that stops (seconds), in module state.
    typevariable EXPECT_TTL 604800

    method Expected {} {
        set text [[$self S] module_get_text [$self A] roster expect]
        set now [tacky::clock seconds]
        set out {}
        dict for {j until} $text {
            if {$until > $now} { dict set out $j $until }
        }
        return $out
    }

    method SaveExpected {expected} {
        [$self S] commit [list [::tacky::core::storage::op_module_put_text [$self A] roster expect $expected]]
    }

    # True, and forgotten, when $bare's subscribe is one we expect.
    method TakeExpected {bare} {
        set expected [$self Expected]
        if {![dict exists $expected $bare]} { return 0 }
        $self SaveExpected [dict remove $expected $bare]
        return 1
    }

    tackymethod accept_invite {args} {
        array set opts {-name "" -nick ""}
        array set opts $args
        set parsed [ParseInviteUri [dict get $args -uri]]
        set jid [dict get $parsed jid]
        set name [if {$opts(-name) ne ""} {string cat $opts(-name)} else {dict get $parsed name}]
        set itemArgs [list -jid $jid]
        if {$name ne ""} { lappend itemArgs -name $name }
        $self item {*}$itemArgs
        set subArgs [list -jid $jid]
        if {[dict get $parsed token] ne ""} { lappend subArgs -preauth [dict get $parsed token] }
        if {$opts(-nick) ne ""} { lappend subArgs -nick $opts(-nick) }
        $self subscribe {*}$subArgs
        # The inviter will ask for our presence back: approved ahead.
        $self Expect -jid $jid
        return $jid
    }

    # A subscribe from $jid that is expected (an inviter asking back, a
    # gateway just registered with, XEP-0100 4.1 step 10) is approved here
    # when it arrives, within EXPECT_TTL. Never through the server's
    # pre-approval: a gateway asks as soon as it answers the register, so
    # its subscribe beats our pre-approving subscribed, and ejabberd then
    # marks the item approved without ever setting `from`, ignoring the
    # subscribed we answer the delivered subscribe with; the gateway stays
    # at `to`.
    method Expect {args} {
        set jid [jid norm [dict get $args -jid]]
        set expected [$self Expected]
        dict set expected $jid [expr {[tacky::clock seconds] + $EXPECT_TTL}]
        $self SaveExpected $expected
    }

    # A contact's item just went to both (from to or from from): our
    # presence, directed to them once. ejabberd 26.09 (mod_caps) keeps a
    # contact's caps only from a presence that comes while the item is
    # from or both, and sends PEP notifications (avatar, nick, cover,
    # mood...) only to contacts whose caps it keeps. When two accounts
    # approve each other at about the same time, our presence reaches
    # their session while their item is still to, is not kept, and is
    # never asked for again (no probe when their item then goes both), so
    # they hear none of our PEP until our next presence. Prosody probes on that approval; this
    # does the same from our side, one stanza per new mutual subscription,
    # which on a server without the race is a presence they already have.
    # The same presence the broadcast carried (show, status, caps); none
    # before this stream said one (the broadcast still reaches them), none
    # to a contact we block.
    method PresenceOnMutual {jid} {
        if {[catch {$client conn state} st] || $st ne "connected"} return
        if {[catch {$client presenceSaid} said] || !$said} return
        if {[$client has blocking] && [$client blocking covers $jid]} return
        if {[catch {$client presence ownStanza} p]} return
        dict set p attrs to $jid
        if {[catch {$client write $p} err]} {
            jlog warn "roster: our presence was not directed to $jid: $err"
        }
    }

    # Store one roster <item/> node, committed on its own.
    method StoreItem {itemNode} {
        [$self S] commit [list [$self ItemOp $itemNode]]
    }

    # The storage op that stores one roster <item/> node.
    method ItemOp {itemNode} {
        set jid [jid norm [xsearch $itemNode -get @jid]]
        set subscription [xsearch $itemNode -get @subscription]
        if {$subscription eq ""} {
            set subscription none
        }
        set approved [xsearch $itemNode -get @approved]
        set groups [lsort -unique [xsearch $itemNode group -gather body]]
        ::tacky::core::storage::op_roster_put [$self A] $jid \
            -name [xsearch $itemNode -get @name] -subscription $subscription \
            -ask [xsearch $itemNode -get @ask] -groups $groups \
            -approved [expr {$approved in {true 1}}]
    }


    # -- XEP-0012 Last Activity (asked since 1.1.5) ----------------------
    #
    # last_activity -jid JID -command CMD ?-onerror ECMD?: ask JID how long
    # ago it was last online (jabber:iq:last): a contact's bare JID (its
    # server answers, or a gateway for its users, from its network's
    # last seen), a full JID (that client's idle time) or a server (its
    # uptime). CMD hears {seconds S status T}; a refusal, or an answer with
    # no seconds, reaches ECMD in words. Nothing here answers the question
    # for us (jabber:iq:last is not advertised): our idle time is in our
    # presence (XEP-0319).
    method last_activity {args} {
        array set opts {-jid "" -command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client roster last_activity \
                $opts(-command) $opts(-onerror)]
        if {$opts(-jid) eq "" || ![jid valid $opts(-jid)]} {
            error "roster last_activity: -jid is a JID"
        }
        $client iq request -type get -to $opts(-jid) \
            -payload [j query -ns jabber:iq:last] \
            -command [mymethod OnLastActivity $opts(-command) $opts(-onerror)]
    }

    method OnLastActivity {command onerror stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            set text [stanza_error_text $stanza -cond 1 \
                -or "The entity did not say when it was last seen"]
            if {$onerror ne ""} { {*}$onerror $text }
            return
        }
        set q [lindex [xsearch $stanza query -ns jabber:iq:last] 0]
        set secs [expr {$q eq "" ? "" : [xsearch $q -get @seconds]}]
        if {![::tacky::xmpp::isint $secs] || $secs < 0} {
            if {$onerror ne ""} { {*}$onerror "The entity answered without a time" }
            return
        }
        if {$command ne ""} {
            {*}$command [dict create seconds [expr {int($secs)}] \
                status [string range [string trim [xsearch $q -get body]] 0 1023]]
        }
    }

    # -- what an address is (identify.tcl) -----------------------------------
    #
    # roster add refuses an address no one could be (since 1.3.0-rc7): one
    # that is not a JID we may write (jid why), one with a resource (a roster
    # item is a bare JID, RFC 6121 2.1.2.2) or an empty localpart. The wire
    # already refuses what `jid valid` does not take.
    method AddableOrError {raw} {
        if {[regexp {\s} $raw]} {
            error "roster add: \"$raw\" is not an address: an address holds no space"
        }
        set why [jid why $raw]
        if {$why eq "" && [jid resource $raw] ne ""} {
            set why "a contact's address has no resource"
        }
        if {$why eq "" && [string index $raw 0] eq "@"} {
            set why "the address has an empty name before the @"
        }
        if {$why ne ""} { error "roster add: \"$raw\" is not an address: $why" }
    }

    # identify -address TEXT ?-refresh 0|1? -command CMD ?-onerror ECMD?
    #   What TEXT (a JID as typed or pasted, or an xmpp: URI) is: the
    #   AddressIdentity identify.tcl's classify answers. The domain's and
    #   the bare JID's disco#info are asked at once, through the account's
    #   own server, each bounded by IDENTIFY_TIMEOUT_MS; an answer is kept
    #   IDENTIFY_KEEP_MS (unreachable IDENTIFY_KEEP_UNREACHABLE_MS) and for
    #   the session only, and a second ask while one is out waits for it.
    #   Offline the answer is at once kind unknown, reason offline.
    variable Identified {}
    typevariable IDENTIFY_TIMEOUT_MS 5000
    typevariable IDENTIFY_KEEP_MS 600000
    typevariable IDENTIFY_KEEP_UNREACHABLE_MS 30000
    method identify {args} {
        array set opts {-address "" -refresh 0 -command "" -onerror ""}
        array set opts $args
        set command $opts(-command)
        set parsed [::tacky::identify::parse $opts(-address)]
        if {[dict exists $parsed error]} {
            $self IdentifyReply $command [::tacky::identify::answer invalid \
                reason syntax text [dict get $parsed error]]
            return
        }
        set bare [dict get $parsed jid]
        if {[dict exists $Identified $bare]} {
            set e [dict get $Identified $bare]
            if {[dict get $e state] eq "asking"} {
                dict lappend e waiters $command
                dict set Identified $bare $e
                return
            }
            if {![string is true -strict $opts(-refresh)]
                    && [tacky::clock milliseconds] < [dict get $e until]} {
                $self IdentifyReply $command [dict get $e answer]
                return
            }
        }
        if {![$client iq IsLive]} {
            $self IdentifyReply $command [::tacky::identify::answer unknown jid $bare \
                reason offline text "the account is not connected"]
            return
        }
        set domain [jid domain $bare]
        set want [expr {[jid username $bare] eq "" ? {domain} : {domain bare}}]
        dict set Identified $bare [dict create state asking waiters [list $command] \
            want $want got {}]
        foreach which $want {
            set to [if {$which eq "domain"} {string cat $domain} else {string cat $bare}]
            $client iq request -type get -to $to -timeout $IDENTIFY_TIMEOUT_MS \
                -payload [j query -ns http://jabber.org/protocol/disco#info] \
                -command [mymethod OnIdentifyInfo $bare $which]
        }
    }

    method OnIdentifyInfo {bare which stanza} {
        if {![dict exists $Identified $bare]} return
        set e [dict get $Identified $bare]
        if {[dict get $e state] ne "asking"} return
        dict set e got $which $stanza
        dict set Identified $bare $e
        foreach w [dict get $e want] {
            if {![dict exists $e got $w]} return
        }
        set got [dict get $e got]
        set answer [::tacky::identify::classify $bare [dict get $got domain] \
            [dict getdef $got bare ""]]
        set keep [expr {[dict get $answer kind] eq "unreachable"
            ? $IDENTIFY_KEEP_UNREACHABLE_MS : $IDENTIFY_KEEP_MS}]
        dict set Identified $bare [dict create state done answer $answer \
            until [expr {[tacky::clock milliseconds] + $keep}]]
        foreach cmd [dict get $e waiters] {
            if {[catch {$self IdentifyReply $cmd $answer} err]} {
                jlog warn "roster identify $bare: an answer's handler failed: $err"
            }
        }
    }

    method IdentifyReply {command answer} {
        if {$command ne ""} { {*}$command $answer }
    }
}
