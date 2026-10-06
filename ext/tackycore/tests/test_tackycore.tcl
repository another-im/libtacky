# Test of the tackycore extension under tclsh 9: the binding -- two commands
# and a lifecycle -- not the core under it, whose own suites are
# another-tacky/tacky-core/tests. Plain asserts like the sibling suites.
# Self-contained: the XMPP peer is peer.tcl beside this file (on
# loopback in this interpreter's event loop).
#
# Covered: the command surface and its errors, frames both ways as text
# (UTF-8 at the boundary, a frame that is none refused), replies, delivery on
# the Tcl event loop in batches with the loop's timers served between them,
# a poll-only handle (a session's frames waiting for poll), `durable` and the acks it releases, the settings object
# from the conn options (the checks the session extension's configure had
# until 2026-09-29), the node tree both ways (`tree`, `decode`, the JSON
# parser's escapes and refusals), an XMPP account end to end, destroying a
# handle from inside its own callback, and deleting an interpreter with live
# ones.
#
# Usage: tclsh9.0 test_tackycore.tcl /path/to/_build/ext/tackycore
set extdir [file normalize [lindex $argv 0]]
lappend auto_path $extdir
package require tackycore
package require json
package require json::write
source [file join [file dirname [file normalize [info script]]] peer.tcl]

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc errname {script} {
    if {[catch [list uplevel 1 $script] msg]} {
        if {[lindex $::errorCode 0] eq "ATCL"} { return [lindex $::errorCode 3] }
        return TCL
    }
    return OK
}
proc errmsg {script} {
    if {[catch [list uplevel 1 $script] msg]} { return $msg }
    return ""
}

# -- frames -----------------------------------------------------------------
# A request frame from a method and a JSON args text; a token makes it a request.
proc req {method args_json {tok ""}} {
    if {$tok eq ""} { return "\[\"core\",[::json::write string $method],$args_json\]" }
    return "\[\"core\",[::json::write string $method],$args_json,$tok\]"
}
proc js {s} { ::json::write string $s }

