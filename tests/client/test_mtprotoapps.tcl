# Tests for a gateway contact's web apps (https://ns.another.im/mtproto/1,
# "Web apps", since 1.4.0; docs/protocol/mtproto-1.md;
# webapps.tcl): the <webapps/> marker on a received
# message's XEP-0439 buttons (quickresponses.tcl ParseQuick, webappmarks.tcl WebappMarks), shown
# on received rows only (messagestore's host row) and kept in step by a
# correction; mtproto webapp_open, webapp_keep, webapp_send_data and
# webapp_list, the
# stanzas they write, the answers they take and refuse, whom they ask
# (messagestore peerAppRow), their error words; and the url, a bearer
# secret, blanked in the console's and the log's rules and never logged;
# the four answered by the browser worker's client and in a build without
# MTProto, where every other mtproto method stays refused.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@test.example.com
set NS_QR urn:xmpp:tmp:quick-response
set NS_WA https://ns.another.im/mtproto/1
set BOT bot@gw.example
set WA_URL "https://shop.example/app?x=1#tgWebAppData=query_id%3DSECRETLOGIN&tgWebAppVersion=7.0"

set wa_common [tacky_env -mock conn -account $acc -capture-emit 1 -extra-setup {
    $::_client omemo set_enabled -jid bot@gw.example -value 0
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    wa_gateway gw.example 1
    set ::wa_res NONE
}]

proc wa_rows {{chat bot@gw.example}} {
    dict get [$::_client message messagestore get latest $chat] messages
}
proc wa_row {{chat bot@gw.example}} { lindex [wa_rows $chat] end }

# The account registered with gateway $dom (a roster item subscribed to),
# its mtproto/1 feature noted as $has.
proc wa_gateway {dom has} {
    $::_client roster StoreItem [j item -jid $dom -subscription both]
    $::_client mtprotoapps GatewayFeature $dom $has
}

# A keyboard with an inline action and a reply button that open apps, and
# one of each that do not.
proc wa_feed_keyboard {{id k1} {marks ""}} {
    if {$marks eq ""} {
        set marks {
            j app -action 41:c2hvcA -ref REF-SHOP
            j app -response Menu -ref REF-MENU
        }
    }
    $::_client conn feed [j message -type chat -from $::BOT -id $id {
        j origin-id -ns urn:xmpp:sid:0 -id $id
        j body -body "Order:\n\n\[Menu\] \[Help\]\n\[Open shop\] \[Ping\]"
        j response -ns $::NS_QR -value Menu
        j response -ns $::NS_QR -value Help
        j action -ns $::NS_QR -id 41:c2hvcA -label "Open shop"
        j action -ns $::NS_QR -id 41:cGluZw -label Ping
        j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 8 -end 40 }
        j webapps -ns $::NS_WA { eval $marks }
    }]
}

# The last iq written whose first child is a web app request of mtproto/1, or "".
proc wa_iq {} {
    set out ""
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w * -ns $::NS_WA -get tag] in {webapp-open webapp-keep webapp-data webapps}} {
            set out $w
        }
    }
    return $out
}
proc wa_answer {iq type {script ""} {from ""}} {
    if {$from eq ""} { set from [xsearch $iq -get @to] }
    set id [xsearch $iq -get @id]
    $::_client conn feed [uplevel 1 [list j iq -type $type -from $from \
        -to $::acc/res -id $id $script]]
}
proc wa_cbs {} {
    list -command [list apply {{r} {set ::wa_res [list ok $r]}}] \
        -onerror [list apply {{m} {set ::wa_res [list error $m]}}]
}
proc wa_open_to {jid args} {
    set ::wa_res NONE
    $::_client mtproto webapp_open -jid $jid {*}$args {*}[wa_cbs]
}
proc wa_open {args} {
    set ::wa_res NONE
    $::_client mtproto webapp_open -jid $::BOT {*}$args {*}[wa_cbs]
}
proc wa_app_answer {iq args} {
    array set a [list -url $::WA_URL -session SESS-1 -keep 45 -data false \
        -bridge telegram -same-origin false]
    array set a $args
    set attrs {}
    foreach {k v} [array get a] { if {$v ne "-"} { lappend attrs $k $v } }
    wa_answer $iq result [list j webapp -ns $::NS_WA {*}$attrs]
}
proc wa_error {cond} {
    format {j error -type cancel { j %s -ns urn:ietf:params:xml:ns:xmpp-stanzas }} $cond
}
proc wa_pick {l key val} {
    foreach e $l { if {[dict get $e $key] eq $val} { return $e } }
    return ""
}

# --- the marker -------------------------------------------------------------

