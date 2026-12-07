# The XML console of the Tcl session (tacky/xmpp/session/console.tcl): the
# redaction list, the 64 KiB cut, the backlog bounded by count and bytes,
# nothing rendered while both are off, the ring filling while the console is
# open (R23), and no credential in a console line, a kept line or a log
# (R24). The Tcl ports of the Rust session's console.rs tests (16, until 2026-10-07) and of
# session.rs's console and backlog cases (the_console_is_silent_until_turned_on,
# the_console_shows_both_ways_with_sizes_and_hides_the_credentials,
# the_console_turned_on_mid_stream_sees_what_follows,
# the_backlog_fills_while_the_console_is_off_and_emits_nothing,
# the_backlog_keeps_the_newest_within_both_bounds,
# the_backlog_and_the_console_run_together,
# a_session_with_no_backlog_and_no_console_renders_nothing).
package require tcltest
namespace import ::tcltest::*
package require tacky::sessionrig

proc ready {args} {
    set S [rig::new {*}$args]
    rig::connect
    rig::events
    rig::wire
    return $S
}
proc lines {} {
    set out {}
    foreach e [rig::events] {
        if {[dict get $e type] eq "console"} {
            lappend out [list [dict get $e dir] [dict get $e xml] [dict get $e bytes]]
        }
    }
    return $out
}
proc kept {S} {
    lmap k [tacky::xmpp::session::console_backlog $S] { list [dict get $k dir] [dict get $k xml] [dict get $k bytes] }
}
# One element through the redaction as an outbound line would be.
proc shown {xml} {
    set node [mockstream::Parse $xml]
    namespace eval ::tacky::xmpp::session::console [list set node $node]
    namespace eval ::tacky::xmpp::session::console {
        set x [Write $node]
        if {[NeedsRedaction $node]} { set x [Write [Redact $node]] }
        set x
    }
}
proc in {id} { rig::el "<message from='you@example.test/p' id='$id'><body>hi</body></message>" }

# -- the redaction list (console.rs) -------------------------------------------------

test console-sasl-auth-and-response {SASL's <auth/> and <response/> lose their payload and keep the mechanism} -body {
    set a [shown "<auth xmlns='urn:ietf:params:xml:ns:xmpp-sasl' mechanism='SCRAM-SHA-256'>biwsbj1tZSxyPXh5eg==</auth>"]
    set r [shown "<response xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>Yz1iaXdzLHI9</response>"]
    list [string match *SCRAM-SHA-256* $a] [string match {*\[redacted\]*} $a] [string match *biwsbj1t* $a] [string match *Yz1iaXdz* $r]
} -result {1 1 0 0}

test console-sasl-success-and-challenge {a <challenge/> and a <success/> read in are redacted} -body {
    list [string match *cj1hYmM* [shown "<challenge xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>cj1hYmMscz1zYWx0LGk9NDA5Ng==</challenge>"]] \
        [string match {*\[redacted\]*} [shown "<success xmlns='urn:ietf:params:xml:ns:xmpp-sasl'>dj1zaWduYXR1cmU=</success>"]]
} -result {0 1}

test console-sasl2-authenticate {SASL2's <authenticate/> keeps the user agent and the FAST count and hides the response} -body {
    set x [shown "<authenticate xmlns='urn:xmpp:sasl:2' mechanism='SCRAM-SHA-256-PLUS'><initial-response>cD10bHMtZXhwb3J0ZXIsLG49bWU=</initial-response><user-agent id='u1'><software>libtacky</software></user-agent><fast xmlns='urn:xmpp:fast:0' count='3'/></authenticate>"]
    list [string match *cD10bHMt* $x] [string match *libtacky* $x] [string match *count* $x]
} -result {0 1 1}

