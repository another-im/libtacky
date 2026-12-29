# ::tacky::core::wire::dispatch (wire.tcl), the one entry every JSON host
# (tacky_send in libtacky.a, the browser worker's queue) hands a frame to:
# what a frame may reach, and what the reply frame looks like. backend itself is
# a recording stub here -- what is under test is what dispatch lets through
# to it and what it answers on the token.
package require tcltest
namespace import ::tcltest::*
package require tacky::core::wire

proc dwSink {msg} { lappend ::dwFrames $msg }

proc dwSetup {} {
    set ::dwFrames {}
    set ::dwCalls {}
    unset -nocomplain ::dwRan
    ::tacky::core::wire::install_emit dwSink
    # tacky_call's target: record the call, answer a token the way a
    # tackymethod does.
    proc ::tacky::backend {args} {
        lappend ::dwCalls $args
        set d [lrange $args 2 end]
        if {[dict exists $d -command]} {
            {*}[dict get $d -command] ok
        }
    }
}

proc dwCleanup {} {
    catch {rename ::tacky::backend {}}
    catch {namespace delete ::tacky::core::wire::out}
    unset -nocomplain ::dwRan
}

set dw {-setup dwSetup -cleanup dwCleanup}

# -- what a frame may reach ---------------------------------------------------

test dispatch-a-command-key-on-a-tokenless-frame-is-refused-and-never-runs \
    {a notify carrying "command" is refused before backend sees it, so its value never runs as Tcl} \
    {*}$dw -body {
        set code [catch {::tacky::core::wire::dispatch {["account","list",{"command":"set ::dwRan 1"}]}} err]
        update
        list $code [info exists ::dwRan] $::dwCalls [string match {*argument "command" is not accepted*} $err]
    } -result {1 0 {} 1}

test dispatch-an-onerror-key-is-refused-on-the-token-and-never-runs \
    {a request carrying "onerror" gets an error reply on its token, and the script is not run} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["account","exists",{"acc":"a@b","onerror":"set ::dwRan 1"},4]}
        update
        set f [::tacky::core::json::parse [lindex $::dwFrames 0]]
        list [lrange $f 0 1] [info exists ::dwRan] $::dwCalls \
            [string match {*argument "onerror" is not accepted*} [lindex $f 2]]
    } -result {{error 4} 0 {} 1}

test dispatch-callback-shaped-keys-are-refused \
    {progress, callback and any *-callback or *command key are refused whatever the method} \
    {*}$dw -body {
        lmap key {progress callback on-callback x_callback doneCommand} {
            catch {::tacky::core::wire::dispatch [format {["account","list",{"%s":"set ::dwRan 1"}]} $key]}
        }
    } -result {1 1 1 1 1}

test dispatch-an-internal-method-is-unknown-to-a-frame \
    {transfer request, whose -progress is a command prefix, is internal and a frame cannot name it} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["transfer","request",{"url":"http://x/","method":"GET"},7]}
        set f [::tacky::core::json::parse [lindex $::dwFrames 0]]
        list [lrange $f 0 2] $::dwCalls
    } -result {{error 7 {unknown method: transfer request}} {}}

test dispatch-snit-configure-on-a-component-is-unknown-to-a-frame \
    {a component's snit configure (and cget, destroy) cannot be named by a frame} \
    {*}$dw -body {
        lmap m {configure cget destroy} {
            catch {::tacky::core::wire::dispatch [format {["media","%s",{"x-callback":"set ::dwRan 1"}]} $m]} err
            set err
        }
    } -result {{unknown method: media configure} {unknown method: media cget} {unknown method: media destroy}}

test dispatch-a-module-the-schema-lacks-is-unknown \
    {a frame naming no schema module is refused, with or without a token} \
    {*}$dw -body {
        set code [catch {::tacky::core::wire::dispatch {["exec","sh",{}]}} err]
        list $code $err $::dwCalls
    } -result {1 {unknown method: exec sh} {}}