test webapp-marker-marks-actions-and-responses {the <webapps/> marker of the message gives the action and the response it names app 1 and their ref; the others stay plain buttons} \
    {*}$wa_common -body {
        wa_feed_keyboard
        set m [wa_row]
        list [wa_pick [dict get $m actions] id 41:c2hvcA] [wa_pick [dict get $m actions] id 41:cGluZw] \
            [wa_pick [dict get $m responses] value Menu] [wa_pick [dict get $m responses] value Help]
    } -result {{id 41:c2hvcA label {Open shop} app 1 app_ref REF-SHOP} {id 41:cGluZw label Ping} {value Menu label Menu app 1 app_ref REF-MENU} {value Help label Help}}

test webapp-marker-bad-marks-are-nothing {a ref with a bidi override, a ref over 2048 characters, a mark naming both or neither, one naming no button and an element of another name mark nothing; the first mark of an id counts} \
    {*}$wa_common -body {
        wa_feed_keyboard k1 {
            j app -action 41:c2hvcA -ref "bad\u202eref"
            j app -action 41:c2hvcA -ref [string repeat r 2049]
            j app -action 41:c2hvcA -response Menu -ref BOTH
            j app -ref NEITHER
            j app -action nosuch -ref NOBUTTON
            j other -action 41:cGluZw -ref OTHER
            j app -action 41:c2hvcA -ref FIRST
            j app -action 41:c2hvcA -ref SECOND
            j app -response Help -ref [string repeat h 2048]
        }
        set m [wa_row]
        list [dict getdef [wa_pick [dict get $m actions] id 41:c2hvcA] app_ref ""] \
            [dict exists [wa_pick [dict get $m actions] id 41:cGluZw] app] \
            [dict exists [wa_pick [dict get $m responses] value Menu] app] \
            [string length [dict get [wa_pick [dict get $m responses] value Help] app_ref]]
    } -result {FIRST 0 0 2048}

test webapp-marker-only-a-direct-child-of-the-message {a <webapps/> not a direct child of the message, or in another namespace, marks nothing} \
    {*}$wa_common -body {
        $::_client conn feed [j message -type chat -from $::BOT -id n1 {
            j body -body "Go"
            j action -ns $::NS_QR -id go -label Go
            j wrapper -ns urn:example:other {
                j webapps -ns $::NS_WA { j app -action go -ref NESTED }
            }
            j webapps -ns urn:example:other { j app -action go -ref WRONGNS }
        }]
        dict get [wa_row] actions
    } -result {{id go label Go}}

test webapp-marker-kept-across-a-reload-and-replaced-by-a-correction {the marks are stored with the buttons, and a correction from the sender replaces them with its own set} \
    {*}$wa_common -body {
        wa_feed_keyboard
        set raw [dict get [$::_client message messagestore rowAt $::BOT [dict get [wa_row] timestamp]] quick]
        set a [dict get [lindex [dict get $raw actions] 0] app_ref]
        $::_client conn feed [j message -type chat -from $::BOT -id k2 {
            j replace -ns urn:xmpp:message-correct:0 -id k1
            j body -body "Order:\n\n\[Open shop\]"
            j action -ns $::NS_QR -id 41:c2hvcA -label "Open shop"
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 8 -end 19 }
            j webapps -ns $::NS_WA { j app -action 41:c2hvcA -ref REF-SHOP-2 }
        }]
        set b [dict get [wa_row] actions]
        $::_client conn feed [j message -type chat -from $::BOT -id k3 {
            j replace -ns urn:xmpp:message-correct:0 -id k1
            j body -body "Order:\n\n\[Open shop\]"
            j action -ns $::NS_QR -id 41:c2hvcA -label "Open shop"
            j fallback -ns urn:xmpp:fallback:0 -for $::NS_QR { j body -start 8 -end 19 }
        }]
        list $a $b [dict get [wa_row] actions] [llength [wa_rows]]
    } -result {REF-SHOP {{id 41:c2hvcA label {Open shop} app 1 app_ref REF-SHOP-2}} {{id 41:c2hvcA label {Open shop}}} 1}

test webapp-marker-not-shown-on-our-own-message {a carbon of a message of ours carrying marks shows its buttons without them, and its ref opens nothing} \
    {*}$wa_common -body {
        $::_client conn feed [j message -from $::acc {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id own1 -from $::acc/other -to $::BOT {
                        j origin-id -ns urn:xmpp:sid:0 -id own1
                        j body -body "hi"
                        j action -ns $::NS_QR -id go -label Go
                        j webapps -ns $::NS_WA { j app -action go -ref OWNREF }
                    }
                }
            }
        }]
        set m [wa_row]
        $::_client conn clear
        list [dict get $m is_outgoing] [dict get $m actions] \
            [catch {wa_open -ref OWNREF} err] [string match "*offers that app*" $err] [wa_iq]
    } -result {1 {{id go label Go}} 1 1 {}}