test console-sasl2-success {SASL2's <success/> hides the additional data, the FAST token and the resume id, and keeps the JID and the expiry} -body {
    set x [shown "<success xmlns='urn:xmpp:sasl:2'><additional-data>dj1zZXJ2ZXI=</additional-data><authorization-identifier>me@example.test/desk</authorization-identifier><token xmlns='urn:xmpp:fast:0' token='s3cr3t-t0ken' expiry='2026-12-01T00:00:00Z'/><bound xmlns='urn:xmpp:bind:0'><enabled xmlns='urn:xmpp:sm:3' id='resume-id-123' resume='true'/></bound></success>"]
    list [string match *dj1zZXJ2ZXI* $x] [string match *s3cr3t-t0ken* $x] [string match *resume-id-123* $x] \
        [string match *me@example.test/desk* $x] [string match *2026-12-01* $x]
} -result {0 0 0 1 1}

test console-resume-hides-previd {<resume/> hides previd and keeps h} -body {
    set x [shown "<resume xmlns='urn:xmpp:sm:3' h='4' previd='old-session-id'/>"]
    list [string match *old-session-id* $x] [string match "*h='4'*" $x]
} -result {0 1}

test console-password-change {a registration's <password/> is hidden and the username kept} -body {
    set x [shown "<iq xmlns='jabber:client' type='set' id='p1' to='example.test'><query xmlns='jabber:iq:register'><username>me</username><password>hunter2</password></query></iq>"]
    list [string match *hunter2* $x] [string match *>me<* $x]
} -result {0 1}

test console-private-form-fields {a form's text-private field and one named password hide their values; the username stays} -body {
    set x [shown "<iq xmlns='jabber:client' type='set' id='r1'><query xmlns='jabber:iq:register'><x xmlns='jabber:x:data' type='submit'><field var='username'><value>me</value></field><field var='old_password' type='text-private'><value>old-pw</value></field><field var='password'><value>new-pw</value></field></x></query></iq>"]
    list [string match *old-pw* $x] [string match *new-pw* $x] [string match *>me<* $x]
} -result {0 0 1}

test console-fields-named-for-a-secret {a field named for a secret hides its values whatever its type, a boolean so named does not} -body {
    set x [shown "<iq xmlns='jabber:client' type='set' id='c1' to='room@muc.example.test'><query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'><field var='muc#roomconfig_roomsecret' type='text-single'><value>room-pw</value></field><field var='Old_Password'><value>old-pw</value></field><field var='muc#roomconfig_passwordprotectedroom' type='boolean'><value>1</value></field><field var='muc#roomconfig_roomname'><value>Balcony</value></field></x></query></iq>"]
    list [string match *room-pw* $x] [string match *old-pw* $x] [string match *<value>1</value>* $x] [string match *Balcony* $x]
} -result {0 0 1 1}

test console-a-built-forms-fields-inherit-its-namespace {a form we build with j (its fields carry no namespace of their own, inheriting jabber:x:data) hides a secret field's value as a parsed one does: a push enable's secret (since 1.2.17)} -body {
    set node [j iq -type set -id e1 -to me@example.test {
        j enable -ns urn:xmpp:push:0 -jid push.example.test -node tok {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#publish-options }
                j field -var pushModule { j value -body webpush }
                j field -var secret { j value -body 1.the-secret }
            }
        }
    }]
    namespace eval ::tacky::xmpp::session::console [list set node $node]
    set x [namespace eval ::tacky::xmpp::session::console {
        set x [Write $node]
        if {[NeedsRedaction $node]} { set x [Write [Redact $node]] }
        set x
    }]
    list [string match *the-secret* $x] [string match *webpush* $x] [string match {*\[redacted\]*} $x]
} -result {0 1 1}

