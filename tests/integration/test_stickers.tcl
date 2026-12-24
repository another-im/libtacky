# XEP-0449 sticker packs against a real server (the ejabberd rig, which has
# a pubsub service at pubsub.<domain> and an XEP-0363 service whose slots
# are https on the loopback): the public catalogue as `tackyd stickers
# publish` fills it, read and imported by another account, and a pack made
# on one account's own node, sent as a sticker whose row names the pack's
# URI, which the receiver previews from there.
#
# The tool runs as itself: tacky/programs/stickers.tcl under this tclsh,
# with the tree and the extensions on TCLLIBPATH, as dist/tackyd runs it
# from its image.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::stickers_int {

    variable HOST "example.local"
    variable TIMEOUT 20000
    variable ROMEO "stka@example.local"
    variable JULIET "stkb@example.local"
    variable ROOT [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    variable NS urn:xmpp:stickers:0

    # The rig's XEP-0363 service, https on the loopback: with_ejabberd.sh
    # says its port; the Prosody rig runs none, and a client refuses a slot
    # over plain http, so there the two cases are skipped, not failed. The
    # slot's path is the service's (ejabberd /upload/..., Openfire's plugin
    # /httpfileupload/...), so only the scheme, host and file are checked.
    ::tcltest::testConstraint httpsUpload [info exists ::env(XMPP_UPLOAD_PORT)]

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        # The uploads' https (the rig's own CA) trusts what the sessions do.
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        tacky account add -acc $ROMEO -password stkapass -domain $HOST -username stka
        tacky account add -acc $JULIET -password stkbpass -domain $HOST -username stkb
        foreach a [list $ROMEO $JULIET] { tacky account enable -acc $a }
        wait_events [lmap a [list $ROMEO $JULIET] { list conn <State> -acc $a -state connected }]
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    # A call's answer: {ok RESULT} or {error MESSAGE}.
    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::r[incr [namespace current]::n]
        set $var ""
        tacky {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        return [set $var]
    }
    variable n 0

    # A directory of $count small PNGs, each its own picture.
    proc images {name count} {
        set dir [file join [::tcltest::temporaryDirectory] stickers-int-$name-[pid]]
        file delete -force $dir
        file mkdir $dir
        for {set i 1} {$i <= $count} {incr i} {
            set ihdr [string cat IHDR [binary format IuIucucucucu [expr {8 * $i}] 8 8 6 0 0 0]]
            set png [string cat "\x89PNG\r\n\x1a\n" [binary format Iu 13] $ihdr \
                [binary format Iu 0] "rest of picture $name $i"]
            set f [open [file join $dir s$i.png] wb]
            puts -nonewline $f $png
            close $f
        }
        return $dir
    }

    # Run the tool: {status stdout+stderr}.
    proc tool {args} {
        variable ROOT
        set env [array get ::env]
        set ::env(TCLLIBPATH) [list [file join $ROOT tacky] \
            {*}[split [expr {[info exists ::env(TACKY_AUTOPATH)] ? $::env(TACKY_AUTOPATH) : ""}] "\n"]]
        set extra {}
        foreach {k v} [server_args backend] { lappend extra $k $v }
        # stdout alone is the answer (the URI); stderr, the tool's log, is
        # kept apart and added to it only when the tool failed. Read
        # together, a warning logged as the tool signed off (MongooseIM
        # answering an iq still in flight with "shutting down", once) was
        # the last line and taken for the URI.
        set errFile [file join [::tcltest::temporaryDirectory] stickers-tool-[pid].err]
        try {
            set rc [catch {exec [info nameofexecutable] [file join $ROOT tacky programs stickers.tcl] \
                publish {*}$args {*}$extra 2> $errFile} out opts]
        } finally {
            array unset ::env
            array set ::env $env
        }
        set err ""
        catch {
            set f [open $errFile]
            set err [read $f]
            close $f
        }
        file delete -force $errFile
        set status 0
        if {$rc} {
            set code [dict get $opts -errorcode]
            set status [expr {[lindex $code 0] eq "CHILDSTATUS" ? [lindex $code 2] : -1}]
            # exec's own message names the child's exit; the log says why.
            set out "$out\n$err"
        }
        list $status $out
    }

    proc sha {bytes} { binary encode base64 [::tacky::crypto::digest sha-256 $bytes] }

    set common {
        -constraints {withServer httpsUpload}
        -setup { ::test::stickers_int::setup }
        -cleanup { ::test::stickers_int::cleanup }
    }

    test stickers-int-catalogue-publish-list-fetch-import {tackyd stickers publish uploads a directory's images through romeo's upload service and publishes the pack on pubsub.<domain>, printing its URI; juliet's catalogue lists it, fetch_pack previews it, the files are there under their hashes, and import_pack takes it and publishes it to her own node} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable HOST
            variable NS
            set dir [images cat 3]
            lassign [tool -acc $ROMEO -password stkapass -dir $dir -name "Rig cats" \
                -summary "Three of them"] status out
            set uri [lindex [split [string trim $out] \n] end]
            if {$status != 0} { error "the tool failed ($status): $out" }
            set parsed [::tacky::XmppUri $uri]
            set id [dict get $parsed params item]
            # Listed by the catalogue, not held.
            lassign [call stickers catalogue -acc $JULIET] ok packs
            set p ""
            foreach q $packs { if {[dict get $q id] eq $id} { set p $q } }
            # Previewed from the URI the tool printed.
            lassign [call stickers fetch_pack -acc $JULIET -uri $uri] fok preview
            # The first sticker's file is what its id says.
            set url [dict get [lindex [dict get $preview stickers] 0] url]
            lassign [call file download -acc $JULIET -url $url] dok local
            set f [open $local rb]; set bytes [read $f]; close $f
            set fileOk [expr {[sha $bytes] eq [dict get [lindex [dict get $preview stickers] 0] id]}]
            # Imported: held now, on her own node too.
            lassign [call stickers import_pack -acc $JULIET -uri $uri] iok iid
            lassign [call stickers catalogue -acc $JULIET -refresh 1] - again
            set held {}
            foreach q $again { if {[dict get $q id] eq $id} { set held [dict get $q held] } }
            set mine [lmap q [tacky stickers packs -acc $JULIET] { dict get $q id }]
            list [dict get $parsed jid] [dict get $parsed params node] $ok \
                [dict get $p name] [dict get $p summary] [dict get $p held] [expr {[dict get $p uri] eq $uri}] \
                $fok [dict get $preview held] [llength [dict get $preview stickers]] \
                [lmap s [dict get $preview stickers] { dict get $s name }] \
                [string match "https://127.0.0.1:*/*" $url] $fileOk \
                $iok [expr {$iid eq $id}] $held [expr {$id in $mine}]
        } -result {pubsub.example.local urn:xmpp:stickers:0 ok {Rig cats} {Three of them} 0 1 ok 0 3 {s1 s2 s3} 1 1 ok 1 1 1}

    test stickers-int-sent-sticker-names-its-pack {a pack romeo makes with create_pack is on his own node; the sticker he sends juliet arrives naming the pack's URI there, which she previews} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set dir [images own 2]
            lassign [call stickers create_pack -acc $ROMEO -name "Romeo's" \
                -files [list [dict create path [file join $dir s1.png] name rose] \
                             [dict create path [file join $dir s2.png]]]] cok id
            if {$cok ne "ok"} { error "create_pack: $id" }
            set p [lindex [lmap q [tacky stickers packs -acc $ROMEO] {
                if {[dict get $q id] ne $id} continue; set q }] 0]
            set var [namespace current]::arrived
            set $var ""
            set tag [tacky listen message <New> -acc $JULIET -jid $ROMEO [list apply {{var ev} {
                set m [dict get $ev -message]
                if {[dict getdef $m sticker 0]} { set $var $m }
            }} $var]]
            # In the clear: juliet has no OMEMO devices for him to encrypt to.
            [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
            tacky stickers send -acc $ROMEO -jid $JULIET -pack_id $id \
                -sticker_id [dict get [lindex [dict get $p stickers] 0] id]
            wait_var $var $::test::stickers_int::TIMEOUT
            tacky unlisten $tag
            set m [set $var]
            lassign [call stickers fetch_pack -acc $JULIET -uri [dict get $m sticker_pack_uri]] fok preview
            list $cok [dict get $m sticker_pack] [expr {[dict get $m sticker_pack_uri] eq [dict get $p uri]}] \
                [string match "xmpp:stka@example.local?pubsub;action=retrieve;node=urn:xmpp:stickers:0;item=*" [dict get $p uri]] \
                $fok [expr {[dict get $preview id] eq $id}] [lmap s [dict get $preview stickers] { dict get $s name }] \
                [dict get $m content caption] [dict get $m encryption]
        } -result {ok * 1 1 ok 1 {rose s2} rose {}} -match glob

    # The user, 2026-11-18: "replies with stickers do not work". A sticker
    # romeo sends as the answer to his own words arrives at juliet as a
    # sticker that answers them: her row's reply names her copy of his
    # message and quotes it, and his body is the picture's url whole (no
    # quote span over it).
    test stickers-int-sticker-as-a-reply {a sticker sent with -reply_to_id answers the message it names on the other side too: a sticker row whose reply_to_ts is that message's and whose reply_body its words} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set dir [images reply 1]
            lassign [call stickers create_pack -acc $ROMEO -name "Answers" \
                -files [list [dict create path [file join $dir s1.png] name lily]]] cok id
            if {$cok ne "ok"} { error "create_pack: $id" }
            set p [lindex [lmap q [tacky stickers packs -acc $ROMEO] {
                if {[dict get $q id] ne $id} continue; set q }] 0]
            [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
            set ts [tacky message send -acc $ROMEO -chat $JULIET -body "a flower for you"]
            # Juliet's copy of his words, and later her sticker: read off
            # her store as they land.
            set landed {{who pred} {
                for {set i 0} {$i < 200} {incr i} {
                    foreach r [[tacky client $::test::stickers_int::JULIET] message messagestore rows $who] {
                        if {[apply [list r $pred] $r]} { return $r }
                    }
                    after 100 {set ::test::stickers_int::tick 1}
                    vwait ::test::stickers_int::tick
                }
                error "nothing landed"
            }}
            set w [apply $landed $ROMEO {expr {[dict get $r body] eq "a flower for you"}}]
            set mine [lindex [lmap r [[tacky client $ROMEO] message messagestore rows $JULIET] {
                if {[dict get $r body] ne "a flower for you"} continue; set r }] 0]
            tacky stickers send -acc $ROMEO -jid $JULIET -pack_id $id \
                -sticker_id [dict get [lindex [dict get $p stickers] 0] id] \
                -reply_to_id [dict get $mine id]
            set s [apply $landed $ROMEO {expr {[dict getdef $r sticker 0] && [dict get $r body] eq "lily"}}]
            # The row as the host reads it, its reply resolved.
            set m [lindex [lmap q [dict get [[tacky client $JULIET] message messagestore get latest $ROMEO] messages] {
                if {[dict get $q timestamp] != [dict get $s timestamp]} continue; set q }] 0]
            list [dict get $m sticker] [expr {[dict get $m reply_to_ts] == [dict get $w timestamp]}] \
                [dict get $m reply_body] [dict get $m content caption]
        } -result {1 1 {a flower for you} lily}

    # Until $from has read a device list of $to's that names the device $to
    # signed in with here. Each case is a new device (its store is not
    # kept), and for its first second or so the list on the server is the
    # one from before it: a message sent then is encrypted for the devices
    # of the cases before, or waits when none is listed, on any server.
    proc deviceSeen {from to} {
        variable TIMEOUT
        set f [tacky client $from]
        set t [tacky client $to]
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while 1 {
            call omemo prepare_chat -acc $from -jid $to
            set dev [$t omemo device_id]
            if {$dev ni {"" 0} && $dev in [$f omemo device_list -jid $to]} return
            if {[clock milliseconds] > $deadline} {
                error "$from never read $to's device $dev (listed: [$f omemo device_list -jid $to])"
            }
            after 200 {set ::test::stickers_int::tick 1}
            vwait ::test::stickers_int::tick
        }
    }

    # Under OMEMO the body a client without stickers reads is the aesgcm://
    # url of a copy romeo uploads encrypted for the send (the user,
    # 2026-10-25: Conversations showed our stickers as their names); juliet,
    # who has stickers, gets the sticker with its pack's https url and its
    # name, the fallback dropped. The copy's slot hides its name since
    # 1.3.0-rc6 (upload_hidden_slot: a random name, the extension kept only
    # for a reader under OMEMO 0.3), so its url is never .../sticker.png.
    test stickers-int-encrypted-sticker-goes-with-a-picture-fallback {an OMEMO sticker from romeo arrives as a sticker row with the pack's https url and its name as caption, and the readable record of his send holds the aesgcm:// body and the fallbacks} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set dir [images enc 1]
            lassign [call stickers create_pack -acc $ROMEO -name "Sealed" \
                -files [list [dict create path [file join $dir s1.png] name tulip]]] cok id
            if {$cok ne "ok"} { error "create_pack: $id" }
            set p [lindex [lmap q [tacky stickers packs -acc $ROMEO] {
                if {[dict get $q id] ne $id} continue; set q }] 0]
            set var [namespace current]::arrived
            set $var ""
            set tag [tacky listen message <New> -acc $JULIET -jid $ROMEO [list apply {{var ev} {
                set m [dict get $ev -message]
                if {[dict getdef $m sticker 0]} { set $var $m }
            }} $var]]
            [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 1
            deviceSeen $ROMEO $JULIET
            set ts [tacky stickers send -acc $ROMEO -jid $JULIET -pack_id $id \
                -sticker_id [dict get [lindex [dict get $p stickers] 0] id]]
            wait_var $var [expr {3 * $::test::stickers_int::TIMEOUT}]
            tacky unlisten $tag
            set m [set $var]
            set ours [lindex [lmap r [[tacky client $ROMEO] message messagestore rows $JULIET] {
                if {[dict get $r timestamp] != $ts} continue; set r }] 0]
            # The readable record, as stored (the stanza without its
            # stream's namespace): its body and the markers beside it.
            set raw [dict get $ours raw_xml]
            regexp {<body>([^<]*)</body>} $raw -> rawBody
            set url [dict get [lindex [dict get $m content attachments] 0] url]
            list [dict get $m encryption] [dict get $m content caption] \
                [string match "https://127.0.0.1:*/*" $url] \
                [expr {[regexp {^aesgcm://127\.0\.0\.1:[0-9]+/[^#]+#[0-9a-f]+$} $rawBody]
                    && ![string match */sticker.png#* $rawBody]}] \
                [regexp -all -inline {for='urn:xmpp:[a-z]+:0'} $raw] \
                [string match *jabber:x:oob* $raw] [dict get $ours body]
        } -result {omemo tulip 1 1 {for='urn:xmpp:sfs:0' for='urn:xmpp:stickers:0'} 0 tulip}

    # ---- in a room (lane RR of r14) ----------------------------------------
    #
    # The user, 2026-11-18: "in a normal room a sticker sent as the answer to
    # a message loses the reply". Juliet says something in a room, romeo
    # answers it with a sticker: her row is a sticker answering her own
    # message, its <reply/> naming her nick in the room and the room's
    # stanza-id of her message (XEP-0461 in a groupchat), with no reply
    # fallback over the picture's url; his own row keeps the reply once the
    # room has reflected it to him.

    # Poll until $script (an expr, in the caller) holds; error after $ms.
    proc until {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} { error "never true within $ms ms: $script" }
            after 100 {set ::test::stickers_int::tick 1}
            vwait ::test::stickers_int::tick
        }
    }

    proc roomRows {acc chat} {
        dict get [[tacky client $acc] message messagestore get latest $chat 200] messages
    }

    # The last of $acc's rows in $chat for which $pred (an expr over $r)
    # holds, or "".
    # $skip: ids of rows not to answer.
    proc roomRow {acc chat pred {skip {}}} {
        set found ""
        foreach r [roomRows $acc $chat] {
            if {[dict get $r id] in $skip} continue
            if {[apply [list r [list expr $pred]] $r]} { set found $r }
        }
        return $found
    }

    # A fresh room romeo makes and juliet joins: open, or (private 1)
    # members-only and non-anonymous with juliet a member, which is OMEMO's
    # (omemo 1 turns it on for both, else both send in the clear). Answers
    # the room's chat JID (ROOM?join). archive 0 turns the room's archive
    # off (ejabberd's `mam` field, Prosody's muc#roomconfig_enablearchiving)
    # before juliet joins, and waits until both sides know the room vouches
    # for no stanza-id.
    proc room {private omemo {archive 1}} {
        variable ROMEO
        variable JULIET
        variable TIMEOUT
        set room "stkroom-[clock microseconds]@conference.example.local"
        set c [tacky client $ROMEO]
        set j [namespace current]::joined
        set $j ""
        set tag [tacky listen muc <Joined> -acc $ROMEO -jid $room [list apply {{v args} { set $v 1 }} $j]]
        $c muc join -jid $room -nick romeo
        wait_var $j $TIMEOUT
        tacky unlisten $tag
        set $j ""
        $c muc create_instant -jid $room -command [list apply {{v args} { set $v 1 }} $j]
        wait_var $j $TIMEOUT
        if {$private} {
            set form [wait_call $c muc get_config -jid $room]
            set form [::tacky::forms::apply $form \
                {muc#roomconfig_membersonly 1 muc#roomconfig_whois anyone}]
            wait_call $c muc set_config -jid $room -form $form
            wait_call $c muc affiliation -jid $room -target $JULIET -affiliation member
        }
        if {!$archive} {
            set form [wait_call $c muc get_config -jid $room]
            set vars [lmap f [dict get $form fields] { dict get $f var }]
            set off ""
            foreach v {mam muc#roomconfig_enablearchiving} {
                if {$v in $vars} { set off $v; break }
            }
            if {$off eq ""} {
                error "the room's form has no archive field"
            }
            wait_call $c muc set_config -jid $room -form [::tacky::forms::apply $form [list $off 0]]
        }
        set $j ""
        set tag [tacky listen muc <Joined> -acc $JULIET -jid $room [list apply {{v args} { set $v 1 }} $j]]
        [tacky client $JULIET] muc join -jid $room -nick juliet
        wait_var $j $TIMEOUT
        tacky unlisten $tag
        foreach acc [list $ROMEO $JULIET] {
            [tacky client $acc] omemo set_enabled -jid $room?join -value $omemo
        }
        if {$omemo} {
            foreach acc [list $ROMEO $JULIET] {
                until {[dict get [[tacky client $acc] omemo room_status -jid $room] eligible]}
            }
            # And until each holds the other's device with its key: a room
            # names the sender, so the first key exchange from a device the
            # reader has no row for is not read (omemo Unwrap's no_key: its
            # bundle is fetched and the device's next exchange is read).
            # Juliet speaking at once raced the member lists' reads.
            # And each device on its own list at the server first: the two
            # are no contacts, so a list one publishes after the other read
            # it (each case's devices are new, the last case's retired)
            # reaches the other by no event, and a member's list read empty
            # is asked again only after 30 s (omemo EMPTY_LIST_RECHECK_MS;
            # seen on MongooseIM: both read 100 ms before the publishes).
            # Read again once they are there.
            foreach acc [list $ROMEO $JULIET] {
                until {[set d [[tacky client $acc] omemo device_id]] ni {"" 0}
                    && $d in [[tacky client $acc] omemo device_list -jid $acc]}
            }
            foreach {acc other} [list $ROMEO $JULIET $JULIET $ROMEO] {
                set p [namespace current]::prepared
                set $p 0
                [tacky client $acc] omemo prepare_chat -jid $other -command [list apply {{v args} { set $v 1 }} $p]
                wait_var $p $TIMEOUT
            }
            foreach {acc other} [list $ROMEO $JULIET $JULIET $ROMEO] {
                set dev [[tacky client $other] omemo device_id]
                until {[llength [lmap d [[tacky client $acc] omemo trust_list -jid $other] {
                    if {[dict get $d device] != $dev || [dict get $d fingerprint] eq ""} continue
                    set d
                }]]}
            }
        }
        # The room's disco#info in on both sides: 0 on ejabberd with mam
        # off, 1 on Prosody, whose room lists urn:xmpp:sid:0 with archiving
        # off too (its rows still come with no stanza-id).
        if {!$archive} {
            foreach acc [list $ROMEO $JULIET] {
                until {[[tacky client $acc] message SidTrust [jid norm $room]] ne ""}
            }
        }
        return $room?join
    }

    # Romeo's pack of one sticker: {pack_id sticker_id}.
    proc onePack {name} {
        variable ROMEO
        set dir [images $name 1]
        lassign [call stickers create_pack -acc $ROMEO -name $name \
            -files [list [dict create path [file join $dir s1.png] name lily]]] cok id
        if {$cok ne "ok"} { error "create_pack: $id" }
        set p [lindex [lmap q [tacky stickers packs -acc $ROMEO] {
            if {[dict get $q id] ne $id} continue; set q }] 0]
        list $id [dict get [lindex [dict get $p stickers] 0] id]
    }

    # Juliet says $words in $chat; romeo answers with the sticker, naming
    # her message by $how (-reply_to_id, the app's). Answers
    # {juliet's row of the sticker, romeo's own row of it once reflected,
    # juliet's row of her words, romeo's row of her words}; sticker rows
    # whose ids are in $skip are earlier answers.
    proc stickerAnswer {chat pack sticker words how {skip {}}} {
        variable ROMEO
        variable JULIET
        tacky message send -acc $JULIET -chat $chat -body $words
        # Both hold her words under the room's stanza-id.
        set q "\[::test::helpers::msgText \$r\] eq [list $words] && \[dict get \$r server_id\] ne {}"
        until {[roomRow $ROMEO $chat $q] ne "" && [roomRow $JULIET $chat $q] ne ""}
        set hers [roomRow $JULIET $chat $q]
        set his [roomRow $ROMEO $chat $q]
        set target [dict get $his id]
        # What the host is told (<New>) of the sticker on each side, as
        # well as what the store holds.
        variable told {}
        set tags [lmap acc [list $JULIET $ROMEO] {
            tacky listen message <New> -acc $acc -jid $chat [list apply {{acc ev} {
                set m [dict get $ev -message]
                if {[dict getdef $m sticker 0]} { dict set ::test::stickers_int::told $acc $m }
            }} $acc]
        }]
        tacky stickers send -acc $ROMEO -jid $chat -pack_id $pack -sticker_id $sticker $how $target
        # Romeo's own once reflected: the room's stanza-id on it.
        set isSticker {[dict getdef $r sticker 0] && [dict get $r server_id] ne ""}
        until {[roomRow $JULIET $chat $isSticker $skip] ne "" && [roomRow $ROMEO $chat $isSticker $skip] ne ""} 40000
        # A moment more for anything the reflection would still change.
        after 1000 {set ::test::stickers_int::tick 1}
        vwait ::test::stickers_int::tick
        until {[dict size $told] == 2}
        foreach tag $tags { tacky unlisten $tag }
        list [roomRow $JULIET $chat $isSticker $skip] [roomRow $ROMEO $chat $isSticker $skip] $hers $his \
            [dict get $told $JULIET] [dict get $told $ROMEO]
    }

    # What the case asks of a sticker row answering $target: {sticker
    # reply_to_id-is-the-target's reply_body caption}.
    proc answers {m target} {
        list [dict getdef $m sticker 0] \
            [expr {[dict getdef $m reply_to_id ""] eq [dict get $target id]}] \
            [dict getdef $m reply_body ""] [dict getdef $m content caption ""]
    }

    test stickers-int-room-sticker-as-a-reply {in an open room a sticker romeo sends with -reply_to_id answers juliet's message at her side and at his after the room's reflection: the <reply/> names her nick and the room's stanza-id, with no reply fallback} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            lassign [onePack RoomAnswers] pack sticker
            set chat [room 0 0]
            set room [lindex [split $chat ?] 0]
            set out {}
            set skip {}
            foreach how {-reply_to_id} {
                lassign [stickerAnswer $chat $pack $sticker "words for $how" $how $skip] theirs mine hers his toldHer toldHim
                lappend skip [dict get $theirs id] [dict get $mine id]
                set raw [dict get $theirs raw_xml]
                set rto ""; set rid ""
                regexp {<reply [^>]*\sto=['"]([^'"]*)['"]} $raw -> rto
                regexp {<reply [^>]*\sid=['"]([^'"]*)['"]} $raw -> rid
                lappend out [list $how [answers $theirs $hers] [answers $mine $his] \
                    [answers $toldHer $hers] [answers $toldHim $his] \
                    [expr {$rto eq "$room/juliet"}] [expr {$rid eq [dict get $hers server_id]}] \
                    [regexp {for=['"]urn:xmpp:reply:0['"]} $raw] [dict get $theirs encryption]]
            }
            set out
        } -result {{-reply_to_id {1 1 {words for -reply_to_id} lily} {1 1 {words for -reply_to_id} lily} {1 1 {words for -reply_to_id} lily} {1 1 {words for -reply_to_id} lily} 1 1 0 {}}}

    # The same under OMEMO, in a private room (members-only, non-anonymous):
    # the sticker waits for its encrypted fallback's upload and goes by the
    # retry path (RetrySend, RowParts), which keeps the reply.
    test stickers-int-omemo-room-sticker-as-a-reply {in a private OMEMO room a sticker romeo sends with -reply_to_id answers juliet's message at her side and at his after the room's reflection, encrypted} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            lassign [onePack SealedAnswers] pack sticker
            set chat [room 1 1]
            lassign [stickerAnswer $chat $pack $sticker "sealed words" -reply_to_id] theirs mine hers his toldHer toldHim
            list [answers $theirs $hers] [answers $mine $his] \
                [answers $toldHer $hers] [answers $toldHim $his] \
                [dict get $hers encryption] [dict get $theirs encryption] [dict get $mine encryption]
        } -result {{1 1 {sealed words} lily} {1 1 {sealed words} lily} {1 1 {sealed words} lily} {1 1 {sealed words} lily} omemo omemo omemo}


    # A room that keeps no archive vouches for no stanza-id (ejabberd stamps
    # one all the same, which is nobody's word): a reply there names the
    # message by the origin-id its sender gave it (XEP-0461 §3, as
    # Conversations does), and the other side resolves it among that
    # occupant's rows. Before 1.2.23 both the text and the sticker answer
    # went out with no <reply/> and no quote. On Prosody too since 1.2.24:
    # its room with archiving off (muc#roomconfig_enablearchiving 0) stamps
    # no stanza-id but still lists urn:xmpp:sid:0 in its disco#info
    # (mod_muc_mam), and the fallback is decided per message, by the row
    # having no stanza-id once filed.
    proc unstampedRow {acc chat pred {skip {}}} {
        roomRow $acc $chat "($pred) && \[dict get \$r server_id\] eq {}" $skip
    }

    # notMongoose notOpenfire: neither server can keep a room from its
    # archive (MongooseIM 6.10.0's form has no archive field, Openfire 5.1.2
    # stamps stanza-ids whatever muc#roomconfig_enablelogging says), as
    # test_muc_readers.tcl's room without archive has it.
    test stickers-int-room-without-archive-reply {in a room with no archive a text and a sticker romeo sends as answers to juliet's message carry a <reply/> naming her origin-id, and both sides draw the quote} \
        {*}$common -constraints {withServer httpsUpload notMongoose notOpenfire} -body {
            variable ROMEO
            variable JULIET
            lassign [onePack NoArchive] pack sticker
            set chat [room 0 0 0]
            set room [lindex [split $chat ?] 0]
            tacky message send -acc $JULIET -chat $chat -body "words with no archive"
            set q {[::test::helpers::msgText $r] eq "words with no archive"}
            until {[unstampedRow $ROMEO $chat $q] ne "" && [unstampedRow $JULIET $chat $q] ne ""}
            set hers [unstampedRow $JULIET $chat $q]
            set his [unstampedRow $ROMEO $chat $q]
            # A text answer by stamp, a sticker answer by row id.
            tacky message send -acc $ROMEO -chat $chat -body "text answer" \
                -reply_ts [dict get $his timestamp]
            tacky stickers send -acc $ROMEO -jid $chat -pack_id $pack -sticker_id $sticker \
                -reply_to_id [dict get $his id]
            set qt {[::test::helpers::msgText $r] eq "text answer" && ![dict get $r is_outgoing]}
            set qs {[dict getdef $r sticker 0] && ![dict get $r is_outgoing]}
            until {[roomRow $JULIET $chat $qt] ne "" && [roomRow $JULIET $chat $qs] ne ""} 40000
            # Romeo's own once the room reflected them.
            set mt {[::test::helpers::msgText $r] eq "text answer" && [dict get $r server_status] ne "pending"}
            set ms {[dict getdef $r sticker 0] && [dict get $r server_status] ne "pending"}
            until {[roomRow $ROMEO $chat $mt] ne "" && [roomRow $ROMEO $chat $ms] ne ""} 40000
            set out {}
            foreach {acc pt ps target} [list $JULIET $qt $qs $hers $ROMEO $mt $ms $his] {
                foreach pred [list $pt $ps] {
                    set m [roomRow $acc $chat $pred]
                    set rid ""; set rto ""
                    regexp {<reply [^>]*\sid=['"]([^'"]*)['"]} [dict get $m raw_xml] -> rid
                    regexp {<reply [^>]*\sto=['"]([^'"]*)['"]} [dict get $m raw_xml] -> rto
                    lappend out [list [dict get $m server_id] \
                        [expr {[dict getdef $m reply_to_id ""] eq [dict get $target id]}] \
                        [dict getdef $m reply_body ""] \
                        [expr {$acc eq $ROMEO || $rid eq [dict get $hers origin_id]}] \
                        [expr {$acc eq $ROMEO || $rto eq "$room/juliet"}]]
                }
            }
            list [dict get $hers server_id] [dict get $his server_id] $out
        } -result {{} {} {{{} 1 {words with no archive} 1 1} {{} 1 {words with no archive} 1 1} {{} 1 {words with no archive} 1 1} {{} 1 {words with no archive} 1 1}}}

    # Romeo's other device (a second backend on his account, in the room
    # under the same nick) gets his sticker as his own from elsewhere: it
    # too answers juliet's words there.
    test stickers-int-room-sticker-reply-on-the-senders-other-device {a sticker romeo sends in a room as a reply answers juliet's message on his other device too} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable HOST
            lassign [onePack OtherDevice] pack sticker
            set chat [room 0 0]
            set room [lindex [split $chat ?] 0]
            tacky_type create ::tacky2 -transient 1 \
                {*}[tacky_backend_args [tacky_test_backend]] {*}[server_args backend]
            try {
                ::tacky2 setting set -key tls_ca_file -value [server_tls_ca]
                ::tacky2 account add -acc $ROMEO -password stkapass -domain $HOST -username stka
                ::tacky2 account enable -acc $ROMEO
                set c2 [::tacky2 client $ROMEO]
                until {[dict get [$c2 conn status] state] eq "connected"}
                $c2 muc join -jid $room -nick romeo
                $c2 omemo set_enabled -jid $chat -value 0
                until {[catch {$c2 muc people -jid $room} pp] == 0 && [llength [lmap p [dict get $pp people] {
                    if {![dict get $p present]} continue; set p }]] >= 2}
                lassign [stickerAnswer $chat $pack $sticker "words for both" -reply_to_id] theirs mine hers his
                set q {[::test::helpers::msgText $r] eq "words for both"}
                set other ""
                set target ""
                set deadline [expr {[clock milliseconds] + 20000}]
                while {$other eq "" && [clock milliseconds] < $deadline} {
                    foreach r [dict get [$c2 message messagestore get latest $chat 200] messages] {
                        if {[::test::helpers::msgText $r] eq "words for both"} { set target $r }
                        if {[dict getdef $r sticker 0] && [dict get $r server_id] ne ""} { set other $r }
                    }
                    after 100 {set ::test::stickers_int::tick 1}
                    vwait ::test::stickers_int::tick
                }
                if {$other eq "" || $target eq ""} { error "romeo's other device has no sticker or words: [dict get [$c2 message messagestore get latest $chat 200] messages]" }
                list [dict get $other is_outgoing] [answers $other $target]
            } finally {
                catch {::tacky2 destroy}
            }
        } -result {1 {1 1 {words for both} lily}}
}
