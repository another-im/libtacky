if 0 {
    tacky_webxdc - XEP-0491 WebXDC (0.1.4, Experimental). RESERVED: not
    implemented; a skeleton since 1.1.6: the namespaces, the update and
    realtime element builders and parsers and the widget test, as pure procs
    below (namespace webxdc); no protocol logic.

    The API is reserved at 0.9.9-alpha6 (reserved.tcl); every method answers
    "not implemented: webxdc <method> (XEP-0491; reserved in the API at
    0.9.9-alpha6)" and does nothing else. No disco feature is advertised.

    The storage is already there (tacky/core/storage.tcl, schema v10):
    webxdc_update keeps an app instance's state updates, numbered per
    instance in arrival order (`serial`), with sender, payload, info,
    document and summary; webxdc_instance keeps what a launcher shows
    (document, summary, max_serial). `instance` there is the app_id here.
    `message clear_history` (messagestore clearChat) already deletes both
    with the chat's rows.

    What it will do: send a .xdc app as a file share whose message is the
    instance (its id the app_id), carry state updates as XEP-0491 messages
    that name it, store them in webxdc_update and hand them to the host's
    sandbox in serial order.

    Tacky API:
        tacky webxdc send_app    -acc $acc -jid $chat -path $xdcFile
            -> the app_id (the widget message's thread)
        tacky webxdc send_update -acc $acc -jid $chat -app_id $id -payload $json
        tacky webxdc updates     -acc $acc -jid $chat -app_id $id ?-since $serial?
            -> the updates after serial `since` (all of them without it)
        tacky webxdc send_realtime -acc $acc -jid $chat -app_id $id -data $bytes
            (since 1.1.6: a realtime channel's ephemeral data, XEP-0491 §5;
            its error says "reserved in the API at 1.1.6")

    Events (reserved; nothing emits them yet):
        webxdc <Update>   -jid $chat -app_id $id -serial $n
        webxdc <Realtime> -jid $chat -app_id $id -from $sender -data $bytes
                          (since 1.1.6)

    XEP-0491 names an instance by the widget message's <thread/>: the
    app_id will be that thread id, which send_app mints.

    The skeleton's pure procs (nothing calls them yet):
        webxdc::app_thread msgNode         -> the thread of a message carrying
                                              a widget (a SIMS file of type
                                              application/webxdc+zip, or an OOB
                                              url ending .xdc), or ""
        webxdc::update_children update     -> the children of an update's
                                              message: <thread/>, <x/> and the
                                              info as <body/>
        webxdc::parse_update msgNode       -> {thread info document summary
                                              payload} or "" (no <x/>)
        webxdc::realtime_children thread data
                                           -> <thread/>, <no-store/>, <data/>
        webxdc::parse_realtime msgNode     -> {thread data} (data decoded) or ""

    An update dict: thread, info (the body), document, summary and payload
    (the JSON text inside XEP-0335's <json/>, "" when none; has_payload says
    whether there was one).
}

namespace eval webxdc {
    variable NS urn:xmpp:webxdc:0
    variable NS_JSON urn:xmpp:json:0
    variable NS_SIMS urn:xmpp:sims:1
    variable NS_JFT urn:xmpp:jingle:apps:file-transfer:5
    variable NS_OOB jabber:x:oob
    variable NS_HINTS urn:xmpp:hints
    variable MIME application/webxdc+zip
}

proc webxdc::app_thread {msgNode} {
    variable NS_SIMS
    variable NS_JFT
    variable NS_OOB
    variable MIME
    set thread [string trim [xsearch $msgNode thread -get body]]
    if {$thread eq ""} { return "" }
    foreach ms [xsearch $msgNode media-sharing -ns $NS_SIMS] {
        foreach f [xsearch $ms file -ns $NS_JFT] {
            if {[string trim [xsearch $f media-type -get body]] eq $MIME} {
                return $thread
            }
        }
    }
    foreach x [xsearch $msgNode x -ns $NS_OOB] {
        set url [string trim [xsearch $x url -get body]]
        if {[string match -nocase *.xdc [lindex [split $url ?#] 0]]} {
            return $thread
        }
    }
    return ""
}

proc webxdc::update_children {update} {
    variable NS
    variable NS_JSON
    set u [dict merge {thread "" info "" document "" summary "" payload ""
        has_payload 0} $update]
    if {[dict get $u payload] ne ""} { dict set u has_payload 1 }
    set out [list [j thread -body [dict get $u thread]]]
    lappend out [j x -ns $NS {
        if {[dict get $u document] ne ""} { j document -body [dict get $u document] }
        if {[dict get $u summary] ne ""} { j summary -body [dict get $u summary] }
        if {[dict get $u has_payload]} {
            j json -ns $NS_JSON -body [dict get $u payload]
        }
    }]
    if {[dict get $u info] ne ""} { lappend out [j body -body [dict get $u info]] }
    return $out
}

proc webxdc::parse_update {msgNode} {
    variable NS
    variable NS_JSON
    set x [lindex [xsearch $msgNode x -ns $NS] 0]
    if {$x eq ""} { return "" }
    set json [lindex [xsearch $x json -ns $NS_JSON] 0]
    dict create thread [string trim [xsearch $msgNode thread -get body]] \
        info [xsearch $msgNode body -get body] \
        document [xsearch $x document -ns $NS -get body] \
        summary [xsearch $x summary -ns $NS -get body] \
        payload [expr {$json eq "" ? "" : [dict get $json body]}] \
        has_payload [expr {$json ne ""}]
}

proc webxdc::realtime_children {thread data} {
    variable NS
    variable NS_HINTS
    list [j thread -body $thread] [j no-store -ns $NS_HINTS] \
        [j data -ns $NS -body [binary encode base64 $data]]
}

proc webxdc::parse_realtime {msgNode} {
    variable NS
    set d [lindex [xsearch $msgNode data -ns $NS] 0]
    if {$d eq ""} { return "" }
    if {[catch {binary decode base64 -strict [string trim [dict get $d body]]} bytes]} {
        return ""
    }
    dict create thread [string trim [xsearch $msgNode thread -get body]] data $bytes
}

snit::type tacky_webxdc {
    option -client -readonly yes

    constructor args {
        $self configurelist $args
    }

    tackymethod send_app {args} {
        tacky_not_implemented "webxdc send_app" XEP-0491
    }

    tackymethod send_update {args} {
        tacky_not_implemented "webxdc send_update" XEP-0491
    }

    tackymethod updates {args} {
        tacky_not_implemented "webxdc updates" XEP-0491
    }

    tackymethod send_realtime {args} {
        tacky_not_implemented "webxdc send_realtime" XEP-0491 1.1.6
    }

    # --- Hooks of the implementation to come (skeleton since 1.1.6) -------
    # Nothing calls these: message.tcl does not hand webxdc messages here,
    # and no feature is advertised.

    # A message of a chat carrying <x xmlns='urn:xmpp:webxdc:0'/> or a
    # realtime <data/>: file the update (webxdc_update, the next serial of
    # its instance) and emit <Update>, or pass the data on as <Realtime>.
    method OnMessage {chat from msgNode} {}

    # Write one update row and move webxdc_instance's document, summary and
    # max_serial.
    method StoreUpdate {chat appId from update} {}
}