test console-an-invitation-uri-hides-its-token {an xmpp: URI's invitation token (XEP-0401's preauth, an ibr-token, a room's join password) is hidden in a form value, a body or an attribute, the rest of the URI kept, and the element is looked at at all (interop S13)} -body {
    set xml "<iq xmlns='jabber:client' type='result' id='i1'><command xmlns='http://jabber.org/protocol/commands' node='urn:xmpp:invite#create-account' status='completed'><x xmlns='jabber:x:data' type='result'><field var='uri'><value>xmpp:me@example.test?roster;preauth=Tok3nAbc;ibr=y</value></field></x></command></iq>"
    set x [shown $xml]
    set y [shown "<message xmlns='jabber:client' to='you@example.test' id='m2'><body>xmpp:room@muc.example.test?join;password=RoomPw9</body><reference xmlns='urn:xmpp:reference:0' type='data' uri='xmpp:me@example.test?register;ibr-token=IbrTok7'/></message>"]
    set may [namespace eval ::tacky::xmpp::session::console [list MayNeedRedaction "<message><body>xmpp:a@b?roster;PREAUTH=t</body></message>"]]
    list [string match *Tok3nAbc* $x] [string match {*;ibr=y*} $x] [string match *RoomPw9* $y] \
        [string match *IbrTok7* $y] [string match {*xmpp:room@muc.example.test?join;password=*} $y] $may
} -result {0 1 0 0 1 1}

test console-a-direct-invitations-password-is-hidden {XEP-0249's password attribute is hidden and the room kept} -body {
    set x [shown "<message xmlns='jabber:client' to='you@example.test' id='d1'><x xmlns='jabber:x:conference' jid='room@muc.example.test' password='RoomPw8'/></message>"]
    list [string match *RoomPw8* $x] [string match *room@muc.example.test* $x]
} -result {0 1}

test console-upload-slot {an upload slot's Authorization header is hidden, Expires kept} -body {
    set x [shown "<iq xmlns='jabber:client' type='result' id='s1'><slot xmlns='urn:xmpp:http:upload:0'><put url='https://up.example.test/a'><header name='Authorization'>Basic Zm9vOmJhcg==</header><header name='Expires'>Tue</header></put><get url='https://up.example.test/a'/></slot></iq>"]
    list [string match *Zm9vOmJhcg* $x] [string match *Tue* $x]
} -result {0 1}

test console-capabilities-jlog-blanks-are-hidden-too {what the log blanks the console hides too, by the same rules (audit 2026-12-07 B5): an upload slot's PUT URL (0.3 attribute, 0.2 text), XEP-0445's preauth token, XEP-0488's invitation token and revocation, a MUX join's or preview's token (built children inheriting the namespace too), XEP-0448's key and iv, a Jingle ICE password; the names around them kept} -body {
    set out {}
    foreach {xml secret keep} {
        "<slot xmlns='urn:xmpp:http:upload:0'><put url='https://up.example/SIGNEDPUT'/><get url='https://up.example/get'/></slot>" SIGNEDPUT up.example/get
        "<slot xmlns='urn:xmpp:http:upload'><put>https://up.example/SIGNEDPUT</put><get>https://up.example/get</get></slot>" SIGNEDPUT up.example/get
        "<preauth xmlns='urn:xmpp:pars:0' token='PARSTOKEN'/>" PARSTOKEN urn:xmpp:pars:0
        "<x xmlns='urn:xmpp:muc-token-invite:0' jid='room@muc.example'><token>INVITETOKEN</token></x>" INVITETOKEN room@muc.example
        "<revoke xmlns='urn:xmpp:muc-token-invite:0'>REVOKETOKEN</revoke>" REVOKETOKEN revoke
        "<join xmlns='https://ns.another.im/mux/0'><token>MUXTOKEN</token></join>" MUXTOKEN join
        "<encrypted xmlns='urn:xmpp:esfs:0' cipher='urn:xmpp:ciphers:aes-256-gcm-nopadding:0'><key>FILEKEY</key><iv>FILEIV</iv></encrypted>" FILEKEY cipher
        "<transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' ufrag='uf' pwd='ICEPWD'/>" ICEPWD uf
    } {
        set x [shown $xml]
        lappend out [list [string match *$secret* $x] [string match *$keep* $x] [string match {*\[redacted\]*} $x]]
    }
    set built [dict create tag preview ns https://ns.another.im/mux/0 attrs {} body {} tail {} \
        children [list [dict create tag token ns {} attrs {} body BUILTTOKEN tail {} children {}]]]
    namespace eval ::tacky::xmpp::session::console [list set node $built]
    lappend out [string match *BUILTTOKEN* [namespace eval ::tacky::xmpp::session::console {
        expr {[NeedsRedaction $node] ? [Write [Redact $node]] : [Write $node]}
    }]]
} -result {{0 1 1} {0 1 1} {0 1 1} {0 1 1} {0 1 1} {0 1 1} {0 1 1} {0 1 1} 0}