test dispatch-a-request-missing-a-required-argument-is-refused-on-its-token \
    {account exists without acc gets an error reply naming the argument, and backend never sees it} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["account","exists",{},5]}
        list [::tacky::core::json::parse [lindex $::dwFrames 0]] $::dwCalls
    } -result {{error 5 {account exists: missing argument "acc"}} {}}

test dispatch-a-notify-missing-a-required-argument-is-refused \
    {roster add without jid is refused before backend sees it} \
    {*}$dw -body {
        set code [catch {::tacky::core::wire::dispatch {["roster","add",{"acc":"a@b"}]}} err]
        list $code $err $::dwCalls
    } -result {1 {roster add: missing argument "jid"} {}}

test dispatch-an-argument-of-the-wrong-type-is-refused \
    {an int that is no number, a list that does not parse and an object that is no dict are refused} \
    {*}$dw -body {
        lmap frame {
            {["message","upload_slot",{"acc":"a@b","chat":"c@d","name":"x","size":"big"}]}
            {["blocking","block",{"acc":"a@b","jid":"\"oops"}]}
            {["captcha","answer",{"acc":"a@b","id":"c1","values":"x"}]}
        } {
            catch {::tacky::core::wire::dispatch $frame} err
            set err
        }
    } -result {{message upload_slot: argument "size" is not a valid int} {blocking block: argument "jid" is not a valid list} {captcha answer: argument "values" is not a valid dict}}

test dispatch-a-required-typed-argument-sent-empty-is-missing \
    {a required int sent as "" or null is missing, not an optional argument left out} \
    {*}$dw -body {
        lmap size {{""} null} {
            catch {::tacky::core::wire::dispatch [format {["message","upload_slot",{"acc":"a@b","chat":"c@d","name":"x","size":%s}]} $size]} err
            set err
        }
    } -result {{message upload_slot: missing argument "size"} {message upload_slot: missing argument "size"}}

test dispatch-chatlist-move-place-must-be-an-int \
    {chatlist move with a place that is a fraction or a word, or none, is refused before backend sees it; an int goes through} \
    {*}$dw -body {
        set out [lmap place {1.5 {"two"} {""} {}} {
            set args {"acc":"a@b","jid":"c@d"}
            if {$place ne ""} { append args ",\"place\":$place" }
            catch {::tacky::core::wire::dispatch "\[\"chatlist\",\"move\",{$args}\]"} err
            set err
        }]
        ::tacky::core::wire::dispatch {["chatlist","move",{"acc":"a@b","jid":"c@d","place":2}]}
        list $out [llength $::dwCalls]
    } -result {{{chatlist move: argument "place" is not a valid int} {chatlist move: argument "place" is not a valid int} {chatlist move: missing argument "place"} {chatlist move: missing argument "place"}} 1}

test dispatch-a-list-of-objects-is-checked-element-by-element \
    {an album whose files are not objects is refused before the method reads them} \
    {*}$dw -body {
        catch {::tacky::core::wire::dispatch {["message","send_album",{"acc":"a@b","chat":"c@d","files":["x","y z w"]}]}} err
        set err
    } -result {message send_album: argument "files" is not a valid list of dict}

test dispatch-null-or-empty-stands-for-an-optional-argument-left-out \
    {a typed argument sent as null or "" is not checked, as hosts send it for "not given"} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["roster","add",{"acc":"a@b","jid":"c@d","groups":null}]}
        ::tacky::core::wire::dispatch {["roster","add",{"acc":"a@b","jid":"c@d","groups":""}]}
        llength $::dwCalls
    } -result 2

test dispatch-a-required-argument-sent-null-is-refused-on-the-token \
    {change_password with a null password is answered with an error and never reaches the account (it set the password to "null")} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["account","change_password",{"acc":"a@b","password":null},1]}
        list $::dwCalls {*}$::dwFrames
    } -result {{} {["error",1,"account change_password: missing argument \"password\""]}}

