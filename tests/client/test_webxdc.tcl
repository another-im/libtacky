# Tests for XEP-0491 WebXDC (webxdc.tcl, with message.tcl Classify,
# attachments.tcl media_kinds and muc.tcl's bodyless filter): an app sent and received as a
# file share of a thread, its state updates sent, filed per instance in
# serial order and told as <Update> (the XEP's own examples), never a chat
# row, deduplicated on their id and sender; realtime data sent as a
# no-store headline and told live only; the same in a room, where the
# sender is the occupant id.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire
package require tacky::draftsharness

set acc user@test.example.com
set NS_WX urn:xmpp:webxdc:0
set APP 018fe972-ea89-7f4b-90f8-729b85b7f32d

set wx_common [tacky_env -mock conn -account $acc -extra-setup {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client roster StoreItem [j item -jid juliet@capulet.lit -subscription both]
    $::_client omemo set_enabled -jid juliet@capulet.lit -value 0
    $::_client conn clear
    set ::wx_events {}
    tacky listen -tag wx1 webxdc <Update> {apply {{ev} {
        lappend ::wx_events [list update [dict get $ev -jid] [dict get $ev -app_id] [dict get $ev -serial]]
    }}}
    tacky listen -tag wx2 webxdc <Realtime> {apply {{ev} {
        lappend ::wx_events [list realtime [dict get $ev -jid] [dict get $ev -app_id] \
            [dict get $ev -from] [dict get $ev -data]]
    }}}
} -extra-cleanup {
    catch {tacky setting set -key olm_enabled -value ""}
}]

proc wx_written {} {
    lmap s [$::_client conn get_written] { if {[dict get $s tag] ne "message"} continue; set s }
}
proc wx_rows {chat} {
    dict get [$::_client message messagestore get latest $chat] messages
}
proc wx_updates {chat {since 0}} {
    lmap u [tacky webxdc updates -acc $::acc -jid $chat -app_id $::APP -since $since] {
        list [dict get $u serial] [dict get $u sender] [dict get $u is_own] [dict get $u info] \
            [dict get $u document] [dict get $u summary] [dict get $u payload]
    }
}
proc wx_instance {chat} {
    [[$::_client store] db] eval {SELECT document, summary, max_serial FROM webxdc_instance
        WHERE chat_jid = $chat}
}

# One of XEP-0491's examples (an update or realtime data), from juliet's
# phone to us, with the id $id and the children inside the example's
# message; $extra more children (a <delay/>).
proc wx_from_juliet {id type kids {extra {}}} {
    set m [j message -type $type -id $id -from juliet@capulet.lit/phone -to user@test.example.com/res]
    dict set m children [list [j thread -body $::APP] {*}$kids {*}$extra]
    $::_client conn feed $m
    update
}
proc wx_example_info {} {
    list [j x -ns $::NS_WX] [j body -body "Juliet has added an event."]
}
proc wx_example_doc {} {
    list [j x -ns $::NS_WX {
        j document -ns $::NS_WX -body "Our Calendar"
        j summary -ns $::NS_WX -body "12 events"
    }]
}
proc wx_example_payload {} {
    list [j x -ns $::NS_WX { j json -ns urn:xmpp:json:0 -body "{}" }]
}
proc wx_example_realtime {} {
    list [j no-store -ns urn:xmpp:hints] [j data -ns $::NS_WX -body aGVsbG8K]
}

test webxdc-the-xeps-updates-are-filed-in-serial-order-and-told \
    {the info, document-and-summary and payload examples from a contact are three updates of the thread's instance, serials 1 to 3, each an <Update>; none is a row of the chat, which has no such app} \
    {*}$wx_common -body {
        wx_from_juliet u1 chat [wx_example_info]
        wx_from_juliet u2 chat [wx_example_doc]
        wx_from_juliet u3 chat [wx_example_payload]
        list [wx_updates juliet@capulet.lit] [wx_instance juliet@capulet.lit] \
            [llength [wx_rows juliet@capulet.lit]] $::wx_events
    } -result [list [list \
        {1 juliet@capulet.lit 0 {Juliet has added an event.} {} {} {}} \
        {2 juliet@capulet.lit 0 {} {Our Calendar} {12 events} {}} \
        {3 juliet@capulet.lit 0 {} {} {} {{}}}] \
        {{Our Calendar} {12 events} 3} 0 \
        [list [list update juliet@capulet.lit $APP 1] [list update juliet@capulet.lit $APP 2] \
            [list update juliet@capulet.lit $APP 3]]]

test webxdc-updates-since-a-serial-are-the-later-ones \
    {updates -since 2 answers the third alone; an instance nobody wrote to answers none} \
    {*}$wx_common -body {
        wx_from_juliet u1 chat [wx_example_info]
        wx_from_juliet u2 chat [wx_example_doc]
        wx_from_juliet u3 chat [wx_example_payload]
        list [lmap u [wx_updates juliet@capulet.lit 2] { lindex $u 0 }] \
            [tacky webxdc updates -acc $acc -jid juliet@capulet.lit -app_id nothing-here]
    } -result {3 {}}

test webxdc-the-same-update-twice-is-filed-once \
    {an update coming again with its id (the offline copy, the archive's) is not filed a second time and not told again} \
    {*}$wx_common -body {
        wx_from_juliet u1 chat [wx_example_payload]
        wx_from_juliet u1 chat [wx_example_payload]
        list [llength [wx_updates juliet@capulet.lit]] [llength $::wx_events]
    } -result {1 1}

test webxdc-send-update-sends-the-xeps-message-and-files-it-as-ours \
    {send_update writes a chat message of the thread with <x/> (document, summary, the JSON payload), the info as body, an origin-id and <store/>, answers its id and files it as ours} \
    {*}$wx_common -body {
        set id [tacky webxdc send_update -acc $acc -jid juliet@capulet.lit -app_id $APP \
            -payload {{"n":1}} -info "Romeo added an event." -document "Our Calendar" -summary "13 events"]
        set m [lindex [wx_written] end]
        dict set m ns jabber:client
        set m [::tacky::core::xml::parse [::tacky::core::xml::write $m]]
        list [xsearch $m -get @to] [xsearch $m -get @type] [xsearch $m thread -get body] \
            [xsearch $m x -ns $NS_WX document -ns $NS_WX -get body] [xsearch $m x -ns $NS_WX summary -ns $NS_WX -get body] \
            [xsearch $m x -ns $NS_WX json -ns urn:xmpp:json:0 -get body] [xsearch $m body -get body] \
            [expr {[xsearch $m origin-id -ns urn:xmpp:sid:0 -get @id] eq $id}] \
            [llength [xsearch $m store -ns urn:xmpp:hints]] \
            [wx_updates juliet@capulet.lit] [llength $::wx_events]
    } -result {juliet@capulet.lit chat 018fe972-ea89-7f4b-90f8-729b85b7f32d {Our Calendar} {13 events} {{"n":1}} {Romeo added an event.} 1 1 {{1 user@test.example.com 1 {Romeo added an event.} {Our Calendar} {13 events} {{"n":1}}}} 1}

test webxdc-our-update-coming-back-is-not-filed-again \
    {the carbon of our own update (another device's echo of the same id) finds the row send_update filed} \
    {*}$wx_common -body {
        set id [tacky webxdc send_update -acc $acc -jid juliet@capulet.lit -app_id $APP -payload {{}}]
        set m [lindex [wx_written] end]
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id $id -from user@test.example.com/res -to juliet@capulet.lit {
                        foreach k [dict get $m children] { j #as-is $k }
                    }
                }
            }
        }]
        update
        list [llength [wx_updates juliet@capulet.lit]] [llength [wx_rows juliet@capulet.lit]]
    } -result {1 0}

test webxdc-an-update-past-the-payload-bound-is-dropped \
    {a peer's update whose payload is over MAX_PAYLOAD bytes is not filed, and send_update refuses one before sending anything} \
    {*}$wx_common -body {
        set big [string repeat x [expr {$::webxdc::MAX_PAYLOAD + 1}]]
        wx_from_juliet u1 chat [list [j x -ns $NS_WX { j json -ns urn:xmpp:json:0 -body $big }]]
        set before [llength [wx_written]]
        set code [catch {tacky webxdc send_update -acc $acc -jid juliet@capulet.lit -app_id $APP -payload $big} err]
        list [llength [wx_updates juliet@capulet.lit]] $code \
            [expr {[llength [wx_written]] - $before}] $::wx_events
    } -result {0 1 0 {}}

test webxdc-an-encrypted-chat-gets-no-update-in-the-clear \
    {with OMEMO on for the chat and its keys never coming, send_update and send_realtime write nothing in the clear: the update waits for the keys and is dropped, the data at once; OMEMO off again, the update goes (audit 2026-11-02 W3-1; sealed since 1.3.0, test_webxdc_omemo.tcl)} -constraints omemoBuilt \
    {*}$wx_common -body {
        $::_client omemo set_enabled -jid juliet@capulet.lit -value 1
        set ::tacky_webxdc::SEAL_RETRY_MS 1
        set before [llength [wx_written]]
        set c1 [catch {tacky webxdc send_update -acc $acc -jid juliet@capulet.lit -app_id $APP \
            -payload {{"secret":1}} -info "Romeo moved."}]
        set c2 [catch {tacky webxdc send_realtime -acc $acc -jid juliet@capulet.lit -app_id $APP \
            -data secret}]
        after 100 { set ::wx_wait 1 }
        vwait ::wx_wait
        set ::tacky_webxdc::SEAL_RETRY_MS 500
        set clear [lmap m [lrange [wx_written] $before end] {
            if {[xsearch $m x -ns $NS_WX] eq "" && [xsearch $m data -ns $NS_WX] eq ""} continue
            set m
        }]
        $::_client omemo set_enabled -jid juliet@capulet.lit -value 0
        set c3 [catch {tacky webxdc send_update -acc $acc -jid juliet@capulet.lit -app_id $APP -payload {{}}}]
        set m [lindex [wx_written] end]
        list $c1 $c2 [llength $clear] $c3 [llength [xsearch $m x -ns $NS_WX]]
    } -result {0 0 0 0 1}

