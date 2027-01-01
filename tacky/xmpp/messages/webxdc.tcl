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
    (WebxdcUpdate.info).

    Of an update filed anew (since 1.5, StoreUpdate's one answer of
    whether it was here already, so a carbon, a reflection or the
    archive's copy adds nothing):
      - its info is a notice in the chat's history, content type
        `webxdc_info` {app_id body href own jid nick occupant_id}: from
        nobody (from_jid ''), never unread, notified or the chat's preview
        (InfoRow), its content naming who sent the update (Who, since
        1.5-rc7). Anyone may write an update for any thread, so there is a
        row only where the chat has the thread's app; the info of an update
        read before its app (an archive is read newest page first) waits in
        webxdc_update.notice and is filed as the app's row is (OnInserted).
      - its <notify/> (Monocles' form: a JSON object of address -> text,
        `*` for everybody, in the <x/>) alerts through the notify module,
        notify <Notify> with app_id, when it is not ours and names us
        (our self_addr; in a 1:1 our bare JID too) or everybody. Naming us
        is a mention in a room alone; in a 1:1 it alerts as any message of
        that contact would. No row
        and no unread count of its own. What it says to us is kept with
        the update (webxdc_update.notify, NoteFor) until it was told, or
        judged not to be: one that comes as a stanza is told then, one the
        archive brings (since 1.5-rc7) with its chat's catch-up, as a
        missed message is (NotesPending, notify.tcl OnCatchupDone).
      - href, a place in the app its info opens (docs/protocol/webxdc-0.md:
        <href xmlns='https://ns.another.im/webxdc/0'/> in the <x/>).

    Realtime data (XEP-0491 §8) is a message of the thread with
    <no-store/> and the data in base64. Since 1.4.0 it goes in the form
    Cheogram and Monocles send and read, <x xmlns='urn:xmpp:webxdc:0'>
    <data/></x>, a chat message in a 1:1 chat and a groupchat in a room;
    the XEP's own form (a headline with <data/> a direct child, what 1.3.10
    and before sent), which no deployed client reads, is still read. Only
    one arriving live and undelayed is told (webxdc <Realtime>); nothing of
    it is stored, an archived or offline copy, and our own, are dropped.

    The app itself (since 1.4.0). describe reads an instance's .xdc for
    the host to run: the widget's file through the file module (`file
    read`, so a file kept as OMEMO ciphertext at rest is decrypted in
    memory; nothing is unpacked to disk), or the bytes or a path the host
    hands over (-data, -path: the browser build keeps a file's bytes in the
    page). The archive is read by tacky::core::zip with its bounds (32 MiB
    checked before reading, 2000 entries, 16 MiB a file, 64 MiB together,
    no traversal, no encryption, no zip64) and must hold index.html. Of
    manifest.toml only `name` and `source_code_url` are read (manifest, no
    TOML parser); the icon is icon.png, icon.jpg or icon.webp at the root,
    at most MAX_ICON bytes. selfAddr and selfName are Cheogram's: in a room
    and its private chats our occupant id, else an id of our own making
    (RoomSelf), and our nick there; elsewhere our bare JID's, and our nick,
    else our JID's local part. An address made of a JID is `xmpp:` and the
    JID percent-encoded as Android's Uri.encode with `@/+` left alone (since
    1.5), which is what Cheogram and Monocles write. The
    directory read is kept per instance (Archives: CACHE_MAX of them, the
    host's bytes CACHE_BYTES at most, least recently used first), never
    the inflated files; `file` answers one entry from it, reading only that
    entry's range of a file on disk, and a cold cache is an error (`not
    loaded`) for the host to describe again. inspect reads a .xdc in no
    chat (a host's shelf of apps) the same way and keeps nothing.
    An instance's app is its origin's (AppSource, Origin): the widget of
    the sender of the oldest widget row of its thread by the rows' own
    stamps, pinned in the module's state with that stamp when first asked
    and taken over by an older row of another sender when one is stored
    (the original paged in after a reuse was seen: Repinned drops the
    cached archive and tells the widget rows again as message <Edited>),
    never when it is pinned to us. Only the pinned widget is served:
    retracted, the instance has no app, and a later .xdc naming the same
    thread, the origin's or another sender's, is never served for it (a
    retracted message of the thread that was no widget is nothing to it). Where a clear update is dropped (ClearAccepted, below) a widget
    that came in the clear counts for nothing: it
    neither starts an instance nor takes one over nor is served, so a
    clear .xdc a server backdates into the archive, or one sent after a
    clear retraction of the sealed widget, never replaces the sealed app.
    A file a row offers both as an app and under another media type is no
    app. Whenever the app an instance serves changes (its origin moved,
    its widget retracted) the archive read for it is dropped and every
    widget row of its thread is told again as message <Edited>. What this
    leaves: an app sent in the clear before a chat's OMEMO was turned on
    no longer opens there (as its clear updates are not taken); under
    OMEMO 0.3 the <thread/> stands beside the ciphertext, so the server
    can put a sealed .xdc the same peer really sent under another
    instance's thread; and in a room a member holding its keys, with the
    room's server backdating its sealed .xdc in the archive, can still
    take over an instance not ours (one pinned to us is never taken over).
    Updates are not bound so: XEP-0491 has
    any participant update an instance, named by its thread alone, so a
    member reusing another's thread mixes its updates into that instance
    and nothing on the wire tells them apart. Errors
    carry {WEBXDC NO_APP}, {WEBXDC NOT_DOWNLOADED}, {WEBXDC TOO_LARGE},
    {WEBXDC BAD_APP WHY} (WHY tacky::core::zip's, or NO_INDEX),
    {WEBXDC NOT_LOADED} and {WEBXDC NO_FILE}, their messages the words a
    host maps (`no app`, `not downloaded`, ...).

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

    Read symmetrically (since 1.4.0): an update or realtime data that
    arrives in the clear is taken only where ours would itself go in the
    clear (ClearAccepted: OMEMO off for the chat, or a contact with no
    OMEMO at all where the default turned it on); elsewhere it is dropped,
    logged once per chat and instance, never filed or told -- a peer's, a
    room occupant's or our own carbon or reflection, live or from the
    archive. message.tcl Classify says whether it was opened from an
    envelope (the node's omemo_profile or matrix_decrypted). The cost:
    updates sent in the clear before OMEMO was turned on in a chat are not
    taken from the archive by a device that catches up afterwards (nothing
    records when a chat's encryption was turned on), and Cheogram's clear
    updates in an OMEMO chat are not read.

    Missing (WIP): no disco feature (the XEP defines none); the host
    renders and sandboxes the app (and rate-limits it: webxdc's
    sendUpdateInterval 10000, sendUpdateMaxSize MAX_PAYLOAD).

    Tacky API:
        tacky webxdc send_app    -acc $acc -jid $chat -path $xdcFile
            -> the app_id (the widget message's thread)
        tacky webxdc send_update -acc $acc -jid $chat -app_id $id -payload $json
                                 ?-info $t? ?-document $t? ?-summary $t?
                                 ?-href $relative? ?-notify $json?
            -> the update message's id (its serial in <Update>)
        tacky webxdc updates     -acc $acc -jid $chat -app_id $id ?-since $serial?
            -> the updates after serial `since` (all of them without it)
        tacky webxdc send_realtime -acc $acc -jid $chat -app_id $id -data $bytes
            -> the message's id
        tacky webxdc describe    -acc $acc -jid $chat -app_id $id ?-data $bytes | -path $p?
            -> {app_id name source_code_url icon icon_mime files size
                self_addr self_name document summary max_serial}, files a
               list of {name size}
        tacky webxdc file        -acc $acc -jid $chat -app_id $id -name $file
                                 ?-data $bytes | -path $p?
            -> the file's bytes
        tacky webxdc inspect     -acc $acc (-data $bytes | -path $p)
            -> {name source_code_url icon icon_mime files size}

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
                                              payload has_payload href notify}
                                              or "" (no <x/>)
        webxdc::clean_href href            -> the href, "" for one that is no
                                              place inside an app
        webxdc::notify_text json addrs     -> {text mention}: what an update's
                                              notify says to who goes by
                                              $addrs, mention 1 when it names
                                              one of them; {} for nothing
        webxdc::jid_addr jid               -> xmpp:<the JID, percent-encoded>
        webxdc::realtime_children thread data
                                           -> <thread/>, <no-store/>,
                                              <x><data/></x>
        webxdc::parse_realtime msgNode     -> {thread data} (data decoded) or "",
                                              either form
        webxdc::manifest text              -> {name N source_code_url U}, the
                                              ones manifest.toml gives
        webxdc::clean_name name            -> the name without control or
                                              direction characters, bounded

    An update dict: thread, info (the body), document, summary, href,
    notify (its JSON text as it came, "" when over MAX_NOTIFY) and payload
    (the JSON text inside XEP-0335's <json/>, "" when none; has_payload says
    whether there was one).
}

package require tacky::core::zip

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
    # What the XEP has no element for (docs/protocol/webxdc-0.md).
    variable NS_OWN https://ns.another.im/webxdc/0
    variable MIME application/webxdc+zip
    # An update's payload past this many bytes is dropped (webxdc's own
    # sendUpdateMaxSize is of this order), and so is every update of an
    # instance past MAX_UPDATES.
    variable MAX_PAYLOAD 131072
    variable MAX_UPDATES 20000
    # An update's href, its notify (all of its JSON) and the words of one
    # alert or info row, in characters.
    variable MAX_HREF 2048
    variable MAX_NOTIFY 16384
    variable MAX_WORDS 1024
    # describe: an app's name at most MAX_NAME characters, its source url
    # MAX_URL; its icon (icon.png, icon.jpg or icon.webp at the root) at
    # most MAX_ICON bytes, its manifest.toml MAX_MANIFEST, else none is read.
    variable MAX_NAME 64
    variable MAX_URL 2048
    variable MAX_ICON 1048576
    variable MAX_MANIFEST 65536
    variable ICONS {icon.png image/png icon.jpg image/jpeg icon.webp image/webp}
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

# The app of a widget row's attachments $atts, as {url path name}: the
# first app attachment whose url no other attachment of the row names
# under another media type (one file offered as a picture and as an app
# is fetched as the picture by itself, and is no app); {} when none.
proc webxdc::app_of {atts} {
    variable MIME
    foreach att $atts {
        if {[catch {webxdc::is_app_attachment $att} is] || !$is} continue
        set url [dict getdef $att url ""]
        set twice 0
        foreach o [expr {$url eq "" ? {} : $atts}] {
            if {[catch {dict getdef $o url ""} u] || $u ne $url} continue
            set mime [string tolower [dict getdef $o mime ""]]
            if {$mime ne "" && $mime ne $MIME} { set twice 1; break }
        }
        if {$twice} continue
        return [list $url [dict getdef $att path ""] [dict getdef $att name ""]]
    }
    return {}
}

proc webxdc::update_children {update} {
    variable NS
    variable NS_JSON
    variable NS_OWN
    set u [dict merge {thread "" info "" document "" summary "" payload ""
        has_payload 0 href "" notify ""} $update]
    if {[dict get $u payload] ne ""} { dict set u has_payload 1 }
    set out [list [j thread -body [dict get $u thread]]]
    lappend out [j x -ns $NS {
        if {[dict get $u document] ne ""} { j document -body [dict get $u document] }
        if {[dict get $u summary] ne ""} { j summary -body [dict get $u summary] }
        if {[dict get $u has_payload]} {
            j json -ns $NS_JSON -body [dict get $u payload]
        }
        if {[dict get $u notify] ne ""} { j notify -body [dict get $u notify] }
        if {[dict get $u href] ne ""} { j href -ns $NS_OWN -body [dict get $u href] }
    }]
    if {[dict get $u info] ne ""} { lappend out [j body -body [dict get $u info]] }
    return $out
}

proc webxdc::parse_update {msgNode} {
    variable NS
    variable NS_JSON
    variable NS_OWN
    variable MAX_NOTIFY
    set x [lindex [xsearch $msgNode x -ns $NS] 0]
    if {$x eq ""} { return "" }
    set notify [xsearch $x notify -ns $NS -get body]
    if {[string length $notify] > $MAX_NOTIFY} { set notify "" }
    set json [lindex [xsearch $x json -ns $NS_JSON] 0]
    dict create thread [string trim [xsearch $msgNode thread -get body]] \
        info [xsearch $msgNode body -get body] \
        document [xsearch $x document -ns $NS -get body] \
        summary [xsearch $x summary -ns $NS -get body] \
        payload [if {$json ne ""} {dict get $json body}] \
        has_payload [expr {$json ne ""}] \
        href [webxdc::clean_href [xsearch $x href -ns $NS_OWN -get body]] \
        notify $notify
}

# An href as an app gives it: relative to its index.html (`index.html#about`,
# `#about`, `page.html?x=1`), so that it never leads out of the app: no
# scheme, no host, no absolute path, no `..`, no control character or
# backslash (a browser reads one as a slash). "" for any other.
proc webxdc::clean_href {href} {
    variable MAX_HREF
    set href [string trim $href]
    if {$href eq "" || [string length $href] > $MAX_HREF
            || [regexp {[\x00-\x20\x7f\\]} $href]} { return "" }
    set path [lindex [split $href ?#] 0]
    if {[string index $path 0] eq "/" || [string first : $path] >= 0} { return "" }
    # A segment of dots alone, percent-encoded ones too.
    if {".." in [split [string map -nocase {%2e . %2f / %5c /} $path] /]} { return "" }
    return $href
}

# What an update's notify ($json, an object of address -> text) says to who
# goes by the addresses $addrs, the first one named; else its `*`, which is
# everybody's. The text on one line, without control or direction characters.
proc webxdc::notify_text {json addrs} {
    variable MAX_NOTIFY
    if {$json eq "" || [string length $json] > $MAX_NOTIFY} { return {} }
    if {[catch {::tacky::core::json::parse -null "" $json} d] || [catch {dict size $d}]} { return {} }
    foreach a [list {*}$addrs *] {
        if {$a eq "" || ![dict exists $d $a]} continue
        set text [webxdc::one_line [dict get $d $a]]
        if {$text ne ""} { return [list $text [expr {$a ne "*"}]] }
    }
    return {}
}

# A JID as an app's address: `xmpp:` and Android's Uri.encode(jid, "@/+"),
# the UTF-8 bytes of all but letters, digits and _-!.~'()*@/+ in %XX.
proc webxdc::jid_addr {jid} {
    set out xmpp:
    foreach c [split $jid ""] {
        if {[regexp {^[A-Za-z0-9_!.~'()*@/+-]$} $c]} { append out $c; continue }
        foreach b [split [encoding convertto utf-8 $c] ""] {
            append out % [format %02X [scan $b %c]]
        }
    }
    return $out
}

proc webxdc::realtime_children {thread data} {
    variable NS
    variable NS_HINTS
    list [j thread -body $thread] [j no-store -ns $NS_HINTS] \
        [j x -ns $NS { j data -ns $NS -body [binary encode base64 $data] }]
}

proc webxdc::parse_realtime {msgNode} {
    variable NS
    # Cheogram's form, <data/> inside <x/>, else the XEP's, a direct child.
    set d ""
    foreach x [xsearch $msgNode x -ns $NS] {
        set d [lindex [xsearch $x data -ns $NS] 0]
        if {$d ne ""} break
    }
    if {$d eq ""} { set d [lindex [xsearch $msgNode data -ns $NS] 0] }
    if {$d eq ""} { return "" }
    if {[catch {binary decode base64 -strict [string trim [dict get $d body]]} bytes]} {
        return ""
    }
    dict create thread [string trim [xsearch $msgNode thread -get body]] data $bytes
}

# The keys of an app's manifest.toml a host shows: `name` and
# `source_code_url`, top-level string values ("basic", with its escapes, or
# 'literal'); everything else of TOML is skipped, a table's keys included.
proc webxdc::manifest {text} {
    set out [dict create]
    foreach line [split $text \n] {
        set line [string trim $line]
        if {[string match {\[*} $line]} break
        if {![regexp {^(name|source_code_url)\s*=\s*(.*)$} $line -> key rest]} continue
        if {[regexp {^'([^']*)'} $rest -> v]} {
            dict set out $key $v
        } elseif {[regexp {^"((?:[^"\\]|\\.)*)"} $rest -> v]} {
            if {![catch {TomlUnescape $v} t]} { dict set out $key $t }
        }
    }
    return $out
}

# A TOML basic string's escapes, decoded by hand (never `subst` over a
# peer's text); an unknown escape or a code point out of range is an error.
proc webxdc::TomlUnescape {v} {
    set out ""
    set n [string length $v]
    for {set i 0} {$i < $n} {incr i} {
        set c [string index $v $i]
        if {$c ne "\\"} { append out $c; continue }
        set e [string index $v [incr i]]
        switch -- $e {
            b { append out \b }
            t { append out \t }
            n { append out \n }
            f { append out \f }
            r { append out \r }
            \" { append out \" }
            \\ { append out \\ }
            u - U {
                set len [expr {$e eq "u" ? 4 : 8}]
                set hex [string range $v [expr {$i + 1}] [expr {$i + $len}]]
                if {![regexp {^[0-9A-Fa-f]+$} $hex] || [string length $hex] != $len} {
                    error "a bad \\$e escape"
                }
                scan $hex %x cp
                if {$cp > 0x10ffff || ($cp >= 0xd800 && $cp <= 0xdfff)} {
                    error "a bad \\$e escape"
                }
                append out [format %c $cp]
                incr i $len
            }
            default { error "a bad escape" }
        }
    }
    return $out
}

# A name a host can show: control and format characters dropped, white
# space run together, at most MAX_NAME characters; "" when nothing is left.
proc webxdc::clean_name {name} {
    variable MAX_NAME
    webxdc::one_line $name $MAX_NAME
}

# TEXT an app's update shows outside the app: likewise, MAX_WORDS by default.
proc webxdc::one_line {name {max ""}} {
    variable MAX_WORDS
    if {$max eq ""} { set max $MAX_WORDS }
    set name [string map {\n { } \r { } \t { }} $name]
    set name [regsub -all {[\u0000-\u001f\u007f-\u009f​-‏‪-‮⁦-⁩﻿]} $name ""]
    set name [string trim [regsub -all {\s+} $name " "]]
    if {[string length $name] > $max} {
        set name [string trimright [string range $name 0 [expr {$max - 1}]]]
    }
    return $name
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
        # A widget row older than an instance's pinned origin (Origin).
        catch {$client bus subscribe $self messagestore:<Inserted> [mymethod OnInserted]}
        # The widget an instance serves retracted (AppSource): none now.
        catch {$client bus subscribe $self messagestore:<Retracted> [mymethod OnRetracted]}
        # A row put into a thread after it was stored (a direct file's, by
        # its announcement): looked at as a row stored is.
        catch {$client bus subscribe $self messagestore:<Threaded> [mymethod OnThreaded]}
    }

    destructor {
        catch {$client bus unsubscribe $self}
        # A send that waits for keys (Deliver).
        cancel_instance_timers $selfns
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
    # or MTProto one, an encrypted Matrix chat: message.tcl writers refuse,
    # whose module's own error is raised), and never in the clear into a
    # chat whose messages OMEMO seals: one nothing of which reads OMEMO 2
    # (its devices on 0.3 alone, set to 0.3 alone) is refused
    # ({WEBXDC ENCRYPTED}), 0.3 sealing a body's text and nothing else.
    #
    # Nor in the clear into a room that takes nothing so (message
    # sealing mustEncrypt: a MUX channel, an encrypted lobby, a lobby that has not
    # said its mode yet), whatever the chat's OMEMO says or this build has
    # (ClearInto, since 1.5.0-rc1): {WEBXDC ENCRYPTED}.
    method Seal {what chat} {
        if {[$client has message]} {
            $client message RefuseSecret $chat "a WebXDC [expr {$what eq "send_update" ? "update" : "realtime packet"}]"
        }
        if {![$client has omemo] && !([$client has message] && [$client message CanSeal $chat])} {
            return [$self ClearInto $what $chat]
        }
        # An error is no "off".
        set sealer [$client message Sealer $chat]
        if {![catch {{*}$sealer IsEnabled $chat} on] && !$on} { return [$self ClearInto $what $chat] }
        set why [{*}$sealer envelope_check $chat]
        if {$why eq ""} { return seal }
        lassign $why code msg
        if {[lindex $code 0] eq "TACKY_OMEMO_NOT_READY"} { return wait }
        if {![catch {{*}$sealer DefaultPlaintext $chat} plain] && $plain} { return [$self ClearInto $what $chat] }
        return -code error -errorcode {WEBXDC ENCRYPTED} \
            "webxdc $what: $chat is encrypted and none of its devices reads an OMEMO 2 envelope, and an app's [expr {$what eq "send_update" ? "updates" : "data"}] would go in the clear ($msg)"
    }

    # `clear`, or {WEBXDC ENCRYPTED} for a chat that takes nothing in the
    # clear. An error asking is no permission.
    method ClearInto {what chat} {
        if {[$client has message] && ([catch {$client message MustEncrypt $chat} m] || $m)} {
            return -code error -errorcode {WEBXDC ENCRYPTED} \
                "webxdc $what: $chat is end-to-end encrypted, and an app's data would go in the clear"
        }
        return clear
    }

    # -require_encryption: an update and realtime data have no row that could
    # say later that they did not go, so what is not sealed at once is refused,
    # while the keys are still fetched too.
    method SealedOnly {args what chat how} {
        if {![string is true -strict [dict getdef $args -require_encryption 0]]} { return 0 }
        if {$how eq "clear"} { $client message sealedonly refuse "webxdc $what" $chat }
        if {$how ne "seal"} {
            return -code error -errorcode {TACKY_MESSAGE SEND NOT_ENCRYPTED} \
                "webxdc $what: the keys of $chat are still being fetched: nothing was sent, try again in a moment"
        }
        return 1
    }

    # Write the message to $to of $msgType with id $id carrying $content (the
    # update's or the data's children) and $outside (hints, origin-id,
    # which are the server's and stand beside a ciphertext): in the clear,
    # or sealed in an OMEMO 2 envelope with nothing of the app's outside
    # it. A send whose keys are being fetched waits for them (SEAL_RETRY_MS,
    # at most SEAL_TRIES times; realtime data, worth nothing late, not at
    # all) and is then dropped, never sent in the clear. $sealedOnly: so is
    # one whose chat turns out to be in the clear meanwhile.
    method Deliver {chat how to msgType id content outside {tries 0} {sealedOnly 0}} {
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
                # Back in a room whose join's answer is slow: not counted
                # past the first (muc RejoinAsks).
                if {$tries == 0 || [catch {$client muc RejoinAsks $to} once] || !$once} { incr tries }
                tacky::clock after $SEAL_RETRY_MS [mymethod Deliver $chat wait $to $msgType $id $content $outside $tries $sealedOnly]
                return
            }
        }
        set stanza [j message -to $to -type $msgType -id $id]
        if {$how eq "clear"} {
            if {$sealedOnly} {
                jlog warn "webxdc: $id to $chat dropped: the chat is not encrypted"
                return
            }
            # Never into a room that takes nothing in the clear (ClearInto):
            # the callers' Seal refused it; this is the last gate.
            if {[catch {$self ClearInto deliver $chat} err]} {
                jlog warn "webxdc: $id to $chat dropped, not sent in the clear: $err"
                return
            }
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
            set enc [{*}[$client message Sealer $chat] encrypt_envelope $chat $content]
        } trap TACKY_OMEMO_NOT_READY {} {
            $self Deliver $chat wait $to $msgType $id $content $outside [incr tries] $sealedOnly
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
        dict set stanza children [list $enc [$client message SealedMarker $enc] {*}$outside]
        $client write $stanza
    }

    # The stanza's to and type for a chat: a room's groupchat, else $other
    # (chat, for an update and realtime data alike) to the peer.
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
        $client message send_file -chat $chat -path $path -thread $thread \
            -require_encryption [dict getdef $args -require_encryption 0]
        return $thread
    }

    tackymethod send_update {args} {
        set opts [dict merge {-info "" -document "" -summary "" -payload "" -href "" -notify ""} $args]
        set chat [$self Chat [dict get $opts -jid]]
        set appId [string trim [dict get $opts -app_id]]
        if {$appId eq ""} { error "webxdc send_update: -app_id is required" }
        set how [$self Seal send_update $chat]
        set sealedOnly [$self SealedOnly $opts send_update $chat $how]
        set payload [dict get $opts -payload]
        if {[string length [encoding convertto utf-8 $payload]] > $::webxdc::MAX_PAYLOAD} {
            error "webxdc send_update: the payload is over $::webxdc::MAX_PAYLOAD bytes"
        }
        # The app's own words: told where they are wrong, not sent and lost.
        set href [webxdc::clean_href [dict get $opts -href]]
        if {$href eq "" && [string trim [dict get $opts -href]] ne ""} {
            error "webxdc send_update: the href is no place inside the app"
        }
        set notify [dict get $opts -notify]
        if {[string length $notify] > $::webxdc::MAX_NOTIFY} {
            error "webxdc send_update: the notify is over $::webxdc::MAX_NOTIFY characters"
        }
        if {$notify ne "" && ([string index [string trimleft $notify] 0] ne "\{"
                || [catch {::tacky::core::json::parse $notify} d] || [catch {dict size $d}])} {
            error "webxdc send_update: the notify is no JSON object of address and text"
        }
        set update [dict create thread $appId info [dict get $opts -info] \
            document [dict get $opts -document] summary [dict get $opts -summary] \
            payload $payload has_payload [expr {$payload ne ""}] href $href notify $notify]
        lassign [$self Address $chat chat] to type
        set id [NewId]
        $self Deliver $chat $how $to $type $id [webxdc::update_children $update] \
            [list [j origin-id -ns urn:xmpp:sid:0 -id $id] [j store -ns $::webxdc::NS_HINTS]] 0 $sealedOnly
        $self StoreUpdate $chat $appId [jid bare [$client cget -jid]] 1 $id \
            [tacky::clock microseconds] $update [$self Who $chat 1 ""]
        return $id
    }

    tackymethod updates {args} {
        set opts [dict merge {-since 0} $args]
        set chat [$self Chat [dict get $opts -jid]]
        set appId [dict get $opts -app_id]
        set since [dict get $opts -since]
        if {![::tacky::xmpp::isint $since]} { set since 0 }
        set acc [$client account_id]
        set out {}
        [$self Db] eval {SELECT serial, timestamp, sender, is_own, payload, info, document, summary, href
                FROM webxdc_update WHERE account_id = $acc AND chat_jid = $chat
                AND instance = $appId AND serial > $since ORDER BY serial} r {
            lappend out [dict create app_id $appId serial $r(serial) timestamp $r(timestamp) \
                sender $r(sender) is_own $r(is_own) payload $r(payload) info $r(info) \
                document $r(document) summary $r(summary) href $r(href)]
        }
        return $out
    }

    tackymethod send_realtime {args} {
        set chat [$self Chat [dict get $args -jid]]
        set appId [string trim [dict get $args -app_id]]
        if {$appId eq ""} { error "webxdc send_realtime: -app_id is required" }
        set how [$self Seal send_realtime $chat]
        set sealedOnly [$self SealedOnly $args send_realtime $chat $how]
        set data [dict get $args -data]
        if {[string length $data] > $::webxdc::MAX_PAYLOAD} {
            error "webxdc send_realtime: the data is over $::webxdc::MAX_PAYLOAD bytes"
        }
        lassign [$self Address $chat chat] to type
        set id [NewId]
        set kids [webxdc::realtime_children $appId $data]
        # <no-store/> is the server's: beside the envelope, not in it.
        set outside [lmap k $kids { if {[dict get $k tag] ne "no-store"} continue; set k }]
        set content [lmap k $kids { if {[dict get $k tag] eq "no-store"} continue; set k }]
        $self Deliver $chat $how $to $type $id $content $outside 0 $sealedOnly
        return $id
    }

    # The archives read (describe, inspect, file), by instance: the
    # directory and what describe shows, never the inflated files. An
    # archive a host handed over as bytes (-data) is kept with them, there
    # being nowhere to read it again from; one on disk is read again by
    # the entry's range. At most CACHE_MAX archives and CACHE_BYTES of
    # handed-over bytes, the least recently used going first.
    typevariable CACHE_MAX 8
    typevariable CACHE_BYTES 67108864
    variable Archives {}
    variable ArchiveOrder {}

    # The widget of instance $appId in $chat, as {url path name ts} of its
    # attachment and its row's stamp: the widget row the instance is pinned to (Origin), the
    # first one of the sender who started it by the rows' own stamps. That
    # row alone: retracted (a retraction or a room's moderation empties
    # it) the instance has no app, and nothing falls through to a later
    # .xdc naming the same thread, the origin's or anyone else's (a room
    # member reusing another's instance id). Only when no row is left at
    # the pinned stamp (the row deleted, or moved to the server's stamp)
    # is the origin's first widget row served. In a chat whose clear
    # updates are dropped (ClearAccepted) a clear widget row is no widget
    # at all (WidgetRows). An app attachment whose url another attachment
    # of the row names under another media type (one file offered as a
    # picture and as an app) is no app. describe and file answer `no app`
    # while the instance has none this device holds.
    method AppSource {chat appId} {
        set rows [$self WidgetRows $chat $appId]
        set origin [$self Origin $chat $appId $rows]
        if {$origin eq ""} { $self NoApp $chat $appId }
        lassign [$self Pin $chat $appId] - pinnedTs
        set acc [$client account_id]
        if {[::tacky::xmpp::isint $pinnedTs] && [[$self Db] exists {SELECT 1
                FROM chat_message WHERE account_id = $acc AND chat_jid = $chat
                AND timestamp = $pinnedTs AND thread = $appId}]} {
            # The pinned row is there: it is the app, or there is none.
            foreach {ts retracted atts own from occ enc} $rows {
                if {$ts != $pinnedTs} continue
                if {$retracted || [$self RowSender $chat $own $from $occ] ne $origin} break
                set src [webxdc::app_of $atts]
                if {[llength $src]} { return [linsert $src end $ts] }
                break
            }
            $self NoApp $chat $appId
        }
        foreach {ts retracted atts own from occ enc} $rows {
            if {[$self RowSender $chat $own $from $occ] ne $origin} continue
            if {!$retracted} {
                set src [webxdc::app_of $atts]
                if {[llength $src]} {
                    # The row served is the pinned one now (moved to the
                    # server's stamp): its retraction leaves no app.
                    [$client store] commit [list [::tacky::core::storage::op_module_put_text \
                        $acc webxdc "origin:$chat\n$appId" \
                        "$origin\t$ts\t[expr {$enc ne "" ? 1 : 0}]"]]
                    return [linsert $src end $ts]
                }
            }
            break
        }
        $self NoApp $chat $appId
    }

    # The error AppSource raises for an instance with no app.
    method NoApp {chat appId} {
        return -code error -errorcode {WEBXDC NO_APP} \
            "webxdc: no app: $chat has no app of instance $appId"
    }

    # The widget rows of instance $appId in $chat, oldest first by their
    # own stamps: {ts retracted attachments own_id from_jid occupant_id
    # encryption}. In a chat whose clear updates are dropped
    # (ClearAccepted: OMEMO on for it, a secret chat) only the rows that
    # came sealed: a clear one there is anyone's word on the way -- the
    # server's, an archive's backdated copy, a session of the peer's
    # without its keys -- and can neither start an instance, take its
    # origin over (Origin) nor be served for it. Left out in the query,
    # before its bound.
    method WidgetRows {chat appId} {
        set acc [$client account_id]
        set clear [$self ClearAccepted $chat]
        [$self Db] eval {SELECT timestamp, retracted, attachments, own_id, from_jid,
                occupant_id, encryption FROM chat_message
            WHERE account_id = $acc AND chat_jid = $chat AND thread = $appId
            AND instr(media, 'webxdc') > 0 AND ($clear OR encryption != '')
            ORDER BY timestamp LIMIT 200}
    }

    # The pin of instance $appId in $chat: {sender stamp sealed}, sealed 1
    # when the pinned row came sealed, 0 in the clear, "" for a pin of
    # 1.4.0-rc4 (which kept no third field); {} while none.
    method Pin {chat appId} {
        split [[$client store] module_get_text [$client account_id] webxdc \
            "origin:$chat\n$appId"] \t
    }

    # Who an instance is from: the sender of the oldest widget row of its
    # thread this device holds ($rows: WidgetRows), pinned in the module's
    # state with that row's stamp and whether it came sealed (webxdc
    # origin:CHAT\nINSTANCE = SENDER\tSTAMP\tSEALED) so that it survives
    # the row's deletion and a later row of another sender. A row of
    # another sender older than the pinned one (the original paged in
    # after a reuse of its thread was seen) takes the pin over (Repinned):
    # the order is the rows' own stamps, never the order they arrived in.
    # An instance pinned to us is never taken over: we mint the ids of the
    # instances we start, so another's older row under one is a stamp
    # somebody wrote, not an original. A pin taken from a clear row where
    # clear rows are no widgets now (pinned while the chat was clear, or
    # by 1.4.0-rc4, whose pin says nothing: its row is looked up) is
    # dropped and the origin found again. "" while none.
    method Origin {chat appId rows} {
        set store [$client store]
        set acc [$client account_id]
        set key "origin:$chat\n$appId"
        lassign [$self Pin $chat $appId] pinned pinnedTs sealed
        set was ""
        if {$pinned ne "" && ![$self ClearAccepted $chat]
                && ($sealed eq "0" || ($sealed eq "" && [::tacky::xmpp::isint $pinnedTs]
                    && [[$self Db] exists {SELECT 1 FROM chat_message WHERE account_id = $acc
                        AND chat_jid = $chat AND timestamp = $pinnedTs AND thread = $appId
                        AND encryption = ''}]))} {
            set was $pinned
            set pinned ""
            $store commit [list [::tacky::core::storage::op_module_put_text $acc webxdc $key ""]]
        }
        set oldest ""
        if {[llength $rows]} {
            lassign $rows ts retracted atts own from occ enc
            set oldest [$self RowSender $chat $own $from $occ]
        }
        if {$oldest eq ""} {
            if {$was ne ""} { $self Repinned $chat $appId $was "" }
            return $pinned
        }
        if {$pinned ne ""} {
            if {$oldest eq $pinned || $pinned eq [jid bare [$client cget -jid]]
                    || ([::tacky::xmpp::isint $pinnedTs] && $pinnedTs <= $ts)} {
                return $pinned
            }
        }
        set sealedNow [expr {$enc ne "" ? 1 : 0}]
        $store commit [list [::tacky::core::storage::op_module_put_text $acc webxdc $key \
            "$oldest\t$ts\t$sealedNow"]]
        if {$pinned ne ""} {
            $self Repinned $chat $appId $pinned $oldest
        } elseif {$was ne ""} {
            $self Repinned $chat $appId $was $oldest
        }
        return $oldest
    }

    # The origin of instance $appId in $chat moved from $was to $now ("":
    # none now): the app served for it changed (TellWidgets).
    method Repinned {chat appId was now} {
        jlog inform "webxdc: instance $appId in $chat is [expr {$now eq "" ? "nobody" : $now}]'s now, no longer $was's"
        $self TellWidgets $chat $appId
    }

    # The app instance $appId in $chat serves changed (Repinned, a widget
    # retracted): the archive read for it leaves the cache (Archives), and
    # every unretracted widget row of the thread, a clear one too, is told
    # again as message <Edited>, so a host draws each card afresh (describe
    # reads the app now served, or says there is none). The instance's
    # updates, document and summary stay: XEP-0491 has any participant
    # update an instance by its thread, so nothing tells the updates sent
    # for one widget from those sent for the other.
    method TellWidgets {chat appId} {
        set acc [$client account_id]
        set key [list $acc $chat $appId]
        if {[dict exists $Archives $key]} {
            set Archives [dict remove $Archives $key]
            set ArchiveOrder [lsearch -all -inline -exact -not $ArchiveOrder $key]
        }
        if {![$client has message]} return
        foreach ts [[$self Db] eval {SELECT timestamp FROM chat_message
                WHERE account_id = $acc AND chat_jid = $chat AND thread = $appId
                AND kind = 'message' AND retracted = 0 AND instr(media, 'webxdc') > 0
                ORDER BY timestamp LIMIT 200}] {
            catch {$client message EmitMessagePatch $chat $ts}
        }
    }

    # A row put into a thread late (messagestore:<Threaded>): as OnInserted.
    method OnThreaded {args} {
        $self OnInserted -jid [dict getdef $args -jid ""] \
            -timestamps [list [dict getdef $args -timestamp ""]]
    }

    # A row retracted (messagestore:<Retracted>, a room's moderation too):
    # one of an instance's thread whose origin is pinned may have been the
    # widget it serves (AppSource), which falls through to nothing; the
    # instance's other widget rows are told (TellWidgets).
    method OnRetracted {args} {
        set chat [dict getdef $args -jid ""]
        set ts [dict getdef $args -timestamp ""]
        if {$chat eq "" || ![::tacky::xmpp::isint $ts]} return
        set acc [$client account_id]
        set appId [[$self Db] onecolumn {SELECT thread FROM chat_message
            WHERE account_id = $acc AND chat_jid = $chat AND timestamp = $ts AND thread != ''}]
        if {$appId eq ""} return
        if {[[$client store] module_get_text $acc webxdc "origin:$chat\n$appId"] eq ""} return
        $self TellWidgets $chat $appId
    }

    # Rows stored (messagestore:<Inserted>): a widget of an instance whose
    # origin is pinned has Origin look again, an older one taking it over;
    # what updates read before it had to say is filed (FileWaiting).
    method OnInserted {args} {
        set chat [dict getdef $args -jid ""]
        set stamps [dict getdef $args -timestamps {}]
        if {$chat eq "" || ![llength $stamps]} return
        set acc [$client account_id]
        set threads {}
        foreach ts $stamps {
            if {![::tacky::xmpp::isint $ts]} continue
            [$self Db] eval {SELECT thread FROM chat_message WHERE account_id = $acc
                    AND chat_jid = $chat AND timestamp = $ts AND thread != ''
                    AND instr(media, 'webxdc') > 0} r {
                dict set threads $r(thread) 1
            }
        }
        set store [$client store]
        foreach appId [dict keys $threads] {
            $self FileWaiting $chat $appId [dict getdef $args -live 0]
            if {[$store module_get_text $acc webxdc "origin:$chat\n$appId"] eq ""} continue
            catch {$self Origin $chat $appId [$self WidgetRows $chat $appId]}
        }
    }

    # A row's sender as Observe names an update's: ours our bare JID, a
    # room member's occupant id, else its room/nick, a contact's bare JID.
    method RowSender {chat own from occ} {
        if {$own ne ""} { return [jid bare [$client cget -jid]] }
        if {[IsMucChatJid $chat]} {
            return [if {$occ ne ""} {string cat $occ} else {string cat $from}]
        }
        jid bare $from
    }

    # The archive's bytes and its size, from the host (-data, or -path) or,
    # for an instance, from its widget's file through the file module (an
    # encrypted-at-rest one included). The size bound is checked before
    # anything is read.
    method ArchiveBytes {what opts {src ""}} {
        set max $::tacky::core::zip::MAX_ARCHIVE
        if {[dict getdef $opts -data ""] ne ""} {
            set bytes [dict get $opts -data]
            if {[string length $bytes] > $max} {
                return -code error -errorcode {WEBXDC TOO_LARGE} \
                    "webxdc $what: too large: the app is [string length $bytes] bytes, over $max"
            }
            return $bytes
        }
        if {[dict getdef $opts -path ""] ne ""} {
            set url ""
            set path [dict get $opts -path]
            if {![file isfile $path]} { error "webxdc $what: no such file: $path" }
        } elseif {$src ne ""} {
            lassign $src url path
        } else {
            return -code error -errorcode {TCL WRONGARGS} "webxdc $what: -path or -data is required"
        }
        if {$src ne "" && [dict getdef $opts -path ""] eq ""} {
            set size [$client file PlainSize $url $path]
            if {$size < 0} {
                return -code error -errorcode {WEBXDC NOT_DOWNLOADED} \
                    "webxdc $what: not downloaded: the app's file is not on this device yet"
            }
        } else {
            set size [file size $path]
        }
        if {$size > $max} {
            return -code error -errorcode {WEBXDC TOO_LARGE} \
                "webxdc $what: too large: the app is $size bytes, over $max"
        }
        if {$url eq ""} { return [read_file $path] }
        $client file read -url $url -path $path
    }

    # Read an archive: its directory and what describe and inspect show of
    # it, as a cache entry ({dir name source_code_url icon icon_mime size});
    # a refused archive, or one with no index.html, is not an app.
    method Parse {what bytes fallbackName} {
        if {[catch {::tacky::core::zip::directory $bytes} dir opts]} {
            set code [dict get $opts -errorcode]
            if {[lrange $code 0 1] ne {TACKY ZIP}} { return -options $opts $dir }
            return -code error -errorcode [list WEBXDC BAD_APP [lindex $code 2]] \
                "webxdc $what: not an app: $dir"
        }
        if {![dict exists $dir index.html]} {
            return -code error -errorcode {WEBXDC BAD_APP NO_INDEX} \
                "webxdc $what: not an app: it has no index.html"
        }
        set manifest {}
        if {[dict exists $dir manifest.toml]
                && [dict get $dir manifest.toml size] <= $::webxdc::MAX_MANIFEST
                && ![catch {::tacky::core::zip::extract $bytes [dict get $dir manifest.toml]} m]
                && ![catch {encoding convertfrom -profile strict utf-8 $m} text]} {
            set manifest [webxdc::manifest $text]
        }
        set name [webxdc::clean_name [dict getdef $manifest name ""]]
        if {$name eq ""} {
            set name [webxdc::clean_name [regsub -nocase {\.xdc$} $fallbackName ""]]
        }
        set source [string trim [dict getdef $manifest source_code_url ""]]
        if {![regexp -nocase {^https?://[^\s]+$} $source]
                || [string length $source] > $::webxdc::MAX_URL} {
            set source ""
        }
        set icon ""
        set iconMime ""
        foreach {file mime} $::webxdc::ICONS {
            if {![dict exists $dir $file] || [dict get $dir $file size] > $::webxdc::MAX_ICON} continue
            if {[catch {::tacky::core::zip::extract $bytes [dict get $dir $file]} icon]} {
                set icon ""
                continue
            }
            set iconMime $mime
            break
        }
        dict create dir $dir name $name source_code_url $source icon $icon \
            icon_mime $iconMime size [string length $bytes]
    }

    method CacheGet {key} {
        if {![dict exists $Archives $key]} { return "" }
        set ArchiveOrder [lsearch -all -inline -exact -not $ArchiveOrder $key]
        lappend ArchiveOrder $key
        dict get $Archives $key
    }

    method CachePut {key entry} {
        if {[dict exists $Archives $key]} {
            set Archives [dict remove $Archives $key]
            set ArchiveOrder [lsearch -all -inline -exact -not $ArchiveOrder $key]
        }
        set held [string length [dict getdef $entry bytes ""]]
        if {$held > $CACHE_BYTES} { dict unset entry bytes; set held 0 }
        while {[llength $ArchiveOrder]} {
            set total $held
            dict for {k e} $Archives { incr total [string length [dict getdef $e bytes ""]] }
            if {[llength $ArchiveOrder] < $CACHE_MAX && $total <= $CACHE_BYTES} break
            set Archives [dict remove $Archives [lindex $ArchiveOrder 0]]
            set ArchiveOrder [lrange $ArchiveOrder 1 end]
        }
        dict set Archives $key $entry
        lappend ArchiveOrder $key
        return $entry
    }

    # The cache entry of instance $appId in $chat: read afresh when the
    # host hands the archive over (-path, -data), else the one cached while
    # its widget's file is the same on disk, else read from that file.
    method Archive {what chat appId opts} {
        set key [list [$client account_id] $chat $appId]
        set given [expr {[dict getdef $opts -data ""] ne "" || [dict getdef $opts -path ""] ne ""}]
        # The instance has an app first, whatever the host hands over or
        # handed over before: one whose widget was retracted since has none.
        # describe asks (AppSource); a file of an archive describe read
        # takes the answer it kept (`asked`), the entry being dropped
        # whenever the app served changes (TellWidgets).
        set src ""
        if {$what eq "file" && [dict exists $Archives $key]} {
            set src [dict getdef [dict get $Archives $key] asked ""]
        }
        if {$src eq ""} { set src [$self AppSource $chat $appId] }
        # A host asking for one message's card (-id): answered only when that
        # message is the widget the instance serves (a later .xdc of the
        # thread, a clear one in an encrypted chat, is no app).
        if {[dict getdef $opts -id ""] ne ""} {
            set at ""
            if {[$client has message]} {
                set at [$client message messagestore stampOf $chat [dict get $opts -id]]
            }
            if {$at eq "" || $at != [lindex $src 3]} {
                return -code error -errorcode {WEBXDC NO_APP} \
                    "webxdc $what: no app: that message is not the app of instance $appId in $chat"
            }
        }
        if {!$given} {
            set e [$self CacheGet $key]
            if {$e ne "" && [dict get $e from] eq "host"} { return $e }
        }
        if {!$given && $e ne ""} {
            lassign $src url path
            if {[dict get $e src] eq $src
                    && [$client file PlainSize $url $path] == [dict get $e size]} {
                return $e
            }
        }
        set bytes [$self ArchiveBytes $what $opts $src]
        set fallback [lindex $src 2]
        if {$fallback eq ""} { set fallback [file tail [lindex [split [lindex $src 0] ?#] 0]] }
        set e [$self Parse $what $bytes $fallback]
        if {[dict getdef $opts -data ""] ne ""} {
            dict set e from host
            dict set e bytes $bytes
        } elseif {[dict getdef $opts -path ""] ne ""} {
            dict set e from host
            dict set e path [dict get $opts -path]
        } else {
            dict set e from file
            dict set e src $src
        }
        dict set e asked $src
        dict set e clear [$self ClearAccepted $chat]
        $self CachePut $key $e
    }

    # The account's secret RoomSelf's ids are made of, as handed out this
    # session; the store's entry (SELF_KEY) goes before it.
    variable RoomSeed ""
    typevariable SELF_KEY webxdc-self

    # Our id for the apps of $room, which gives us no occupant id: XEP-0491
    # has selfAddr be neither the room nick, which changes and is reused,
    # nor a JID. HMAC-SHA256 of the room under a random secret of the
    # account, so it stays through a nick change and a restart, is another
    # in every room, and tells nobody our JID, not even by guessing it.
    method RoomSelf {room} {
        binary encode hex [string range [::tacky::crypto::hmac sha-256 \
            [$self SelfSeed] [encoding convertto utf-8 $room]] 0 15]
    }

    # The secret: the sync store's (sync-0.md 7.4), so our other devices
    # give the same ids. One is made, and written, only once this session's
    # read says there is none; until then a new one is the session's alone.
    method SelfSeed {} {
        set T ""
        catch {set T [$client sync tier open]}
        if {$T ne ""} {
            set e [$T own_get $SELF_KEY]
            if {$e ne "" && ![dict get $e del]
                    && ![catch {binary decode base64 -strict [dict get [::tacky::core::json::parse [dict get $e value]] seed]} seed]
                    && [string length $seed] == 32} {
                set RoomSeed $seed
                return $seed
            }
        }
        if {$RoomSeed eq ""} { set RoomSeed [::tacky::crypto::random 32] }
        if {$T ne "" && [$T ready] && ![$T blocked $SELF_KEY]} {
            if {[catch {$T own_set $SELF_KEY "{\"seed\":\"[binary encode base64 $RoomSeed]\"}"} err]} {
                jlog inform "webxdc: our id in rooms without occupant ids is this session's alone: $err"
            }
        }
        return $RoomSeed
    }

    # Ours in the chat as an app sees it: in a room and in its private chats
    # (room/nick) our occupant id, else an id of our own making (RoomSelf),
    # and our nick there, never our JID or a part of it, which the app could
    # send on to who does not know it (issue #140); elsewhere our bare
    # JID as jid_addr writes it and our nick (PEP, else vCard), else our
    # JID's local part.
    method Self {chat} {
        set bare [jid bare [$client cget -jid]]
        # A secret chat's JID may have a resource too, the contact's device.
        if {[IsMucChatJid $chat] && [$client message PrivateChat $chat] eq ""} {
            set me [$client message OwnAddressIn $chat]
            set occ ""
            catch {set occ [$client message MyOccupantIdFor [jid bare $me]]}
            if {$occ eq ""} { set occ [$self RoomSelf [jid bare $me]] }
            return [list $occ [jid resource $me]]
        }
        set name ""
        catch {set name [$client roster OwnNick]}
        if {$name eq ""} { set name [jid username $bare] }
        list [webxdc::jid_addr $bare] $name
    }

    proc Files {dir} {
        lmap {n size} [::tacky::core::zip::files $dir] { dict create name $n size $size }
    }

    tackymethod describe {args} {
        set chat [$self Chat [dict get $args -jid]]
        set appId [string trim [dict get $args -app_id]]
        if {$appId eq ""} { error "webxdc describe: -app_id is required" }
        set e [$self Archive describe $chat $appId $args]
        lassign [$self Self $chat] addr name
        set acc [$client account_id]
        set doc ""
        set summary ""
        set max 0
        [$self Db] eval {SELECT document, summary, max_serial FROM webxdc_instance
                WHERE account_id = $acc AND chat_jid = $chat AND instance = $appId} r {
            set doc $r(document)
            set summary $r(summary)
            set max $r(max_serial)
        }
        dict create app_id $appId name [dict get $e name] \
            source_code_url [dict get $e source_code_url] icon [dict get $e icon] \
            icon_mime [dict get $e icon_mime] files [Files [dict get $e dir]] \
            size [dict get $e size] self_addr $addr self_name [webxdc::clean_name $name] \
            document $doc summary $summary max_serial $max
    }

    tackymethod inspect {args} {
        set bytes [$self ArchiveBytes inspect $args]
        set fallback [file tail [dict getdef $args -path ""]]
        set e [$self Parse inspect $bytes $fallback]
        dict create name [dict get $e name] source_code_url [dict get $e source_code_url] \
            icon [dict get $e icon] icon_mime [dict get $e icon_mime] \
            files [Files [dict get $e dir]] size [dict get $e size]
    }

    tackymethod file {args} {
        set chat [$self Chat [dict get $args -jid]]
        set appId [string trim [dict get $args -app_id]]
        if {$appId eq ""} { error "webxdc file: -app_id is required" }
        set name [dict get $args -name]
        if {[string index $name 0] eq "/"} { set name [string range $name 1 end] }
        set key [list [$client account_id] $chat $appId]
        set given [expr {[dict getdef $args -data ""] ne "" || [dict getdef $args -path ""] ne ""}]
        # An archive describe read while the chat took clear widgets, or
        # took none, is dropped once that changed (the chat's OMEMO turned
        # on or off, a secret chat begun): which widget is the app may
        # have changed with it.
        if {[dict exists $Archives $key]
                && [dict getdef [dict get $Archives $key] clear ""] ne [$self ClearAccepted $chat]} {
            set Archives [dict remove $Archives $key]
            set ArchiveOrder [lsearch -all -inline -exact -not $ArchiveOrder $key]
        }
        # Read only after describe (or with the archive handed over): a
        # cold cache says so, for the host to describe the app again.
        if {!$given && ![dict exists $Archives $key]} {
            return -code error -errorcode {WEBXDC NOT_LOADED} \
                "webxdc file: not loaded: describe the app first"
        }
        set e [$self Archive file $chat $appId $args]
        set dir [dict get $e dir]
        if {![dict exists $dir $name]} {
            return -code error -errorcode {WEBXDC NO_FILE} \
                "webxdc file: no file: the app has no \"$name\""
        }
        set entry [dict get $dir $name]
        if {[dict exists $e bytes]} {
            return [FileEntry [dict get $e bytes] $entry]
        }
        # Just the entry's range, from the host's file or through the file
        # module (which keeps a sealed file decrypted in its read cache).
        set off [dict get $entry offset]
        set len [dict get $entry csize]
        if {[dict exists $e path]} {
            set part [read_file_range [dict get $e path] $off $len]
        } else {
            lassign [dict get $e src] url path
            set part [$client file read -url $url -path $path -offset $off -length $len]
        }
        if {[string length $part] != $len} {
            # Changed on disk since: read afresh once.
            set Archives [dict remove $Archives $key]
            return -code error -errorcode {WEBXDC NOT_LOADED} \
                "webxdc file: not loaded: the app's file changed, describe it again"
        }
        FileEntry $part [dict replace $entry offset 0]
    }

    # One entry's bytes for `file`: an entry that lies (inflating past its
    # size, a wrong CRC or length) is `not an app`, {WEBXDC BAD_APP WHY}
    # as describe's refusals are, never tacky::core::zip's own error.
    proc FileEntry {bytes entry} {
        if {[catch {::tacky::core::zip::extract $bytes $entry} out opts]} {
            set code [dict get $opts -errorcode]
            if {[lrange $code 0 1] ne {TACKY ZIP}} { return -options $opts $out }
            return -code error -errorcode [list WEBXDC BAD_APP [lindex $code 2]] \
                "webxdc file: not an app: $out"
        }
        return $out
    }

    # Chats a clear update or realtime data was dropped in (Observe), each
    # with how many: the first logged as a warning, the rest counted. At
    # most CLEAR_DROPPED_MAX chats, the oldest forgotten (and warned of
    # again should it drop more).
    variable ClearDropped {}
    typevariable CLEAR_DROPPED_MAX 64

    # Whether an update or realtime data arriving in the clear in $chat is
    # taken: only where ours would itself go in the clear (Seal), its exact
    # mirror: never in a chat Seal refuses (message writers refuse: an OTR or
    # MTProto secret chat, an encrypted Matrix chat), else OMEMO off for
    # the chat (a MUX channel's is always on), or a contact with no OMEMO
    # at all where the chat's default turned it on (omemo DefaultPlaintext).
    method ClearAccepted {chat} {
        if {[$client has message]
                && [catch {$client message RefuseSecret $chat "a WebXDC update"}]} {
            return 0
        }
        if {![$client has omemo] && !([$client has message] && [$client message CanSeal $chat])} { return 1 }
        # An error is no "off".
        set sealer [$client message Sealer $chat]
        if {![catch {{*}$sealer IsEnabled $chat} on] && !$on} { return 1 }
        if {![catch {{*}$sealer DefaultPlaintext $chat} plain] && $plain} { return 1 }
        return 0
    }

    # A message of the chat carrying <x xmlns='urn:xmpp:webxdc:0'/> or a
    # realtime <data/> (message.tcl Classify, after any decryption): 1 when
    # it is one (and so no row), else 0. $ids is Classify's {serverId ownId
    # originId}; $live 1 for a stanza arriving now, undelayed; $arriving 1
    # for any stanza, one the server held included, 0 for an archive's page.
    method Observe {chatJid msgNode ts ids live {opened 0} {arriving 0}} {
        set rt [webxdc::parse_realtime $msgNode]
        set update ""
        if {$rt eq ""} {
            set update [webxdc::parse_update $msgNode]
            if {$update eq ""} { return 0 }
        }
        # A clear one where our own would go sealed is dropped, never filed
        # or told: what came in the clear into an encrypted chat is anyone's
        # word on the way (ClearAccepted).
        if {!$opened && ![$self ClearAccepted $chatJid]} {
            $self NoteClearDropped $chatJid [expr {$rt ne "" ? "realtime data" : "an update"}]
            return 1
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
        set who [$self Who $chatJid [dict get $sender is_own] [xsearch $msgNode -get @from] $msgNode]
        set key [if {$originId ne ""} {string cat $originId} else {string cat $serverId}]
        set note [if {![dict get $sender is_own]} {
            $self NoteFor $chatJid [xsearch $msgNode -get @from] $originId $serverId [dict get $update notify]
        }]
        set serial [$self StoreUpdate $chatJid $thread $from [dict get $sender is_own] $key $ts $update $who $note \
            [expr {![dict exists $msgNode archived]}]]
        if {$serial && $note ne "" && ($live || $arriving)} {
            $client notify AppNote -jid $chatJid -app_id $thread -serial $serial -timestamp $ts \
                -late [dict exists $msgNode room_archived] {*}$note
        }
        return 1
    }

    # One clear update or realtime packet dropped in $chat: a warning the
    # first time for the chat, then counted (a debug line at each power
    # of ten), the chats bounded (CLEAR_DROPPED_MAX).
    method NoteClearDropped {chat what} {
        if {[dict exists $ClearDropped $chat]} {
            set n [dict incr ClearDropped $chat]
            if {[string match {1*} $n] && [regexp {^10*$} $n]} {
                jlog debug "webxdc: $n clear app messages dropped in $chat"
            }
            return
        }
        while {[dict size $ClearDropped] >= $CLEAR_DROPPED_MAX} {
            set ClearDropped [dict remove $ClearDropped [lindex [dict keys $ClearDropped] 0]]
        }
        dict set ClearDropped $chat 1
        jlog warn "webxdc: clear $what in $chat dropped: the chat is encrypted (more are counted, not logged)"
    }

    # Write one update row and move webxdc_instance's document, summary and
    # max_serial; <Update> for a new one. One already filed (the same
    # message id from the same sender), one over the payload bound or past
    # the instance's MAX_UPDATES is dropped. $who: Who's; $note: NoteFor's;
    # $tell 0 for the archive's copy (InfoRow).
    method StoreUpdate {chat appId from isOwn msgId ts update who {note ""} {tell 1}} {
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
        set href [dict getdef $update href ""]
        set isOwn [expr {$isOwn ? 1 : 0}]
        set notice ""
        set waits ""
        if {[set text [webxdc::one_line $info]] ne ""} {
            set notice [dict create type webxdc_info app_id $appId body $text href $href {*}$who]
            if {![llength [$self WidgetRows $chat $appId]]} {
                set waits $notice
                set notice ""
            }
        }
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
                    timestamp, msg_id, sender, is_own, payload, info, document, summary, href, notify, notice)
                VALUES ($acc, $chat, $appId, $serial, $ts, $msgId, $from, $isOwn,
                    $payload, $info, $document, $summary, $href, $note, $waits)}
            $db eval {UPDATE webxdc_instance SET max_serial = $serial,
                    document = CASE WHEN $document != '' THEN $document ELSE document END,
                    summary = CASE WHEN $summary != '' THEN $summary ELSE summary END
                WHERE account_id = $acc AND chat_jid = $chat AND instance = $appId}
        }
        $client emit webxdc <Update> -jid $chat -app_id $appId -serial $serial
        if {$notice ne ""} { $self InfoRow $chat $ts $notice $tell }
        return $serial
    }

    # An update's info as a notice of the chat's history (messagestore's
    # `notice`, as message/callrows.tcl's), told as message <New>: one an
    # update, for it is written with the update alone. With $tell 0, what an
    # archive brought, nothing is told: no line of it is (archivepage.tcl).
    method InfoRow {chat ts notice tell} {
        if {![$client has message]} return
        set row [dict create timestamp $ts chat_jid $chat from_jid "" body "" server_status "" \
            notice $notice]
        if {[catch {dict get [$client message messagestore store [list $row]] inserted} inserted]} {
            jlog warn "webxdc: an update's info in $chat could not be filed: $inserted"
            return
        }
        if {!$tell || ![llength $inserted]} return
        $client emit message <New> -jid $chat \
            -message [lindex [$client message messagestore get ids $chat $inserted] 0]
    }

    # The instance has its app: the infos that waited for it (StoreUpdate)
    # are rows now, each at its update's stamp; told ($tell) when the app
    # came live.
    method FileWaiting {chat appId tell} {
        set acc [$client account_id]
        set db [$self Db]
        set waiting [$db eval {SELECT serial, timestamp, notice FROM webxdc_update
            WHERE account_id = $acc AND chat_jid = $chat AND instance = $appId AND notice != ''
            ORDER BY serial}]
        if {![llength $waiting] || ![llength [$self WidgetRows $chat $appId]]} return
        $db eval {UPDATE webxdc_update SET notice = ''
            WHERE account_id = $acc AND chat_jid = $chat AND instance = $appId AND notice != ''}
        foreach {serial ts notice} $waiting { $self InfoRow $chat $ts $notice $tell }
    }

    # Who sent an update, for its info's row, by the names a message's row
    # has them: `own`; a contact's (or our) bare JID as `jid`, "" in a room
    # and its private chats, where it is `nick` and `occupant_id`.
    method Who {chat own from {msgNode ""}} {
        set own [expr {$own ? 1 : 0}]
        if {![IsMucChatJid $chat]} {
            if {$own} { set from [$client cget -jid] }
            return [dict create own $own jid [jid norm [jid bare $from]] nick "" occupant_id ""]
        }
        if {$own} {
            set me [$client message OwnAddressIn $chat]
            set occ ""
            catch {set occ [$client message MyOccupantIdFor [jid bare $me]]}
            return [dict create own 1 jid "" nick [jid resource $me] occupant_id $occ]
        }
        dict create own 0 jid "" nick [jid resource $from] \
            occupant_id [$client message OccupantIdOf $msgNode]
    }

    # What the notify $json of an update FROM somebody else says to us, as
    # the notify module's AppNote takes it, "" for nothing.
    method NoteFor {chat from id serverId json} {
        if {$json eq "" || ![$client has notify]} { return "" }
        lassign [webxdc::notify_text $json [$self Addresses $chat]] text mention
        if {$text eq ""} { return "" }
        # Rooms only, as message MentionsMe has it: a 1:1 or a private chat
        # has nothing to mention, and a mention passes a mute.
        if {![string match {*\?join} $chat]} { set mention 0 }
        # As a message's from_jid: the occupant in a room, else the contact.
        if {![IsMucChatJid $chat]} { set from [jid norm [jid bare $from]] }
        dict create -from $from -body $text -mention $mention -id $id -server_id $serverId
    }

    # What the updates of $chat say to us that was neither told nor judged
    # not to be, the newest first: AppNote's arguments each.
    method NotesPending {chat} {
        set acc [$client account_id]
        set out {}
        [$self Db] eval {SELECT instance, serial, timestamp, notify FROM webxdc_update
                WHERE account_id = $acc AND chat_jid = $chat AND notify != ''
                ORDER BY timestamp DESC} r {
            lappend out [dict merge $r(notify) [dict create -jid $chat -app_id $r(instance) \
                -serial $r(serial) -timestamp $r(timestamp)]]
        }
        return $out
    }

    # The chats that have any.
    method NoteChats {} {
        set acc [$client account_id]
        [$self Db] eval {SELECT DISTINCT chat_jid FROM webxdc_update WHERE account_id = $acc AND notify != ''}
    }

    # An update's word to us is told, or is not to be; with no $appId all of
    # the chat's.
    method NoteDone {chat {appId ""} {serial ""}} {
        set acc [$client account_id]
        if {$appId eq ""} {
            [$self Db] eval {UPDATE webxdc_update SET notify = ''
                WHERE account_id = $acc AND chat_jid = $chat AND notify != ''}
        } else {
            [$self Db] eval {UPDATE webxdc_update SET notify = '' WHERE account_id = $acc
                AND chat_jid = $chat AND instance = $appId AND serial = $serial AND notify != ''}
        }
    }

    # What an app may name us by in $chat: the address Self gives it, the
    # same not encoded (this library's before 1.5), and in a 1:1 our bare
    # JID, as Monocles takes it.
    method Addresses {chat} {
        set addr [lindex [$self Self $chat] 0]
        set bare [jid bare [$client cget -jid]]
        if {[IsMucChatJid $chat] && [$client message PrivateChat $chat] eq ""} {
            return [list $addr xmpp:[$client message OwnAddressIn $chat]]
        }
        list $addr xmpp:$bare $bare
    }
}
