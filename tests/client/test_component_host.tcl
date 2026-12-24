# tacky::xmpp::component's commands for a host that puts itself between the
# package and its stream (since 1.5.0): two components in one process, the
# handler a route has, the disco#info as a node, registrations taken back, the
# address of a gone and a redirect, a stanza for this stream alone, and the
# addressing of messages and presences; against fakepeer.tcl's listener.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::component
package require tacky::fakepeer

set INFO http://jabber.org/protocol/disco#info
set ITEMS http://jabber.org/protocol/disco#items
interp alias {} C {} tacky::xmpp::component

proc onEvent {h ev} {
    dict lappend ::events $h $ev
    set ::tick 1
}
proc settle {{ms 100}} {
    after $ms {set ::settled 1}
    vwait ::settled
}
# Until H has had an event of TYPE; how many it had.
proc had {h type {ms 3000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while 1 {
        set n 0
        foreach ev [dict getdef $::events $h {}] { if {[dict get $ev type] eq $type} { incr n } }
        if {$n || [clock milliseconds] > $end} { return $n }
        set t [after 20 {set ::tick 0}]
        vwait ::tick
        after cancel $t
    }
}
proc forget {h} { dict set ::events $h {} }

# A component of DOMAIN on a peer of its own, PEER.
proc mk {peer domain args} {
    fakepeer create ::$peer -domain $domain -component-secret s-$domain
    C new -domain $domain -secret s-$domain -host 127.0.0.1 -port [$peer port] -command onEvent -backoff {50} {*}$args
}
proc ready {peer h} {
    C connect $h
    had $h ready
    $peer wait ready 2000
    settle 50
    $peer forget
    forget $h
}
proc up {args} {
    set ::H [mk peer comp.example.test {*}$args]
    ready peer $::H
}
# What PEER gets next.
proc got {{peer peer} {ms 2000}} { lindex [$peer wait stanza $ms] 1 }
proc ask {xml {peer peer}} {
    $peer send-xml $xml
    got $peer
}
proc iq {ns args} {
    set a [dict merge {to comp.example.test from ann@a.example/x type get id q1 node ""} $args]
    dict with a {}
    return "<iq type='$type' id='$id' from='$from' to='$to'><query xmlns='$ns'[expr {$node eq "" ? "" : " node='$node'"}]/></iq>"
}
proc features {node} { xsearch $node query feature -gather @var }

set S {-setup { set ::events {}; set ::H "" } -cleanup {
    foreach h [array names ::tacky::xmpp::component::State] { catch {C destroy $h} }
    foreach p {peer peer2} { catch {$p destroy} }
}}

# -- two components in one process -----------------------------------------------------

test component-two-names {two components in one process: each gets its own stanzas and answers, and the package answers each under the name that was asked} {*}$S -body {
    set a [mk peer a.example.test -name A]
    set b [mk peer2 b.example.test -name B]
    ready peer $a
    ready peer2 $b
    C disco $a feature urn:only:a
    C disco $a serve ping
    C disco $b serve ping
    set out {}
    foreach {p d} {peer a.example.test peer2 b.example.test} {
        set info [ask [iq $::INFO to $d id same] $p]
        set pong [ask "<iq type='get' id='p' from='ann@a.example/x' to='$d'><ping xmlns='urn:xmpp:ping'/></iq>" $p]
        lappend out [dict get $info attrs from] [xsearch $info query identity -get @name] \
            [expr {"urn:only:a" in [features $info]}] [dict get $pong attrs from] [dict get $pong attrs type]
    }
    # One id at both, answered crosswise: each hears its own.
    set ::answers {}
    foreach {h d} [list $a a.example.test $b b.example.test] {
        C request $h [j iq -type get -to srv.example -id one { j query -ns urn:q }] \
            -command [list apply {{d r} { lappend ::answers $d [xsearch [dict get $r node] query -get body]; set ::tick 1 }} $d]
    }
    got peer; got peer2
    foreach {p d} {peer2 b.example.test peer a.example.test} {
        $p send-xml "<iq type='result' id='one' from='srv.example' to='$d'><query xmlns='urn:q'>$d</query></iq>"
        $p send-xml "<message from='ann@a.example' to='x@$d'><body>$d</body></message>"
    }
    settle 200
    lappend out {*}[lsort $::answers] [had $a message 0] [had $b message 0] \
        [xsearch [dict get [lsearch -inline [dict get $::events $b] *message*] node] body -get body]
} -result {a.example.test A 1 a.example.test result b.example.test B 0 b.example.test result a.example.test a.example.test b.example.test b.example.test 1 1 b.example.test}

test component-two-ends {one's lost stream, reconnect, close and destroy leave the other's stream, requests, timers and handlers as they are} {*}$S -body {
    set a [mk peer a.example.test]
    set b [mk peer2 b.example.test]
    ready peer $a
    ready peer2 $b
    foreach h [list $a $b] {
        C handle $h iq get urn:q {apply {{h req} { C reply $h $req [j query -ns urn:q] }}}
    }
    set ::late {}
    C request $b [j iq -type get -to srv.example -id wait { j query -ns urn:q }] \
        -command {apply {{r} { lappend ::late [dict get $r ok] }}} -timeout 60000
    got peer2
    set out {}
    set alive {{b} {
        set n [ask [iq urn:q to b.example.test] peer2]
        list [dict get $n attrs type] [dict get [C status $b] state] [dict get [C status $b] requests] [llength $::late]
    }}
    peer drop
    lappend out [expr {[had $a error] > 0}] [apply $alive $b]
    had $a ready
    lappend out [dict get [ask [iq urn:q to a.example.test]] attrs type] [apply $alive $b]
    C close $a
    lappend out [apply $alive $b]
    C destroy $a
    settle 100
    lappend out [apply $alive $b] [had $b disconnected 0] [had $b error 0]
    peer2 send-xml "<iq type='result' id='wait' from='srv.example' to='b.example.test'/>"
    settle 100
    lappend out $::late
} -result {1 {result connected 1 0} result {result connected 1 0} {result connected 1 0} {result connected 1 0} 0 0 1}

# -- handler ---------------------------------------------------------------------------

test component-handler {the handler a route has is read, the package's own too, and called for what is not the host's: its answer and its refusal go out as if it had been asked} {*}$S -body {
    up
    set prev [C handler $::H iq get $::ITEMS]
    set out [list [C handler $::H iq get urn:none] [C handler $::H message] [expr {$prev ne ""}]]
    C handle $::H iq get $::ITEMS [list apply {{prev h req} {
        if {[xsearch $req query -get @node] ne "mine"} { return [{*}$prev $h $req] }
        C reply $h $req [j query -ns http://jabber.org/protocol/disco#items { j item -jid mine.example }]
    }} $prev]
    C handle $::H message {hears it}
    lappend out [C handler $::H message]
    foreach node {mine "" nosuch} {
        set n [ask [iq $::ITEMS node $node]]
        lappend out [dict get $n attrs type] [xsearch $n query item -gather @jid]
    }
    lappend out [dict get [::tacky::xmpp::stanza_error $n] condition]
    C unhandle $::H message
    lappend out [C handler $::H message]
    foreach args {{iq get} {message x} {pubsub}} { lappend out [catch {C handler $::H {*}$args} e o] [dict get $o -errorcode] }
    return $out
} -result {{} {} 1 {hears it} result mine.example result {} error {} item-not-found {} 1 {TACKY COMPONENT ARG} 1 {TACKY COMPONENT ARG} 1 {TACKY COMPONENT ARG}}

# -- disco ------------------------------------------------------------------------------

test component-disco-query {the disco#info the package answers, as a node: what a requester gets, with a node's too, an unknown node an error} {*}$S -body {
    up -name Gate
    C disco $::H feature urn:b
    C disco $::H identity automation bot -node N
    set wire [lindex [xsearch [ask [iq $::INFO]] query] 0]
    set own [C disco $::H query]
    list [expr {[features [j x { j #as-is $own }]] eq [xsearch $wire feature -gather @var]}] \
        [xsearch $own identity -gather {@category @type @name}] [dict get $own ns] \
        [xsearch [C disco $::H query -node N] -get @node] [xsearch [C disco $::H query -node N] identity -get @type] \
        [catch {C disco $::H query -node none} e o] [dict get $o -errorcode]
} -result {1 {{component generic Gate}} http://jabber.org/protocol/disco#info N bot 1 {TACKY COMPONENT ARG}}

test component-disco-by-asker {a disco#info that depends on who asks: a handler of the host's round the package's, its answer the package's own with a feature more, in order; the policy is asked for what is passed on} {*}$S -body {
    set ::asked 0
    up -answer-policy {apply {{args} { incr ::asked; return serve }}}
    C disco $::H feature urn:a
    C disco $::H feature urn:c
    set prev [C handler $::H iq get $::INFO]
    C handle $::H iq get $::INFO [list apply {{prev h req} {
        if {[jid bare [dict get $req attrs from]] ne "boss@a.example" || [xsearch $req query -get @node] ne ""} {
            return [{*}$prev $h $req]
        }
        C reply $h $req [C disco $h query -features {urn:b urn:a}]
    }} $prev]
    set out {}
    foreach from {boss@a.example/x ann@a.example/x} {
        lappend out [lsearch -all -inline [features [ask [iq $::INFO from $from]]] urn:*] $::asked
    }
    return $out
} -result {{urn:a urn:b urn:c} 0 {urn:a urn:c} 1}

test component-disco-alias {a node made an alias answers as the component itself, now and after a change, until it is taken back} {*}$S -body {
    up
    C disco $::H alias http://gate.example#ver1
    C disco $::H feature urn:later
    set n [ask [iq $::INFO node http://gate.example#ver1]]
    C disco $::H unalias http://gate.example#ver1
    list [xsearch $n query -get @node] [expr {"urn:later" in [features $n]}] \
        [dict get [ask [iq $::INFO node http://gate.example#ver1]] attrs type] [catch {C disco $::H alias ""}]
} -result {http://gate.example#ver1 1 error 1}

test component-disco-remove {a form, an identity, a feature and a node's items are taken back alone, others stay, one not there is no error} {*}$S -body {
    up
    foreach t {urn:f1 urn:f2} {
        C disco $::H form [dict create type result fields [list [dict create var FORM_TYPE type hidden value [list $t]]]]
    }
    C disco $::H identity gateway sms
    C disco $::H identity automation bot
    C disco $::H items {{jid a.example}} -node N
    C disco $::H feature urn:x -node N
    C disco $::H remove form urn:f1
    C disco $::H remove form urn:none
    C disco $::H remove identity gateway sms
    C disco $::H remove items -node N
    set q [C disco $::H query]
    set out [list [xsearch $q x field value -gather body] [xsearch $q identity -gather @type] \
        [xsearch [ask [iq $::ITEMS node N]] query item -gather @jid]]
    foreach args {{form} {identity gateway} {form urn:x -nod N} {forms x}} {
        lappend out [catch {C disco $::H remove {*}$args} e o] [dict get $o -errorcode]
    }
    return $out
} -result {urn:f2 bot {} 1 {TACKY COMPONENT ARG} 1 {TACKY COMPONENT ARG} 1 {TACKY COMPONENT ARG} 1 {TACKY COMPONENT ARG}}

test component-disco-serve {ping, version and time are served and advertised by a public command, and taken back} {*}$S -body {
    up
    set out [dict get [ask [iq jabber:iq:version]] attrs type]
    C disco $::H serve version -name Gate -version 7
    set n [ask [iq jabber:iq:version]]
    lappend out [xsearch $n query name -get body] [xsearch $n query version -get body] \
        [expr {"jabber:iq:version" in [xsearch [C disco $::H query] feature -gather @var]}]
    C disco $::H unserve version
    lappend out [dict get [ask [iq jabber:iq:version]] attrs type] \
        [catch {C disco $::H serve coffee}] [catch {C disco $::H serve version -nope 1} e o] [dict get $o -errorcode]
} -result {error Gate 7 1 error 1 1 {TACKY COMPONENT ARG}}

# -- gone and redirect -------------------------------------------------------------------

test component-error-uri {the new address of a gone and a redirect is the text of the condition: a JID as its xmpp: URI, escaped, a URI as it is; by error and by fail} {*}$S -body {
    up
    set ::uri ""
    C handle $::H iq get urn:e {apply {{h req} { C error $h $req gone -uri $::uri -text moved }}}
    C handle $::H iq get urn:f {apply {{h req} { C fail redirect -uri $::uri }}}
    C handle $::H iq get urn:g {apply {{h req} { ::tacky::xmpp::fail gone -uri $::uri }}}
    set out {}
    foreach {ns uri} {
        urn:e room@muc.example urn:f "room@muc.example/a b?c%" urn:g xmpp:room@muc.example?join
        urn:e https://new.example/x?a=b&c=d urn:f été@exemple.fr
    } {
        set ::uri $uri
        set n [ask [iq $ns]]
        lappend out [xsearch $n error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get {tag body}] [xsearch $n error text -get body]
    }
    return $out
} -result {{gone xmpp:room@muc.example} moved {redirect xmpp:room@muc.example/a%20b%3Fc%25} {} {gone xmpp:room@muc.example?join} {} {gone https://new.example/x?a=b&c=d} moved {redirect xmpp:été@exemple.fr} {}}

test component-error-uri-refused {an address that is neither, and one for another condition, is an error at the call} -body {
    set out {}
    foreach {cond uri} [list gone {} gone "a b@c" gone "https://x y" gone "xmpp:<x>" redirect "x@y\nz" \
            redirect [string repeat a 9000] item-not-found room@muc.example] {
        lappend out [catch {C fail $cond -uri $uri} e o] [lindex [dict get $o -errorcode] 2]
        lappend out [catch {::tacky::xmpp::fail $cond -uri $uri} e o] [lindex [dict get $o -errorcode] 2]
    }
    return $out
} -result {1 FAIL 1 FAIL 1 ARG 1 ARG 1 ARG 1 ARG 1 ARG 1 ARG 1 ARG 1 ARG 1 ARG 1 ARG 1 ARG 1 ARG}

# -- a stanza for this stream alone ---------------------------------------------------------

test component-send-once {-queue 0: 1 on a ready stream, 0 before the first, during a handshake and after a close, and what got 0 is never sent; without it a stanza waits} {*}$S -body {
    set ::H [mk peer comp.example.test]
    set msg {{n} { j message -to a@b.example -id $n }}
    set out [C send $::H [apply $msg down] -queue 0]
    # The handshake is not over: connected, not ready.
    C connect $::H
    lappend out [C send $::H [apply $msg dialling] -queue 0] [C send $::H [apply $msg kept]] \
        [C send $::H [apply $msg kept2] -queue 1]
    had $::H ready
    lappend out [C send $::H [apply $msg up] -queue 0]
    settle 200
    C close $::H
    lappend out [C send $::H [apply $msg closed] -queue 0]
    C connect $::H
    settle 300
    lappend out [lmap e [lsearch -all -inline -index 0 [peer events] stanza] { xsearch [lindex $e 1] -get @id }]
    lappend out [catch {C send $::H [apply $msg x] -queue maybe}] [catch {C send $::H [apply $msg x] -nope 1}] \
        [catch {C send $::H [j message] -queue 0}]
} -result {0 0 {} {} 1 0 {kept kept2 up} 1 1 1}

test component-send-once-behind {one that got 1 but had to wait behind a full stream goes with that stream: the next one sends what was to be kept, and not it} {*}$S -body {
    up
    # A stream that takes nothing more just now.
    rename ::tacky::xmpp::session::session::Queued Queued.was
    proc ::tacky::xmpp::session::session::Queued {S} { return 99999999 }
    set out [C send $::H [j message -to a@b.example -id once] -queue 0]
    C send $::H [j message -to a@b.example -id kept]
    peer drop
    had $::H error
    rename ::tacky::xmpp::session::session::Queued {}
    rename Queued.was ::tacky::xmpp::session::session::Queued
    had $::H ready
    settle 200
    lappend out [lmap e [lsearch -all -inline -index 0 [peer events] stanza] { xsearch [lindex $e 1] -get @id }] \
        [dict get [C status $::H] pending]
} -result {1 kept 0}

# -- the addressing of messages and presences --------------------------------------------------

test component-addressing {a message or presence not to the component is handed over, marked or dropped as -addressing says; its own never are} {*}$S -body {
    set out {}
    foreach how {deliver mark drop} {
        up -addressing $how
        foreach to {comp.example.test x@comp.example.test/r other.example.test x@sub.comp.example.test ""} {
            peer send-xml "<message from='a@b.example' [expr {$to eq "" ? "" : "to='$to'"}] id='$to'/>"
        }
        peer send-xml "<presence from='a@b.example' to='other.example.test' id='p'/>"
        settle 200
        lappend out [lmap ev [dict get $::events $::H] {
            if {[dict get $ev type] ni {message presence}} continue
            string cat [xsearch [dict get $ev node] -get @id] [expr {[dict exists $ev node misaddressed] ? "!" : ""}]
        }]
        C destroy $::H
        peer destroy
    }
    lappend out [catch {mk peer comp.example.test -addressing maybe}]
} -result {{comp.example.test x@comp.example.test/r other.example.test x@sub.comp.example.test {} p} {comp.example.test x@comp.example.test/r other.example.test! x@sub.comp.example.test! ! p!} {comp.example.test x@comp.example.test/r} 1}