test webapp-marker-typed-on-the-wire {a marked button's app is a JSON true in the host's message} \
    {*}$wa_common -body {
        wa_feed_keyboard
        set json [::tacky::core::wire::jsonify convert message/<New> [dict create message [wa_row]]]
        list [string match {*"app":true*"app_ref":"REF-SHOP"*} $json] [string match {*"app":"1"*} $json]
    } -result {1 0}

# --- open -------------------------------------------------------------------

test webapp-open-by-ref-asks-the-sender-and-answers-the-app {open with a button's ref sends the bot an iq get <open ref/> with the theme, and answers the url, session, keep, data, bridge and same-origin} \
    {*}$wa_common -body {
        wa_feed_keyboard
        $::_client conn clear
        wa_open -ref REF-SHOP -theme {{"bg_color":"#ffffff"}}
        set iq [wa_iq]
        set out [list [xsearch $iq -get @type] [xsearch $iq -get @to] [xsearch $iq * -get tag] \
            [xsearch $iq * -get @ref] [xsearch $iq * -get @kind] [xsearch $iq webapp-open theme -get body]]
        wa_app_answer $iq -data true -same-origin 1
        lappend out [lindex $::wa_res 0] \
            [dict get [lindex $::wa_res 1] url] [dict remove [lindex $::wa_res 1] url]
    } -result [list get bot@gw.example webapp-open REF-SHOP {} {{"bg_color":"#ffffff"}} ok $WA_URL \
        {session SESS-1 keep 45 data 1 bridge telegram same_origin 1}]

test webapp-open-by-kind-asks-for-the-menu-or-main-app {open with kind menu or main sends <open kind/> and no theme when none is given; absent keep, data, bridge and same-origin read 0, 0, '' and 0} \
    {*}$wa_common -body {
        set out {}
        foreach kind {menu main} {
            $::_client conn clear
            wa_open -kind $kind
            set iq [wa_iq]
            lappend out [xsearch $iq * -get @kind] [xsearch $iq * -get @ref] [llength [xsearch $iq webapp-open theme]]
        }
        wa_app_answer $iq -keep - -data - -bridge - -same-origin -
        lappend out [dict remove [lindex $::wa_res 1] url]
    } -result {menu {} 0 main {} 0 {session SESS-1 keep 0 data 0 bridge {} same_origin 0}}

test webapp-open-refusals-send-nothing {open with both or neither of ref and kind, an unknown kind, a room, a room occupant, a full JID, our own JID, a secret chat's JID, a ref no message offers, a ref of an encrypted message, a theme over 4096 bytes or not a JSON object is refused in words, nothing written} \
    {*}$wa_common -body {
        wa_feed_keyboard
        set ts [dict get [wa_row] timestamp]
        $::_client conn clear
        set out {}
        foreach call [list \
                {wa_open -ref REF-SHOP -kind menu} \
                {wa_open} \
                {wa_open -kind settings} \
                {$::_client mtproto webapp_open -jid room@muc.example?join -kind menu} \
                {$::_client mtproto webapp_open -jid room@muc.example/bot -kind menu} \
                {$::_client mtproto webapp_open -jid bot@gw.example/res -kind menu} \
                {$::_client mtproto webapp_open -jid $::acc -kind menu} \
                {$::_client mtproto webapp_open -jid alice+e2e-42@gw.example -kind menu} \
                {wa_open -ref NOSUCH} \
                [list wa_open -kind menu -theme "{\"a\":\"[string repeat x 4100]\"}"] \
                {wa_open -kind menu -theme {["not","an","object"]}} \
                {wa_open -kind menu -theme {{broken}}}] {
            lappend out [catch $call]
        }
        [[$::_client message messagestore cget -store] db] eval {
            UPDATE chat_message SET encryption='omemo' WHERE chat_jid='bot@gw.example' AND timestamp=$ts
        }
        lappend out [catch {wa_open -ref REF-SHOP} err] [string match *encrypted* $err]
        lappend out [llength [$::_client conn get_written]]
    } -result {1 1 1 1 1 1 1 1 1 1 1 1 1 1 0}

test webapp-open-a-known-room-is-refused {a bare JID that is a room we know is refused, nothing written} \
    {*}$wa_common -body {
        mock_rename ::tacky_muc IsKnown IsKnown.real
        mock_proc ::tacky_muc IsKnown {room} { expr {$room eq "room@muc.example"} }
        try {
            $::_client conn clear
            list [catch {$::_client mtproto webapp_open -jid room@muc.example -kind menu} err] \
                [string match "*in a room*" $err] [llength [$::_client conn get_written]]
        } finally {
            mock_rename ::tacky_muc IsKnown {}
            mock_rename ::tacky_muc IsKnown.real IsKnown
        }
    } -result {1 1 0}