test console-a-plain-message-as-it-is {a message with nothing secret in it is shown as it is} -body {
    set xml "<message xmlns='jabber:client' to='you@example.test' id='m1'><body>a password is fine in a body? no: hello</body></message>"
    expr {[shown $xml] eq [tacky::core::xml::write [mockstream::Parse $xml]]}
} -result 1

test console-handshake {a component's <handshake/> is hidden} -body {
    string match *0123456789abcdef* [shown "<handshake xmlns='jabber:component:accept'>0123456789abcdef</handshake>"]
} -result 0

test console-a-redacted-password-keeps-its-children {a <password/> with a child keeps the child beside the marker} -body {
    set x [shown "<iq xmlns='jabber:client' type='set' id='p2'><query xmlns='jabber:iq:register'><password>hunter2<hint xmlns='urn:example:hint'/></password></query></iq>"]
    list [string match *hunter2* $x] [string match {*\[redacted\]*} $x] [string match "*<hint xmlns='urn:example:hint'/>*" $x]
} -result {0 1 1}

test console-a-huge-element-is-cut {past 64 KiB the text is cut at a character boundary with a marker naming the whole size, which is counted whole} -body {
    set body [string repeat é 65536]
    set xml "<message xmlns='jabber:client'><body>$body</body></message>"
    set bytes [string length [encoding convertto utf-8 $xml]]
    set t [::tacky::xmpp::session::console::Truncated $xml $bytes]
    list [expr {[string length [encoding convertto utf-8 $t]] < 65536 + 100}] \
        [string match "*of $bytes bytes shown\\\]" $t] [::tacky::xmpp::session::console::Truncated short 5]
} -result {1 1 short}

# -- the console on a session (session.rs) -------------------------------------------------

test console-silent-until-turned-on {no console line until the console is on} -body {
    set S [ready]
    tacky::xmpp::session::send $S [rig::msg m1]
    in in1
    lines
} -result {}

test console-both-ways-with-sizes {on, it shows both ways with sizes: the PLAIN payload, the resume id never; an outbound line is sized by the stream; an inbound one its own length; off is off} -body {
    set S [rig::new]
    set ::rig::Server(sid) secret-resume-id
    tacky::xmpp::session::console $S 1
    rig::connect
    set ls [lines]
    set auth [lsearch -inline -index 1 -glob $ls <auth*]
    set enabled [lsearch -inline -index 1 -glob $ls *enabled*]
    set out [list [string match {*\[redacted\]*} [lindex $auth 1]] [string match *PLAIN* [lindex $auth 1]] \
        [string match *secret-resume-id* [lindex $enabled 1]] \
        [string match *AG1lAHNlY3JldA* $ls] [llength [lsearch -all -index 1 -glob $ls <stream:stream*]]]
    rig::wire
    tacky::xmpp::session::send $S [rig::msg m1]
    set w [rig::wire]
    set m [lindex [lines] 0]
    lappend out [lindex $m 0] [expr {[lindex $m 1] eq $w}] [expr {[lindex $m 2] == [string length $w]}]
    rig::advance 100
    lappend out [lindex [lines] 0 1]
    in in1
    set l [lines]
    lappend out [llength $l] [lindex $l 0 0] [expr {[lindex $l 0 2] == [string length [lindex $l 0 1]]}]
    tacky::xmpp::session::console $S 0
    tacky::xmpp::session::send $S [rig::msg m2]
    in in2
    lappend out [lines]
} -result {1 1 0 0 2 out 1 1 {<r xmlns='urn:xmpp:sm:3'/>} 1 in 1 {}}

test console-on-mid-stream {the console turned on mid-stream sees what follows} -body {
    set S [ready]
    tacky::xmpp::session::console $S 1
    rig::el "<iq from='example.test' type='get' id='p1'><ping xmlns='urn:xmpp:ping'/></iq>"
    string match *urn:xmpp:ping* [lines]
} -result 1

