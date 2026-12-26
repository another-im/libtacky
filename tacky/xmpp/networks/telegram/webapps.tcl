if 0 {
    tacky_mtprotoapps - a gateway contact's web apps, part of the Telegram
    gateway extension https://ns.another.im/mtproto/1 (docs/protocol/
    mtproto-1.md, "Web apps"), since 1.4.0. The host's methods are the
    `mtproto` wire module's webapp_list, webapp_open, webapp_keep and
    webapp_send_data, delegated by tacky_client to WebappList,
    WebappOpen, WebappKeep and WebappSendData here (client/client.tcl),
    and let by where the mtproto component is not (tacky/xmpp/client/
    client.tcl _routeToClient).

    Why a type of its own beside mtproto.tcl: this part needs nothing of
    the secret chats (no tacky::mtproto, no keys in the store), and the
    mtproto component is left out of the browser worker (-transfer memory,
    whose store a reload loses) and of a build without WITH_MTPROTO
    (client.tcl InitModules). This one is installed in every full-tier
    client, so a host has its web apps there too.

    A contact behind the gateway (a bot) may offer web pages of its own for
    the user to open: a button of a message (an XEP-0439 action or
    response the message's <webapps/> marks, Message.actions[].app with
    its `app_ref`; message.tcl ParseQuick), the contact's menu app or its
    main app. Nothing here shows or runs a page; the host does, in a
    sandbox of its own. This type asks the contact for the page's url and
    keeps the page's session alive for the host:

      webapp_open       <iq type='get'><webapp-open ref='R'|kind='menu|main'><theme/></webapp-open></iq>
                        -> <webapp url session keep data bridge same-origin/>
      webapp_keep       <iq type='set'><webapp-keep session/></iq>, every `keep` seconds
      webapp_send_data  <iq type='set'><webapp-data session>TEXT</webapp-data></iq>
                        (an app whose answer said data='true'; the page closes after it)
      webapp_list       <iq type='get'><webapps/></iq> -> <webapps><app kind label/>...</webapps>

    The element names keep apart from the secret chats' (whose <data/> is
    a child of <send/>, <service/> and <message/>). A gateway older than
    this answers the iqs with an error (`unsupported`) and marks no
    button, so a host shows no web-app buttons.

    Who may offer one at all (audit W-M1): a bot on a gateway the account
    is registered with whose disco#info lists mtproto/1 (GatewayContact,
    WithGateway, below); any other JID is refused before anything is sent
    to it, and messagestore shows a button's mark only for such a bot.

    Who is asked: the chat's JID only, a bare JID that is no room and no
    secret chat's (<peer>+e2e-<C>@D): a room, a room occupant, a JID with
    a resource, a secret chat and our own JID are refused, nothing sent.
    A ref is asked only of the sender of a received message that offered
    it (messagestore peerAppRow: not ours, not a tombstone, among the
    chat's newest 200 with buttons), and not when that message came
    encrypted: the IQ goes in the clear, as message select_action's press
    does, and is refused where select_action is (a room's chat, our own
    message, a message that came encrypted). The answer is checked: the
    url is https with no userinfo (else `bad answer: not https`), the
    session a token of at most 2048 characters, `keep` 0..3600 seconds,
    `bridge` a word of at most 32 characters (the in-page event protocol
    the host speaks, the gateway's to name).

    The url is a bearer secret: it carries the user's signed login data
    for the contact's site. It is handed to the host in the answer and
    nowhere else: never logged (this type logs no answer), never stored,
    in no event; the XML console and the stanza logs blank it
    (console.tcl SECRET_ELEMENTS: the url of mtproto/1's <webapp/>).

    Errors, by their words: `gone` (item-not-found: the button or the
    session is no longer valid, the host closes the page), `not
    acceptable` (not-acceptable or bad-request), `unsupported`
    (feature-not-implemented or service-unavailable), `refused: COND`
    (forbidden, not-authorized, registration-required, not-allowed),
    `timed out` (no answer), else `failed: COND`; an answer that breaks
    the rules above is `bad answer: WHY`. webapp_list answers [] for
    unsupported and gone.

    Tacky API (wire module mtproto):
        tacky mtproto webapp_list      -acc $acc -jid $bot
            -> {{kind menu label L} {kind main label L} ...}
        tacky mtproto webapp_open      -acc $acc -jid $bot (-ref $r | -kind menu|main) ?-theme $json?
            -> {url U session S keep N data 0|1 bridge B same_origin 0|1}
        tacky mtproto webapp_keep      -acc $acc -jid $bot -session $s -> 1
        tacky mtproto webapp_send_data -acc $acc -jid $bot -session $s -data $text -> 1
}

tacky::type tacky_mtprotoapps {
    option -client -readonly yes

    typevariable NS https://ns.another.im/mtproto/1
    # The answer's wait: open asks the gateway, which asks its network.
    typevariable OPEN_TIMEOUT_MS 30000
    typevariable TIMEOUT_MS 20000
    # Bounds (mtproto-1.md, "Web apps").
    typevariable THEME_MAX 4096
    typevariable DATA_MAX 4096
    typevariable URL_MAX 8192
    typevariable KEEP_MAX 3600
    typevariable OFFERS_MAX 8

    variable client
    # Gateway domain -> 1 or 0: whether its disco#info lists mtproto/1, as
    # last answered (GatewayFeature), kept in the module's state across
    # starts.
    variable GwFeat {}
    # Gateway domain -> 1 while its disco#info is being asked (Ask).
    # Gateway domain -> 1 while its disco#info is being asked, and after an
    # answer that was no result (an error of any type, wait or modify too;
    # in the browser worker any error): "unknown, asked" until the next
    # <Ready> or a roster change of that domain, so a row read meanwhile
    # asks nothing (GatewayContact) and shows no mark.
    variable Asking {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $self LoadFeatures
        $client bus subscribe $self <Ready> [mymethod OnReady]
        # The roster comes after <Ready> (client.tcl defers it), and a
        # registration may come mid-session: each roster change asks a
        # gateway newly subscribed to, and forgets one no longer.
        $client bus subscribe $self roster:<Changed> [mymethod OnRosterChanged]
    }

    # The gateways' features as the module's state kept them.
    method LoadFeatures {} {
        set GwFeat {}
        catch {
            foreach {k v} [[$client store] module_prefix [$client account_id] mtprotoapps gw:] {
                dict set GwFeat [string range $k 3 end] [expr {[encoding convertfrom utf-8 $v] eq "1"}]
            }
        }
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    # --- Which contacts may offer web apps (audit W-M1) ------------------
    #
    # Only a bot on a gateway the account is registered with that speaks
    # mtproto/1: its domain is a roster item with a subscription to it (to
    # or both: registered, as uploadservice.tcl AtGateway judges a gateway) and its
    # disco#info lists https://ns.another.im/mtproto/1. Both facts are
    # taken where they live without the mtproto component (the roster, the
    # session's shared disco answers through ::tacky::disco::ask), so the
    # browser worker and a build without MTProto judge alike; the feature
    # is kept per domain in this module's state, so a cold start judges
    # at once from the last answer. At every <Ready> each registered
    # gateway is asked again.

    # The registered gateways' domains: roster items with no localpart and
    # a subscription to them.
    method Gateways {} {
        set out {}
        if {[catch {$client roster get} items]} { return {} }
        foreach it $items {
            set j [dict getdef $it jid ""]
            if {$j eq "" || [string first @ $j] >= 0 || [string first / $j] >= 0} continue
            if {[dict getdef $it subscription ""] in {to both}} { lappend out [jid norm $j] }
        }
        return $out
    }

    # Whether $dom is a gateway the account is registered with.
    method Registered {dom} {
        if {$dom eq "" || [string equal -nocase $dom [jid domain [$client cget -jid]]]} { return 0 }
        expr {![catch {$client roster subscription -jid $dom} sub] && $sub in {to both}}
    }

    # Every gateway known at <Ready> asked again (a gateway may gain or
    # lose the feature). Nothing is forgotten here: the roster the store
    # holds may not be the server's yet; its fetch (roster clear) settles
    # that.
    method OnReady {args} {
        set Asking {}
        foreach dom [$self Gateways] { $self Ask $dom }
    }

    # The roster as the server has it: every registered gateway asked, the
    # features of domains no longer registered forgotten.
    method Reconcile {} {
        set Asking {}
        set gws [$self Gateways]
        foreach dom [dict keys $GwFeat] {
            if {$dom ni $gws} { $self Forget $dom }
        }
        foreach dom $gws { $self Ask $dom }
    }

    # roster <Changed>: a whole roster (clear: the result of the fetch,
    # which tells no item by itself) reconciled; an item of a domain added
    # or updated with a subscription to it asked, one removed or no longer
    # subscribed to forgotten.
    method OnRosterChanged {args} {
        set action [dict getdef $args -action ""]
        if {$action eq "clear"} { $self Reconcile; return }
        set jid [dict getdef $args -jid ""]
        if {$jid eq "" || [string first @ $jid] >= 0 || [string first / $jid] >= 0} return
        set dom [jid norm $jid]
        dict unset Asking $dom
        if {$action ne "remove" && [$self Registered $dom]} {
            $self Ask $dom
        } else {
            $self Forget $dom
        }
    }

    # $dom's disco#info asked once at a time (the session's shared answer),
    # and not again after an answer that was no result until <Ready> or a
    # roster change of $dom (Asking).
    method Ask {dom} {
        if {[dict exists $Asking $dom]} return
        dict set Asking $dom 1
        ::tacky::disco::ask $client $dom [mymethod OnGatewayInfo $dom ""]
    }

    # A domain no longer a registered gateway: its feature dropped here and
    # in the store; rows of its bots that showed marks shown again.
    method Forget {dom} {
        if {![dict exists $GwFeat $dom]} return
        set was [dict get $GwFeat $dom]
        dict unset GwFeat $dom
        catch {
            [$client store] commit [list [::tacky::core::storage::op_module_delete \
                [$client account_id] mtprotoapps gw:$dom]]
        }
        if {$was == 1} { $self Reserve $dom }
    }

    # The received rows of $dom's bots that offer a web app mark, sent to
    # the host again as message <Edited> (the row-refresh every late fact
    # uses), so their buttons appear or go as the gateway now stands. The
    # newest 200 such rows.
    method Reserve {dom} {
        if {![$client has message]} return
        set acc [$client account_id]
        set like "%@$dom"
        set rows {}
        catch {
            set rows [[[$client store] db] eval {SELECT chat_jid, timestamp FROM chat_message
                WHERE account_id = $acc AND chat_jid LIKE $like AND own_id = ''
                  AND quick LIKE '%app_ref%' AND retracted = 0
                ORDER BY timestamp DESC LIMIT 200}]
        }
        foreach {chat ts} $rows {
            if {[jid domain $chat] ne $dom} continue
            catch {$client message EmitMessagePatch $chat $ts}
        }
    }

    # A gateway's disco#info answered: its mtproto/1 feature noted; then
    # {*}$then HAS when given.
    method OnGatewayInfo {dom then stanza} {
        set has 0
        if {[xsearch $stanza -get @type] eq "result"} {
            dict unset Asking $dom
            set has [expr {$NS in [xsearch $stanza query feature -gather @var]}]
            $self GatewayFeature $dom $has
        }
        if {$then ne ""} { {*}$then $has }
    }

    # Note whether gateway $dom speaks mtproto/1, kept across starts.
    method GatewayFeature {dom has} {
        set has [expr {$has ? 1 : 0}]
        set dom [jid norm $dom]
        set was [dict getdef $GwFeat $dom ""]
        if {$was eq $has} return
        dict set GwFeat $dom $has
        catch {
            [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                [$client account_id] mtprotoapps gw:$dom $has]]
        }
        # What its bots' rows show changed: they are served again.
        if {($was eq "1") != $has} { $self Reserve $dom }
    }

    # Whether $jid (a chat's bare JID) is a bot on a registered gateway
    # known to speak mtproto/1: what messagestore shows a button's web app
    # mark for (Message.actions[].app). Synchronous, from what is known.
    method GatewayContact {jid} {
        if {[catch {jid username $jid} user] || $user eq "" || [jid resource $jid] ne ""
                || [string match {*+e2e-*} $user]} { return 0 }
        set dom [jid norm [jid domain $jid]]
        if {![$self Registered $dom]} { return 0 }
        # Not known yet: asked (once), the rows served again on the answer.
        if {![dict exists $GwFeat $dom]} { $self Ask $dom; return 0 }
        expr {[dict get $GwFeat $dom] == 1}
    }

    # {*}$then once $peer is known to be such a bot: at once when the
    # gateway's feature is known, else after asking its disco#info; a
    # gateway that turns out not to speak mtproto/1 is the error words
    # `not a web app gateway` to $ecb, nothing sent to $peer.
    method WithGateway {who peer ecb then} {
        set dom [jid norm [jid domain $peer]]
        if {[dict getdef $GwFeat $dom 0] == 1} { {*}$then; return }
        ::tacky::disco::ask $client $dom [mymethod OnGatewayInfo $dom \
            [mymethod GatewayAnswered $who $dom $ecb $then]]
    }

    method GatewayAnswered {who dom ecb then has} {
        if {$has} { {*}$then; return }
        Fail $ecb "not a web app gateway: $dom does not speak https://ns.another.im/mtproto/1"
    }

    # --- Whom to ask -----------------------------------------------------

    # The contact $jid as a bare JID that is no room, or an error in
    # words: a web app is a contact's, never a room's or an occupant's.
    method Peer {who jid} {
        if {$jid eq "" || [string match {*\?join} $jid]} {
            error "mtproto $who: no web apps in a room"
        }
        if {[jid resource $jid] ne "" || [jid username $jid] eq ""} {
            error "mtproto $who: a web app is asked of a contact's bare JID, not $jid"
        }
        if {![catch {$client muc IsKnown $jid} known] && $known} {
            error "mtproto $who: no web apps in a room"
        }
        if {[string match {*+e2e-*} [jid username $jid]]} {
            error "mtproto $who: a secret chat has no web apps"
        }
        if {[jid matches-bare $jid [$client cget -jid]]} {
            error "mtproto $who: not of our own account"
        }
        if {![$self Registered [jid norm [jid domain $jid]]]} {
            error "mtproto $who: not a web app gateway: $jid is no contact on a gateway the account is registered with"
        }
        return $jid
    }

    # A session token from the host, or an error.
    proc Session {who s} {
        if {![WebappToken $s]} { error "mtproto $who: no such session" }
        return $s
    }

    # --- list ----------------------------------------------------------

    method WebappList {args} {
        array set opts {-jid "" -command "" -onerror ""}
        array set opts $args
        set peer [$self Peer webapp_list $opts(-jid)]
        set ecb [tacky_onerror $client mtproto webapp_list $opts(-command) $opts(-onerror)]
        $self WithGateway webapp_list $peer $ecb [list $client iq request -type get -to $peer \
            -timeout $TIMEOUT_MS -payload [j webapps -ns $NS] \
            -command [mymethod OnList $opts(-command) $ecb]]
    }

    method OnList {cmd ecb stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set cond [dict get [stanza_error $stanza] condition]
            if {$cond in {feature-not-implemented service-unavailable item-not-found}} {
                if {$cmd ne ""} { {*}$cmd {} }
                return
            }
            Fail $ecb [Words $cond]
            return
        }
        set out {}
        set seen {}
        set apps [lindex [xsearch $stanza webapps -ns $NS] 0]
        foreach node [expr {$apps eq "" ? {} : [dict getdef $apps children {}]}] {
            if {[dict getdef $node tag ""] ne "app"} continue
            set kind [xsearch $node -get @kind]
            if {$kind ni {menu main} || [dict exists $seen $kind]} continue
            dict set seen $kind 1
            lappend out [dict create kind $kind label [QuickLabel [xsearch $node -get @label]]]
            if {[llength $out] >= $OFFERS_MAX} break
        }
        if {$cmd ne ""} { {*}$cmd $out }
    }

    # --- open ----------------------------------------------------------

    method WebappOpen {args} {
        array set opts {-jid "" -ref "" -kind "" -theme "" -command "" -onerror ""}
        array set opts $args
        set peer [$self Peer webapp_open $opts(-jid)]
        set ref $opts(-ref)
        set kind $opts(-kind)
        if {($ref eq "") == ($kind eq "")} {
            error "mtproto webapp_open: give either ref or kind"
        }
        if {$kind ne "" && $kind ni {menu main}} {
            error "mtproto webapp_open: kind is menu or main, not \"$kind\""
        }
        if {$ref ne ""} {
            set row [expr {[WebappToken $ref]
                ? [$client message messagestore peerAppRow $peer $ref] : ""}]
            if {$row eq ""} {
                error "mtproto webapp_open: no message of $peer offers that app"
            }
            if {[dict get $row encryption] ne ""} {
                error "mtproto webapp_open: the message came encrypted; its button would go in the clear"
            }
        }
        set theme [string trim $opts(-theme)]
        if {$theme ne ""} {
            if {[string length [encoding convertto utf-8 $theme]] > $THEME_MAX} {
                error "mtproto webapp_open: theme is at most $THEME_MAX bytes"
            }
            if {[catch {::tacky::core::json::parse $theme} parsed]
                    || [string index $theme 0] ne "\{"} {
                error "mtproto webapp_open: theme is a JSON object"
            }
        }
        set ecb [tacky_onerror $client mtproto webapp_open $opts(-command) $opts(-onerror)]
        set attrs [expr {$ref ne "" ? [list -ref $ref] : [list -kind $kind]}]
        set payload [j webapp-open -ns $NS {*}$attrs {
            if {$theme ne ""} { j theme -body $theme }
        }]
        $self WithGateway webapp_open $peer $ecb [list $client iq request -type get -to $peer \
            -timeout $OPEN_TIMEOUT_MS -payload $payload -command [mymethod OnOpen $opts(-command) $ecb]]
    }

    method OnOpen {cmd ecb stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            Fail $ecb [Words [dict get [stanza_error $stanza] condition]]
            return
        }
        set app [lindex [xsearch $stanza webapp -ns $NS] 0]
        if {$app eq ""} {
            Fail $ecb "bad answer: no <webapp/>"
            return
        }
        if {[catch {$self AppAnswer $app} answer]} {
            Fail $ecb "bad answer: $answer"
            return
        }
        if {$cmd ne ""} { {*}$cmd $answer }
    }

    # The <app/> of an open's answer as the host gets it, or an error
    # naming what is wrong (never quoting the url).
    method AppAnswer {app} {
        set url [xsearch $app -get @url]
        if {![regexp -nocase {^https://[^/?#\s@]+(?:[/?#]\S*)?$} $url]
                || [string length $url] > $URL_MAX} {
            error "not https"
        }
        set session [xsearch $app -get @session]
        if {![WebappToken $session]} { error "no session" }
        set keep [xsearch $app -get @keep]
        if {$keep eq ""} { set keep 0 }
        if {![string is digit -strict $keep] || $keep > $KEEP_MAX} {
            error "keep is 0 to $KEEP_MAX seconds"
        }
        set bridge [xsearch $app -get @bridge]
        if {$bridge ne "" && ![regexp {^[a-z0-9][a-z0-9.-]{0,31}$} $bridge]} {
            error "bridge is a word"
        }
        dict create url $url session $session keep [scan $keep %d] \
            data [Flag [xsearch $app -get @data]] bridge $bridge \
            same_origin [Flag [xsearch $app -get @same-origin]]
    }

    # An XML boolean: true or 1.
    proc Flag {v} { expr {$v in {true 1}} }

    # --- keep, send_data -----------------------------------------------

    method WebappKeep {args} {
        array set opts {-jid "" -session "" -command "" -onerror ""}
        array set opts $args
        set peer [$self Peer webapp_keep $opts(-jid)]
        set session [Session webapp_keep $opts(-session)]
        set ecb [tacky_onerror $client mtproto webapp_keep $opts(-command) $opts(-onerror)]
        $self WithGateway webapp_keep $peer $ecb [list $client iq request -type set -to $peer \
            -timeout $TIMEOUT_MS -payload [j webapp-keep -ns $NS -session $session] \
            -command [mymethod OnDone $opts(-command) $ecb]]
    }

    method WebappSendData {args} {
        array set opts {-jid "" -session "" -data "" -command "" -onerror ""}
        array set opts $args
        set peer [$self Peer webapp_send_data $opts(-jid)]
        set session [Session webapp_send_data $opts(-session)]
        set data $opts(-data)
        set n [string length [encoding convertto utf-8 $data]]
        if {$n == 0 || $n > $DATA_MAX} {
            error "mtproto webapp_send_data: data is 1 to $DATA_MAX bytes"
        }
        if {[regexp {[\u0000-\u0008\u000b\u000c\u000e-\u001f￾￿]} $data]} {
            error "mtproto webapp_send_data: data holds a character XML cannot carry"
        }
        set ecb [tacky_onerror $client mtproto webapp_send_data $opts(-command) $opts(-onerror)]
        $self WithGateway webapp_send_data $peer $ecb [list $client iq request -type set -to $peer \
            -timeout $TIMEOUT_MS -payload [j webapp-data -ns $NS -session $session -body $data] \
            -command [mymethod OnDone $opts(-command) $ecb]]
    }

    method OnDone {cmd ecb stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            Fail $ecb [Words [dict get [stanza_error $stanza] condition]]
            return
        }
        if {$cmd ne ""} { {*}$cmd 1 }
    }

    # --- Errors --------------------------------------------------------

    # The words of a refused request (mtproto-1.md, "Web apps").
    proc Words {condition} {
        switch -- $condition {
            item-not-found { return "gone: the app's button or session is no longer valid" }
            not-acceptable - bad-request { return "not acceptable: the contact refused the request ($condition)" }
            feature-not-implemented - service-unavailable {
                return "unsupported: the contact offers no web apps"
            }
            forbidden - not-authorized - registration-required - not-allowed {
                return "refused: $condition"
            }
            remote-server-timeout { return "timed out: no answer from the contact" }
            default { return "failed: $condition" }
        }
    }

    proc Fail {ecb why} {
        if {$ecb ne ""} { {*}$ecb $why }
    }
}