test dispatch-the-string-null-is-a-value \
    {a JSON string "null" is the four letters, told from a JSON null: a password may be them} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["account","change_password",{"acc":"a@b","password":"null"},1]}
        lrange [lindex $::dwCalls 0] 0 5
    } -result {account change_password -acc a@b -password null}

test dispatch-an-optional-null-is-left-out \
    {an optional argument sent as null reaches the method as not given, not as -before null} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["calls","history",{"acc":"a@b","before":null,"limit":5}]}
        lindex $::dwCalls 0
    } -result {calls history -acc a@b -limit 5}

test dispatch-a-null-inside-a-value-stays-the-word \
    {a null nested in an argument's value is read as before, the word null} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["captcha","answer",{"acc":"a@b","id":"c1","values":{"muted":null,"accounts":[null]}}]}
        dict get [lrange [lindex $::dwCalls 0] 2 end] -values
    } -result {muted null accounts null}

test dispatch-an-empty-string-is-a-value \
    {"" is never taken for null: a sync entry's empty value is one, a setting's clears it, a room's subject is cleared, and an optional "" reaches the method as given} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["sync","set",{"acc":"a@b","ns":"shared","key":"k","value":""}]}
        ::tacky::core::wire::dispatch {["setting","set",{"key":"k","value":""}]}
        ::tacky::core::wire::dispatch {["muc","subject",{"acc":"a@b","jid":"r@m","body":""}]}
        ::tacky::core::wire::dispatch {["roster","item",{"acc":"a@b","jid":"c@d","name":""}]}
        lmap c $::dwCalls { lrange $c 0 [expr {[lindex $c 0] eq "roster" ? 7 : 1}] }
    } -result {{sync set} {setting set} {muc subject} {roster item -acc a@b -jid c@d -name {}}}

test dispatch-a-required-empty-list-or-object-is-a-value \
    {polls vote with "choices":[] (a vote withdrawn) and captcha answer with "values":{} reach the method: the empty list and object are values of their type, not missing} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["polls","vote",{"acc":"a@b","jid":"c@d","id":"p1","choices":[]},1]}
        ::tacky::core::wire::dispatch {["captcha","answer",{"acc":"a@b","id":"c1","values":{}}]}
        list [lmap c $::dwCalls { lrange $c 0 1 }] {*}$::dwFrames
    } -result {{{polls vote} {captcha answer}} {["result",1,"ok"]}}

test dispatch-a-schema-method-reaches-backend-with-dashed-args-and-the-token-wired \
    {a listed method goes on to tacky_call with its keys as options and the token's -command answering} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["account","user_agent_id",{"acc":"a@b"},9]}
        set call [lindex $::dwCalls 0]
        list [lrange $call 0 3] [dict exists [lrange $call 2 end] -onerror] $::dwFrames
    } -result {{account user_agent_id -acc a@b} 1 {{["result",9,"ok"]}}}

test dispatch-storage-info-and-destroy-stay-reachable \
    {the schema's own storage info and storage destroy (snit names tacky/xmpp/client/installation.tcl routes) are admitted} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["storage","info",{},1]}
        ::tacky::core::wire::dispatch {["storage","destroy",{},2]}
        lmap c $::dwCalls { lrange $c 0 1 }
    } -result {{storage info} {storage destroy}}

test dispatch-every-admitted-method-is-a-schema-method \
    {the generated table admits no internal verb, and no daemon verb since the daemon stops on EOF} \
    -body {
        set t $::tacky::core::wire::methods
        list [dict exists $t tackyd] \
            [expr {"request" in [dict get $t http]}] \
            [dict exists $t transfer] [expr {"p2p_open" in [dict get $t file]}]
    } -result {0 1 0 0}

# -- the reply frame -----------------------------------------------------------