test console-the-backlog-fills-while-off {the backlog keeps lines while the console is off and emits nothing: redacted, oldest first, stamped with the wall clock; asking does not take} -body {
    set S [rig::new]
    set ::rig::Server(sid) secret-resume-id
    tacky::xmpp::session::console_ring $S 1000
    rig::connect
    tacky::xmpp::session::send $S [rig::msg m1]
    in in1
    set out [list [lines]]
    set k [kept $S]
    set auth [lsearch -inline -index 1 -glob $k <auth*]
    lappend out [string match {*\[redacted\]*} [lindex $auth 1]] [string match *secret-resume-id* $k] \
        [string match *AG1lAHNlY3JldA* $k]
    set pos {}
    foreach p {<?xml id='m1' id='in1'} { lappend pos [lsearch -index 1 -glob $k *$p*] }
    lappend out [expr {[lindex $pos 0] < [lindex $pos 1] && [lindex $pos 1] < [lindex $pos 2]}]
    set last [lindex $k end]
    lappend out [lindex $last 0] [expr {[lindex $last 2] == [string length [lindex $last 1]]}]
    set ts0 [mockstream::Wall]
    mockstream::advance 7000
    in in2
    set b [tacky::xmpp::session::console_backlog $S]
    lappend out [expr {[dict get [lindex $b end] ts] - $ts0}] \
        [expr {[llength [kept $S]] == [llength $k] + 2}] [expr {[llength [kept $S]] == [llength [kept $S]]}]
} -result {{} 1 0 0 1 in 1 7000 1 1}