# -- delivery capture -------------------------------------------------------
set ::frames {}
set ::cursor 0
set ::tick 0
proc on_frame {tag handle frame} {
    lappend ::frames [list $tag $handle $frame [::json::json2dict $frame]]
    set ::tick 1
    if {[info exists ::hook]} { uplevel #0 $::hook [list $handle $frame] }
}
# The next delivered frame (parsed) for which `pred` (a lambda on the parsed
# list) is true, from the cursor on; "" after the timeout.
proc wait_frame {pred {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while 1 {
        for {set i $::cursor} {$i < [llength $::frames]} {incr i} {
            set f [lindex $::frames $i 3]
            if {[apply [list f $pred] $f]} {
                set ::cursor [expr {$i + 1}]
                return $f
            }
        }
        set left [expr {$end - [clock milliseconds]}]
        if {$left <= 0} { return "" }
        set tid [after [expr {min($left, 50)}] {set ::tick 0}]
        vwait ::tick
        after cancel $tid
    }
}
proc wait_event {name acc {timeout 5000}} {
    wait_frame [format {expr {[lindex $f 0] eq "event" && [lindex $f 2] eq {%s} && [dict get [lindex $f 3] acc] eq {%s}}} $name $acc] $timeout
}
proc wait_reply {tok {timeout 5000}} {
    wait_frame [format {expr {[lindex $f 0] in {result error} && [lindex $f 1] == %s}} $tok] $timeout
}
proc pump {ms} { after $ms {set ::pumped 1}; vwait ::pumped }

# =============================================================================
puts "-- package and command surface"
check "package version" {[package present tackycore] eq "0.1"}
check "eight commands in ::tacky::core" {[lsort [info commands ::tacky::core::*]] eq {::tacky::core::call ::tacky::core::decode ::tacky::core::destroy ::tacky::core::durable ::tacky::core::open ::tacky::core::poll ::tacky::core::settings ::tacky::core::tree}}
check "::tacky::core is an ensemble over them" {[namespace ensemble exists ::tacky::core] && [lsort [dict keys [namespace ensemble configure ::tacky::core -map]]] eq {} && [lsort [namespace eval ::tacky::core {namespace export}]] eq {call decode destroy durable open poll settings tree}}

puts "-- open"
check "open with a dangling option is wrong # args" {[string match {wrong # args*} [errmsg {tacky::core open -command}]]}
check "open refuses an unknown option" {[errname {tacky::core open -bogus x}] eq "ARG"}
check "errorcode is {ATCL tackycore <int> NAME}" {[catch {tacky::core open -bogus x}] && [lrange $::errorCode 0 1] eq {ATCL tackycore} && [string is integer [lindex $::errorCode 2]]}
check "-store is no option any more" {[errname {tacky::core open -store x}] eq "ARG"}
# Each delivery appends the event name and the frame to the prefix: one that
# is not a list would drop both and run the callback bare.
check "open refuses a -command that is not a list" {[errname [list tacky::core open -command "on_frame \{"]] eq "TCL"}
set h [tacky::core open -command {on_frame t}]
check "handle looks like tackycoreN" {[regexp {^tackycore\d+$} $h]}
set p [tacky::core open]
check "open with no options is a poll-only handle" {[regexp {^tackycore\d+$} $p] && $p ne $h}

puts "-- call and poll"
check "call is wrong # args without a frame" {[string match {wrong # args*} [errmsg {tacky::core call $h}]]}
check "call on an unknown handle is BAD_HANDLE" {[errname {tacky::core call tackycore999 {[]}}] eq "BAD_HANDLE"}
check "poll on an unknown handle is BAD_HANDLE" {[errname {tacky::core poll tackycore999}] eq "BAD_HANDLE"}
check "a request is answered at once" {[tacky::core call $h [req role {{}} 1]] eq {["result",1,{"role":"client"}]}}
check "a notify returns nothing" {[tacky::core call $h [req role {{"role":"component"}}]] eq ""}
check "and took effect" {[tacky::core call $h [req role {{}} 2]] eq {["result",2,{"role":"component"}]}}
check "an unknown method is an error reply" {[tacky::core call $h [req nope {{}} 3]] eq {["error",3,"no such method: core.nope"]}}
check "a malformed frame is answered, not raised" {[string match {\["error",null,"frame: *} [tacky::core call $h "not json"]]}
# A lone surrogate is a Tcl string but no UTF-8: the core refuses the bytes
# before it reads a frame, so this one is raised, not answered.
set lone "\[\"core\",\"role\",{\"x\":\"\uD800\"},1\]"
check "a frame that is not UTF-8 is refused as ARG" {[errname {tacky::core call $h $lone}] eq "ARG" && [errmsg {tacky::core call $h $lone}] eq "frame is not UTF-8"}
check "and the handle still answers" {[string match {\["result",8,*} [tacky::core call $h [req role {{}} 8]]]}
check "nothing waiting on the poll-only handle yet" {[tacky::core poll $p] eq ""}
tacky::core call $p [req account.connect {{"acc":"nobody"}}]
set f [::json::json2dict [tacky::core poll $p]]
check "a failed notify is an Error event, polled" {[lrange $f 0 2] eq {event core Error} && [dict get [lindex $f 3] message] eq "no such account: nobody"}
check "and nothing after it" {[tacky::core poll $p] eq ""}
pump 50
check "the poll-only handle delivered nothing" {[llength $::frames] == 0}

puts "-- text crosses as UTF-8"
set odd "h\u00E9llo \U0001F600 \u4E2D \"q\" \\ nul\u0000end"
set r [tacky::core call $h [req account.add "{\"acc\":[js $odd],\"kind\":\"xmpp\",\"config\":{\"domain\":\"x\"}}" 4]]
check "an account name with every awkward character comes back identical" {[dict get [lindex [::json::json2dict $r] 2] acc] eq $odd}
check "and is listed" {[dict get [lindex [lindex [::json::json2dict [tacky::core call $h [req account.list {{}} 5]]] 2] 0] acc] eq $odd}
tacky::core call $h [req account.remove "{\"acc\":[js $odd]}" 6]
tacky::core call $h [req role {{"role":"client"}}]

# =============================================================================
# The conversions a Tcl caller speaks frames with. `settings` is the option
# vocabulary the session extension's configure took until 2026-09-29, with its checks.
puts "-- settings"
proc settings {args} { ::json::json2dict [tacky::core settings {*}$args] }
check "settings with no options wants -domain" {[errname {tacky::core settings}] eq "ARG" && [string match {*-domain is required*} [errmsg {tacky::core settings}]]}
check "a dangling option is wrong # args" {[string match {wrong # args*} [errmsg {tacky::core settings -domain}]]}
check "settings needs -domain" {[errname {tacky::core settings -host x}] eq "ARG"}
check "empty -domain is refused" {[errname {tacky::core settings -domain ""}] eq "ARG"}
check "the device and FAST options are accepted" {[errname {tacky::core settings -domain example.test \
    -user-agent-id 0f3c2a4e-7b1d-4c6e-9a2f-1b2c3d4e5f60 -device-name bench \
    -fast-token tok -fast-token-mechanism HT-SHA-256-NONE -fast-request-mechanism HT-SHA-256-NONE}] eq "OK"}
check "and land in the object" {[dict get [settings -domain d -fast-token tok -fast-token-mechanism M -device-name bench] fast_token] eq "tok" && [dict get [settings -domain d -device-name bench] device_name] eq "bench"}
check "a token without its mechanism is not sent" {![dict exists [settings -domain d -fast-token tok] fast_token]}
check "the token's count, expiry and invalidate travel with it" {[dict get [settings -domain d -fast-token tok -fast-token-mechanism M -fast-token-count 7 -fast-token-expiry 2036-01-01T00:00:00Z -fast-token-invalidate 1] fast_token_count] == 7
    && [dict get [settings -domain d -fast-token tok -fast-token-mechanism M -fast-token-expiry 2036-01-01T00:00:00Z] fast_token_expiry] eq "2036-01-01T00:00:00Z"
    && [dict get [settings -domain d -fast-token tok -fast-token-mechanism M -fast-token-invalidate yes] fast_token_invalidate] eq "true"}
check "an empty count, expiry or invalidate is none" {![dict exists [settings -domain d -fast-token tok -fast-token-mechanism M -fast-token-count "" -fast-token-expiry "" -fast-token-invalidate 0] fast_token_count]
    && ![dict exists [settings -domain d -fast-token tok -fast-token-mechanism M -fast-token-expiry ""] fast_token_expiry]
    && ![dict exists [settings -domain d -fast-token tok -fast-token-mechanism M] fast_token_invalidate]}
check "a count that is not one is refused" {[errname {tacky::core settings -domain d -fast-token-count -1}] eq "ARG" && [errname {tacky::core settings -domain d -fast-token-count 4294967296}] eq "ARG" && [errname {tacky::core settings -domain d -fast-token-count x}] eq "TCL"}
check "an OAuth token and a discovery dial land in the object, and empty is none" {[dict get [settings -domain d -oauth-token bearer1] oauth_token] eq "bearer1"
    && [dict get [settings -domain d -oauth-discover 1] oauth_discover] eq "true"
    && ![dict exists [settings -domain d -oauth-token "" -oauth-discover 0] oauth_token]
    && ![dict exists [settings -domain d -oauth-discover 0] oauth_discover]}
check "a FAST option nobody knows is still an ARG error" {[errname {tacky::core settings -domain example.test -fast-tokn x}] eq "ARG"}
check "unknown option is ARG and named" {[errname {tacky::core settings -domain d -frob 1}] eq "ARG" && [string match {*unknown option -frob*} [errmsg {tacky::core settings -domain d -frob 1}]]}
check "-port 0 is out of range" {[errname {tacky::core settings -domain d -port 0}] eq "ARG"}
check "-port 65536 is out of range" {[errname {tacky::core settings -domain d -port 65536}] eq "ARG"}
check "-port abc is a Tcl integer error" {[errname {tacky::core settings -domain d -port abc}] eq "TCL"}
check "-tls takes starttls or direct only" {[errname {tacky::core settings -domain d -tls tlsv1}] eq "ARG" && [errname {tacky::core settings -domain d -tls direct}] eq "OK" && [errname {tacky::core settings -domain d -tls starttls}] eq "OK"}
check "-mode takes client, bare or component" {[errname {tacky::core settings -domain d -mode server}] eq "ARG" && [errname {tacky::core settings -domain d -mode bare}] eq "OK" && [dict get [settings -domain d -mode component] mode] eq "component"}
check "-autoreconnect wants a boolean" {[errname {tacky::core settings -domain d -autoreconnect maybe}] eq "TCL" && [dict get [settings -domain d -autoreconnect yes] auto_reconnect] eq "true"}
check "-allow-plain wants a boolean, and is false unless given" {[errname {tacky::core settings -domain d -allow-plain maybe}] eq "TCL" && [dict get [settings -domain d -allow-plain 1] allow_plain] eq "true" && [dict get [settings -domain d] allow_plain] eq "false"}
check "-connect-timeout refuses a negative" {[errname {tacky::core settings -domain d -connect-timeout -1}] eq "ARG" && [dict get [settings -domain d -connect-timeout 0] connect_timeout_ms] == 0}
check "the liveness knobs are milliseconds" {[dict get [settings -domain d -ack-timeout 60000 -probe-grace 1000 -resume-timeout 5000 -ping-interval 0] probe_grace_ms] == 1000 && [errname {tacky::core settings -domain d -ping-interval -5}] eq "ARG"}
check "-backoff refuses a negative" {[errname {tacky::core settings -domain d -backoff {100 -5}}] eq "ARG"}
check "-backoff refuses a non-integer" {[errname {tacky::core settings -domain d -backoff {100 x}}] eq "ARG"}
check "-backoff is a list of ms" {[dict get [settings -domain d -backoff {100 200 500}] backoff_ms] eq {100 200 500} && [dict get [settings -domain d -backoff {}] backoff_ms] eq {}}
check "nothing named is the lookup" {[dict get [settings -domain d] endpoint] eq {kind srv}}
check "a host is starttls on 5222 unless told" {[dict get [settings -domain d -host h] endpoint] eq {kind starttls host h port 5222} && [dict get [settings -domain d -host h -port 5223 -tls direct] endpoint] eq {kind directtls host h port 5223}}
check "-url is a websocket and outranks a host" {[dict get [settings -domain d -url wss://example.test/ws -host h] endpoint] eq {kind websocket url wss://example.test/ws}}
check "credentials, and no resource is null" {[dict get [settings -domain d -username u -password p] username] eq "u" && [dict get [settings -domain d] resource] eq "null" && [dict get [settings -domain d -resource r] resource] eq "r"}
set capem "-----BEGIN CERTIFICATE-----\nAAECAwQF\n-----END CERTIFICATE-----\n"
check "-tls-ca-pem is carried, and empty is none" {[dict get [settings -domain d -tls-ca-pem $capem] tls_extra_roots_pem] eq $capem && ![dict exists [settings -domain d -tls-ca-pem ""] tls_extra_roots_pem]}
check "awkward text survives into the JSON" {[dict get [settings -domain d -password $odd] password] eq $odd}
set pinned [settings -domain d -tls-overrides [list [dict create host d sha256 AB:CD ignore_until 9] [dict create host up.d]]]
check "-tls-overrides carries each host with its pin and its end" {[dict get $pinned tls_overrides] eq {{host d sha256 AB:CD ignore_until 9} {host up.d}} && ![dict exists [settings -domain d -tls-overrides {}] tls_overrides]}
check "-tls-overrides refuses an entry with no host" {[errname {tacky::core settings -domain d -tls-overrides {{sha256 AB}}}] eq "ARG" && [string match {*names no host*} [errmsg {tacky::core settings -domain d -tls-overrides {{sha256 AB}}}]]}
check "-tls-overrides wants a whole ignore_until" {[errname {tacky::core settings -domain d -tls-overrides {{host d ignore_until soon}}}] eq "TCL" && [errname {tacky::core settings -domain d -tls-overrides {{host d ignore_until -1}}}] eq "ARG"}
check "-tls-overrides that is not a list of dicts is Tcl's error" {[errname {tacky::core settings -domain d -tls-overrides {{host}}}] eq "TCL"}
# The parser the core runs refuses what the options could not say wrong.
set tc [tacky::core open]
tacky::core call $tc [req account.add {{"acc":"k","kind":"xmpp"}} 1]
set r [::json::json2dict [tacky::core call $tc [req account.configure "{\"acc\":\"k\",\"config\":[tacky::core settings -domain d -tls-ca-pem "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----\n"]}" 2]]]
check "a key is not a trust anchor: the core says so" {[lindex $r 0] eq "error" && [string match {tls_extra_roots_pem:*} [lindex $r 2]]}
set r [::json::json2dict [tacky::core call $tc [req account.configure "{\"acc\":\"k\",\"config\":[tacky::core settings -domain d -host h -port 5 -username u]}" 3]]]
check "a good settings object configures" {[lindex $r 0] eq "result"}
set r [::json::json2dict [tacky::core call $tc [req account.configure "{\"acc\":\"k\",\"config\":[tacky::core settings -domain d -tls-overrides {{host d sha256 AB:CD}}]}" 4]]]
check "a fingerprint that is not SHA-256 is the core's refusal" {[lindex $r 0] eq "error" && [string match {*not a SHA-256 fingerprint*} [lindex $r 2]]}
tacky::core destroy $tc

puts "-- tree and decode"
set n {tag message ns jabber:client attrs {to a@b id 7 {http://www.w3.org/XML/1998/namespace lang} en} body {} tail {} children {{tag body ns {} attrs {} body hi tail {} children {}}}}
set t [::json::json2dict [tacky::core tree $n]]
check "tree writes the JSON tree" {[dict get $t tag] eq "message" && [lindex [dict get $t attrs] 0] eq {to a@b} && [lindex [dict get $t children] 0 1] eq "body"}
check "a namespaced attribute is a triple" {{http://www.w3.org/XML/1998/namespace lang en} in [dict get $t attrs]}
check "-xml:lang is the xml namespace" {{http://www.w3.org/XML/1998/namespace lang fr} in [dict get [::json::json2dict [tacky::core tree {tag x attrs {xml:lang fr}}]] attrs]}
check "tree refuses a node without a tag" {[errmsg {tacky::core tree {ns x}}] eq "node has no tag" && [errmsg {tacky::core tree {tag {}}}] eq "node has no tag"}
check "tree refuses attrs that are not a dict" {[errname {tacky::core tree {tag a attrs {x}}}] eq "TCL"}
check "tree refuses children that are not a list" {[errname [list tacky::core tree [list tag a children "\{"]]] eq "TCL"}
check "tree refuses a non-dict node" {[errname {tacky::core tree "\{"}] eq "TCL"}
set deep {tag leaf}
for {set i 0} {$i < 210} {incr i} { set deep [list tag n children [list $deep]] }
check "210 levels are refused before any JSON is built" {[errmsg {tacky::core tree $deep}] eq "stanza tree too deep"}
set ev [tacky::core decode "\[\"event\",\"core\",\"Stanza\",{\"acc\":\"me\",\"h\":3,\"node\":[tacky::core tree $n]}\]"]
check "decode: a Stanza's node is a node dict" {[lrange $ev 0 2] eq {event core Stanza} && [dict get [lindex $ev 3] h] == 3 && [dict get [lindex $ev 3] node attrs id] eq "7" && [dict get [lindex $ev 3] node attrs {http://www.w3.org/XML/1998/namespace lang}] eq "en"}
check "and round-trips" {[dict get [lindex $ev 3] node] eq [dict create tag message ns jabber:client body {} tail {} attrs [dict get $n attrs] children [list [dict create tag body ns {} body hi tail {} attrs {} children {}]]]}
set ev [tacky::core decode "\[\"event\",\"core\",\"Acked\",{\"acc\":\"me\",\"ops\":\[1,2\],\"stanzas\":\[[tacky::core tree $n],[tacky::core tree {tag iq}]\]}\]"]
check "decode: an Acked's stanzas are node dicts" {[llength [dict get [lindex $ev 3] stanzas]] == 2 && [dict get [lindex [dict get [lindex $ev 3] stanzas] 1] tag] eq "iq" && [dict get [lindex $ev 3] ops] eq {1 2}}
set ev [tacky::core decode {["event","core","Ready",{"acc":"me","jid":null,"resumed":false,"features":["urn:xmpp:sm:3"],"inline":[]}]}]
check "decode: null is empty, false is 0, arrays are lists" {[dict get [lindex $ev 3] jid] eq "" && [dict get [lindex $ev 3] resumed] == 0 && [dict get [lindex $ev 3] features] eq {urn:xmpp:sm:3}}
check "decode: an Event keeps its args as they came" {[dict get [lindex [tacky::core decode {["event","core","Event",{"acc":"a","module":"xmpp","name":"N","args":{"node":"x"}}]}] 3] args node] eq "x"}
check "decode: a reply" {[tacky::core decode {["result",4,{"did":1}]}] eq {result 4 {did 1}} && [tacky::core decode {["error",5,"no"]}] eq {error 5 no}}
check "decode: text crosses" {[lindex [tacky::core decode [tacky::core call $h [req role {{}} 7]]] 2] eq {role client}}
set notjson "\{"
check "decode refuses what is not JSON" {[errname {tacky::core decode $notjson}] eq "ARG"}
# The parser under decode (ext/common/atcl_json.h), escape by escape: the
# core's serde_json writes UTF-8 raw, but a frame from anywhere else may not.
set bs \\
set ev [tacky::core decode "\[\"a${bs}u0000b\",\"${bs}ud83d${bs}ude00\",\"${bs}uD800x\",\"${bs}uDBFF${bs}u0041\",\"${bs}/${bs}b${bs}f${bs}n${bs}r${bs}t${bs}\"${bs}${bs}\",\"${bs}u00e9${bs}u4E2D\"\]"]
check "decode: \\u0000 is a NUL inside the string" {[lindex $ev 0] eq "a\u0000b"}
check "decode: a surrogate pair is one character" {[lindex $ev 1] eq "\U0001F600" && [string length [lindex $ev 1]] == 1}
check "decode: a lone high surrogate is kept as it came" {[string length [lindex $ev 2]] == 2 && [scan [lindex $ev 2] %c] == 0xD800}
check "decode: a high surrogate before a non-low \\u stays two characters" {[lmap c [split [lindex $ev 3] ""] {scan $c %c}] eq {56319 65}}
check "decode: the one-letter escapes" {[lindex $ev 4] eq "/\b\f\n\r\t\"\\"}
check "decode: \\u in either case" {[lindex $ev 5] eq "é中"}
check "decode: whitespace between tokens" {[tacky::core decode " \[ 1 ,\n\t2\r\] "] eq {1 2}}
check "decode: true, false, null and a number" {[tacky::core decode {[true,false,null,-1.5e3]}] eq {1 0 {} -1.5e3}}
foreach {name bad msg} [list \
    "an unknown escape"          "\[\"${bs}x\"\]"   "json: bad string escape at offset 3" \
    "a \\u with a non-hex digit" "\[\"${bs}u12G4\"\]" "json: bad string escape at offset 3" \
    "a \\u cut short"            "\[\"${bs}u12\"\]"   "json: bad string escape at offset 3" \
    "a string never closed"      {["abc}            "json: bad string escape at offset 5" \
    "a backslash at the end"     "\[\"abc${bs}"     "json: bad string escape at offset 6" \
    "tru"                        {[tru]}            "json: unexpected character at offset 1" \
    "nul"                        {[nul]}            "json: unexpected character at offset 1" \
    "fals"                       {[fals]}           "json: unexpected character at offset 1" \
    "a stray character"          {[@]}              "json: unexpected character at offset 1" \
    "a missing comma in an object" {{"a":1 "b":2}}  "json: expected ',' or '\}' at offset 7" \
    "a missing comma in an array"  {[1 2]}          "json: expected ',' or '\]' at offset 3" \
    "a key without its colon"    {{"a" 1}}          "json: expected ':' at offset 5" \
    "a key that is not a string" {{1:2}}            "json: expected string at offset 1" \
    "nothing at all"             {}                 "json: unexpected end at offset 0"] {
    check "decode refuses $name, saying where" {[errname {tacky::core decode $bad}] eq "ARG" && [errmsg {tacky::core decode $bad}] eq $msg}
}
set t [::json::json2dict [tacky::core tree [list tag a body "q\"b\\s\r\t\x01\x1f\n"]]]
check "tree escapes quotes, backslashes and every control character" {[dict get $t body] eq "q\"b\\s\r\t\x01\x1f\n"}
check "and writes the controls as \\u escapes" {[string match {*"body":"q\\"b\\\\s\\r\\t\\u0001\\u001f\\n"*} [tacky::core tree [list tag a body "q\"b\\s\r\t\x01\x1f\n"]]]}
# Tcl holds U+0000 as the bytes C0 80; the tree must carry it as \u0000,
# never as a raw NUL inside the JSON string, which serde refuses.
set nulTree [tacky::core tree [list tag a body "x\u0000y" attrs [list k "\u0000"]]]
check "tree writes U+0000 as \\u0000" {[string first "\u0000" $nulTree] < 0 && [string match {*"body":"x\\u0000y"*} $nulTree] && [string match {*\["k","\\u0000"\]*} $nulTree]}
check "and the U+0000 reads back" {[dict get [::json::json2dict $nulTree] body] eq "x\u0000y"}

puts "-- durable"
set sc [tacky::core open]
check "durable is wrong # args without a handle" {[string match {wrong # args*} [errmsg {tacky::core durable}]]}
check "durable on an unknown core is BAD_HANDLE" {[errname {tacky::core durable tackycore999}] eq "BAD_HANDLE"}
check "durable on a core with no accounts is fine" {[errname {tacky::core durable $sc}] eq "OK" && [tacky::core durable $sc] eq ""}
tacky::core destroy $sc

# =============================================================================
puts "-- an XMPP account through the core"
set port [peer::start]
set x [tacky::core open -command {on_frame x}]
set cfg "{\"domain\":\"example.test\",\"endpoint\":{\"kind\":\"starttls\",\"host\":\"127.0.0.1\",\"port\":$port},\"username\":\"me\",\"password\":\"secret\",\"resource\":\"desk\",\"allow_plain\":true}"
check "account.add" {[tacky::core call $x [req account.add "{\"acc\":\"me\",\"kind\":\"xmpp\",\"config\":$cfg}" 10]] eq {["result",10,{"acc":"me","kind":"xmpp"}]}}
check "account.connect" {[tacky::core call $x [req account.connect {{"acc":"me"}} 11]] eq {["result",11,true]}}
set states {}
foreach want {connecting authenticating binding connected} {
    set ev [wait_event State me]
    lappend states [expr {$ev eq "" ? "" : [dict get [lindex $ev 3] state]}]
}
check "the states arrive on the event loop, in order" {$states eq {connecting authenticating binding connected}}
set ready [wait_event Ready me]
check "Ready with the bound JID" {$ready ne "" && [dict get [lindex $ready 3] jid] eq "me@example.test/desk"}
set node {{"tag":"message","attrs":[["id","t1"],["to","you@example.test"]],"children":[{"tag":"body","body":"hi"}]}}
set r [::json::json2dict [tacky::core call $x [req send "{\"acc\":\"me\",\"node\":$node}" 12]]]
set op [dict get [lindex $r 2] op]
set got [lindex [peer::wait stanza] 1]
check "the peer receives the tree as a stanza" {[attr $got id] eq "t1" && [dict get [child $got body] body] eq "hi"}
set ack [wait_event Acked me]
check "Acked names the op" {$ack ne "" && [dict get [lindex $ack 3] ops] eq [list $op]}
peer::send "<message xmlns='jabber:client' from='you@example.test/p' id='in1'><body>yo</body></message>"
set st [wait_event Stanza me]
check "an inbound stanza arrives with its h" {$st ne "" && [dict get [lindex $st 3] h] == 1}
peer::request-ack
check "not acked before handled" {[lindex [peer::wait ack] 1] == 0}
tacky::core call $x [req handled {{"acc":"me","h":1}}]
peer::request-ack
check "handled alone does not ack: the host has not said it is on disk" {[lindex [peer::wait ack] 1] == 0}
tacky::core durable $x
peer::request-ack
check "durable releases the ack (LOCALSTORE.md \u00a74)" {[lindex [peer::wait ack] 1] == 1}
set s [lindex [::json::json2dict [tacky::core call $x [req status {{"acc":"me"}} 13]]] 2]
check "status reports the session" {[dict get $s state] eq "connected" && [dict get $s detail sm_enabled]}
tacky::core call $x [req account.close {{"acc":"me"}}]
check "close ends the stream politely" {[peer::wait closed] ne ""}
set ev [wait_event State me]
check "and says disconnected" {$ev ne "" && [dict get [lindex $ev 3] state] eq "disconnected"}
tacky::core destroy $x

# =============================================================================
puts "-- a poll-only handle with an XMPP account"
# No command, so no wakeup is ever queued for it: the session's frames, which
# arrive from its thread and not out of a call, wait for poll.
peer::start
set po [tacky::core open]
tacky::core call $po [req account.add "{\"acc\":\"p\",\"kind\":\"xmpp\",\"config\":$cfg}" 1]
tacky::core call $po [req account.connect {{"acc":"p"}}]
set polled {}
set end [expr {[clock milliseconds] + 5000}]
while {[clock milliseconds] < $end} {
    pump 50
    while {[set f [tacky::core poll $po]] ne ""} { lappend polled [::json::json2dict $f] }
    if {[lsearch -exact -index 2 $polled Ready] >= 0} break
}
set ri [lsearch -exact -index 2 $polled Ready]
check "its session's Ready waits for poll" {$ri >= 0 && [dict get [lindex $polled $ri 3] acc] eq "p"}
check "with the account's State before it" {[set si [lsearch -exact -index 2 $polled State]] >= 0 && $si < $ri}
tacky::core destroy $po

puts "-- delivery in batches"
peer::start
set e [tacky::core open -command {on_frame e}]
tacky::core call $e [req account.add "{\"acc\":\"a\",\"kind\":\"xmpp\",\"config\":$cfg}" 20]
tacky::core call $e [req account.connect {{"acc":"a"}}]
check "the account comes up" {[wait_event Ready a] ne ""}
set before [llength $::frames]
for {set i 0} {$i < 40} {incr i} {
    peer::send "<message xmlns='jabber:client' from='you@example.test/p' id='b$i'><body>$i</body></message>"
}
set r [wait_frame {expr {[lindex $f 2] eq "Stanza" && [dict get [lindex $f 3] h] == 40}}]
check "forty stanzas, forty frames, all delivered" {$r ne "" && [llength $::frames] - $before >= 40}

puts "-- a timer between two batches"
# The flood is all in the core before the first of it is handed over (the
# hook sleeps in the first callback while the session reads the rest), and
# a timer comes due in that callback: it runs once the batch is out, not
# after the last frame -- an event queueing its own successor kept the
# queue busy and the timer out until the end.
set before [llength $::frames]
for {set i 0} {$i < 200} {incr i} {
    peer::send "<message xmlns='jabber:client' from='you@example.test/p' id='t$i'><body>$i</body></message>"
}
set ::hook {apply {{handle frame} {
    if {![string match {*"Stanza"*} $frame]} return
    unset ::hook
    after 300
    after 0 {set ::timerAt [llength $::frames]}
}}}
set r [wait_frame {expr {[lindex $f 2] eq "Stanza" && [dict get [lindex $f 3] h] == 240}}]
check "two hundred stanzas, all delivered" {$r ne "" && [llength $::frames] - $before >= 200}
# A batch or two: the order of the timer's event and the next batch's is the
# order the two sources were created in.
check "the timer ran a batch or two after the first, not after the flood" \
    {[info exists ::timerAt] && $::timerAt - $before < 64}

puts "-- destroy from inside the callback"
set ::hook {apply {{handle frame} { if {[string match {*"Stanza"*} $frame]} { tacky::core destroy $handle; unset ::hook } }}}
peer::send "<message xmlns='jabber:client' from='you@example.test/p' id='last'><body>bye</body></message>"
pump 300
check "the handle destroyed in its own callback is gone" {[errname {tacky::core poll $e}] eq "BAD_HANDLE"}
check "and destroy on it again is BAD_HANDLE" {[errname {tacky::core destroy $e}] eq "BAD_HANDLE"}

puts "-- deleting an interpreter with live handles"
peer::start
set kid [interp create]
$kid eval [list set auto_path $auto_path]
$kid eval {package require tackycore}
$kid eval [list set cfg $cfg]
$kid eval {
    set k [tacky::core open -command {apply {{h f} { incr ::seen }}}]
    tacky::core call $k "\[\"core\",\"account.add\",{\"acc\":\"k\",\"kind\":\"xmpp\",\"config\":$cfg},1\]"
    tacky::core call $k {["core","account.connect",{"acc":"k"}]}
    tacky::core open
}
pump 200
set t0 [clock milliseconds]
interp delete $kid
check "deleting it returns promptly" {[clock milliseconds] - $t0 < 2000}
pump 200
check "the parent's handles still work" {[tacky::core call $h [req role {{}} 300]] eq {["result",300,{"role":"client"}]}}

tacky::core destroy $h
tacky::core destroy $p
check "destroyed handles are gone" {[errname {tacky::core call $h {[]}}] eq "BAD_HANDLE"}
peer::stop

puts "-- settings and decode refusals"
check "-software lands in the object, empty is none" \
    {[dict get [settings -domain d -software "Tacky 1.0"] software] eq "Tacky 1.0" && ![dict exists [settings -domain d -software ""] software]}
check "-backoff that is not a list is a Tcl list error" {[errname {tacky::core settings -domain d -backoff "\{"}] eq "TCL"}
check "decode: a Stanza whose node is not a tree is refused" \
    {[errname {tacky::core decode {["event","core","Stanza",{"acc":"me","h":1,"node":[1,2,3]}]}}] eq "TCL"}
check "decode: an Acked with a stanza that is not a tree is refused" \
    {[errname {tacky::core decode {["event","core","Acked",{"acc":"me","ops":[],"stanzas":[{"tag":"iq"},[1,2,3]]}]}}] eq "TCL"}
set badlist "\[\"event\",\"core\",\"Acked\",{\"acc\":\"me\",\"ops\":\[\],\"stanzas\":\"\{\"}\]"
check "decode: an Acked whose stanzas are not a list is refused" {[errname {tacky::core decode $badlist}] eq "TCL"}
check "decode: a Stanza without a node passes through" \
    {[tacky::core decode {["event","core","Stanza",{"acc":"me","h":1}]}] eq {event core Stanza {acc me h 1}}}

puts "-- an interpreter that cannot take the ensemble"
# The init makes ::tacky::core an ensemble with `namespace`: an interpreter
# that has no such command (one a host stripped down) refuses the load with
# that error rather than half-providing the package.
set bare [interp create]
$bare eval {rename namespace {}}
set rc [catch {$bare eval [list load [file join $extdir tackycore[info sharedlibextension]] Tackycore]} msg]
check "the load fails with the error of the missing namespace command, and no package is provided" \
    {$rc == 1 && [string match {*"::namespace"*} $msg] && [$bare eval {package provide tackycore}] eq ""}
interp delete $bare

puts ""
if {$fails} { puts "$fails FAILED"; exit 1 }
puts "all ok"
