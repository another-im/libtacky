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
    test stickers-int-sticker-as-a-reply {a sticker sent with -reply_to_ts answers the message it names on the other side too: a sticker row whose reply_to_ts is that message's and whose reply_body its words} \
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
                -reply_to_ts [dict get $mine timestamp]
            set s [apply $landed $ROMEO {expr {[dict getdef $r sticker 0] && [dict get $r body] eq "lily"}}]
            # The row as the host reads it, its reply resolved.
            set m [lindex [lmap q [dict get [[tacky client $JULIET] message messagestore get latest $ROMEO] messages] {
                if {[dict get $q timestamp] != [dict get $s timestamp]} continue; set q }] 0]
            list [dict get $m sticker] [expr {[dict get $m reply_to_ts] == [dict get $w timestamp]}] \
                [dict get $m reply_body] [dict get $m content caption]
        } -result {1 1 {a flower for you} lily}

    # Under OMEMO the body a client without stickers reads is the aesgcm://
    # url of a copy romeo uploads encrypted for the send (the user,
    # 2026-10-25: Conversations showed our stickers as their names); juliet,
    # who has stickers, gets the sticker with its pack's https url and its
    # name, the fallback dropped.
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
                [string match "aesgcm://127.0.0.1:*/*/sticker.png#*" $rawBody] \
                [regexp -all -inline {for='urn:xmpp:[a-z]+:0'} $raw] \
                [string match *jabber:x:oob* $raw] [dict get $ours body]
        } -result {omemo tulip 1 1 {for='urn:xmpp:sfs:0' for='urn:xmpp:stickers:0'} 0 tulip}
}