test webapp-open-refuses-a-bad-answer {an answer with an http url, a url with a userinfo, no session, keep over 3600, a bridge that is no word, or no <webapp/> fails as bad answer, the url quoted nowhere} \
    {*}$wa_common -body {
        set out {}
        foreach args [list {-url http://shop.example/app} {-url https://u@shop.example/} {-session -} \
                {-keep 3601} {-keep -1} {-bridge "Tele gram"}] {
            $::_client conn clear
            wa_open -kind menu
            wa_app_answer [wa_iq] {*}$args
            lappend out [lindex $::wa_res 0] [lindex [split [lindex $::wa_res 1] :] 0] \
                [string match *shop.example* [lindex $::wa_res 1]]
        }
        $::_client conn clear
        wa_open -kind menu
        wa_answer [wa_iq] result
        lappend out [lindex $::wa_res 1]
    } -result {error {bad answer} 0 error {bad answer} 0 error {bad answer} 0 error {bad answer} 0 error {bad answer} 0 error {bad answer} 0 {bad answer: no <webapp/>}}

test webapp-open-an-answer-from-another-jid-is-not-taken {a result carrying the request's id from another JID is not the answer: nothing is told} \
    {*}$wa_common -body {
        $::_client conn clear
        wa_open -kind menu
        set iq [wa_iq]
        wa_answer $iq result [list j webapp -ns $::NS_WA -url $::WA_URL -session S] evil@gw.example
        set a $::wa_res
        wa_app_answer $iq
        list $a [lindex $::wa_res 0]
    } -result {NONE ok}

test webapp-errors-are-words {the contact's item-not-found, not-acceptable, bad-request, feature-not-implemented, service-unavailable, forbidden, registration-required, remote-server-timeout and another condition are the words gone, not acceptable, unsupported, refused, timed out and failed} \
    {*}$wa_common -body {
        set out {}
        foreach cond {item-not-found not-acceptable bad-request feature-not-implemented service-unavailable
                      forbidden registration-required remote-server-timeout internal-server-error} {
            $::_client conn clear
            wa_open -kind main
            wa_answer [wa_iq] error [wa_error $cond]
            lappend out [lindex [split [lindex $::wa_res 1] :] 0]
        }
        set out
    } -result {gone {not acceptable} {not acceptable} unsupported unsupported refused refused {timed out} failed}

# --- keep, send_data --------------------------------------------------------

test webapp-keep-sends-the-session {keep sends the bot an iq set <keep session/> and answers 1; item-not-found is gone} \
    {*}$wa_common -body {
        $::_client conn clear
        $::_client mtproto webapp_keep -jid $::BOT -session SESS-1 {*}[wa_cbs]
        set iq [wa_iq]
        set out [list [xsearch $iq -get @type] [xsearch $iq -get @to] [xsearch $iq * -get tag] [xsearch $iq * -get @session]]
        wa_answer $iq result
        lappend out $::wa_res
        $::_client conn clear
        $::_client mtproto webapp_keep -jid $::BOT -session SESS-1 {*}[wa_cbs]
        wa_answer [wa_iq] error [wa_error item-not-found]
        lappend out [lindex [split [lindex $::wa_res 1] :] 0]
    } -result {set bot@gw.example webapp-keep SESS-1 {ok 1} gone}

test webapp-send-data-sends-the-text {send_data sends the bot an iq set <data session>TEXT</data> and answers 1} \
    {*}$wa_common -body {
        $::_client conn clear
        $::_client mtproto webapp_send_data -jid $::BOT -session SESS-2 -data {{"size":"L"}} {*}[wa_cbs]
        set iq [wa_iq]
        set out [list [xsearch $iq -get @type] [xsearch $iq * -get tag] [xsearch $iq * -get @session] [xsearch $iq * -get body]]
        wa_answer $iq result
        lappend out $::wa_res
    } -result {set webapp-data SESS-2 {{"size":"L"}} {ok 1}}

test webapp-keep-and-send-data-refusals {an empty or controlled session, empty data, data over 4096 bytes of UTF-8 (2049 two-byte characters) or with a character XML cannot carry, and a room are refused, nothing written} \
    {*}$wa_common -body {
        $::_client conn clear
        set out {}
        foreach call [list \
                {$::_client mtproto webapp_keep -jid $::BOT -session ""} \
                {$::_client mtproto webapp_keep -jid $::BOT -session "a\nb"} \
                {$::_client mtproto webapp_keep -jid room@muc.example?join -session S} \
                {$::_client mtproto webapp_send_data -jid $::BOT -session S -data ""} \
                [list $::_client mtproto webapp_send_data -jid $::BOT -session S -data [string repeat ж 2049]] \
                [list $::_client mtproto webapp_send_data -jid $::BOT -session S -data "a\u0001b"]] {
            lappend out [catch $call]
        }
        lappend out [catch {$::_client mtproto webapp_send_data -jid $::BOT -session S \
            -data [string repeat ж 2048] {*}[wa_cbs]}]
        lappend out [llength [$::_client conn get_written]]
    } -result {1 1 1 1 1 1 0 1}

# --- list -------------------------------------------------------------------

test webapp-list-reads-the-offers {webapp_list sends <webapps/> and answers each kind once, an unknown kind left out, a label cleaned} \
    {*}$wa_common -body {
        $::_client conn clear
        $::_client mtproto webapp_list -jid $::BOT {*}[wa_cbs]
        set iq [wa_iq]
        set out [list [xsearch $iq -get @type] [xsearch $iq * -get tag]]
        wa_answer $iq result {
            j webapps -ns $::NS_WA {
                j app -kind menu -label "  Shop\n now "
                j app -kind menu -label Again
                j app -kind settings -label No
                j app -kind main
            }
        }
        lappend out $::wa_res
    } -result {get webapps {ok {{kind menu label {Shop now}} {kind main label {}}}}}

test webapp-list-of-a-contact-without-apps-is-empty {feature-not-implemented, service-unavailable and item-not-found answer [], another refusal is its words} \
    {*}$wa_common -body {
        set out {}
        foreach cond {feature-not-implemented service-unavailable item-not-found forbidden} {
            $::_client conn clear
            $::_client mtproto webapp_list -jid $::BOT {*}[wa_cbs]
            wa_answer [wa_iq] error [wa_error $cond]
            lappend out $::wa_res
        }
        set out
    } -result {{ok {}} {ok {}} {ok {}} {error {refused: forbidden}}}

# --- the wire ---------------------------------------------------------------

test webapp-replies-typed-on-the-wire {open's answer goes to the host with keep an int and data and same_origin booleans, keep's and send_data's as true, list's as objects} \
    {*}$wa_common -body {
        $::_client conn clear
        wa_open -kind menu
        wa_app_answer [wa_iq] -data true
        set f [::tacky::core::wire::jsonify convert mtproto/webapp_open [lindex $::wa_res 1] string]
        list [string match {*"keep":45*} $f] [string match {*"data":true*} $f] \
            [string match {*"same_origin":false*} $f] [string match {*"session":"SESS-1"*} $f] \
            [::tacky::core::wire::jsonify convert mtproto/webapp_keep 1 string] \
            [::tacky::core::wire::jsonify convert mtproto/webapp_send_data 1 string] \
            [::tacky::core::wire::jsonify convert mtproto/webapp_list {{kind menu label Shop}} string]
    } -result {1 1 1 1 true true {[{"kind":"menu","label":"Shop"}]}}

# --- the url, a bearer secret ----------------------------------------------

test webapp-url-is-never-logged {opening an app with debug logging on writes the url nowhere in the log} \
    {*}$wa_common -body {
        set ::wa_logged {}
        set savedProc [jlog cget -logproc]
        set savedLevel [jlog cget -defaultlevel]
        jlog configure -logproc {apply {{opts} {lappend ::wa_logged [dict get $opts -text]}}} -defaultlevel debug
        try {
            $::_client conn clear
            wa_open -kind menu
            wa_app_answer [wa_iq]
        } finally {
            jlog configure -logproc $savedProc -defaultlevel $savedLevel
        }
        list [lindex $::wa_res 0] [string match *SECRETLOGIN* [join $::wa_logged \n]]
    } -result {ok 0}

test webapp-url-blanked-in-the-console-and-the-stanza-log {the console's rendering and log_redact_node blank the url of mtproto/1's <webapp/>, keeping its session and the rest} \
    -body {
        set xml "<iq xmlns='jabber:client' type='result' from='bot@gw.example' id='o1'><webapp xmlns='https://ns.another.im/mtproto/1' url='https://shop.example/#tgWebAppData=SECRETLOGIN' session='SESS-1' keep='45'/></iq>"
        set node [tacky::core::xml::parse $xml]
        set c [lindex [::tacky::xmpp::session::console::Render in $node ""] 0]
        set l [tacky::core::xml::write [log_redact_node $node]]
        list [string match *SECRETLOGIN* $c] [string match *SESS-1* $c] \
            [string match *SECRETLOGIN* $l] [string match *SESS-1* $l]
    } -result {0 1 0 1}

# --- where the mtproto component is not ------------------------------------

# The four through the backend, as a host's frame reaches them: the
# iq written for webapp_open, and what mtproto chats answers beside it.
proc wa_route {} {
    $::_client conn clear
    set ::wa_res NONE
    tacky_call [tacky_backend] mtproto webapp_open -acc $::acc -jid $::BOT -kind menu {*}[wa_cbs]
    set iq [wa_iq]
    wa_app_answer $iq
    set out [list [xsearch $iq * -get tag] [lindex $::wa_res 0]]
    foreach {m a} [list webapp_keep [list -session S] webapp_send_data [list -session S -data x] \
            webapp_list {}] {
        $::_client conn clear
        set ::wa_res NONE
        tacky_call [tacky_backend] mtproto $m -acc $::acc -jid $::BOT {*}$a {*}[wa_cbs]
        wa_answer [wa_iq] result
        lappend out [lindex $::wa_res 0]
    }
    lappend out [catch {tacky_call [tacky_backend] mtproto chats -acc $::acc} err opts] [lrange [dict get $opts -errorcode] 0 1]
}

test webapp-the-browser-workers-client-answers-them {a client of the browser worker (-transfer memory), which has no mtproto component, answers the four web app methods; mtproto chats stays refused as a module it lacks} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1 -backend-args {-transfer memory} -extra-setup {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
    wa_gateway gw.example 1
    }] -constraints mtprotoBuilt -body {
        list [$::_client has mtproto] [$::_client has mtprotoapps] {*}[wa_route]
    } -result {0 1 webapp-open ok ok ok ok 1 {TACKY TIER}}