test dispatch-a-string-token-comes-back-quoted \
    {a string token ("t1") is answered as a JSON string, so the reply frame parses} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["account","user_agent_id",{"acc":"a@b"},"t1"]}
        ::tacky::core::wire::dispatch {["nope","nope",{},"t\"2"]}
        list {*}$::dwFrames [lmap f $::dwFrames { lindex [::tacky::core::json::parse $f] 1 }]
    } -result {{["result","t1","ok"]} {["error","t\"2","unknown method: nope nope"]} {t1 t\"2}}

test dispatch-a-number-token-stays-a-number \
    {an integer token is answered unquoted, as hosts that match tokens by number expect} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["account","user_agent_id",{"acc":"a@b"},42]}
        set ::dwFrames
    } -result {{["result",42,"ok"]}}

# `account get -field F` answers one value of the AccountInfo dict. The
# token was recorded as account/get all the same, and the dict schema run
# on the scalar threw (a value with a space, say) or mistyped it; the token
# now carries the field, and the value is typed as that field is in the
# record (upstream tacky 64a3276).
proc dwAccountGetStub {} {
    proc ::tacky::backend {args} {
        lappend ::dwCalls $args
        set d [lrange $args 2 end]
        set row {jid a@b username a domain b port 5223 enabled 0 password {hunter two}}
        if {[dict exists $d -field]} {
            set r [dict get $row [dict get $d -field]]
        } else {
            set r $row
        }
        if {[dict exists $d -command]} { {*}[dict get $d -command] $r }
    }
}

test dispatch-account-get-field-is-typed-as-in-the-record \
    {a field request answers that one value, an int as a number and a bool as a boolean} \
    {*}$dw -body {
        dwAccountGetStub
        ::tacky::core::wire::dispatch {["account","get",{"acc":"a@b","field":"port"},1]}
        ::tacky::core::wire::dispatch {["account","get",{"acc":"a@b","field":"enabled"},2]}
        set ::dwFrames
    } -result {{["result",1,5223]} {["result",2,false]}}

test dispatch-account-get-field-untyped-is-a-string \
    {a field the record does not type, and one whose value has a space, come back as JSON strings} \
    {*}$dw -body {
        dwAccountGetStub
        ::tacky::core::wire::dispatch {["account","get",{"acc":"a@b","field":"domain"},1]}
        ::tacky::core::wire::dispatch {["account","get",{"acc":"a@b","field":"password"},2]}
        set ::dwFrames
    } -result {{["result",1,"b"]} {["result",2,"hunter two"]}}

test dispatch-account-get-whole-row-is-still-the-record \
    {without a field the reply is the typed dict, and the token's entry is used up} \
    {*}$dw -body {
        dwAccountGetStub
        ::tacky::core::wire::dispatch {["account","get",{"acc":"a@b"},7]}
        list [string match {*"port":5223*"enabled":false*} [lindex $::dwFrames 0]] \
            [string match {*"password":"hunter two"*} [lindex $::dwFrames 0]] \
            [dict size $::tacky::core::wire::token_schemas]
    } -result {1 1 0}

# -- text that is not characters ----------------------------------------------

test dispatch-a-lone-surrogate-reaches-backend-as-the-replacement-character \
    {\ud83d alone (JSON.stringify of a string cut in a pair) arrives as U+FFFD, a pair as its one character} \
    {*}$dw -body {
        ::tacky::core::wire::dispatch {["setting","set",{"key":"k","value":"a\ud83db\ude00c\ud83d\ude00"}]}
        set v [dict get [lrange [lindex $::dwCalls 0] 2 end] -value]
        list [lmap c [split $v ""] { format %X [scan $c %c] }] \
            [binary encode hex [encoding convertto utf-8 $v]]
    } -result {{61 FFFD 62 FFFD 63 1F600} 61efbfbd62efbfbd63f09f9880}

# -- event frames ----------------------------------------------------------------