test webxdc-a-secret-chat-gets-no-update-in-the-clear \
    {an OTR secret chat (the peer's full JID), an MTProto one and an encrypted Matrix chat refuse send_update and send_realtime with their module's error, and nothing is written (audit 2026-11-02 W3-1)} -constraints {otrBuilt mtprotoBuilt olmBuilt} \
    {*}$wx_common -body {
        set otrChat juliet@capulet.lit/phone
        set mtChat juliet@capulet.lit/e2e-42
        set mxChat bob%matrix.org@mx.example
        dict set [$::_client.otr info vars Chats] $otrChat {}
        dict set [$::_client.mtproto info vars Chats] $mtChat {}
        # On (unset is on since 1.3.0), said outright.
        tacky setting set -key olm_enabled -value 1
        $::_client.matrixgateway SetPin mx.example
        $::_client omemo set_enabled -jid $mxChat -value 0
        set before [llength [wx_written]]
        set out {}
        foreach chat [list $otrChat $mtChat $mxChat] {
            set c1 [catch {tacky webxdc send_update -acc $acc -jid $chat -app_id $APP -payload {{}}} e1 o1]
            set c2 [catch {tacky webxdc send_realtime -acc $acc -jid $chat -app_id $APP -data x} e2 o2]
            lappend out [list $c1 [lrange [dict get $o1 -errorcode] 0 1] $c2 [lrange [dict get $o2 -errorcode] 0 1]]
        }
        lappend out [expr {[llength [wx_written]] - $before}]
    } -result {{1 {OTR REFUSED} 1 {OTR REFUSED}} {1 {MTPROTO REFUSED} 1 {MTPROTO REFUSED}} {1 {MATRIX REFUSED} 1 {MATRIX REFUSED}} 0}

test webxdc-a-clear-update-is-not-taken-where-ours-would-be-refused \
    {ClearAccepted mirrors Seal: an OTR secret chat, an MTProto one and an encrypted Matrix chat, which refuse our updates, take none arriving in the clear (a clear update into the Matrix chat is dropped, not filed), while a plain contact's chat with OMEMO off takes them (audit W-L3)} -constraints {otrBuilt mtprotoBuilt olmBuilt} \
    {*}$wx_common -body {
        set otrChat juliet@capulet.lit/phone
        set mtChat juliet@capulet.lit/e2e-42
        set mxChat bob%matrix.org@mx.example
        dict set [$::_client.otr info vars Chats] $otrChat {}
        dict set [$::_client.mtproto info vars Chats] $mtChat {}
        tacky setting set -key olm_enabled -value 1
        $::_client.matrixgateway SetPin mx.example
        $::_client omemo set_enabled -jid $mxChat -value 0
        set out [lmap chat [list $otrChat $mtChat $mxChat juliet@capulet.lit] {
            $::_client webxdc ClearAccepted $chat
        }]
        set m [j message -type chat -id mx1 -from $mxChat -to user@test.example.com/res]
        dict set m children [list [j thread -body $::APP] {*}[wx_example_payload]]
        lappend out [$::_client webxdc Observe $mxChat $m 1000 {s1 "" mx1} 1 0] \
            [llength [tacky webxdc updates -acc $acc -jid $mxChat -app_id $APP]] \
            [$::_client webxdc Observe $mxChat $m 1000 {s1 "" mx1} 1 1] \
            [llength [tacky webxdc updates -acc $acc -jid $mxChat -app_id $APP]]
    } -result {0 0 0 1 1 0 1 1}

test webxdc-dropped-clear-updates-are-warned-once-per-chat-and-bounded \
    {clear app messages dropped in a chat are one warning for the chat and then a count; at most CLEAR_DROPPED_MAX chats are remembered, the oldest forgotten first (audit W-L5)} \
    {*}$wx_common -body {
        set ::wx_logged {}
        set savedProc [jlog cget -logproc]
        set savedLevel [jlog cget -defaultlevel]
        set savedMax $::tacky_webxdc::CLEAR_DROPPED_MAX
        jlog configure -logproc {apply {{o} {lappend ::wx_logged [dict get $o -text]}}} -defaultlevel warning
        set ::tacky_webxdc::CLEAR_DROPPED_MAX 2
        try {
            foreach chat {a@x b@x b@x b@x c@x} { $::_client webxdc NoteClearDropped $chat "an update" }
            set held [$::_client.webxdc info vars ClearDropped]
            set held [set $held]
        } finally {
            jlog configure -logproc $savedProc -defaultlevel $savedLevel
            set ::tacky_webxdc::CLEAR_DROPPED_MAX $savedMax
        }
        list [llength [lsearch -all $::wx_logged "*clear an update in*dropped*"]] $held
    } -result {3 {b@x 3 c@x 1}}

test webxdc-realtime-data-is-told-live-and-never-stored \
    {the XEP's realtime example from a contact is told as <Realtime> with its bytes; the same with a <delay/> (held offline) is not; neither is a row or an update} \
    {*}$wx_common -body {
        wx_from_juliet r1 headline [wx_example_realtime]
        wx_from_juliet r2 headline [wx_example_realtime] \
            [list [j delay -ns urn:xmpp:delay -from capulet.lit -stamp 2026-11-01T10:00:00Z]]
        list $::wx_events [llength [wx_updates juliet@capulet.lit]] [llength [wx_rows juliet@capulet.lit]]
    } -result [list [list [list realtime juliet@capulet.lit $APP juliet@capulet.lit "hello\n"]] 0 0]

test webxdc-send-realtime-is-cheograms-no-store-chat-message \
    {send_realtime writes what Cheogram sends and reads: a chat message of the thread with <no-store/>, no body and the bytes in base64 as <x><data/></x>, no <data/> beside <x/>, and files nothing} \
    {*}$wx_common -body {
        set id [tacky webxdc send_realtime -acc $acc -jid juliet@capulet.lit -app_id $APP -data "hello\n"]
        set m [lindex [wx_written] end]
        list [xsearch $m -get @type] [xsearch $m -get @to] [xsearch $m thread -get body] \
            [llength [xsearch $m no-store -ns urn:xmpp:hints]] [xsearch $m x -ns $NS_WX data -ns $NS_WX -get body] \
            [llength [xsearch $m data -ns $NS_WX]] [llength [xsearch $m body]] \
            [expr {[xsearch $m -get @id] eq $id}] [llength [wx_updates juliet@capulet.lit]]
    } -result {chat juliet@capulet.lit 018fe972-ea89-7f4b-90f8-729b85b7f32d 1 aGVsbG8K 0 0 1 0}

test webxdc-cheograms-realtime-form-is-told-and-never-an-update \
    {Cheogram's realtime data, a no-store chat message with <x><data/></x>, is told as <Realtime> with its bytes and is no update and no row; held offline it is not told} \
    {*}$wx_common -body {
        set kids [list [j no-store -ns urn:xmpp:hints] [j x -ns $NS_WX { j data -ns $::NS_WX -body aGVsbG8K }]]
        wx_from_juliet r1 chat $kids
        wx_from_juliet r2 chat $kids \
            [list [j delay -ns urn:xmpp:delay -from capulet.lit -stamp 2026-11-01T10:00:00Z]]
        list $::wx_events [llength [wx_updates juliet@capulet.lit]] [llength [wx_rows juliet@capulet.lit]] \
            [wx_instance juliet@capulet.lit]
    } -result [list [list [list realtime juliet@capulet.lit $APP juliet@capulet.lit "hello\n"]] 0 0 {}]

test webxdc-a-received-app-is-a-file-row-of-media-webxdc \
    {the XEP's widget message is a row whose attachment is the .xdc, its media `file webxdc` and its thread the app_id} \
    {*}$wx_common -body {
        $::_client conn feed [j message -type chat -id w1 -from juliet@capulet.lit/phone -to user@test.example.com/res {
            j thread -body $::APP
            j media-sharing -ns urn:xmpp:sims:1 {
                j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                    j media-type -body application/webxdc+zip
                    j name -body Calendar
                    j size -body 3032449
                }
                j sources {
                    j reference -ns urn:xmpp:reference:0 -type data \
                        -uri https://download.montague.lit/4a771ac1/calendar.xdc
                }
            }
            j x -ns jabber:x:oob { j url -body https://download.montague.lit/4a771ac1/calendar.xdc }
        }]
        update
        set row [lindex [wx_rows juliet@capulet.lit] end]
        list [dict get $row media] [dict get $row thread] \
            [dict get [lindex [dict get $row content attachments] 0] mime]
    } -result {{file webxdc} 018fe972-ea89-7f4b-90f8-729b85b7f32d application/webxdc+zip}

test webxdc-media-kinds-know-an-app-by-mime-or-name \
    {media_kinds names webxdc beside file for an attachment of the app media type, a .xdc name or a .xdc url; a zip is only a file} \
    -body {
        list [media_kinds [list [dict create mime application/webxdc+zip url https://x/a]] ""] \
            [media_kinds [list [dict create mime application/zip name game.XDC url https://x/a]] ""] \
            [media_kinds [list [dict create url https://x/chess.xdc?v=1]] ""] \
            [media_kinds [list [dict create mime application/zip url https://x/a.zip]] ""]
    } -result {{file webxdc} {file webxdc} {file webxdc} file}

test webxdc-send-app-sends-the-file-under-a-fresh-thread \
    {send_app hands the .xdc to send_file with the app media type and a new UUID thread, and answers that thread: the row carries both} \
    {*}$wx_common -body {
        set path [file join [::tcltest::temporaryDirectory] wx-[pid]-chess.xdc]
        set fd [open $path wb]; puts -nonewline $fd PK-not-really; close $fd
        set app [tacky webxdc send_app -acc $acc -jid juliet@capulet.lit -path $path]
        file delete $path
        set row [lindex [wx_rows juliet@capulet.lit] end]
        set att [lindex [dict get $row content attachments] 0]
        list [regexp {^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$} $app] \
            [expr {[dict get $row thread] eq $app}] [dict get $att mime] [dict get $att name] \
            [dict get $row media]
    } -result [list 1 1 application/webxdc+zip wx-[pid]-chess.xdc {file webxdc}]

test webxdc-send-app-refuses-a-missing-file \
    {send_app with a path that is no file, or a file that is no .xdc, is an error and sends nothing} \
    {*}$wx_common -body {
        set code [catch {tacky webxdc send_app -acc $acc -jid juliet@capulet.lit -path /nonexistent/x.xdc} err]
        set path [file join [::tcltest::temporaryDirectory] wx-[pid]-notes.zip]
        set fd [open $path wb]; puts -nonewline $fd PK; close $fd
        set code2 [catch {tacky webxdc send_app -acc $acc -jid juliet@capulet.lit -path $path} err2]
        file delete $path
        list $code $err $code2 $err2 [llength [wx_written]] [llength [wx_rows juliet@capulet.lit]]
    } -result [list 1 {webxdc send_app: no such file: /nonexistent/x.xdc} 1 "webxdc send_app: not a .xdc file: wx-[pid]-notes.zip" 0 0]

# Join room@muc.example.com as "me", the room vouching for occupant ids.
proc wx_join_room {{features {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0}} {clear 1}} {
    $::_client muc join -jid room@muc.example.com -nick me
    set q ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
            set q $st
        }
    }
    $::_client conn feed [j iq -type result -from room@muc.example.com -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Room
            foreach f $features { j feature -var $f }
        }
    }]
    foreach {nick occ self} {bob occ-bob 0 me occ-me 1} {
        $::_client conn feed [j presence -from room@muc.example.com/$nick {
            if {"urn:xmpp:occupant-id:0" in $features} { j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ }
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                if {$self} { j status -code 110 }
            }
        }]
    }
    update
    if {$clear} { $::_client conn clear }
}

test webxdc-an-occupant-id-that-reads-as-a-number {the sender a stored row of the room is taken for is its occupant id as it came, one that reads as a number too} \
    {*}$wx_common -body {
        lmap occ {70262E93 007 {}} {
            $::_client webxdc RowSender room@muc.example.com?join "" room@muc.example.com/bob $occ
        }
    } -result {70262E93 007 room@muc.example.com/bob}

test webxdc-in-a-room-the-sender-is-the-occupant-id \
    {an occupant's bodyless update in a room is filed under room?join with the occupant id as its sender, and realtime data there is told with it} \
    {*}$wx_common -body {
        wx_join_room
        $::_client conn feed [j message -type groupchat -id g1 -from room@muc.example.com/bob {
            j thread -body $::APP
            j x -ns $::NS_WX { j json -ns urn:xmpp:json:0 -body {{"move":"e4"}} }
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
            j stanza-id -ns urn:xmpp:sid:0 -id s1 -by room@muc.example.com
        }]
        $::_client conn feed [j message -type groupchat -id g2 -from room@muc.example.com/bob {
            j thread -body $::APP
            j no-store -ns urn:xmpp:hints
            j data -ns $::NS_WX -body aGk=
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
        }]
        update
        list [wx_updates room@muc.example.com?join] $::wx_events
    } -result [list {{1 occ-bob 0 {} {} {} {{"move":"e4"}}}} \
        [list [list update room@muc.example.com?join $APP 1] \
            [list realtime room@muc.example.com?join $APP occ-bob hi]]]

test webxdc-in-a-room-our-update-goes-groupchat-and-its-reflection-is-ours \
    {send_update to a room (by its bare JID) writes a groupchat to it; the room's reflection of it, under our occupant id, is not filed again} \
    {*}$wx_common -body {
        wx_join_room
        set id [tacky webxdc send_update -acc $acc -jid room@muc.example.com -app_id $APP -payload {{}}]
        set m [lindex [wx_written] end]
        set out [list [xsearch $m -get @to] [xsearch $m -get @type]]
        $::_client conn feed [j message -type groupchat -id $id -from room@muc.example.com/me {
            foreach k [dict get $m children] { j #as-is $k }
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
            j stanza-id -ns urn:xmpp:sid:0 -id s2 -by room@muc.example.com
        }]
        update
        lappend out [wx_updates room@muc.example.com?join] [llength $::wx_events]
    } -result {room@muc.example.com groupchat {{1 user@test.example.com 1 {} {} {} {{}}}} 1}

test webxdc-our-own-realtime-echo-is-not-told \
    {a room's reflection of our realtime data says nothing to the host} \
    {*}$wx_common -body {
        wx_join_room
        $::_client conn feed [j message -type groupchat -id g3 -from room@muc.example.com/me {
            j thread -body $::APP
            j no-store -ns urn:xmpp:hints
            j data -ns $::NS_WX -body aGk=
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-me
        }]
        update
        set ::wx_events
    } -result {}

test webxdc-the-wire-answers-updates-typed \
    {updates as tacky::core::wire serialises them: serial and timestamp numbers, is_own a boolean, the payload a string} \
    {*}$wx_common -body {
        tacky webxdc send_update -acc $acc -jid juliet@capulet.lit -app_id $APP -payload {{"a":1}}
        set u [tacky webxdc updates -acc $acc -jid juliet@capulet.lit -app_id $APP]
        set j [::tacky::core::wire::jsonify convert webxdc/updates [list [dict replace [lindex $u 0] timestamp 1]] string]
        list [string match {*"serial":1*} $j] [string match {*"is_own":true*} $j] \
            [string match {*"payload":"{\\"a\\":1}"*} $j] [string match {*"timestamp":1*} $j]
    } -result {1 1 1 1}

test webxdc-send-realtime-in-a-room-is-a-groupchat-in-cheograms-form \
    {send_realtime to a room writes a groupchat to it with <x><data/></x> and <no-store/>} \
    {*}$wx_common -body {
        wx_join_room
        tacky webxdc send_realtime -acc $acc -jid room@muc.example.com -app_id $APP -data hi
        set m [lindex [wx_written] end]
        list [xsearch $m -get @to] [xsearch $m -get @type] [xsearch $m x -ns $NS_WX data -ns $NS_WX -get body] \
            [llength [xsearch $m no-store -ns urn:xmpp:hints]]
    } -result {room@muc.example.com groupchat aGk= 1}


# --- the archive: describe, file, inspect (since 1.4.0) -------------------

# A .xdc of $files ({name data ..}), each entry deflated; the entry named
# $lie carries a wrong CRC in both its headers.
proc wx_xdc {files {lie ""}} {
    set out ""
    set central ""
    foreach {name data} $files {
        set nameB [encoding convertto utf-8 $name]
        set raw [zlib deflate $data]
        set crc [zlib crc32 $data]
        if {$name eq $lie} { set crc [expr {($crc ^ 1) & 0xffffffff}] }
        set at [string length $out]
        append out [binary format isssssiiiss 0x04034b50 20 0 8 0 0 $crc \
            [string length $raw] [string length $data] [string length $nameB] 0] $nameB $raw
        append central [binary format issssssiiisssssii 0x02014b50 20 20 0 8 0 0 $crc \
            [string length $raw] [string length $data] [string length $nameB] 0 0 0 0 0 $at] $nameB
    }
    set cd [string length $out]
    append out $central [binary format issssiis 0x06054b50 0 0 [expr {[llength $files] / 2}] \
        [expr {[llength $files] / 2}] [string length $central] $cd 0]
}
set wx_icon "\x89PNG\r\n\x1a\nnot really a picture"
set wx_chess [wx_xdc [list index.html "<html>chess</html>" js/app.js "let board = 1;" \
    icon.png $wx_icon manifest.toml "name = \"Chess \\u2654\"\nsource_code_url = 'https://example.org/chess'\n\[extra\]\nname = \"not this\"\n"]]

proc wx_put {name bytes} {
    set path [file join [::tcltest::temporaryDirectory] wx-[pid]-$name]
    set fd [open $path wb]; puts -nonewline $fd $bytes; close $fd
    return $path
}
proc wx_code {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return ok }
    list [dict get $opts -errorcode] [lindex [split $msg :] 1]
}
# A widget from juliet in the 1:1 chat, of instance $app, at $url.
proc wx_widget_from_juliet {app url} {
    $::_client conn feed [j message -type chat -id w-$app -from juliet@capulet.lit/phone -to user@test.example.com/res {
        j body -body $url
        j thread -body $app
        j x -ns jabber:x:oob { j url -body $url }
    }]
    update
}

test webxdc-describe-reads-our-own-app-from-its-file \
    {describe of an app we sent reads its .xdc where it lies: the manifest's name (its escape decoded, a table's keys skipped) and source url, icon.png, the files in the archive's order, the size, our selfAddr and selfName, and the instance's document, summary and last serial} \
    {*}$wx_common -body {
        set path [wx_put chess.xdc $wx_chess]
        set app [tacky webxdc send_app -acc $acc -jid juliet@capulet.lit -path $path]
        tacky webxdc send_update -acc $acc -jid juliet@capulet.lit -app_id $app -payload {{}} \
            -document "Game 1" -summary "White to move"
        set d [tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id $app]
        file delete $path
        list [dict get $d name] [dict get $d source_code_url] [expr {[dict get $d icon] eq $wx_icon}] \
            [dict get $d icon_mime] [lmap f [dict get $d files] { dict get $f name }] \
            [expr {[dict get $d size] == [string length $wx_chess]}] [dict get $d self_addr] \
            [dict get $d self_name] [dict get $d document] [dict get $d summary] [dict get $d max_serial]
    } -result [list "Chess \u2654" https://example.org/chess 1 image/png \
        {index.html js/app.js icon.png manifest.toml} 1 xmpp:user@test.example.com user \
        {Game 1} {White to move} 1]

test webxdc-file-answers-one-entry-from-the-directory-describe-read \
    {file after describe answers an entry's bytes (a leading / dropped); a name not in the archive is `no file`; an instance never described is `not loaded`} \
    {*}$wx_common -body {
        set path [wx_put chess.xdc $wx_chess]
        set app [tacky webxdc send_app -acc $acc -jid juliet@capulet.lit -path $path]
        set cold [wx_code { tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id $app -name index.html }]
        tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id $app
        set out [list $cold \
            [tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id $app -name index.html] \
            [tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id $app -name /js/app.js] \
            [wx_code { tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id $app -name ../etc/passwd }]]
        file delete $path
        set out
    } -result {{{WEBXDC NOT_LOADED} { not loaded}} <html>chess</html> {let board = 1;} {{WEBXDC NO_FILE} { no file}}}

test webxdc-file-of-an-entry-that-lies-is-not-an-app \
    {file of an entry whose CRC is wrong is `not an app` ({WEBXDC BAD_APP CORRUPT}), whether read from the app's file on disk or from bytes the host handed over; the other entries are still served} \
    {*}$wx_common -body {
        set bad [wx_xdc [list index.html "<html>ok</html>" js/app.js "let board = 1;"] js/app.js]
        set path [wx_put liar.xdc $bad]
        set app [tacky webxdc send_app -acc $acc -jid juliet@capulet.lit -path $path]
        tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id $app
        set out [list [tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id $app -name index.html] \
            [wx_code { tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id $app -name js/app.js }] \
            [wx_code { tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id $app -name js/app.js -data $bad }]]
        file delete $path
        lmap x $out { if {[llength $x] == 2} { list [lrange [lindex $x 0] 0 1] [lindex $x 1] } else { set x } }
    } -result {<html>ok</html> {{WEBXDC BAD_APP} { not an app}} {{WEBXDC BAD_APP} { not an app}}}

# A widget of instance $app at $url from $nick (occupant id $occ) in room@muc.example.com.
proc wx_room_widget {nick occ app url id} {
    $::_client conn feed [j message -type groupchat -id $id -from room@muc.example.com/$nick {
        j body -body $url
        j thread -body $app
        j x -ns jabber:x:oob { j url -body $url }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j stanza-id -ns urn:xmpp:sid:0 -id s-$id -by room@muc.example.com
    }]
    update
}

test webxdc-in-a-room-an-instance-is-its-origins-app-alone \
    {in a room the app of an instance is the widget of the member who started it: a later .xdc by another member naming the same thread is never served for it, not after the first one is retracted or gone from the store either (the origin is pinned when first asked), and an instance first seen from that other member is that member's} \
    {*}$wx_common -body {
        wx_join_room
        $::_client conn feed [j presence -from room@muc.example.com/carol {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-carol
            j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
        }]
        set room room@muc.example.com?join
        wx_room_widget bob occ-bob app-r https://up.example/bob/chess.xdc w1
        wx_room_widget carol occ-carol app-r https://up.example/carol/evil.xdc w2
        set out [list [lindex [$::_client webxdc AppSource $room app-r] 0]]
        [$::_client webxdc Db] eval {UPDATE chat_message SET retracted = 1
            WHERE chat_jid = $room AND thread = 'app-r' AND body LIKE '%/bob/%'}
        lappend out [wx_code { $::_client webxdc AppSource $room app-r }]
        [$::_client webxdc Db] eval {DELETE FROM chat_message
            WHERE chat_jid = $room AND thread = 'app-r' AND body LIKE '%/bob/%'}
        lappend out [wx_code { $::_client webxdc AppSource $room app-r }] \
            [wx_code { tacky webxdc describe -acc $acc -jid room@muc.example.com -app_id app-r }]
        wx_room_widget carol occ-carol app-c https://up.example/carol/own.xdc w3
        wx_room_widget bob occ-bob app-c https://up.example/bob/late.xdc w4
        lappend out [lindex [$::_client webxdc AppSource $room app-c] 0]
    } -result {https://up.example/bob/chess.xdc {{WEBXDC NO_APP} { no app}} {{WEBXDC NO_APP} { no app}} {{WEBXDC NO_APP} { no app}} https://up.example/carol/own.xdc}

# As wx_room_widget, stamped $stamp by the room (a delayed copy, as the
# archive pages one in).
proc wx_room_widget_at {nick occ app url id stamp} {
    $::_client conn feed [j message -type groupchat -id $id -from room@muc.example.com/$nick {
        j body -body $url
        j thread -body $app
        j x -ns jabber:x:oob { j url -body $url }
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j stanza-id -ns urn:xmpp:sid:0 -id s-$id -by room@muc.example.com
        j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp $stamp
    }]
    update
}

test webxdc-an-instance-origin-follows-the-rows-stamps-not-their-arrival {the instance's origin is the sender of its oldest widget by the rows' own stamps whatever order they arrive in: carol's later reuse of bob's thread seen first, then bob's older original paged in, gives bob as when bob's came first; the move drops the archive cached for carol's and tells the widget rows again as message <Edited>} \
    {*}$wx_common -body {
        wx_join_room
        $::_client conn feed [j presence -from room@muc.example.com/carol {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-carol
            j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
        }]
        set room room@muc.example.com?join
        # bob's first.
        wx_room_widget_at bob occ-bob app-a https://up.example/bob/a.xdc a1 2026-12-01T10:00:00Z
        wx_room_widget_at carol occ-carol app-a https://up.example/carol/a.xdc a2 2026-12-01T11:00:00Z
        set first [lindex [$::_client webxdc AppSource $room app-a] 0]
        # carol's first, bob's older one after.
        wx_room_widget_at carol occ-carol app-b https://up.example/carol/b.xdc b2 2026-12-01T11:00:00Z
        set before [lindex [$::_client webxdc AppSource $room app-b] 0]
        dict set [$::_client.webxdc info vars Archives] [list [$::_client account_id] $room app-b] {cached 1}
        set ::wx_edits {}
        tacky listen -tag wx3 message <Edited> {apply {{ev} { lappend ::wx_edits [dict get $ev -jid] }}}
        wx_room_widget_at bob occ-bob app-b https://up.example/bob/b.xdc b1 2026-12-01T10:00:00Z
        set after [lindex [$::_client webxdc AppSource $room app-b] 0]
        list $first $before $after \
            [dict exists [set [$::_client.webxdc info vars Archives]] [list [$::_client account_id] $room app-b]] \
            [expr {[llength $::wx_edits] >= 2}]
    } -result {https://up.example/bob/a.xdc https://up.example/carol/b.xdc https://up.example/bob/b.xdc 0 1}

test webxdc-an-instance-pinned-to-us-is-not-taken-over {an app we sent to the room pins its instance to us; a member's older widget of the same thread paged in afterwards takes nothing over: we mint the ids of the instances we start (libtacky#85)} \
    {*}$wx_common -body {
        wx_join_room
        set room room@muc.example.com?join
        set path [wx_put own.xdc $wx_chess]
        set app [tacky webxdc send_app -acc $acc -jid room@muc.example.com -path $path]
        set before [lindex [$::_client webxdc AppSource $room $app] 1]
        wx_room_widget_at bob occ-bob $app https://up.example/bob/old.xdc o1 2020-01-01T10:00:00Z
        set after [lindex [$::_client webxdc AppSource $room $app] 1]
        file delete $path
        list [expr {$before eq $path}] [expr {$after eq $path}] \
            [lindex [split [[$::_client store] module_get_text [$::_client account_id] webxdc "origin:$room\n$app"] \t] 0]
    } -result {1 1 user@test.example.com}

# A message of juliet's in the 1:1 chat offering $url as XEP-0447 files of
# the media types $mimes, under thread $app.
proc wx_sfs_from_juliet {app url mimes} {
    $::_client conn feed [j message -type chat -id s-$app -from juliet@capulet.lit/phone -to user@test.example.com/res {
        j thread -body $app
        foreach mime $mimes {
            j file-sharing -ns urn:xmpp:sfs:0 {
                j file -ns urn:xmpp:file:metadata:0 {
                    j media-type -body $mime
                    j name -body [expr {$mime eq "application/webxdc+zip" ? "chess.xdc" : "chess.png"}]
                    j size -body 4096
                }
                j sources { j url-data -ns http://jabber.org/protocol/url-data -target $url }
            }
        }
    }]
    update
}

test webxdc-a-file-offered-as-a-picture-and-an-app-is-no-app {a row offering one url both as image/png and as application/webxdc+zip has no app (a host fetches the picture by itself, which would put the app on disk unasked); the same url offered as the app alone is the instance's (libtacky#85)} \
    {*}$wx_common -body {
        wx_sfs_from_juliet app-two https://up.example/juliet/two.bin {image/png application/webxdc+zip}
        wx_sfs_from_juliet app-one https://up.example/juliet/one.bin {application/webxdc+zip}
        list [wx_code { $::_client webxdc AppSource juliet@capulet.lit app-two }] \
            [lindex [$::_client webxdc AppSource juliet@capulet.lit app-one] 0]
    } -result {{{WEBXDC NO_APP} { no app}} https://up.example/juliet/one.bin}

test webxdc-only-the-origins-first-widget-is-served {a later .xdc of the origin's own naming the instance's thread is not its app: with the first one there the first is served, with it retracted none is (libtacky#85)} \
    {*}$wx_common -body {
        wx_widget_from_juliet app-f https://up.example/juliet/first.xdc
        $::_client conn feed [j message -type chat -id w-app-f2 -from juliet@capulet.lit/phone -to user@test.example.com/res {
            j body -body https://up.example/juliet/second.xdc
            j thread -body app-f
            j x -ns jabber:x:oob { j url -body https://up.example/juliet/second.xdc }
        }]
        update
        set out [list [lindex [$::_client webxdc AppSource juliet@capulet.lit app-f] 0]]
        set second [[$::_client webxdc Db] onecolumn {SELECT timestamp FROM chat_message
            WHERE chat_jid = 'juliet@capulet.lit' AND thread = 'app-f' AND body LIKE '%second%'}]
        set ::wx_edits {}
        tacky listen -tag wxf message <Edited> {apply {{ev} { lappend ::wx_edits [dict get $ev -message timestamp] }}}
        $::_client conn feed [j message -type chat -id r-app-f -from juliet@capulet.lit/phone -to user@test.example.com/res {
            j retract -ns urn:xmpp:message-retract:1 -id w-app-f
        }]
        update
        lappend out [wx_code { $::_client webxdc AppSource juliet@capulet.lit app-f }] \
            [expr {$second in $::wx_edits}]
    } -result {https://up.example/juliet/first.xdc {{WEBXDC NO_APP} { no app}} 1}

test webxdc-a-retracted-message-of-the-thread-is-no-widget {a .xdc sent in a conversation thread whose earlier messages were retracted is that thread's instance: juliet's retracted text in thread T, then her .xdc in T, is served; so is it after a retracted text of our own in T (RV M1 on libtacky#85)} \
    {*}$wx_common -body {
        $::_client conn feed [j message -type chat -id t-1 -from juliet@capulet.lit/phone -to user@test.example.com/res {
            j body -body "first words"
            j thread -body thread-t
            j origin-id -ns urn:xmpp:sid:0 -id t-1
        }]
        update
        $::_client conn feed [j message -type chat -id r-t-1 -from juliet@capulet.lit/phone -to user@test.example.com/res {
            j retract -ns urn:xmpp:message-retract:1 -id t-1
        }]
        update
        tacky message send -acc $acc -chat juliet@capulet.lit -body "my words" -thread thread-t
        update
        set mine [[$::_client webxdc Db] onecolumn {SELECT id FROM chat_message
            WHERE chat_jid = 'juliet@capulet.lit' AND body = 'my words'}]
        tacky message retract -acc $acc -chat juliet@capulet.lit -id $mine
        update
        $::_client conn feed [j message -type chat -id t-2 -from juliet@capulet.lit/phone -to user@test.example.com/res {
            j body -body https://up.example/juliet/threaded.xdc
            j thread -body thread-t
            j x -ns jabber:x:oob { j url -body https://up.example/juliet/threaded.xdc }
        }]
        update
        list [[$::_client webxdc Db] onecolumn {SELECT count(*) FROM chat_message
                WHERE chat_jid = 'juliet@capulet.lit' AND thread = 'thread-t' AND retracted = 1}] \
            [lindex [$::_client webxdc AppSource juliet@capulet.lit thread-t] 0]
    } -result {2 https://up.example/juliet/threaded.xdc}

test webxdc-a-stale-clear-pin-is-dropped-without-its-row {a pin taken from a clear row (its third field 0) in a chat that now takes no clear widget is dropped even when that row is gone, and the sealed app is served (RV L1 on libtacky#85)} -constraints {otrBuilt} \
    {*}$wx_common -body {
        set otrChat juliet@capulet.lit/phone
        dict set [$::_client.otr info vars Chats] $otrChat {}
        $::_client conn feed [j message -type chat -id w-p -from juliet@capulet.lit/phone -to user@test.example.com/res {
            j body -body https://up.example/juliet/sealed.xdc
            j thread -body app-p
            j x -ns jabber:x:oob { j url -body https://up.example/juliet/sealed.xdc }
        }]
        update
        set db [$::_client webxdc Db]
        $db eval {CREATE TEMP TABLE wxc AS SELECT * FROM chat_message
            WHERE chat_jid = 'juliet@capulet.lit' AND thread = 'app-p'}
        $db eval {UPDATE wxc SET chat_jid = $otrChat, encryption = 'otr', server_id = '',
            id = CASE WHEN id = '' THEN '' ELSE id || 'otr' END,
            origin_id = origin_id || 'otr', wire_id = wire_id || 'otr'}
        $db eval {INSERT INTO chat_message SELECT * FROM wxc}
        $db eval {DROP TABLE wxc}
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text [$::_client account_id] \
            webxdc "origin:$otrChat\napp-p" "someone@else.example\t1000\t0"]]
        list [lindex [$::_client webxdc AppSource $otrChat app-p] 0] \
            [lindex [split [[$::_client store] module_get_text [$::_client account_id] webxdc "origin:$otrChat\napp-p"] \t] 2]
    } -result {https://up.example/juliet/sealed.xdc 1}

test webxdc-file-takes-the-app-describe-found {file serves from the archive describe read without asking for the instance's app again; a retraction of the widget drops that archive, and file then says `not loaded` (RV L3 on libtacky#85)} \
    {*}$wx_common -body {
        set path [wx_put chess.xdc $wx_chess]
        set app [tacky webxdc send_app -acc $acc -jid juliet@capulet.lit -path $path]
        tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id $app
        set ::wx_asked 0
        trace add execution [list $::_client.webxdc] enter {apply {{cmd op} {
            if {[lindex $cmd 1] eq "AppSource"} { incr ::wx_asked }
        }}}
        set out [list [tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id $app -name index.html] \
            [tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id $app -name js/app.js]]
        foreach t [trace info execution [list $::_client.webxdc]] { trace remove execution [list $::_client.webxdc] {*}$t }
        lappend out $::wx_asked
        $::_client webxdc TellWidgets juliet@capulet.lit $app
        lappend out [wx_code { tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id $app -name index.html }]
        file delete $path
        set out
    } -result {<html>chess</html> {let board = 1;} 0 {{WEBXDC NOT_LOADED} { not loaded}}}

test webxdc-a-moved-widget-stays-the-pinned-one {our widget pinned at its own stamp moves to the server's (relocate, as a confirmed send does); served from there, the pin follows it, so once it is retracted a later .xdc of ours in the thread is not served (RV round 2 on libtacky#85)} \
    {*}$wx_common -body {
        set chat juliet@capulet.lit
        $::_client message send_file -chat $chat -url https://up.example/me/first.xdc -name first.xdc \
            -size 4096 -mime application/webxdc+zip -thread app-mv
        update
        set first [lindex [$::_client webxdc AppSource $chat app-mv] 0]
        set db [$::_client webxdc Db]
        set ts [$db onecolumn {SELECT timestamp FROM chat_message WHERE chat_jid = $chat AND thread = 'app-mv'}]
        set moved [$::_client message messagestore relocate $chat $ts [expr {$ts + 5000000}]]
        set again [lindex [$::_client webxdc AppSource $chat app-mv] 0]
        $::_client message messagestore applyRetractAt $chat $moved
        $::_client message send_file -chat $chat -url https://up.example/me/second.xdc -name second.xdc \
            -size 4096 -mime application/webxdc+zip -thread app-mv
        update
        list $first $again [expr {$moved != $ts}] \
            [lindex [split [[$::_client store] module_get_text [$::_client account_id] webxdc "origin:$chat\napp-mv"] \t] 1] \
            [wx_code { $::_client webxdc AppSource $chat app-mv }]
    } -match glob -result [list https://up.example/me/first.xdc https://up.example/me/first.xdc 1 * {{WEBXDC NO_APP} { no app}}]

test webxdc-file-drops-what-describe-read-when-the-chat-is-encrypted {an app described while the chat took clear widgets is dropped by file once the chat takes none (its OMEMO turned on): file says `not loaded`, and describe again finds no app in the clear widget (RV round 2 on libtacky#85)} \
    {*}$wx_common -body {
        wx_widget_from_juliet app-o https://up.example/juliet/clear.xdc
        set d [tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id app-o -data $wx_chess]
        set out [list [$::_client webxdc ClearAccepted juliet@capulet.lit] [dict get $d name] \
            [tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id app-o -name index.html]]
        $::_client omemo set_enabled -jid juliet@capulet.lit -value 1
        lappend out [$::_client webxdc ClearAccepted juliet@capulet.lit] \
            [wx_code { tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id app-o -name index.html }] \
            [wx_code { tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id app-o -data $wx_chess }]
    } -result [list 1 "Chess ♔" <html>chess</html> 0 {{WEBXDC NOT_LOADED} { not loaded}} {{WEBXDC NO_APP} { no app}}]

test webxdc-a-secret-chat-takes-no-clear-app \
    {an OTR secret chat, an MTProto one and an encrypted Matrix chat, which take no clear update, take no clear widget either: an older clear .xdc under the thread is passed over for the sealed one; a plain chat serves the older clear one (libtacky#85)} -constraints {otrBuilt mtprotoBuilt olmBuilt} \
    {*}$wx_common -body {
        set otrChat juliet@capulet.lit/phone
        set mtChat juliet@capulet.lit/e2e-42
        set mxChat bob%matrix.org@mx.example
        dict set [$::_client.otr info vars Chats] $otrChat {}
        dict set [$::_client.mtproto info vars Chats] $mtChat {}
        tacky setting set -key olm_enabled -value 1
        $::_client.matrixgateway SetPin mx.example
        $::_client omemo set_enabled -jid $mxChat -value 0
        wx_widget_from_juliet app-s https://evil.example/app.xdc
        $::_client conn feed [j message -type chat -id w-app-s2 -from juliet@capulet.lit/phone -to user@test.example.com/res {
            j body -body https://up.example/juliet/chess.xdc
            j thread -body app-s
            j x -ns jabber:x:oob { j url -body https://up.example/juliet/chess.xdc }
        }]
        update
        set db [$::_client webxdc Db]
        set out {}
        foreach {chat enc} [list $otrChat otr $mtChat mtproto $mxChat matrix] {
            $db eval {CREATE TEMP TABLE wxc AS SELECT * FROM chat_message
                WHERE chat_jid = 'juliet@capulet.lit' AND thread = 'app-s'}
            $db eval {UPDATE wxc SET chat_jid = $chat, origin_id = origin_id || $enc,
                wire_id = wire_id || $enc, server_id = '', id = CASE WHEN id = '' THEN '' ELSE id || $enc END,
                encryption = CASE WHEN body LIKE '%evil%' THEN '' ELSE $enc END}
            $db eval {INSERT INTO chat_message SELECT * FROM wxc}
            $db eval {DROP TABLE wxc}
            lappend out [lindex [$::_client webxdc AppSource $chat app-s] 0]
        }
        lappend out [lindex [$::_client webxdc AppSource juliet@capulet.lit app-s] 0]
    } -result {https://up.example/juliet/chess.xdc https://up.example/juliet/chess.xdc https://up.example/juliet/chess.xdc https://evil.example/app.xdc}

test webxdc-a-widget-put-into-the-thread-late-is-looked-at {a row that joins an instance's thread after it was stored (a direct file's, by its announcement: messagestore setP2pRow -thread) is looked at as a row stored is: carol's older .xdc, threaded late, takes over the instance bob's later widget was pinned to} \
    {*}$wx_common -body {
        wx_join_room
        $::_client conn feed [j presence -from room@muc.example.com/carol {
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-carol
            j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation member }
        }]
        set room room@muc.example.com?join
        $::_client conn feed [j message -type groupchat -id l1 -from room@muc.example.com/carol {
            j body -body https://up.example/carol/old.xdc
            j x -ns jabber:x:oob { j url -body https://up.example/carol/old.xdc }
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-carol
            j stanza-id -ns urn:xmpp:sid:0 -id s-l1 -by room@muc.example.com
            j delay -ns urn:xmpp:delay -from room@muc.example.com -stamp 2026-12-01T09:00:00Z
        }]
        update
        wx_room_widget_at bob occ-bob app-l https://up.example/bob/late.xdc l2 2026-12-01T10:00:00Z
        set before [lindex [$::_client webxdc AppSource $room app-l] 0]
        set ts [[$::_client webxdc Db] onecolumn {SELECT timestamp FROM chat_message
            WHERE chat_jid = $room AND body LIKE '%carol/old%'}]
        set ::wx_edits {}
        tacky listen -tag wxl message <Edited> {apply {{ev} { lappend ::wx_edits [dict get $ev -jid] }}}
        $::_client message messagestore setP2pRow $room $ts -thread app-l
        update
        set told [llength $::wx_edits]
        set pin [lindex [split [[$::_client store] module_get_text [$::_client account_id] webxdc "origin:$room\napp-l"] \t] 0]
        list $before [expr {$told >= 1}] $pin [lindex [$::_client webxdc AppSource $room app-l] 0]
    } -result {https://up.example/bob/late.xdc 1 occ-carol https://up.example/carol/old.xdc}

test webxdc-describe-for-one-message-answers-only-its-widget {describe and file naming the message whose card asks (-id) answer only for the widget the instance serves: juliet's first .xdc of the thread is described with the host's bytes, her later one in the same thread is `no app`, by describe and by file} \
    {*}$wx_common -body {
        wx_widget_from_juliet app-i https://up.example/juliet/first.xdc
        $::_client conn feed [j message -type chat -id w-app-i2 -from juliet@capulet.lit/phone -to user@test.example.com/res {
            j body -body https://up.example/juliet/second.xdc
            j thread -body app-i
            j x -ns jabber:x:oob { j url -body https://up.example/juliet/second.xdc }
        }]
        update
        set db [$::_client webxdc Db]
        set first [$db onecolumn {SELECT id FROM chat_message WHERE thread = 'app-i' AND body LIKE '%first%'}]
        set second [$db onecolumn {SELECT id FROM chat_message WHERE thread = 'app-i' AND body LIKE '%second%'}]
        set d [tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id app-i -id $first -data $wx_chess]
        list [expr {$first ne "" && $second ne ""}] [dict get $d name] \
            [tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id app-i -id $first -name index.html] \
            [wx_code { tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id app-i -id $second -data $wx_chess }] \
            [wx_code { tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id app-i -id $second -name index.html -data $wx_chess }]
    } -result [list 1 "Chess ♔" <html>chess</html> {{WEBXDC NO_APP} { no app}} {{WEBXDC NO_APP} { no app}}]

test webxdc-a-received-app-not-downloaded-says-so \
    {describe of a peer's app whose file is not on this device is `not downloaded` (the host offers Download); an instance the chat has no app of is `no app`} \
    {*}$wx_common -body {
        wx_widget_from_juliet app-1 https://download.montague.lit/4a771ac1/chess.xdc
        list [wx_code { tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id app-1 }] \
            [wx_code { tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id app-2 }]
    } -result {{{WEBXDC NOT_DOWNLOADED} { not downloaded}} {{WEBXDC NO_APP} { no app}}}

test webxdc-an-app-kept-encrypted-at-rest-is-read-in-memory \
    {a peer's .xdc downloaded and kept as its OMEMO ciphertext (decrypt on the fly) is described and its files read, decrypted in memory, nothing plain written beside it} -constraints omemoBuilt \
    {*}$wx_common -body {
        set url https://download.montague.lit/4a771ac1/chess.xdc
        wx_widget_from_juliet app-1 $url
        set enc [::tacky::omemo::media_encrypt $wx_chess]
        set hash [$::_client file UrlHash $url]
        set full [$::_client file AttachPath $url $hash]
        file mkdir [file dirname $full]
        set fh [open $full wb]; puts -nonewline $fh [dict get $enc ct]; close $fh
        $::_client file StoreAttachKey $hash [dict get $enc iv] [dict get $enc key]
        set d [tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id app-1]
        list [dict get $d name] [expr {[dict get $d size] == [string length $wx_chess]}] \
            [tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id app-1 -name index.html] \
            [llength [glob -nocomplain -directory [file dirname $full] *]]
    } -result [list "Chess \u2654" 1 <html>chess</html> 1]

test webxdc-an-archive-that-is-no-app-is-refused \
    {describe of an archive with no index.html, one with a name climbing out, or bytes that are no zip, is `not an app` with the reason; one over the archive bound is `too large`, refused unread} \
    {*}$wx_common -body {
        wx_widget_from_juliet app-1 https://download.montague.lit/x/a.xdc
        set out {}
        foreach bytes [list [wx_xdc {main.html x}] [wx_xdc {index.html x ../up.js y}] "PK not a zip"] {
            lappend out [lindex [wx_code { tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id app-1 -data $bytes }] 0]
        }
        set ::tacky::core::zip::MAX_ARCHIVE 100
        try {
            lappend out [wx_code { tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id app-1 -data $wx_chess }]
        } finally {
            set ::tacky::core::zip::MAX_ARCHIVE 33554432
        }
    } -result {{WEBXDC BAD_APP NO_INDEX} {WEBXDC BAD_APP NAME} {WEBXDC BAD_APP CORRUPT} {{WEBXDC TOO_LARGE} { too large}}}

test webxdc-describe-with-the-hosts-bytes-primes-file \
    {a host keeping the bytes itself (the browser build) describes a peer's app with -data, its file module having nothing, and file then answers from those bytes without them} \
    {*}$wx_common -body {
        wx_widget_from_juliet app-1 https://download.montague.lit/4a771ac1/chess.xdc
        set d [tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id app-1 -data $wx_chess]
        list [dict get $d name] [dict get $d self_addr] \
            [tacky webxdc file -acc $acc -jid juliet@capulet.lit -app_id app-1 -name js/app.js]
    } -result [list "Chess \u2654" xmpp:user@test.example.com {let board = 1;}]

test webxdc-inspect-reads-an-app-in-no-chat \
    {inspect reads a .xdc from bytes or a path with no chat: name, icon and files; with no manifest name the path's file name stands without .xdc, with bytes none; no index.html is `not an app`} \
    {*}$wx_common -body {
        set plain [wx_xdc [list index.html hi icon.webp webp]]
        set path [wx_put "Sudoku.xdc" $plain]
        set a [tacky webxdc inspect -acc $acc -data $wx_chess]
        set b [tacky webxdc inspect -acc $acc -path $path]
        set c [tacky webxdc inspect -acc $acc -data $plain]
        file delete $path
        list [dict get $a name] [dict get $a icon_mime] [llength [dict get $a files]] \
            [dict get $b name] [dict get $b icon] [dict get $b icon_mime] [dict get $c name] \
            [lindex [wx_code { tacky webxdc inspect -acc $acc -data [wx_xdc {a.html x}] }] 0]
    } -result [list "Chess \u2654" image/png 4 wx-[pid]-Sudoku webp image/webp {} {WEBXDC BAD_APP NO_INDEX}]

test webxdc-the-manifest-reader-takes-two-keys-and-nothing-else \
    {manifest reads name and source_code_url as basic (escapes decoded) or literal strings at the top level only; a bad escape drops the key; clean_name drops control and direction characters, runs white space together and bounds the length} \
    -body {
        list [webxdc::manifest "# c\nname = \"A \\\"q\\\" \\u00e9\"\nsource_code_url='https://x/\\n'\n\[t\]\nname = \"no\""] \
            [webxdc::manifest "name = \"bad \\x\"\nversion = \"1\""] \
            [webxdc::clean_name "  Evil\u202e\u0007   app\n "] \
            [string length [webxdc::clean_name [string repeat x 200]]]
    } -result [list [list name "A \"q\" \u00e9" source_code_url {https://x/\n}] {} {Evil app} 64]

test webxdc-in-a-room-self-is-our-occupant-id-and-nick \
    {describe of an app in a room gives our occupant id as selfAddr and our nick as selfName} \
    {*}$wx_common -body {
        wx_join_room
        $::_client conn feed [j message -type groupchat -id gw -from room@muc.example.com/bob {
            j body -body https://download.montague.lit/r/chess.xdc
            j thread -body app-r
            j x -ns jabber:x:oob { j url -body https://download.montague.lit/r/chess.xdc }
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
            j stanza-id -ns urn:xmpp:sid:0 -id s9 -by room@muc.example.com
        }]
        update
        set d [tacky webxdc describe -acc $acc -jid room@muc.example.com -app_id app-r -data $wx_chess]
        list [dict get $d self_addr] [dict get $d self_name]
    } -result {occ-me me}

# Issue #140: whoever knows only our nick in a room sends an app in its
# private chat; the app was given our real JID and our roster nick.
proc wx_pm_widget {id} {
    $::_client conn feed [j message -type chat -id $id -from room@muc.example.com/bob -to user@test.example.com/res {
        j body -body https://download.montague.lit/r/chess.xdc
        j thread -body app-pm
        j x -ns jabber:x:oob { j url -body https://download.montague.lit/r/chess.xdc }
        j x -ns http://jabber.org/protocol/muc#user
        j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
    }]
    update
}

test webxdc-in-a-rooms-private-chat-self-is-our-address-in-the-room \
    {describe of an app in a room's private chat gives our occupant id and our nick there, an opaque id where the room gives none, the same once left with no nick known, then with no name: never our JID or a part of it, nor the nick} \
    {*}$wx_common -body {
        wx_join_room
        wx_pm_widget pm1
        set self {{} {
            set d [tacky webxdc describe -acc $::acc -jid room@muc.example.com/bob -app_id app-pm -data $::wx_chess]
            list [dict get $d self_addr] [dict get $d self_name]
        }}
        set out [list [apply $self]]
        mock_rename ::tacky_message MyOccupantIdFor MyOccupantIdFor.real
        mock_proc ::tacky_message MyOccupantIdFor {room} { return "" }
        try {
            lappend out [apply $self]
            $::_client muc leave -jid room@muc.example.com
            $::_client conn feed [j presence -type unavailable -from room@muc.example.com/me {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role none -affiliation member
                    j status -code 110
                }
            }]
            lappend out [apply $self]
        } finally {
            mock_rename ::tacky_message MyOccupantIdFor {}
            mock_rename ::tacky_message MyOccupantIdFor.real MyOccupantIdFor
        }
        lassign $out occ in left
        list $occ [regexp {^[0-9a-f]{32}$} [lindex $in 0]] [lindex $in 1] \
            [expr {[lindex $in 0] eq [lindex $left 0]}] [lindex $left 1]
    } -result {{occ-me me} 1 me 1 {}}

# XEP-0491: without XEP-0421 selfAddr is neither the nick nor a JID.
test webxdc-in-a-room-without-occupant-ids-self-is-one-id-on-every-device \
    {our id in a room that gives none: the same under another nick, after a restart and on another device that has the account's store, another in another room, and another for another account} \
    {*}[tacky_env -mock conn -own-pep 1 -account $acc -extra-cleanup { ::drafts_h::cleanup }] -body {
        mock_rename ::tacky_message MyOccupantIdFor MyOccupantIdFor.real
        mock_rename ::tacky_message OwnAddressIn OwnAddressIn.real
        mock_proc ::tacky_message MyOccupantIdFor {room} { return "" }
        mock_proc ::tacky_message OwnAddressIn {chat} { return [regsub {\?join$} $chat {}]/$::wx_nick }
        set wx [$::_client.webxdc info vars RoomSeed]
        try {
            set T [$::_client sync tier open]
            set self {{room nick} {
                set ::wx_nick $nick
                $::_client webxdc Self $room?join
            }}
            # No store yet: the session's own, kept for the store.
            lassign [apply $self a@muc.example.com me] first name
            ::drafts_h::up $::_client $::acc laptop
            ::drafts_h::settle $::acc
            set again [apply $self a@muc.example.com other]
            set kept [expr {[$T own_get webxdc-self] ne ""}]
            # A restart, or another device: the store alone.
            set $wx ""
            set restarted [lindex [apply $self a@muc.example.com me] 0]
            set elsewhere [lindex [apply $self b@muc.example.com me] 0]
            # Another account's secret.
            $T own_set webxdc-self "{\"seed\":\"[binary encode base64 [string repeat x 32]]\"}"
            set stranger [lindex [apply $self a@muc.example.com me] 0]
            list $name [lindex $again 1] $kept [expr {$first eq [lindex $again 0]}] \
                [expr {$first eq $restarted}] [expr {$first ne $elsewhere}] [expr {$first ne $stranger}]
        } finally {
            mock_rename ::tacky_message MyOccupantIdFor {}
            mock_rename ::tacky_message MyOccupantIdFor.real MyOccupantIdFor
            mock_rename ::tacky_message OwnAddressIn {}
            mock_rename ::tacky_message OwnAddressIn.real OwnAddressIn
        }
    } -result {me other 1 1 1 1 1}

test webxdc-in-a-secret-chat-self-is-ours \
    {in an OTR and an MTProto secret chat, keyed by a JID with a resource as a room's private chat is, an app is given our own bare JID and name, never the contact's} -constraints {otrBuilt mtprotoBuilt} \
    {*}$wx_common -body {
        dict set [$::_client.otr info vars Chats] juliet@capulet.lit/phone {}
        dict set [$::_client.mtproto info vars Chats] juliet@capulet.lit/e2e-42 {}
        lmap chat {juliet@capulet.lit/phone juliet@capulet.lit/e2e-42} { $::_client webxdc Self $chat }
    } -result {{xmpp:user@test.example.com user} {xmpp:user@test.example.com user}}

test webxdc-the-wire-answers-describe-typed \
    {describe as tacky::core::wire serialises it: the icon in base64, sizes and the serial numbers, files a list of objects} \
    {*}$wx_common -body {
        wx_widget_from_juliet app-1 https://download.montague.lit/4a771ac1/chess.xdc
        set d [tacky webxdc describe -acc $acc -jid juliet@capulet.lit -app_id app-1 -data $wx_chess]
        set j [::tacky::core::wire::jsonify convert webxdc/describe $d string]
        list [string match "*\"icon\":\"[binary encode base64 $wx_icon]\"*" $j] \
            [expr {[string first {"files":[{"name":"index.html","size":18}} $j] >= 0}] \
            [string match {*"max_serial":0*} $j] [string match "*\"size\":[string length $wx_chess]*" $j]
    } -result {1 1 1 1}

# -- info, href and notify (since 1.5) ---------------------------------------

proc wx_infos {chat} {
    lmap m [wx_rows $chat] {
        if {[dict getdef $m content type ""] ne "webxdc_info"} continue
        list [dict get $m content app_id] [dict get $m content body] [dict get $m content href] [dict get $m from_jid]
    }
}
proc wx_notes {} {
    set ::wx_notes {}
    tacky listen -tag wx3 notify <Notify> {apply {{ev} { lappend ::wx_notes $ev }}}
    tacky setting set -key notify_delay_ms -value 0
}
proc wx_said {} {
    lmap ev $::wx_notes {
        list [dict get $ev -jid] [dict get $ev -nick] [dict get $ev -body] [dict get $ev -mention] [dict getdef $ev -app_id none] [dict get $ev -id]
    }
}
# An update's children: the <x/> with a payload, a notify and an href, and an info.
proc wx_full {notify {href ""} {info ""}} {
    set x [j x -ns $::NS_WX {
        j json -ns urn:xmpp:json:0 -body "{}"
        if {$notify ne ""} { j notify -ns $::NS_WX -body $notify }
        if {$href ne ""} { j href -ns https://ns.another.im/webxdc/0 -body $href }
    }]
    list $x {*}[if {$info ne ""} {list [j body -body $info]}]
}

test webxdc-an-updates-info-is-a-row-of-the-history \
    {an update's info is one webxdc_info row with the app and the href, nobody's, not unread, not the chat's preview; a repeat adds none, an update with no info none; and the row's update has the href} \
    {*}$wx_common -body {
        wx_notes
        $::_client conn feed [j message -type chat -id m1 -from juliet@capulet.lit/phone { j body -body "a word" }]
        update
        wx_widget_from_juliet $APP https://up.example.com/a.xdc
        set ::wx_notes {}
        set unread [$::_client message messagestore unreadCount juliet@capulet.lit]
        wx_from_juliet u1 chat [wx_full "" index.html#e7 "Juliet added\n an event."]
        wx_from_juliet u1 chat [wx_full "" index.html#e7 "Juliet added\n an event."]
        wx_from_juliet u2 chat [wx_full ""]
        set e [lindex [tacky chatlist get -acc $::acc] 0]
        list [wx_infos juliet@capulet.lit] [llength [wx_rows juliet@capulet.lit]] \
            [expr {[$::_client message messagestore unreadCount juliet@capulet.lit] == $unread}] \
            [string match "*a.xdc*" $e] [string match "*an event*" $e] [llength $::wx_notes] \
            [lmap u [tacky webxdc updates -acc $::acc -jid juliet@capulet.lit -app_id $::APP] { dict get $u href }]
    } -result [list [list [list $APP {Juliet added an event.} index.html#e7 {}]] 3 1 1 0 0 {index.html#e7 {}}]

# Who the info rows of CHAT are from: {body own jid nick occupant_id} each.
proc wx_whose {chat} {
    lmap m [wx_rows $chat] {
        if {[dict getdef $m content type ""] ne "webxdc_info"} continue
        list [dict get $m content body] {*}[lmap k {own jid nick occupant_id} { dict getdef $m content $k missing }]
    }
}
# An update of the app with an info, from NICK of the room.
proc wx_room_info {nick occ id info {app ""}} {
    $::_client conn feed [j message -type groupchat -id $id -from room@muc.example.com/$nick {
        j thread -body [expr {$app eq "" ? $::APP : $app}]
        j x -ns $::NS_WX
        j body -body $info
        j occupant-id -ns urn:xmpp:occupant-id:0 -id $occ
        j stanza-id -ns urn:xmpp:sid:0 -id s-$id -by room@muc.example.com
    }]
    update
}

test webxdc-an-infos-row-says-whose-words-it-has \
    {the info of an update is nobody's words no more: its row names the contact by the bare JID in a 1:1 and ourselves by ours, a room's member and us there by nick and occupant id} \
    {*}$wx_common -body {
        wx_widget_from_juliet $APP https://up.example.com/a.xdc
        wx_from_juliet u1 chat [wx_full "" "" "Juliet added one."]
        tacky webxdc send_update -acc $acc -jid juliet@capulet.lit -app_id $APP -info "Romeo added one."
        wx_join_room
        wx_room_widget bob occ-bob $APP https://up.example.com/b.xdc w1
        wx_room_info bob occ-bob g1 "Admin made bob an owner"
        wx_room_info me occ-me g2 "We too."
        tacky webxdc send_update -acc $acc -jid room@muc.example.com?join -app_id $APP -info "And here."
        list [wx_whose juliet@capulet.lit] [wx_whose room@muc.example.com?join]
    } -result {{{{Juliet added one.} 0 juliet@capulet.lit {} {}} {{Romeo added one.} 1 user@test.example.com {} {}}} {{{Admin made bob an owner} 0 {} bob occ-bob} {{We too.} 1 {} me occ-me} {{And here.} 1 {} me occ-me}}}

test webxdc-our-own-info-is-a-row-too \
    {send_update writes the href and the notify inside <x/>, files our info as a row once, its carbon adding none, and alerts nobody here} \
    {*}$wx_common -body {
        wx_widget_from_juliet $APP https://up.example.com/a.xdc
        $::_client conn clear
        wx_notes
        set id [tacky webxdc send_update -acc $acc -jid juliet@capulet.lit -app_id $APP -payload {{}} \
            -info "Romeo added one." -href "#e8" -notify {{"*":"look"}}]
        set m [lindex [wx_written] end]
        dict set m ns jabber:client
        set m [::tacky::core::xml::parse [::tacky::core::xml::write $m]]
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id $id -from user@test.example.com/other -to juliet@capulet.lit {
                        foreach k [dict get $m children] { j #as-is $k }
                    }
                }
            }
        }]
        update
        list [xsearch $m x -ns $NS_WX href -ns https://ns.another.im/webxdc/0 -get body] \
            [xsearch $m x -ns $NS_WX notify -ns $NS_WX -get body] [wx_infos juliet@capulet.lit] $::wx_notes
    } -result [list #e8 {{"*":"look"}} [list [list $APP {Romeo added one.} #e8 {}]] {}]

test webxdc-send-update-refuses-a-bad-href-and-notify \
    {an href that leads out of the app and a notify that is no object are errors, and nothing is written or filed} \
    {*}$wx_common -body {
        set out {}
        foreach {k v} {-href https://example.org/ -href ../x -href /etc -notify hello -notify {["a"]} -notify {{"a":}}} {
            lappend out [catch {tacky webxdc send_update -acc $acc -jid juliet@capulet.lit -app_id $APP $k $v}]
        }
        list $out [llength [wx_written]] [wx_updates juliet@capulet.lit]
    } -result {{1 1 1 1 1 1} 0 {}}

test webxdc-a-notify-alerts-by-who-it-names \
    {an update's notify is a <Notify> with app_id: our own text before everybody's, no mention in a 1:1; our bare JID as Monocles takes it; nothing for one that names others, for no object, or for a repeat; one the server held is told as such a message is} \
    {*}$wx_common -body {
        wx_notes
        wx_from_juliet n1 chat [wx_full {{"*":"all","xmpp:user@test.example.com":"you"}}]
        wx_from_juliet n2 chat [wx_full {{"*":"all of you"}}]
        wx_from_juliet n3 chat [wx_full {{"user@test.example.com":"bare"}}]
        wx_from_juliet n4 chat [wx_full {{"xmpp:nurse@capulet.lit":"not you"}}]
        wx_from_juliet n5 chat [wx_full {["*"]}]
        wx_from_juliet n6 chat [wx_full {{"*":"late"}}] [list [j delay -ns urn:xmpp:delay -stamp 2026-01-01T00:00:00Z]]
        wx_from_juliet n1 chat [wx_full {{"*":"again"}}]
        list [lmap s [wx_said] { lreplace $s 1 1 }] [llength [wx_rows juliet@capulet.lit]] \
            [$::_client message messagestore unreadCount juliet@capulet.lit]
    } -result [list [list [list juliet@capulet.lit you 0 $APP n1] [list juliet@capulet.lit {all of you} 0 $APP n2] \
        [list juliet@capulet.lit bare 0 $APP n3] \
        [list juliet@capulet.lit late 0 $APP n6]] 0 0]

test webxdc-a-notify-goes-by-the-chats-mute \
    {in a muted chat, and in one looked at, an update's notify alerts nobody; in between it does} \
    {*}$wx_common -body {
        wx_notes
        tacky notify set -acc $acc -chat juliet@capulet.lit -muted 1
        wx_from_juliet n1 chat [wx_full {{"*":"all"}}]
        tacky notify set -acc $acc -chat juliet@capulet.lit -muted 0
        set muted [llength $::wx_notes]
        wx_from_juliet n2 chat [wx_full {{"*":"all"}}]
        set open [llength $::wx_notes]
        tacky chats show -acc $acc -jid juliet@capulet.lit
        wx_from_juliet n3 chat [wx_full {{"*":"all"}}]
        list $muted $open [llength $::wx_notes]
    } -result {0 1 1}

test webxdc-in-a-room-a-notify-names-us-by-occupant-id \
    {in a room, muted but for mentions by default, the notify of an occupant's update alerts when it names our occupant id, with his nick, and not when it says something to everybody} \
    {*}$wx_common -body {
        wx_notes
        wx_join_room
        foreach {id notify} {g1 {{"*":"all"}} g2 {{"occ-me":"your move","*":"all"}}} {
            $::_client conn feed [j message -type groupchat -id $id -from room@muc.example.com/bob {
                j thread -body $::APP
                j x -ns $::NS_WX { j notify -ns $::NS_WX -body $notify }
                j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
                j stanza-id -ns urn:xmpp:sid:0 -id s-$id -by room@muc.example.com
            }]
            update
        }
        lmap s [wx_said] { lrange $s 0 4 }
    } -result [list [list room@muc.example.com?join bob {your move} 1 $APP]]

test webxdc-self-in-a-room-without-occupant-ids \
    {where a room gives no occupant ids our address is the same opaque one whether the room shows everybody's JID or not (a room may change that)} \
    {*}$wx_common -body {
        set out {}
        foreach f {muc_nonanonymous muc_semianonymous} {
            wx_join_room [list http://jabber.org/protocol/muc urn:xmpp:sid:0 $f]
            lappend out [lindex [$::_client webxdc Self room@muc.example.com?join] 0]
            $::_client muc leave -jid room@muc.example.com
            $::_client conn feed [j presence -type unavailable -from room@muc.example.com/me {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role none -affiliation member
                    j status -code 110
                }
            }]
        }
        lassign $out a b
        list [regexp {^[0-9a-f]{32}$} $a] [expr {$a eq $b}]
    } -result {1 1}

# -- a notify that came while we were away (since 1.5-rc7) ------------------

# The archive's answer: each of ITEMS {id stamp children ?from? ?plain?} a
# result from juliet, or from BY, with the thread unless plain.
proc wx_archived {id at kids {from juliet@capulet.lit/phone} {plain 0}} {
    set stamp [clock format [expr {$at / 1000000}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    set type [expr {[string match room@* $from] ? "groupchat" : "chat"}]
    j result -ns urn:xmpp:mam:2 -id sid-$id {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j message -type $type -id $id -from $from -to user@test.example.com {
                if {!$plain} { j thread -body $::APP }
                foreach k $kids { j #as-is $k }
                j origin-id -ns urn:xmpp:sid:0 -id $id
                if {$type eq "groupchat"} { j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob }
            }
        }
    }
}
# A new stream whose account walk brings ITEMS (wx_archived's), all on one page.
proc wx_away {items} {
    $::_client conn clear
    $::_client conn fire_ready 0
    tacky_mam_answer [tacky_account_query] $items true
    tacky_mam_until_quiet tacky_account_query {apply {{iq} { tacky_mam_answer $iq {} true }}}
    $::_client bus publish message:<ReadPointsIn>
    update
}
# S seconds ago in microseconds, on a whole second as an archive may stamp.
proc wx_ago {s} { expr {([clock seconds] - $s) * 1000000} }
proc wx_bodies {} { lmap ev $::wx_notes { dict get $ev -body } }
proc wx_waiting {} {
    [[$::_client store] db] onecolumn {SELECT count(*) FROM webxdc_update WHERE notify != ''}
}
proc wx_floor {us} { tacky setting set -key notify_floor -value $us }

test webxdc-a-notify-missed-is-told-after-the-catchup \
    {an update that says something to us and came while we were away is one <Notify> once the archive was read, with its app_id and ids, among the chat's messages in their order, though the chat got no message; the next catch-up, bringing it again, tells nothing} \
    {*}$wx_common -body {
        wx_notes
        wx_floor [wx_ago 3600]
        wx_away [list \
            [wx_archived n1 [wx_ago 50] [wx_full {{"*":"all","xmpp:user@test.example.com":"your move"}}]]]
        set first [wx_said]
        wx_away [list \
            [wx_archived n1 [wx_ago 50] [wx_full {{"*":"all","xmpp:user@test.example.com":"your move"}}]] \
            [wx_archived n2 [wx_ago 40] [wx_full {{"*":"second"}}]] \
            [wx_archived n3 [wx_ago 40] [wx_full {{"*":"the same second"}}]] \
            [wx_archived m1 [wx_ago 30] [list [j body -body "a word"]] juliet@capulet.lit/phone 1] \
            [wx_archived n4 [wx_ago 20] [wx_full {{"*":"last"}}]] \
            [wx_archived n5 [wx_ago 10] [wx_full {{"xmpp:nurse@capulet.lit":"not you"}}]]]
        wx_away {}
        list [lreplace [lindex $first 0] 1 1] [wx_bodies] [wx_waiting]
    } -result [list [list juliet@capulet.lit {your move} 0 $APP n1] \
        {{your move} second {the same second} {a word} last} 0]

test webxdc-a-notify-missed-goes-by-the-rules-of-a-message \
    {after a catch-up nothing is told of a notify in a muted chat (nor once it is unmuted), one from before the account was set up here, one below what was read, one the host showed itself, and our own; one past ten is passed over} \
    {*}$wx_common -body {
        set out {}
        wx_notes
        wx_floor [wx_ago 3600]
        tacky notify set -acc $acc -chat juliet@capulet.lit -muted 1
        wx_away [list [wx_archived n1 [wx_ago 500] [wx_full {{"*":"muted"}}]]]
        tacky notify set -acc $acc -chat juliet@capulet.lit -muted 0
        wx_away {}
        lappend out [wx_bodies]
        wx_away [list [wx_archived n2 [wx_ago 7200] [wx_full {{"*":"old"}}]] \
            [wx_archived n3 [wx_ago 490] [wx_full {{"*":"ours"}}] user@test.example.com/other]]
        lappend out [wx_bodies]
        tacky notify told -acc $acc -chat juliet@capulet.lit -ids sid-n4
        wx_away [list [wx_archived n4 [wx_ago 480] [wx_full {{"*":"pushed"}}]]]
        lappend out [wx_bodies]
        $::_client message messagestore markOwnRead juliet@capulet.lit [wx_ago 450]
        wx_away [list [wx_archived n5 [wx_ago 460] [wx_full {{"*":"read"}}]]]
        lappend out [wx_bodies]
        set many {}
        for {set i 0} {$i < 14} {incr i} {
            lappend many [wx_archived b$i [wx_ago [expr {400 - $i}]] [wx_full "{\"*\":\"b$i\"}"]]
        }
        wx_away $many
        wx_away {}
        lappend out [wx_bodies] [wx_waiting]
    } -result {{} {} {} {} {b4 b5 b6 b7 b8 b9 b10 b11 b12 b13} 0}

test webxdc-a-notify-held-by-the-grace-waits \
    {while we are busy on another device a notify, live or caught up, is not told and stays to be: the next catch-up after it tells it once; one whose chat was shown meanwhile is seen} \
    {*}$wx_common -body {
        wx_notes
        wx_floor [wx_ago 3600]
        $::_client notify OnElsewhere
        wx_away [list [wx_archived n1 [wx_ago 50] [wx_full {{"*":"missed"}}]]]
        wx_from_juliet n2 chat [wx_full {{"*":"live"}}]
        set held [list [wx_bodies] [wx_waiting]]
        $::_client notify OnHere
        wx_away {}
        wx_away {}
        lappend held [wx_bodies]
        $::_client notify OnElsewhere
        wx_from_juliet n3 chat [wx_full {{"*":"seen"}}]
        tacky chats show -acc $acc -jid juliet@capulet.lit
        tacky chats hide -acc $acc -jid juliet@capulet.lit
        wx_away {}
        lappend held [wx_bodies] [wx_waiting]
    } -result {{} 2 {missed live} {missed live} 0}

test webxdc-a-held-stanzas-notify-is-told \
    {an update the server kept for us and sends with its <delay/> is told as it comes, as such a message is} \
    {*}$wx_common -body {
        wx_notes
        wx_floor [wx_ago 3600]
        set stamp [clock format [expr {[wx_ago 60] / 1000000}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        wx_from_juliet n1 chat [wx_full {{"*":"kept"}}] \
            [list [j delay -ns urn:xmpp:delay -stamp $stamp -from test.example.com]]
        wx_away {}
        list [wx_bodies] [wx_waiting]
    } -result {kept 0}

test webxdc-a-notify-missed-in-a-room \
    {in a room on mentions only the catch-up tells what an update said to our occupant id, with its author's nick, and not what it said to everybody} \
    {*}$wx_common -body {
        wx_notes
        wx_floor [wx_ago 3600]
        wx_away {}
        wx_join_room {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 urn:xmpp:sid:0 urn:xmpp:mam:2} 0
        tacky_mam_answer [tacky_room_query room@muc.example.com] [list \
            [wx_archived g1 [wx_ago 50] [wx_full {{"*":"all"}}] room@muc.example.com/bob] \
            [wx_archived g2 [wx_ago 40] [wx_full {{"occ-me":"your move","*":"all"}}] room@muc.example.com/bob]] true
        tacky_mam_until_quiet {tacky_room_query room@muc.example.com} {apply {{iq} { tacky_mam_answer $iq {} true }}}
        $::_client bus publish message:<ReadPointsIn>
        update
        list [lmap s [wx_said] { lrange $s 0 4 }] [wx_waiting]
    } -result [list [list [list room@muc.example.com?join bob {your move} 1 $APP]] 0]

test webxdc-a-notify-naming-us-goes-by-the-contacts-mute \
    {in a 1:1 an update that names our address alerts as a message of that contact does: nothing while he is muted, live or after a catch-up, nor in a muted private chat of a room; quietly in a quiet chat; no mention} \
    {*}$wx_common -body {
        wx_notes
        wx_floor [wx_ago 3600]
        set us {{"user@test.example.com":"ring","xmpp:user@test.example.com":"ring"}}
        tacky chats mute -acc $acc -jid juliet@capulet.lit -until never
        wx_from_juliet n1 chat [wx_full $us]
        wx_away [list [wx_archived n2 [wx_ago 50] [wx_full $us]]]
        set muted [llength $::wx_notes]
        tacky notify set -acc $acc -chat juliet@capulet.lit -muted 0 -quiet 1
        wx_away [list [wx_archived n3 [wx_ago 40] [wx_full $us]]]
        wx_from_juliet n4 chat [wx_full $us]
        wx_join_room
        tacky notify set -acc $acc -chat room@muc.example.com/bob -muted 1
        $::_client conn feed [j message -type chat -id p1 -from room@muc.example.com/bob {
            j thread -body $::APP
            j x -ns $::NS_WX { j notify -ns $::NS_WX -body {{"occ-me":"ring"}} }
            j x -ns http://jabber.org/protocol/muc#user
            j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-bob
        }]
        update
        list $muted [lmap ev $::wx_notes { list [dict get $ev -id] [dict get $ev -mention] [dict getdef $ev -quiet 0] }] [wx_waiting]
    } -result {0 {{n3 0 1} {n4 0 1}} 0}

test webxdc-an-info-of-no-app-is-no-row \
    {an update of a thread with no app in the chat adds nothing to the history, a thread of plain words neither, and stays the instance's; the app coming later, on the same page of the archive or after, brings what it said once, at its own time} \
    {*}$wx_common -body {
        wx_floor [wx_ago 3600]
        set out {}
        wx_from_juliet t1 chat [list [j body -body "just words"]]
        wx_from_juliet u1 chat [wx_full "" "" "Admin made bob an owner"]
        lappend out [wx_infos juliet@capulet.lit] [llength [wx_updates juliet@capulet.lit]]
        # The archive's newest page has the update, an older one the app.
        set app [list [j body -body https://up.example.com/a.xdc] [j x -ns jabber:x:oob { j url -body https://up.example.com/a.xdc }]]
        wx_away [list [wx_archived u2 [wx_ago 50] [wx_full "" "" "Juliet moved."]]]
        lappend out [wx_infos juliet@capulet.lit]
        wx_away [list [wx_archived w1 [wx_ago 90] $app] [wx_archived u3 [wx_ago 70] [wx_full "" "" "Juliet began."]] \
            [wx_archived u2 [wx_ago 50] [wx_full "" "" "Juliet moved."]]]
        wx_away {}
        lappend out [lmap r [wx_whose juliet@capulet.lit] { lrange $r 0 2 }]
    } -result {{} 1 {} {{{Juliet began.} 0 juliet@capulet.lit} {{Juliet moved.} 0 juliet@capulet.lit} {{Admin made bob an owner} 0 juliet@capulet.lit}}}

test webxdc-an-archives-info-is-not-told-as-new \
    {the info rows a catch-up brings are in the history and told as no message <New>, as its other lines are not, those that waited for the app neither; a live one is, and what waited for an app that comes live} \
    {*}$wx_common -body {
        wx_floor [wx_ago 3600]
        set ::wx_new {}
        tacky listen -tag wx3 message <New> {apply {{ev} { lappend ::wx_new [dict getdef $ev -message content body [dict getdef $ev -message content type ""]] }}}
        set app [list [j body -body https://up.example.com/a.xdc] [j x -ns jabber:x:oob { j url -body https://up.example.com/a.xdc }]]
        wx_away [list [wx_archived w1 [wx_ago 90] $app] [wx_archived u1 [wx_ago 70] [wx_full "" "" "One."]]]
        wx_away [list [wx_archived u2 [wx_ago 50] [wx_full "" "" "Two."]] [wx_archived m1 [wx_ago 40] [list [j body -body "a word"]] juliet@capulet.lit/phone 1]]
        set out [list [llength [wx_infos juliet@capulet.lit]] $::wx_new]
        wx_from_juliet u3 chat [wx_full "" "" "Three."]
        lappend out $::wx_new
        set ::wx_new {}
        wx_join_room
        wx_room_info bob occ-bob g1 "Early."
        lappend out $::wx_new
        wx_room_widget bob occ-bob $APP https://up.example.com/b.xdc w2
        lappend out [lsort $::wx_new]
    } -result {2 {} Three. {} {Early. media}}

# Juliet's app $app (its .xdc $name) and an info of it.
proc wx_app_with_info {app name info} {
    set was $::APP
    set ::APP $app
    wx_widget_from_juliet $app https://up.example.com/$name.xdc
    wx_from_juliet i-$app-$name chat [wx_full "" "" $info]
    set ::APP $was
}
# The ids of the app's own rows, and what the history says.
proc wx_app_ids {app} {
    lmap m [wx_rows juliet@capulet.lit] {
        if {[dict getdef $m thread ""] ne $app} continue
        dict get $m id
    }
}
proc wx_words {} {
    lsort [lmap m [wx_rows juliet@capulet.lit] {
        if {[dict getdef $m content body ""] eq ""} continue
        dict get $m content body
    }]
}

test webxdc-an-app-deleted-takes-its-infos-with-it \
    {deleting an app's message takes the info rows of that app, named by <Deleted>, and nothing else: not another app's, not a message that says the same words; while another row is the same app they stay; with the history kept and without, and where the message's time is up} \
    {*}$wx_common -body {
        set out {}
        tacky listen -tag wx3 message <Deleted> {apply {{ev} { lappend ::wx_gone [llength [dict get $ev -ids]] }}}
        foreach keep {1 0} {
            tacky setting set -key preserve_history -value $keep
            set ::wx_gone {}
            wx_app_with_info one$keep a "Of one."
            wx_app_with_info one$keep b "Of one too."
            wx_app_with_info two$keep c "Of two."
            $::_client conn feed [j message -type chat -id m$keep -from juliet@capulet.lit/phone { j body -body "webxdc_info one$keep" }]
            update
            foreach id [wx_app_ids one$keep] {
                lappend out [tacky message delete -acc $acc -chat juliet@capulet.lit -ids [list $id]] [wx_words]
            }
            lappend out $::wx_gone
            tacky message delete -acc $acc -chat juliet@capulet.lit -ids [lmap m [wx_rows juliet@capulet.lit] { dict get $m id }]
        }
        wx_app_with_info three d "Of three."
        set ts [dict get [lindex [lsort -command {apply {{a b} { expr {[dict get $a timestamp] - [dict get $b timestamp]} }}} [wx_rows juliet@capulet.lit]] 0] timestamp]
        lappend out [llength [dict getdef [$::_client message messagestore expireRow juliet@capulet.lit $ts] infos {}]] [wx_words]
    } -result {1 {{Of one too.} {Of one.} {Of two.} {webxdc_info one1}} 3 {{Of two.} {webxdc_info one1}} {1 3} 1 {{Of one too.} {Of one.} {Of two.} {webxdc_info one0}} 3 {{Of two.} {webxdc_info one0}} {1 3} 1 {}}

test webxdc-href-and-address-forms {clean_href keeps what stays in the app; jid_addr writes Android's Uri.encode with @/+ left alone; notify_text one line, bounded} -body {
    list [lmap h {index.html#about #a page.html?x=1:2 sub/p.html a%2fb
            /x //h/x http://x javascript:1 ../x a/../b %2e%2E/x a%2f..%2fb a\\b "a b" ""} { webxdc::clean_href $h }] \
        [webxdc::clean_href [string repeat a 2049]] \
        [webxdc::jid_addr user+a@example.org] [webxdc::jid_addr "d\u00fcrer@b\u00fccher.example"] [webxdc::jid_addr "room@muc.example/A B#1"] \
        [webxdc::notify_text "{\"a\":\"x\\ny\u202ez\"}" {b a}] \
        [string length [lindex [webxdc::notify_text "{\"*\":\"[string repeat w 5000]\"}" {}] 0]] \
        [webxdc::notify_text {{"*":""}} {}] [webxdc::notify_text {"x"} {x}]
} -result [list {index.html#about #a page.html?x=1:2 sub/p.html a%2fb {} {} {} {} {} {} {} {} {} {} {}} {} \
    xmpp:user+a@example.org xmpp:d%C3%BCrer@b%C3%BCcher.example xmpp:room@muc.example/A%20B%231 {{x yz} 1} 1024 {} {}]
