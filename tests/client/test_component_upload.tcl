# `tacky::xmpp::component upload` (tacky/xmpp/services/component/upload.tcl): XEP-0363
# slots for a component against fakepeer.tcl's listener: the service found
# among its addresses, slots waiting for it and for the stream, asked for again
# when the stream took them, and a service whose answers are not to be trusted.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::component
package require tacky::fakepeer

interp alias {} C {} tacky::xmpp::component
set FORM {<x xmlns='jabber:x:data' type='result'><field var='FORM_TYPE' type='hidden'><value>urn:xmpp:http:upload:0</value></field><field var='max-file-size'><value>%s</value></field></x>}

proc onEvent {h ev} { if {[dict get $ev type] in {ready error}} { incr ::[dict get $ev type] }; set ::tick 1 }
proc until {script {ms 3000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![uplevel #0 [list expr $script]]} {
        if {[clock milliseconds] > $end} { return 0 }
        set t [after 20 {set ::tick 0}]
        vwait ::tick
        after cancel $t
    }
    return 1
}
proc settle {{ms 100}} { after $ms {set ::settled 1}; vwait ::settled }

# The peer plays the services: ::at address -> the XML inside its disco#info
# answer ("" refuses), ::slot the script that answers a slot request NODE.
proc onStanza {node handled} {
    if {[dict get $node tag] ne "iq" || [dict get $node attrs type] ne "get"} return
    set a [dict get $node attrs]
    set head "id='[dict get $a id]' from='[dict get $a to]' to='[dict get $a from]'"
    if {[llength [xsearch $node request]]} {
        lappend ::asked [list [dict get $a to] [dict get $a from] [xsearch $node request -get {@filename @size @content-type}]]
        set xml [{*}$::slot $node]
        if {$xml ne ""} { after 0 [list peer send-xml [string map [list %H $head] $xml]] }
        return
    }
    if {![llength [xsearch $node query -ns http://jabber.org/protocol/disco#info]]} return
    lappend ::infos [dict get $a to]
    set in [dict getdef $::at [dict get $a to] ""]
    after 0 [list peer send-xml [expr {$in eq ""
        ? "<iq type='error' $head><error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></iq>"
        : "<iq type='result' $head><query xmlns='http://jabber.org/protocol/disco#info'>$in</query></iq>"}]]
}
proc granted {{put https://h.example/p} {get https://h.example/g} {headers ""}} {
    return "<iq type='result' %H><slot xmlns='urn:xmpp:http:upload:0'><put url='$put'>$headers</put><get url='$get'/></slot></iq>"
}
proc onSlot {name r} { dict set ::got $name $r; set ::tick 1 }

proc mk {} {
    set ::FEATURE "<feature var='urn:xmpp:http:upload:0'/>"
    set ::at [dict create up.example "$::FEATURE[format $::FORM 1000]"]
    set ::infos {}; set ::asked {}; set ::got {}; set ::ready 0; set ::error 0
    set ::slot {apply {{node} { granted }}}
    fakepeer create ::peer -domain comp.example.test -component-secret s -on-stanza onStanza
    set ::H [C new -domain comp.example.test -secret s -host 127.0.0.1 -port [peer port] -command onEvent -backoff {50}]
}
proc up {{addresses up.example} args} {
    mk
    C upload $::H service $addresses {*}$args
    C connect $::H
    until {$::ready}
}
set S {-cleanup { catch {C destroy $::H}; catch {peer destroy} }}

test upload-slot {the service is found with its bound, a slot asked for as the JID named, and its addresses and headers answered} {*}$S -body {
    up
    set ::slot {apply {{node} { granted https://h.example/p https://h.example/g \
        "<header name='Authorization'>Basic x&#13;&#10;Evil: 1</header><header name='Host'>evil</header><header name='cookie'>c=1</header>" }}}
    C upload $::H slot "a b.png" 500 image/png {onSlot a} -from u@comp.example.test
    set now $::got
    until {[dict size $::got]}
    list $now [dict get $::got a] $::asked [C upload $::H limit] [C upload $::H service]
} -result {{} {ok 1 put https://h.example/p get https://h.example/g headers {Authorization {Basic xEvil: 1} cookie c=1}} {{up.example u@comp.example.test {{a b.png} 500 image/png}}} 1000 {state found jid up.example max 1000}}

test upload-addresses {the addresses are asked in turn, one that refuses or does not serve it passed over; what is not XEP-0363's form is no bound} {*}$S -body {
    up {up.example/x other.example up2.example up.example}
    dict set ::at other.example "<feature var='urn:x'/>"
    dict set ::at up2.example "$::FEATURE<x xmlns='jabber:x:data' type='result'><field var='FORM_TYPE' type='hidden'><value>urn:other</value></field><field var='max-file-size'><value>3</value></field></x>"
    until {[dict get [C upload $::H service] state] eq "found"}
    list $::infos [C upload $::H service]
} -result {{up.example/x other.example up2.example} {state found jid up2.example max {}}}

test upload-bound-nonsense {a bound that is no number is none, one without end too} {*}$S -body {
    set out {}
    foreach v [list -5 0 1e9 [string repeat 9 50000] " 77 "] {
        mk
        dict set ::at up.example "$::FEATURE[format $::FORM $v]"
        C upload $::H service up.example
        C connect $::H
        until {[dict get [C upload $::H service] state] eq "found"}
        lappend out [C upload $::H limit]
        C destroy $::H
        peer destroy
    }
    return $out
} -result {{} {} {} {} 77}

test upload-too-large {a file over the bound is refused without asking; the service's own refusal gives its bound} {*}$S -body {
    up
    set ::slot {apply {{node} { string cat {<iq type='error' %H><error type='modify'><not-acceptable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>} \
        {<text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>too big</text><file-too-large xmlns='urn:xmpp:http:upload:0'><max-file-size>400</max-file-size></file-too-large></error></iq>} }}}
    C upload $::H slot a 1001 "" {onSlot over}
    C upload $::H slot a 500 "" {onSlot refused}
    until {[dict size $::got] == 2}
    list [dict get $::got over] [dict get $::got refused] [llength $::asked] [lindex $::asked 0 2 2]
} -result {{ok 0 condition not-acceptable text {the file is larger than the service takes} max 1000} {ok 0 condition not-acceptable text {too big} max 400} 1 application/octet-stream}

test upload-hostile-slots {a slot without addresses, with one that is not https, or that could be two, is none} {*}$S -body {
    up
    set out {}
    foreach answer [list [granted "" x] [granted http://h.example/p https://h.example/g] [granted https://h.example/p file:///g] \
            [granted "https://h.example/a b"] [granted https://] [granted https://h.example/[string repeat x 9000]] \
            "<iq type='result' %H/>" "<iq type='result' %H><slot xmlns='urn:x'><put url='https://a.example'/><get url='https://a.example'/></slot></iq>"] {
        set ::slot [list apply {{a node} { return $a }} $answer]
        set ::got {}
        C upload $::H slot a 5 "" {onSlot a}
        until {[dict size $::got]}
        lappend out [dict get $::got a ok]
    }
    C upload $::H service up.example -allow-http 1
    set ::slot {apply {{node} { granted http://h.example/p http://h.example/g }}}
    set ::got {}
    C upload $::H slot a 5 "" {onSlot a}
    until {[dict size $::got]}
    lappend out [dict get $::got a ok]
} -result {0 0 0 0 0 0 0 0 1}

test upload-waits {slots asked for before the stream is up, and while the service is looked for, are all answered, once each, in order} {*}$S -body {
    mk
    C upload $::H service up.example
    foreach n {1 2 3} { C upload $::H slot f$n 5 "" [list onSlot $n] }
    settle 100
    set before $::got
    C connect $::H
    until {[dict size $::got] == 3}
    list $before [lmap a $::asked { lindex $a 2 0 }] [lmap n {1 2 3} { dict get $::got $n ok }] $::infos
} -result {{} {f1 f2 f3} {1 1 1} up.example}

test upload-lost-stream {a slot lost with its stream is asked for on the next, three times in all, then the loss is told} {*}$S -body {
    up
    set ::lose 1
    set ::slot {apply {{node} {
        if {$::lose > 0} { incr ::lose -1; after 0 {peer drop}; return "" }
        granted
    }}}
    C upload $::H slot a 5 "" {onSlot a}
    until {[dict size $::got]} 6000
    set out [list [dict get $::got a ok] [llength $::asked]]
    set ::lose 99
    set ::got {}
    set ::asked {}
    C upload $::H slot b 5 "" {onSlot b}
    until {[dict size $::got]} 6000
    lappend out [dict get $::got b condition] [llength $::asked]
} -result {1 2 disconnected 3}

test upload-timeouts {a slot has its time, asked for or not: a service that says nothing, a stream that does not come} {*}$S -body {
    mk
    C upload $::H service up.example
    C upload $::H slot a 5 "" {onSlot a} -wait 100
    until {[dict size $::got]}
    set out [dict get $::got a condition]
    C connect $::H
    set ::slot {apply {{node} { return "" }}}
    C upload $::H slot b 5 "" {onSlot b} -wait 400
    until {[dict size $::got] == 2}
    lappend out [dict get $::got b condition] [llength $::asked]
} -result {timeout timeout 1}

test upload-none {no address that serves it: the slots are refused; it is looked for again at the next stream} {*}$S -body {
    mk
    dict set ::at up.example ""
    C upload $::H service up.example
    C connect $::H
    C upload $::H slot a 5 "" {onSlot a}
    until {[dict size $::got]}
    C upload $::H slot b 5 "" {onSlot b}
    until {[dict size $::got] == 2}
    set out [list [dict get $::got a condition] [dict get $::got b condition] $::infos]
    dict set ::at up.example $::FEATURE
    set ::ready 0
    peer drop
    until {$::ready}
    C upload $::H slot c 5 "" {onSlot c}
    until {[dict size $::got] == 3}
    lappend out [dict get $::got c ok]
} -result {service-unavailable service-unavailable up.example 1}

test upload-bounded {no more than SLOTS_MAX wait; one a stanza cannot carry fails alone} {*}$S -body {
    mk
    set was $::tacky::xmpp::component::upload::SLOTS_MAX
    set ::tacky::xmpp::component::upload::SLOTS_MAX 2
    C upload $::H service up.example
    C upload $::H slot "a\u0001" 5 "" {onSlot 1}
    foreach n {2 3} { C upload $::H slot a 5 "" [list onSlot $n] }
    until {[dict size $::got]}
    set out [list [dict get $::got 3 condition]]
    set ::tacky::xmpp::component::upload::SLOTS_MAX $was
    C connect $::H
    until {[dict size $::got] == 3}
    lappend out [dict get $::got 1 ok] [dict get $::got 2 ok]
} -match glob -result {resource-constraint ? 1}

test upload-arguments {what is no address, size, sender, time or command is an error at the call} {*}$S -body {
    mk
    set out [catch {C upload $::H slot a 5 "" x}]
    C upload $::H service up.example
    foreach c {
        {service {}} {service a@@b} {service up.example -nope 1} {service up.example -allow-http perhaps}
        {slot {} 5 {} x} {slot a 0 {} x} {slot a -1 {} x} {slot a ten {} x} {slot a 5 {} {}}
        {slot a 5 {} x -from u@other.example} {slot a 5 {} x -wait 0} {slot a 5} {limit x} {nothing}
    } { lappend out [catch {C upload $::H {*}$c} e o]; lappend codes [dict get $o -errorcode] }
    list $out [lsort -unique $codes]
} -result {{1 1 1 1 1 1 1 1 1 1 1 1 1 1 1} {{TACKY COMPONENT ARG}}}

test upload-destroy {a component that goes takes its waiting slots along, unanswered, and leaves no timer} {*}$S -body {
    mk
    C upload $::H service up.example
    C upload $::H slot a 5 "" {onSlot a}
    set h $::H
    C destroy $::H
    settle 100
    list $::got [lsearch -all -inline [lmap t [tacky::clock after info] { tacky::clock after info $t }] *$h*] \
        [info exists ::tacky::xmpp::component::upload::U($h)]
} -result {{} {} 0}