set wa_nomt [tacky_env -mock conn -account $acc -capture-emit 1 -extra-setup {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    wa_gateway gw.example 1
}]
dict set wa_nomt -setup "set ::wa_have \$::tacky::core::build::Have; dict set ::tacky::core::build::Have mtproto 0\n[dict get $wa_nomt -setup]"
dict set wa_nomt -cleanup "[dict get $wa_nomt -cleanup]\nset ::tacky::core::build::Have \$::wa_have"

test webapp-a-build-without-mtproto-answers-them {in a build without MTProto (build has mtproto 0: no mtproto component) the four web app methods are answered; mtproto chats stays refused NOT_BUILT} \
    {*}$wa_nomt -body {
        list [$::_client has mtproto] {*}[wa_route]
    } -result {0 webapp-open ok ok ok ok 1 {TACKY NOT_BUILT}}

# --- only a bot on a registered gateway that speaks mtproto/1 (audit W-M1) ---

# A message from $from offering an action marked as a web app.
proc wa_feed_marked {from id} {
    $::_client conn feed [j message -type chat -from $from -id $id {
        j body -body "Go"
        j action -ns $::NS_QR -id go -label Go
        j webapps -ns $::NS_WA { j app -action go -ref REF-$id }
    }]
}
# The last disco#info asked of $dom, answered with $features.
proc wa_disco_answer {dom features} {
    set q ""
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @to] eq $dom
                && [xsearch $w query -ns http://jabber.org/protocol/disco#info] ne ""} { set q $w }
    }
    if {$q eq ""} { return 0 }
    $::_client conn feed [j iq -type result -from $dom -id [xsearch $q -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category gateway -type telegram
            foreach f $features { j feature -var $f }
        }
    }]
    update
    return 1
}
proc wa_written_to {jid} {
    llength [lmap w [$::_client conn get_written] { if {[xsearch $w -get @to] ne $jid} continue; set w }]
}