test console-the-backlog-keeps-the-newest-within-both-bounds {the count bounds the backlog; the byte bound evicts the oldest; a size of 0 empties it and nothing more is kept or rendered} -body {
    set S [ready]
    tacky::xmpp::session::console_ring $S 3
    foreach i {0 1 2 3 4} { in in$i }
    set k [kept $S]
    set out [list [llength $k] [string match *id='in2'* [lindex $k 0 1]] [string match *id='in4'* [lindex $k 2 1]]]
    set one [string length "<message xmlns='jabber:client' from='you@example.test/p' id='bN'><body>[string repeat y 1000]</body></message>"]
    tacky::xmpp::session::console_ring $S 100 [expr {2 * $one + $one / 2}]
    lappend out [llength [kept $S]]
    foreach i {0 1 2} {
        rig::el "<message from='you@example.test/p' id='b$i'><body>[string repeat y 1000]</body></message>"
    }
    set k [kept $S]
    set held 0
    foreach l $k { incr held [string length [lindex $l 1]] }
    lappend out [expr {$held <= 2 * $one + $one / 2}] [string match *id='b0'* $k] \
        [string match *id='b2'* [lindex $k end 1]] [llength [lsearch -all -index 1 -glob $k *id='b*]]
    tacky::xmpp::session::console_ring $S 0
    lappend out [kept $S]
    in z
    lappend out [kept $S] [lines]
} -result {3 1 1 3 1 0 1 2 {} {} {}}

test console-the-backlog-and-the-console-together {turning the console on keeps the ring, and answers it; the past is no event; the ring keeps filling, and after the console closes too} -body {
    set S [rig::new]
    tacky::xmpp::session::console_ring $S 50
    rig::connect
    in before
    set n [llength [kept $S]]
    set answered [tacky::xmpp::session::console $S 1]
    set out [list [expr {[llength $answered] == $n}] [expr {[llength [kept $S]] == $n}]]
    lines
    in during
    set l [lines]
    lappend out [llength $l] [string match *id='during'* $l] [string match *id='before'* $l] \
        [string match *id='during'* [lindex [kept $S] end 1]]
    tacky::xmpp::session::console $S 0
    in after
    lappend out [lines] [string match *id='after'* [lindex [kept $S] end 1]]
} -result {1 1 1 1 0 1 {} 1}

test console-nothing-renders-with-neither {with no backlog and no console nothing is rendered; a backlog opens the tap, the console keeps it open, both off close it} -body {
    set S [ready]
    in in1
    set tap {::tacky::xmpp::session::console::Tapping}
    set out [list [kept $S] [{*}$tap $S]]
    tacky::xmpp::session::console_ring $S 1 [expr {1 << 20}]
    lappend out [{*}$tap $S]
    tacky::xmpp::session::console $S 1
    tacky::xmpp::session::console_ring $S 0 [expr {1 << 20}]
    lappend out [{*}$tap $S]
    tacky::xmpp::session::console $S 0
    lappend out [{*}$tap $S]
} -result {{} 0 1 1 0}

test console-the-ring-rule {a line over the byte bound alone is not kept and drops nothing; count and bytes both bound it} -body {
    set S [rig::new]
    tacky::xmpp::session::console_ring $S 2 10
    foreach x {<a/> <bb/> <c/> <too-long-for-it/> } {
        ::tacky::xmpp::session::console::Line $S in $x [string length $x]
    }
    set out [list [lmap k [kept $S] {lindex $k 1}]]
    tacky::xmpp::session::console_ring $S 0 10
    lappend out [kept $S]
} -result {{<bb/> <c/>} {}}

test console-headers-and-footers {our header and the server's are shown as opening tags; the footer of a close is kept (a close says nothing more as events, its console line included, as the Rust session's did)} -body {
    set S [rig::new]
    tacky::xmpp::session::console_ring $S 10
    tacky::xmpp::session::console $S 1
    rig::open
    set l [lines]
    tacky::xmpp::session::close $S
    list [string match "<?xml version='1.0'?><stream:stream*to='example.test'*>" [lindex $l 0 1]] \
        [lindex $l 1 0] [string match "<stream:stream *from='example.test'*>" [lindex $l 1 1]] \
        [lines] [lindex [kept $S] end]
} -result {1 in 1 {} {out </stream:stream> 16}}

test console-a-component-handshake-on-the-wire-is-hidden {the handshake the session writes is never shown} -body {
    set S [rig::new -mode component -domain comp.example.test -password s3cret]
    tacky::xmpp::session::console $S 1
    tacky::xmpp::session::connect $S
    mockstream::opened [rig::h] {encrypted 0}
    mockstream::header [rig::h] {from comp.example.test id abc}
    set l [lines]
    set hs [lsearch -inline -index 1 -glob $l <handshake*]
    list [lindex $hs 0] [string match {*\[redacted\]*} [lindex $hs 1]] \
        [string match *[binary encode hex [tacky::crypto::digest sha-1 abcs3cret]]* $l]
} -result {out 1 0}

# -- R24: no credential anywhere ---------------------------------------------------------

test console-r24-nothing-secret-in-logs-or-lines {a sign-in with a password, a resume id and a FAST token in a stanza leaves none of them in a log line, a console line or a kept line} -body {
    set S [rig::new -password hunter2 -fast-token tok-zz9 -fast-token-mechanism HT-SHA-256-NONE \
        -autoreconnect 1 -backoff {100}]
    set ::rig::Server(sid) resume-qq7
    tacky::xmpp::session::console_ring $S 500
    tacky::xmpp::session::console $S 1
    rig::connect
    mockstream::closed [rig::h] eof gone
    rig::advance 100
    set ::rig::Server(resume_h) 0
    rig::open
    rig::login
    rig::el "<message from='example.test'><token xmlns='urn:xmpp:fast:0' token='tok-zz9'/></message>"
    # The stanza itself is the host's, token and all; what must not carry it
    # is a log line, a console line or a kept one.
    set said [lmap e [rig::events] { expr {[dict get $e type] in {log console} ? $e : [continue]} }]
    set all [concat $said [tacky::xmpp::session::console_backlog $S]]
    set leaks {}
    foreach secret [list hunter2 resume-qq7 tok-zz9 [binary encode base64 "\0me\0hunter2"]] {
        if {[string first $secret $all] >= 0} { lappend leaks $secret }
    }
    set leaks
} -result {}