test wire-a-debugtap-stanza-is-a-json-object \
    {debugtap <Stanza> carries the stanza as a Node object, its attrs a map and its children nodes, not the node dict's text as a string} \
    {*}$dw -body {
        set node [::tacky::core::xml::parse {<iq xmlns='jabber:client' type='get' id='c1'><ping xmlns='urn:xmpp:ping'/></iq>}]
        tacky emit debugtap <Stanza> -tap 3 -dir in -stanza $node
        set f [lindex $::dwFrames 0]
        set ev [lindex [::tacky::core::json::parse $f] 3]
        set st [dict get $ev stanza]
        list [lrange [::tacky::core::json::parse $f] 0 2] \
            [string match {*"stanza":\{"tag":"iq",*} $f] [string match {*"attrs":\{*} $f] \
            [dict get $ev tap] [dict get $st tag] [dict get $st attrs id] [dict get [lindex [dict get $st children] 0] ns]
    } -result {{event debugtap Stanza} 1 1 3 iq c1 urn:xmpp:ping}


# -- base64 arguments ---------------------------------------------------------

test dispatch-set-thumbnail-data-arrives-as-bytes \
    {a base64 argument the schema declares is decoded before the method sees it: file set_thumbnail's data arrives as the image's bytes, not the base64 text (rc4 stored the text and get_thumbnail encoded it again, so a kept thumbnail came back as text and the host drew nothing after a restart)} \
    {*}$dw -body {
        set png [binary decode hex 89504e470d0a1a0a]
        ::tacky::core::wire::dispatch [format {["file","set_thumbnail",{"acc":"a@b","url":"http://x/p.png","data":"%s","mime":"image/png"}]} [binary encode base64 $png]]
        update
        set call [lindex $::dwCalls 0]
        list [lrange $call 0 1] [expr {[dict get [lrange $call 2 end] -data] eq $png}]
    } -result {{file set_thumbnail} 1}

test dispatch-every-base64-argument-of-the-schema-is-decoded \
    {the wire's -argschemas table names every argument the schema types base64, so none arrives as text (rc4 missed file set_thumbnail's data and storage encrypt's key); the one exception takes the base64 text on purpose and is named here} \
    -body {
        set f [open [file join [file dirname [file normalize [info script]]] .. .. schema tacky.schema.json]]
        fconfigure $f -encoding utf-8
        set schema [::tacky::core::json::parse [read $f]]
        close $f
        set textOnPurpose {calls/data_message}  ;# the media layer takes the base64 text itself
        set missing {}
        dict for {mod m} [dict get $schema modules] {
            dict for {name meth} [dict getdef $m methods {}] {
                dict for {arg spec} [dict getdef $meth args {}] {
                    if {[dict getdef $spec type ""] ne "base64" || "$mod/$name" in $textOnPurpose} continue
                    set out [::tacky::core::wire::jsonify decode_args $mod/$name [dict create $arg QUJD]]
                    if {[dict get $out $arg] ne "ABC"} { lappend missing $mod/$name/$arg }
                }
            }
        }
        lsort $missing
    } -result {}

# -- a stanza error beside the message (issue #156) ---------------------------

# backend is a stub that asks through a real iq module, so the refusal takes
# the way it takes in the client; dwAnswered is what the method does with it.
proc dwRefusedSetup {} {
    dwSetup
    set ::tacky::core::wire::error_detail 1
    set ::dwSent {}
    iq ::dwIq -send-command {apply {{s} { lappend ::dwSent $s }}}
    proc ::tacky::backend {module method args} {
        ::dwIq request -to $method.example -payload [j query -ns urn:test] \
            -command [list dwAnswered $method [dict get $args -command] [dict get $args -onerror]]
    }
}
proc dwAnswered {method cmd ecb stanza} {
    switch -- $method {
        info  { {*}$ecb [stanza_error_text $stanza] }
        items {
            # The refused question is followed by another, whose answer
            # is no error: what fails on it was not refused.
            if {[xsearch $stanza -get @type] eq "error"} {
                ::dwIq request -to info.example -payload [j query -ns urn:test] -command [list dwAnswered items $cmd $ecb]
            } else {
                {*}$ecb "nothing there"
            }
        }
        default {
            # Another call made while the refusal is handled fails by itself.
            tacky_call dwThrows disco info -command $cmd -onerror $ecb
        }
    }
}
proc dwThrows {args} { error "not connected" }
proc dwRefuse {to type children} {
    set id [xsearch [lindex $::dwSent end] -get @id]
    set error [dict create tag error ns {} attrs {} body {} tail {} children $children]
    if {$type ne ""} { dict set error attrs type $type }
    ::dwIq feed [j iq -type error -id $id -from $to { j #as-is $error }]
}
proc dwRefusedCleanup {} {
    catch {::dwIq destroy}
    set ::tacky::core::wire::error_detail 0
    dwCleanup
}
set dwr {-setup dwRefusedSetup -cleanup dwRefusedCleanup}
set dwNs urn:ietf:params:xml:ns:xmpp-stanzas

test dispatch-a-refused-request-names-condition-and-type \
    {an error reply behind which is a stanza error has a fourth element with its condition, type and words, these absent when there are none and cut at 500 characters; the message is what it was (issue #156)} \
    {*}$dwr -body {
        ::tacky::core::wire::dispatch {["disco","info",{"acc":"a@b","jid":"c.d"},1]}
        dwRefuse info.example auth [list [j text -ns $dwNs -body "Not possible here"] [j forbidden -ns $dwNs]]
        ::tacky::core::wire::dispatch {["disco","info",{"acc":"a@b","jid":"c.d"},2]}
        dwRefuse info.example "" {}
        ::tacky::core::wire::dispatch {["disco","info",{"acc":"a@b","jid":"c.d"},3]}
        dwRefuse info.example wait [list [j resource-constraint -ns $dwNs] [j text -ns $dwNs -body " \n "]]
        ::tacky::core::wire::dispatch {["disco","info",{"acc":"a@b","jid":"c.d"},4]}
        dwRefuse info.example wait [list [j resource-constraint -ns $dwNs] [j text -ns $dwNs -body [string repeat x 9000]]]
        regexp {"text":"(x*)"} [lindex $::dwFrames 3] -> cut
        list {*}[lrange $::dwFrames 0 1] [string match "*resource-constraint*" [lindex $::dwFrames 2]] \
            [string match "*\"text\":*" [lindex $::dwFrames 2]] [string length $cut]
    } -result {{["error",1,"Not possible here",{"condition":"forbidden","type":"auth","text":"Not possible here"}]} {["error",2,"unknown",{"condition":"unknown","type":""}]} 1 0 500}

test dispatch-a-host-that-did-not-ask-gets-three-elements \
    {without -error-detail an error reply is what it was before 1.5.0, whatever is behind it: a reader that takes exactly three (anotherim-js) goes on working} \
    {*}$dwr -body {
        set ::tacky::core::wire::error_detail 0
        ::tacky::core::wire::dispatch {["disco","info",{"acc":"a@b","jid":"c.d"},1]}
        dwRefuse info.example auth [list [j text -ns $dwNs -body "Not possible here"] [j forbidden -ns $dwNs]]
        set ::dwFrames
    } -result {{["error",1,"Not possible here"]}}

test dispatch-an-error-of-the-call-itself-has-three-elements \
    {a request refused before anything was sent, one that failed on an answer that was no error, and a call that threw while another's refusal was handled carry no condition} \
    {*}$dwr -body {
        ::tacky::core::wire::dispatch {["nope","nope",{},1]}
        ::tacky::core::wire::dispatch {["disco","items",{"acc":"a@b","jid":"c.d"},2]}
        dwRefuse items.example cancel [list [j item-not-found -ns $dwNs]]
        ::dwIq feed [j iq -type result -id [xsearch [lindex $::dwSent end] -get @id] -from info.example]
        ::tacky::core::wire::dispatch {["extdisco","fetch",{"acc":"a@b","jid":"c.d"},3]}
        dwRefuse fetch.example cancel [list [j item-not-found -ns $dwNs]]
        list {*}$::dwFrames [::tacky::xmpp::refusal::current]
    } -result {{["error",1,"unknown method: nope nope"]} {["error",2,"nothing there"]} {["error",3,"not connected"]} {}}

test dispatch-a-request-libtacky-answers-itself-names-its-condition \
    {a request given up on is answered as its peer would have, condition and type too, also to an -onerror called later (refusal kept)} \
    {*}$dwr -body {
        ::tacky::core::wire::dispatch {["disco","info",{"acc":"a@b","jid":"c.d"},1]}
        ::dwIq failAll "account closed"
        set later [::tacky::xmpp::refusal::during [j iq -type error { j error -type wait { j resource-constraint -ns $dwNs } }] \
            ::tacky::xmpp::refusal::kept {tacky emit callback <Error> -token 2 -result}]
        {*}$later "too much"
        set ::dwFrames
    } -result {{["error",1,"account closed",{"condition":"undefined-condition","type":"cancel"}]} {["error",2,"too much",{"condition":"resource-constraint","type":"wait"}]}}

# -- the library's own code (issue #156's reply, for a host that must not match words) --

test dispatch-an-errorcode-of-the-librarys-own-is-the-code \
    {an error the library raised with an errorcode of its own has its words as `code`, a refused stanza's condition beside it where a module adds one} \
    {*}$dwr -body {
        proc ::tacky::backend {module method args} {
            switch -- $method {
                info    { return -code error -errorcode {CHATS ENCRYPT} "not sent" }
                items   { return -code error -errorcode {TACKY MODULE_OFF ox} "off" }
                default {
                    ::tacky::xmpp::refusal::during [j iq -type error { j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }] \
                        ::tacky::xmpp::refusal::coded {TACKY SHARED REFUSED} {*}[dict get $args -onerror] "no"
                }
            }
        }
        ::tacky::core::wire::dispatch {["disco","info",{"acc":"a@b","jid":"c.d"},1]}
        ::tacky::core::wire::dispatch {["disco","items",{"acc":"a@b","jid":"c.d"},2]}
        ::tacky::core::wire::dispatch {["extdisco","fetch",{"acc":"a@b","jid":"c.d"},3]}
        set ::dwFrames
    } -result {{["error",1,"not sent",{"code":"CHATS ENCRYPT"}]} {["error",2,"off",{"code":"TACKY MODULE_OFF ox"}]} {["error",3,"no",{"condition":"forbidden","type":"auth","code":"TACKY SHARED REFUSED"}]}}

test dispatch-only-fixed-words-of-an-errorcode-get-out \
    {Tcl's own codes, a path, a peer's text, an address and a value in an errorcode never reach a host: the words stop at the first that is not the library's} \
    -body {
        lmap code {
            NONE {} {POSIX ENOENT {no such file or directory}} {TCL LOOKUP DICT secret} {ARITH DIVZERO {divide by zero}}
            {TACKY tacky::core::keyring::native 1 ARG} {TACKY_MEDIA webrtc {no device /dev/video0}} {TACKY XMPP FAIL forbidden auth {go away} {}}
            {TACKY SETTING INVALID omemo.mode.bob@example.com} {TACKY MESSAGE SEND_DIRECT too_large 1048576}
            {OMEMO ROOM_NOT_ELIGIBLE open anonymous} {MEGOLM ITEM keys} {MTPROTO REFUSED {a thing of theirs}}
            {CHATS ENCRYPT /home/me/file} OMEMO {OMEMO} {unbalanced "}
        } { ::tacky::xmpp::refusal::code $code }
    } -result {{} {} {} {} {} {} {} {TACKY XMPP FAIL} {TACKY SETTING INVALID} {TACKY MESSAGE SEND_DIRECT too_large} {OMEMO ROOM_NOT_ELIGIBLE open anonymous} {MEGOLM ITEM} {MTPROTO REFUSED} {CHATS ENCRYPT} {} {} {}}