test webapp-an-ordinary-contact-offers-no-web-app {a contact on no gateway sending XEP-0439 actions with a <webapps/> marker gets no app mark, and every web app request to it is refused with nothing sent} \
    {*}$wa_common -body {
        $::_client roster StoreItem [j item -jid juliet@capulet.lit -subscription both]
        wa_feed_marked juliet@capulet.lit/phone j1
        $::_client conn clear
        set out [list [dict get [wa_row juliet@capulet.lit] actions]]
        foreach call {
            {$::_client mtproto webapp_open -jid juliet@capulet.lit -ref REF-j1}
            {$::_client mtproto webapp_open -jid juliet@capulet.lit -kind menu}
            {$::_client mtproto webapp_list -jid juliet@capulet.lit}
            {$::_client mtproto webapp_keep -jid juliet@capulet.lit -session S}
            {$::_client mtproto webapp_send_data -jid juliet@capulet.lit -session S -data x}
        } {
            lappend out [catch $call err] [string match "*not a web app gateway*" $err]
        }
        lappend out [llength [$::_client conn get_written]]
    } -result {{{id go label Go}} 1 1 1 1 1 1 1 1 1 1 0}

test webapp-a-gateway-not-registered-or-not-speaking-mtproto-offers-none {a bot on a gateway the account is not registered with gets no mark and is refused with nothing sent; one on a registered gateway that does not speak mtproto/1 gets no mark, and a request to it asks the gateway's disco#info only, then fails `not a web app gateway`} \
    {*}$wa_common -body {
        $::_client mtprotoapps GatewayFeature gw2.example 1
        wa_feed_marked bot@gw2.example b2
        set out [list [dict get [wa_row bot@gw2.example] actions]]
        $::_client conn clear
        lappend out [catch {$::_client mtproto webapp_open -jid bot@gw2.example -kind menu}] \
            [llength [$::_client conn get_written]]
        $::_client roster StoreItem [j item -jid gw3.example -subscription both]
        wa_feed_marked bot@gw3.example b3
        lappend out [dict get [wa_row bot@gw3.example] actions]
        # Reading the row asked the gateway; its answer lists no mtproto/1.
        lappend out [wa_disco_answer gw3.example {jabber:iq:gateway}]
        $::_client conn clear
        wa_open_to bot@gw3.example -kind menu
        lappend out $::wa_res [wa_written_to bot@gw3.example] \
            [dict get [wa_row bot@gw3.example] actions]
    } -result {{{id go label Go}} 1 0 {{id go label Go}} 1 {error {not a web app gateway: gw3.example does not speak https://ns.another.im/mtproto/1}} 0 {{id go label Go}}}

test webapp-marks-show-once-the-gateway-is-known-and-across-a-cold-start {a bot's marked message stored before its registered gateway's features are known shows no mark; once the gateway's disco#info (asked at <Ready>) lists mtproto/1 the same row shows it and open goes to the bot at once; the feature is kept, so a fresh start shows the mark before any answer} \
    {*}$wa_common -body {
        $::_client roster StoreItem [j item -jid gw4.example -subscription both]
        wa_feed_marked bot@gw4.example b4
        set out [list [dict get [wa_row bot@gw4.example] actions]]
        $::_client mtprotoapps OnReady
        lappend out [wa_disco_answer gw4.example [list $::NS_WA]] [dict get [wa_row bot@gw4.example] actions]
        $::_client conn clear
        wa_open_to bot@gw4.example -ref REF-b4
        lappend out [xsearch [wa_iq] -get @to] [xsearch [wa_iq] * -get @ref]
        set [$::_client.mtprotoapps info vars GwFeat] {}
        lappend out [dict exists [lindex [dict get [wa_row bot@gw4.example] actions] 0] app]
        $::_client mtprotoapps LoadFeatures
        lappend out [dict exists [lindex [dict get [wa_row bot@gw4.example] actions] 0] app]
    } -result {{{id go label Go}} 1 {{id go label Go app 1 app_ref REF-b4}} bot@gw4.example REF-b4 0 1}

# --- gateways learned from the roster as it comes (W-M1 follow-up) ----------

# A roster push from the server: $item a {jid J subscription S} dict.
proc wa_roster_push {jid sub} {
    $::_client conn feed [j iq -type set -id push-[incr ::wa_push] {
        j query -ns jabber:iq:roster { j item -jid $jid -subscription $sub }
    }]
    update
}
# The roster fetch made at <Ready>, answered with $items ({jid sub ...}).
proc wa_roster_result {items} {
    $::_client roster request
    set q ""
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w -get @type] eq "get"
                && [xsearch $w query -ns jabber:iq:roster] ne ""} { set q $w }
    }
    $::_client conn feed [j iq -type result -id [xsearch $q -get @id] {
        j query -ns jabber:iq:roster {
            foreach {jid sub} $items { j item -jid $jid -subscription $sub }
        }
    }]
    update
}
# The <Edited> rows told for $chat since the last clear of ::_emitted.
proc wa_edited {chat} {
    llength [lmap e $::_emitted {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne "<Edited>" || [dict get [lrange $e 2 end] -jid] ne $chat} continue
        set e
    }]
}
proc wa_marked {chat} {
    dict exists [lindex [dict get [wa_row $chat] actions] 0] app
}

