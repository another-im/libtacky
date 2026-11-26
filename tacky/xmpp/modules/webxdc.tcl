if 0 {
    tacky_webxdc - XEP-0491 WebXDC (0.1.4, Experimental), since 1.2.0 (a
    skeleton since 1.1.6, reserved in the API at 0.9.9-alpha6).

    An app is a .xdc file share whose message carries a <thread/>: the
    instance's app_id is that thread (XEP-0491 names an instance so). A
    received widget is an ordinary row (message.tcl), its attachment of
    type application/webxdc+zip or named *.xdc, and its Message.media
    names `webxdc` beside `file` (media_kinds); the row's `thread` is the
    app_id. The thread is minted fresh (a UUID), never a message id, so the
    widget and its chat stay on the timeline (no thread root here).

    A state update is a message of the same thread carrying
    <x xmlns='urn:xmpp:webxdc:0'/> (document, summary, the XEP-0335 JSON
    payload, the info as the <body/>). message.tcl Classify hands every
    such message here (Observe) -- live, a carbon, the archive's copy,
    ours or a peer's, after any decryption -- and it is never a chat row:
    it is filed in webxdc_update, numbered per instance in arrival order
    (`serial`), deduplicated on its origin-id (else the stanza-id) and its
    sender, webxdc_instance keeping the launcher's document, summary and
    max_serial, and told as webxdc <Update>. The info is the update's
    (WebxdcUpdate.info), for the host to show as the app's notice.

    Realtime data (XEP-0491 §8) is a message of the thread with
    <no-store/> and a base64 <data/>: a headline in a 1:1 chat, a
    groupchat in a room (a room relays no occupant's headline). Only one
    arriving live and undelayed is told (webxdc <Realtime>); nothing of it
    is stored, an archived or offline copy, and our own, are dropped.

    Who sent an update or data: a contact's bare JID, in a room the
    sender's occupant id (XEP-0421, what XEP-0491's selfAddr is there),
    else room/nick; ours is our bare JID everywhere. Updates are bounded: MAX_PAYLOAD bytes of payload and
    MAX_UPDATES per instance; past either an update is dropped.

    Sealed (since 1.3.0). In a chat or room whose OMEMO is on, an update
    and realtime data go inside an OMEMO 2 envelope (XEP-0420 <content/>:
    the <thread/>, the <x/> or <data/>, the info's <body/>; omemo
    encrypt_envelope, as groupcall.tcl's call messages) to the chat's
    devices on a :2 list and ours, with nothing of the app beside the
    ciphertext: the XEP-0380 marker, the origin-id and <store/> (an
    update, archived as the clear one is) or <no-store/> (realtime data).
    Bodiless: no XEP-0384 fallback body, an update being the app's and no
    message to push for. They are read back as any enveloped payload is
    (omemo SynthesisePlain, then message.tcl Classify hands them here). A
    send while the keys are being fetched waits for them (SEAL_RETRY_MS,
    SEAL_TRIES times; realtime data is dropped at once) and is then
    dropped, never sent in the clear; the update stays filed as ours. A
    chat none of whose devices reads OMEMO 2 (0.3 seals a <body/>'s text
    alone) refuses both ({WEBXDC ENCRYPTED}); a contact with no OMEMO at
    all where the default turned it on (omemo DefaultPlaintext) gets them
    in the clear, as a message would. In an OTR or MTProto secret chat or
    an encrypted Matrix chat they are refused with that module's error
    (message RefuseSecret).

    Missing (WIP): no disco feature (the XEP defines none); the host
    renders and sandboxes the app.

    Tacky API:
        tacky webxdc send_app    -acc $acc -jid $chat -path $xdcFile
            -> the app_id (the widget message's thread)
        tacky webxdc send_update -acc $acc -jid $chat -app_id $id -payload $json
                                 ?-info $t? ?-document $t? ?-summary $t?
            -> the update message's id (its serial in <Update>)
        tacky webxdc updates     -acc $acc -jid $chat -app_id $id ?-since $serial?
            -> the updates after serial `since` (all of them without it)
        tacky webxdc send_realtime -acc $acc -jid $chat -app_id $id -data $bytes
            -> the message's id

    Events:
        webxdc <Update>   -jid $chat -app_id $id -serial $n
        webxdc <Realtime> -jid $chat -app_id $id -from $sender -data $bytes

    The pure procs:
        webxdc::app_thread msgNode         -> the thread of a message carrying
                                              a widget (a SIMS file of type
                                              application/webxdc+zip, bare or
                                              in its XEP-0372 reference, an
                                              XEP-0447 file of that type, or
                                              an OOB url ending .xdc), or ""
        webxdc::is_app_attachment att      -> 1 for a row's attachment that
                                              is an app (its mime, its name
                                              or url ending .xdc)
        webxdc::update_children update     -> the children of an update's
                                              message: <thread/>, <x/> and the
                                              info as <body/>
        webxdc::parse_update msgNode       -> {thread info document summary
                                              payload has_payload} or "" (no <x/>)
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
    variable NS_REF urn:xmpp:reference:0
    variable NS_JFT urn:xmpp:jingle:apps:file-transfer:5
    variable NS_SFS urn:xmpp:sfs:0
    variable NS_FILE urn:xmpp:file:metadata:0
    variable NS_OOB jabber:x:oob
    variable NS_HINTS urn:xmpp:hints
    variable MIME application/webxdc+zip
    # An update's payload past this many bytes is dropped (webxdc's own
    # sendUpdateMaxSize is of this order), and so is every update of an
    # instance past MAX_UPDATES.
    variable MAX_PAYLOAD 131072
    variable MAX_UPDATES 20000
}

proc webxdc::app_thread {msgNode} {
    variable NS_SIMS
    variable NS_REF
    variable NS_JFT
    variable NS_SFS
    variable NS_FILE
    variable NS_OOB
    variable MIME
    set thread [string trim [xsearch $msgNode thread -get body]]
    if {$thread eq ""} { return "" }
    set sims [xsearch $msgNode media-sharing -ns $NS_SIMS]
    foreach ref [xsearch $msgNode reference -ns $NS_REF] {
        lappend sims {*}[xsearch $ref media-sharing -ns $NS_SIMS]
    }
    foreach ms $sims {
        foreach f [xsearch $ms file -ns $NS_JFT] {
            if {[string trim [xsearch $f media-type -get body]] eq $MIME} {
                return $thread
            }
        }
    }
    foreach fs [xsearch $msgNode file-sharing -ns $NS_SFS] {
        foreach f [xsearch $fs file -ns $NS_FILE] {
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

proc webxdc::is_app_attachment {att} {
    variable MIME
    if {[string tolower [dict getdef $att mime ""]] eq $MIME} { return 1 }
    if {[string match -nocase *.xdc [dict getdef $att name ""]]} { return 1 }
    set url [lindex [split [dict getdef $att url ""] ?#] 0]
    string match -nocase *.xdc $url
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

tacky::type tacky_webxdc {
    option -client -readonly yes
    variable client
    # A sealed update whose keys are being fetched is tried again every
    # SEAL_RETRY_MS, SEAL_TRIES times (as groupcall.tcl's call messages).
    typevariable SEAL_RETRY_MS 500
    typevariable SEAL_TRIES 20

    constructor args {
        $self configurelist $args
        set client $options(-client)
    }

    method Db {} { [$client store] db }

    # The chat a host names: a room's ?join form kept, a bare JID that is
    # a room we know made one, a room PM's room/nick kept, else the bare JID.
    method Chat {jid} {
        if {[string match {*\?join} $jid]} {
            regsub {\?join$} $jid {} room
            return "[jid norm [jid bare $room]]?join"
        }
        if {[jid resource $jid] ne ""} { return "[jid norm [jid bare $jid]]/[jid resource $jid]" }
        set bare [jid norm [jid bare $jid]]
        if {[catch {$client message IsKnownRoom $bare} known] == 0 && $known} {
            return ${bare}?join
        }
        return $bare
    }

    proc NewThread {} {
        if {[catch {::tacky::omemo::random 16} r] || [string length $r] != 16} {
            set r [binary format I4 [list [expr {int(rand() * 0xffffffff)}] \
                [clock clicks] [tacky::clock microseconds] [expr {int(rand() * 0xffffffff)}]]]
        }
        binary scan $r H8H4H4H4H12 a b c d e
        return $a-$b-$c-$d-$e
    }

    proc NewId {} {
        if {[catch {binary encode hex [::tacky::omemo::random 8]} id]} {
            set id [format %08x%08x [expr {int(rand() * 0xffffffff)}] [clock clicks]]
        }
        return wx-$id
    }

    # How an update or realtime data goes to $chat: clear (no OMEMO for
    # the chat, or a contact with no OMEMO at all where the chat's default
    # turned it on: omemo DefaultPlaintext), seal (inside an OMEMO 2
    # envelope to the chat's :2 devices and ours, omemo envelope_check) or
    # wait (the keys are being fetched). Never into a secret chat (an OTR
    # or MTProto one, an encrypted Matrix chat: message.tcl RefuseSecret,
    # whose module's own error is raised), and never in the clear into a
    # chat whose messages OMEMO seals: one nothing of which reads OMEMO 2
    # (its devices on 0.3 alone, set to 0.3 alone) is refused
    # ({WEBXDC ENCRYPTED}), 0.3 sealing a body's text and nothing else.
    method Seal {what chat} {
        if {[$client has message]} {
            $client message RefuseSecret $chat "a WebXDC [expr {$what eq "send_update" ? "update" : "realtime packet"}]"
        }
        if {![$client has omemo]} { return clear }
        if {[catch {$client omemo IsEnabled $chat} on] || !$on} { return clear }
        set why [$client omemo envelope_check $chat]
        if {$why eq ""} { return seal }
        lassign $why code msg
        if {[lindex $code 0] eq "TACKY_OMEMO_NOT_READY"} { return wait }
        if {![catch {$client omemo DefaultPlaintext $chat} plain] && $plain} { return clear }
        return -code error -errorcode {WEBXDC ENCRYPTED} \
            "webxdc $what: $chat is encrypted and none of its devices reads an OMEMO 2 envelope, and an app's [expr {$what eq "send_update" ? "updates" : "data"}] would go in the clear ($msg)"
    }

    # Write the message to $to of $msgType with id $id carrying $content (the
    # update's or the data's children) and $outside (hints, origin-id,
    # which are the server's and stand beside a ciphertext): in the clear,
    # or sealed in an OMEMO 2 envelope with nothing of the app's outside
    # it. A send whose keys are being fetched waits for them (SEAL_RETRY_MS,
    # at most SEAL_TRIES times; realtime data, worth nothing late, not at
    # all) and is then dropped, never sent in the clear.
    method Deliver {chat how to msgType id content outside {tries 0}} {
        if {$how eq "wait"} {
            set realtime [expr {"no-store" in [lmap k $outside { dict get $k tag }]}]
            if {$tries >= ($realtime ? 0 : $SEAL_TRIES)} {
                jlog warn "webxdc: $id to $chat dropped: its OMEMO keys did not come"
                return
            }
            if {$tries > 0 && [catch {$self Seal deliver $chat} how]} {
                jlog warn "webxdc: $id to $chat dropped: $how"
                return
            }
            if {$how eq "wait"} {
                tacky::clock after $SEAL_RETRY_MS [mymethod Deliver $chat wait $to $msgType $id $content $outside [incr tries]]
                return
            }
        }
        set stanza [j message -to $to -type $msgType -id $id]
        if {$how eq "clear"} {
            dict set stanza children [list {*}$content {*}$outside]
            $client write $stanza
            return
        }
        # Inside the envelope every element names its namespace (XEP-0420):
        # <thread/> and the info's <body/> are jabber:client's.
        set content [lmap c $content {
            if {[dict getdef $c ns ""] eq ""} { dict set c ns jabber:client }
            set c
        }]
        try {
            set enc [$client omemo encrypt_envelope $chat $content]
        } trap TACKY_OMEMO_NOT_READY {} {
            $self Deliver $chat wait $to $msgType $id $content $outside [incr tries]
            return
        } trap TACKY_OMEMO_TERMINAL {err} {
            jlog warn "webxdc: $id to $chat dropped, not sent in the clear: $err"
            return
        }
        # XEP-0420 section 9: only the server's elements beside the
        # envelope, XEP-0380's marker naming OMEMO 2; bodiless (an update is
        # the app's, never a chat message to push for), the hints as the
        # clear form has them (<store/> keeps an update archived, realtime
        # data's <no-store/> keeps it out).
        dict set stanza children [list $enc \
            [j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:omemo:2] {*}$outside]
        $client write $stanza
    }

    # The stanza's to and type for a chat: a room's groupchat, else $other
    # (chat for an update, headline for realtime data) to the peer.
    method Address {chat other} {
        if {[string match {*\?join} $chat]} {
            regsub {\?join$} $chat {} to
            return [list $to groupchat]
        }
        return [list $chat $other]
    }

    tackymethod send_app {args} {
        set chat [$self Chat [dict get $args -jid]]
        set path [dict get $args -path]
        if {![file isfile $path]} { error "webxdc send_app: no such file: $path" }
        # The name a share goes under is the path's (send_file), and a .xdc
        # is what both its media type and a peer's OOB test read.
        if {![string match -nocase *.xdc $path]} {
            error "webxdc send_app: not a .xdc file: [file tail $path]"
        }
        set thread [NewThread]
        $client message send_file -chat $chat -path $path -thread $thread
        return $thread
    }

    tackymethod send_update {args} {
        set opts [dict merge {-info "" -document "" -summary "" -payload ""} $args]
        set chat [$self Chat [dict get $opts -jid]]
        set appId [string trim [dict get $opts -app_id]]
        if {$appId eq ""} { error "webxdc send_update: -app_id is required" }
        set how [$self Seal send_update $chat]
        set payload [dict get $opts -payload]
        if {[string length [encoding convertto utf-8 $payload]] > $::webxdc::MAX_PAYLOAD} {
            error "webxdc send_update: the payload is over $::webxdc::MAX_PAYLOAD bytes"
        }
        set update [dict create thread $appId info [dict get $opts -info] \
            document [dict get $opts -document] summary [dict get $opts -summary] \
            payload $payload has_payload [expr {$payload ne ""}]]
        lassign [$self Address $chat chat] to type
        set id [NewId]
        $self Deliver $chat $how $to $type $id [webxdc::update_children $update] \
            [list [j origin-id -ns urn:xmpp:sid:0 -id $id] [j store -ns $::webxdc::NS_HINTS]]
        $self StoreUpdate $chat $appId [jid bare [$client cget -jid]] 1 $id \
            [tacky::clock microseconds] $update
        return $id
    }

    tackymethod updates {args} {
        set opts [dict merge {-since 0} $args]
        set chat [$self Chat [dict get $opts -jid]]
        set appId [dict get $opts -app_id]
        set since [dict get $opts -since]
        if {![string is entier -strict $since]} { set since 0 }
        set acc [$client account_id]
        set out {}
        [$self Db] eval {SELECT serial, timestamp, sender, is_own, payload, info, document, summary
                FROM webxdc_update WHERE account_id = $acc AND chat_jid = $chat
                AND instance = $appId AND serial > $since ORDER BY serial} r {
            lappend out [dict create app_id $appId serial $r(serial) timestamp $r(timestamp) \
                sender $r(sender) is_own $r(is_own) payload $r(payload) info $r(info) \
                document $r(document) summary $r(summary)]
        }
        return $out
    }

    tackymethod send_realtime {args} {
        set chat [$self Chat [dict get $args -jid]]
        set appId [string trim [dict get $args -app_id]]
        if {$appId eq ""} { error "webxdc send_realtime: -app_id is required" }
        set how [$self Seal send_realtime $chat]
        set data [dict get $args -data]
        if {[string length $data] > $::webxdc::MAX_PAYLOAD} {
            error "webxdc send_realtime: the data is over $::webxdc::MAX_PAYLOAD bytes"
        }
        lassign [$self Address $chat headline] to type
        set id [NewId]
        set kids [webxdc::realtime_children $appId $data]
        # <no-store/> is the server's: beside the envelope, not in it.
        set outside [lmap k $kids { if {[dict get $k tag] ne "no-store"} continue; set k }]
        set content [lmap k $kids { if {[dict get $k tag] eq "no-store"} continue; set k }]
        $self Deliver $chat $how $to $type $id $content $outside
        return $id
    }

    # A message of the chat carrying <x xmlns='urn:xmpp:webxdc:0'/> or a
    # realtime <data/> (message.tcl Classify, after any decryption): 1 when
    # it is one (and so no row), else 0. $ids is Classify's {serverId ownId
    # originId}; $live 1 for a stanza arriving now, undelayed.
    method Observe {chatJid msgNode ts ids live} {
        set rt [webxdc::parse_realtime $msgNode]
        set update ""
        if {$rt eq ""} {
            set update [webxdc::parse_update $msgNode]
            if {$update eq ""} { return 0 }
        }
        set sender [$client message resolveSender $chatJid $msgNode]
        set from [dict get $sender sender_id]
        # Ours, a room's reflection or a carbon included, is filed under our
        # bare JID as send_update files it, so the copy finds the row.
        if {[dict get $sender is_own]} {
            set from [jid bare [$client cget -jid]]
        } elseif {[IsMucChatJid $chatJid]} {
            set occ [$client message OccupantIdOf $msgNode]
            if {$occ ne ""} {
                set from $occ
            } else {
                set from [xsearch $msgNode -get @from]
            }
        }
        if {$from eq ""} { return 1 }
        if {$rt ne ""} {
            set thread [dict get $rt thread]
            if {$live && $thread ne "" && ![dict get $sender is_own]} {
                $client emit webxdc <Realtime> -jid $chatJid -app_id $thread \
                    -from $from -data [dict get $rt data]
            }
            return 1
        }
        set thread [dict get $update thread]
        if {$thread eq ""} { return 1 }
        lassign $ids serverId ownId originId
        set key [if {$originId ne ""} {string cat $originId} else {string cat $serverId}]
        $self StoreUpdate $chatJid $thread $from [dict get $sender is_own] $key $ts $update
        return 1
    }

    # Write one update row and move webxdc_instance's document, summary and
    # max_serial; <Update> for a new one. One already filed (the same
    # message id from the same sender), one over the payload bound or past
    # the instance's MAX_UPDATES is dropped.
    method StoreUpdate {chat appId from isOwn msgId ts update} {
        set payload [dict get $update payload]
        if {[string length [encoding convertto utf-8 $payload]] > $::webxdc::MAX_PAYLOAD} {
            jlog debug "webxdc: an update of $appId in $chat over the payload bound dropped"
            return 0
        }
        set db [$self Db]
        set acc [$client account_id]
        set info [dict get $update info]
        set document [dict get $update document]
        set summary [dict get $update summary]
        set isOwn [expr {$isOwn ? 1 : 0}]
        set serial 0
        $db transaction {
            if {$msgId ne "" && [$db exists {SELECT 1 FROM webxdc_update
                    WHERE account_id = $acc AND chat_jid = $chat AND instance = $appId
                    AND msg_id = $msgId AND sender = $from}]} {
                return 0
            }
            set max [$db onecolumn {SELECT max_serial FROM webxdc_instance
                WHERE account_id = $acc AND chat_jid = $chat AND instance = $appId}]
            if {$max eq ""} {
                set max 0
                $db eval {INSERT INTO webxdc_instance (account_id, chat_jid, instance)
                    VALUES ($acc, $chat, $appId)}
            }
            if {$max >= $::webxdc::MAX_UPDATES} {
                jlog debug "webxdc: $appId in $chat is at its $::webxdc::MAX_UPDATES updates"
                return 0
            }
            set serial [expr {$max + 1}]
            $db eval {INSERT INTO webxdc_update (account_id, chat_jid, instance, serial,
                    timestamp, msg_id, sender, is_own, payload, info, document, summary)
                VALUES ($acc, $chat, $appId, $serial, $ts, $msgId, $from, $isOwn,
                    $payload, $info, $document, $summary)}
            $db eval {UPDATE webxdc_instance SET max_serial = $serial,
                    document = CASE WHEN $document != '' THEN $document ELSE document END,
                    summary = CASE WHEN $summary != '' THEN $summary ELSE summary END
                WHERE account_id = $acc AND chat_jid = $chat AND instance = $appId}
        }
        $client emit webxdc <Update> -jid $chat -app_id $appId -serial $serial
        return $serial
    }
}