set wa_fresh [tacky_env -mock conn -account $acc -capture-emit 1 -extra-setup {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    set ::wa_res NONE
}]

test webapp-a-fresh-device-learns-the-gateway-when-the-roster-comes {on a fresh store the roster arrives after <Ready>: its result names the gateway, which is then asked; a bot's row stored before the answer shows no mark, then is told again as <Edited> with it, and open goes to the bot} \
    {*}$wa_fresh -body {
        wa_feed_marked bot@gw5.example f1
        set out [list [wa_marked bot@gw5.example]]
        set ::_emitted {}
        wa_roster_result {gw5.example both juliet@capulet.lit both}
        lappend out [wa_disco_answer gw5.example [list $::NS_WA]] \
            [wa_edited bot@gw5.example] [wa_marked bot@gw5.example]
        $::_client conn clear
        wa_open_to bot@gw5.example -kind menu
        lappend out [xsearch [wa_iq] -get @to]
    } -result {0 1 1 1 bot@gw5.example}

test webapp-a-registration-mid-session-is-learned-from-the-push {a gateway subscribed to by a roster push mid-session is asked, and its bots' rows are told again with their marks} \
    {*}$wa_fresh -body {
        wa_roster_result {}
        wa_feed_marked bot@gw6.example f2
        set out [list [wa_marked bot@gw6.example]]
        set ::_emitted {}
        wa_roster_push gw6.example both
        lappend out [wa_disco_answer gw6.example [list $::NS_WA]] [wa_edited bot@gw6.example] \
            [wa_marked bot@gw6.example]
    } -result {0 1 1 1}

test webapp-a-gateway-removed-from-the-roster-stops-at-once {a gateway removed from the roster (or no longer subscribed to) is forgotten here and in the store: its bots' rows are told again without marks and a request to them is refused} \
    {*}$wa_fresh -body {
        wa_roster_result {}
        wa_roster_push gw7.example both
        wa_disco_answer gw7.example [list $::NS_WA]
        wa_feed_marked bot@gw7.example f3
        set out [list [wa_marked bot@gw7.example]]
        set ::_emitted {}
        wa_roster_push gw7.example remove
        lappend out [wa_edited bot@gw7.example] [wa_marked bot@gw7.example] \
            [catch {$::_client mtproto webapp_open -jid bot@gw7.example -kind menu}] \
            [[$::_client store] module_get [$::_client account_id] mtprotoapps gw:gw7.example]
        wa_roster_push gw7.example both
        wa_disco_answer gw7.example [list $::NS_WA]
        set ::_emitted {}
        wa_roster_push gw7.example from
        lappend out [wa_edited bot@gw7.example] [wa_marked bot@gw7.example]
    } -result {1 1 0 1 {} 1 0}

test webapp-a-roster-domain-without-mtproto-never-marks {a domain in the roster whose disco#info lists no mtproto/1 is asked and never marks its contacts' rows, and nothing is told again} \
    {*}$wa_fresh -body {
        wa_roster_result {gw8.example both}
        wa_feed_marked bot@gw8.example f4
        set ::_emitted {}
        list [wa_disco_answer gw8.example {jabber:iq:gateway}] [wa_marked bot@gw8.example] [wa_edited bot@gw8.example]
    } -result {1 0 0}

test webapp-an-unknown-gateway-is-asked-when-a-row-needs-it {a registered gateway whose feature is not known is asked (once) when a row of its bot is read, and the row is told again with its mark when the answer lists mtproto/1} \
    {*}$wa_fresh -body {
        $::_client conn clear
        $::_client roster StoreItem [j item -jid gw9.example -subscription both]
        wa_feed_marked bot@gw9.example f5
        set ::_emitted {}
        set out [list [wa_marked bot@gw9.example]]
        wa_marked bot@gw9.example
        set asks [llength [lmap w [$::_client conn get_written] {
            if {[xsearch $w -get @to] ne "gw9.example"} continue; set w }]]
        lappend out $asks [wa_disco_answer gw9.example [list $::NS_WA]] [wa_edited bot@gw9.example] [wa_marked bot@gw9.example]
    } -result {0 1 1 1 1}

test webapp-a-gateway-answering-an-error-is-asked-once-a-session {a registered gateway whose disco#info answers an error (wait) is asked once however many of its bots' rows are read, the rows showing no mark; the next <Ready> asks again, and a later answer listing mtproto/1 brings the marks} \
    {*}$wa_fresh -body {
        $::_client conn clear
        $::_client roster StoreItem [j item -jid gw10.example -subscription both]
        wa_feed_marked bot@gw10.example e1
        wa_feed_marked bot@gw10.example e2
        set q ""
        foreach w [$::_client conn get_written] {
            if {[xsearch $w -get @to] eq "gw10.example"} { set q $w }
        }
        $::_client conn feed [j iq -type error -from gw10.example -id [xsearch $q -get @id] {
            j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        for {set i 0} {$i < 5} {incr i} { wa_marked bot@gw10.example; wa_rows bot@gw10.example }
        set asks [llength [lmap w [$::_client conn get_written] {
            if {[xsearch $w -get @to] ne "gw10.example"} continue; set w }]]
        set out [list $asks [wa_marked bot@gw10.example]]
        $::_client conn clear
        $::_client mtprotoapps OnReady
        lappend out [wa_disco_answer gw10.example [list $::NS_WA]] [wa_marked bot@gw10.example]
    } -result {1 0 1 1}
