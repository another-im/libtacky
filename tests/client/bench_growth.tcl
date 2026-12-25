# growth: the cost of one message as a content list grows fourfold, small sizes only
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
proc rep {n s} { set o ""; for {set i 0} {$i<$n} {incr i} { append o [subst -nobackslashes $s] }; return $o }
set ::S {}
proc shape {name inner {body {[string repeat {ab c> d *e* } $n]}}} { lappend ::S $name $inner $body }
shape plain {} 
shape lines {} {[string repeat "> quoted line\n" $n]}
shape styled {} {[string repeat "*b* _i_ ~s~ `c` " $n]}
shape nested {} {[string repeat "*_~" [expr {$n/2}]]x[string repeat "~_*" [expr {$n/2}]]}
shape quotes {} {[string repeat [string repeat > 12]\n $n]}
shape fences {} {[string repeat "```a\nx\n" $n]}
shape ticks {} {[string repeat "`" [expr {$n*8}]]}
shape stars {} {[string repeat " *a" [expr {$n*4}]]}
shape spaces {} {[string repeat " \t" [expr {$n*8}]]x}
shape newlines {} {[string repeat "\n" [expr {$n*8}]]x}
shape digits {} {[string repeat 7 [expr {$n*8}]]}
shape word {} {[string repeat w [expr {$n*16}]]}
shape emoji {} {[string repeat "\U1F600" [expr {$n*4}]]}
shape combining {} {[string repeat "a\u0301" [expr {$n*8}]]}
shape bidi {} {[string repeat "\u05d0a " [expr {$n*4}]]}
shape atnicks {} {[string repeat "@alice, " [expr {$n*2}]]}
shape xmppuris {} {[string repeat "xmpp:a@b.example?join " $n]}
shape mdlinks {} {[string repeat "\[a](http://e.example) " $n]}
shape longurl {} {https://e.example/[string repeat "a%20(" [expr {$n*2}]]}
shape dots {} {[string repeat "a." [expr {$n*8}]]}
shape otrtext {} {?OTR,1,3,[string repeat A [expr {$n*8}]],}
shape otrws {} {hi[string repeat " \t  \t\t\t\t \t \t \t  " $n]}
shape claimed {<claimed xmlns='https://ns.another.im/megolm/0' device='D'>[rep $n {<key id='k$i'/>}]</claimed>} -
shape sceheader {<encrypted xmlns='urn:xmpp:omemo:2'><header sid='7'><keys jid='user@example.com'><key rid='1'>[string repeat A [expr {$n*8}]]</key></keys></header><payload>[string repeat A [expr {$n*16}]]</payload></encrypted>}
shape openpgp {<openpgp xmlns='urn:xmpp:openpgp:0'>[string repeat A [expr {$n*16}]]</openpgp>}
shape nick {<nick xmlns='http://jabber.org/protocol/nick'>[string repeat n [expr {$n*8}]]</nick>}
shape longid {<origin-id xmlns='urn:xmpp:sid:0' id='[string repeat i [expr {$n*8}]]'/>}
shape replyecho {<reply xmlns='urn:xmpp:reply:0' id='x' to='alice@example.com'/>} {[string repeat "> a\n" $n]x}
shape attrs {<x xmlns='urn:e' [rep [expr {min($n,200)}] {a$i='1' }]/>}
shape urls {} {[string repeat "https://ex.example/a?b=c " $n]}
shape fallback {[rep $n {<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reply:0'><body start='$i' end='[expr {$i+1}]'/></fallback>}]}
shape fbbodies {<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reply:0'>[rep $n {<body start='[expr {$i*2}]' end='[expr {$i*2+1}]'/>}]</fallback>}
shape spans+fb {<spans xmlns='https://ns.another.im/spans/0'>[rep $n {<link start='[expr {$i*2}]' end='[expr {$i*2+1}]' href='https://e.example/$i'/>}]</spans><fallback xmlns='urn:xmpp:fallback:0' for='https://ns.another.im/spans/0'>[rep $n {<body start='[expr {$i*2+1}]' end='[expr {$i*2+3}]'/>}]</fallback>}
shape oob+fb {<x xmlns='jabber:x:oob'>[rep $n {<url>https://e.example/$i</url>}]</x><fallback xmlns='urn:xmpp:fallback:0' for='jabber:x:oob'>[rep $n {<body start='[expr {$i*2}]' end='[expr {$i*2+3}]'/>}]</fallback>}
shape oobs {[rep $n {<x xmlns='jabber:x:oob'><url>https://e.example/$i</url></x>}]}
shape markup {<markup xmlns='urn:xmpp:markup:0'>[rep $n {<span start='$i' end='[expr {$i+5}]'><emphasis/></span>}]</markup>}
shape markuplists {<markup xmlns='urn:xmpp:markup:0'>[rep $n {<list start='$i' end='[expr {$i+5}]'><li start='$i'/></list>}]</markup>}
shape refs {[rep $n {<reference xmlns='urn:xmpp:reference:0' type='mention' begin='$i' end='[expr {$i+2}]' uri='xmpp:u$i@e.example'/>}]}
shape mentions {[rep $n {<mention xmlns='urn:xmpp:mentions:0' begin='$i' end='[expr {$i+2}]' jid='u$i@e.example'/>}]}
shape sfs {[rep $n {<file-sharing xmlns='urn:xmpp:sfs:0' id='f$i'><file xmlns='urn:xmpp:file:metadata:0'><name>n$i.png</name><media-type>image/png</media-type></file><sources><url-data xmlns='http://jabber.org/protocol/url-data' target='https://e.example/$i.png'/></sources></file-sharing>}]}
shape sfssources {<file-sharing xmlns='urn:xmpp:sfs:0'><file xmlns='urn:xmpp:file:metadata:0'><name>n.png</name></file><sources>[rep $n {<url-data xmlns='http://jabber.org/protocol/url-data' target='https://e.example/$i.png'/>}]</sources></file-sharing>}
shape sims {[rep $n {<reference xmlns='urn:xmpp:reference:0' type='data' uri='https://e.example/$i'><media-sharing xmlns='urn:xmpp:sims:1'><file xmlns='urn:xmpp:jingle:apps:file-transfer:5'><name>n$i</name></file><sources><reference xmlns='urn:xmpp:reference:0' type='data' uri='https://e.example/$i'/></sources></media-sharing></reference>}]}
shape lateSources {<attach-to xmlns='urn:xmpp:message-attaching:1' id='x'/>[rep $n {<sources xmlns='urn:xmpp:sfs:0' id='f$i'><url-data xmlns='http://jabber.org/protocol/url-data' target='https://e.example/$i'/></sources>}]}
shape reactions {<reactions xmlns='urn:xmpp:reactions:0' id='x'>[rep $n {<reaction>e$i</reaction>}]</reactions>} -
shape linkmeta {[rep $n {<Description xmlns='http://www.w3.org/1999/02/22-rdf-syntax-ns#' xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#' rdf:about='https://ex.example/a?b=c'><title xmlns='https://ogp.me/ns#'>t$i</title></Description>}]}
shape linkrepeat {[rep 16 {<Description xmlns='http://www.w3.org/1999/02/22-rdf-syntax-ns#' xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#' rdf:about='http://a'><title xmlns='https://ogp.me/ns#'>t$i</title></Description>}]} {[string repeat "(http://a." [expr {$n*2}]]x}
shape refs+fb {<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reply:0'>[rep 250 {<body start='[expr {$i*4}]' end='[expr {$i*4+1}]'/>}]</fallback>[rep $n {<reference xmlns='urn:xmpp:reference:0' type='mention' begin='996' end='997' uri='xmpp:u@e.example'/>}]}
shape meetings {[rep $n {<x xmlns='jabber:x:oob'><url>https://e.example/$i</url></x>}]<invite xmlns='urn:xmpp:call-invites:0'>[rep $n {<external uri='https://e.example/z$i'/>}][rep $n {<external uri='https://e.example/$i'/>}]</invite>}
shape buttons {[rep $n {<response xmlns='urn:xmpp:tmp:quick-response' value='v$i' label='l$i'/>}][rep $n {<action xmlns='urn:xmpp:tmp:quick-response' id='v$i' label='l$i'/>}]}
shape stanzaids {[rep $n {<stanza-id xmlns='urn:xmpp:sid:0' id='s$i' by='user@example.com'/>}]}
shape originids {[rep $n {<origin-id xmlns='urn:xmpp:sid:0' id='s$i'/>}]}
shape occids {[rep $n {<occupant-id xmlns='urn:xmpp:occupant-id:0' id='s$i'/>}]}
shape delays {[rep $n {<delay xmlns='urn:xmpp:delay' stamp='2026-12-24T10:00:00Z' from='e.example'/>}]}
shape empties {[rep $n {<n$i xmlns='urn:e:$i'/>}]}
shape emptynest {<x xmlns='urn:e'>[rep $n {<a/>}]</x>}
shape bodies {[rep $n {<body xml:lang='l$i'>t$i</body>}]}
shape receipts {[rep $n {<received xmlns='urn:xmpp:receipts' id='r$i'/>}]} -
shape displayed {[rep $n {<displayed xmlns='urn:xmpp:chat-markers:0' id='r$i'/>}]} -
shape omemo {<encrypted xmlns='urn:xmpp:omemo:2'><header sid='7'><keys jid='user@example.com'>[rep $n {<key rid='$i'>AAAA</key>}]</keys></header><payload>AAAA</payload></encrypted>}
shape omemokeys {<encrypted xmlns='urn:xmpp:omemo:2'><header sid='7'>[rep $n {<keys jid='u$i@example.com'><key rid='$i'>AAAA</key></keys>}]</header><payload>AAAA</payload></encrypted>}
shape omemo03 {<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='7'>[rep $n {<key rid='$i'>AAAA</key>}]<iv>AAAA</iv></header><payload>AAAA</payload></encrypted>}
shape pubsub {<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:example'>[rep $n {<item id='i$i'><a xmlns='urn:e'/></item>}]</items></event>} -
shape retracts {<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:bookmarks:1'>[rep $n {<retract id='i$i@m.example'/>}]</items></event>} -
shape mucuser {<x xmlns='http://jabber.org/protocol/muc#user'>[rep $n {<status code='[expr {100+$i}]'/>}]</x>} -
shape invites {[rep $n {<x xmlns='http://jabber.org/protocol/muc#user'><invite from='a$i@e.example'/></x>}]} -
shape form {<x xmlns='jabber:x:data' type='form'>[rep $n {<field var='v$i' type='list-single'><option><value>o$i</value></option></field>}]</x>}
shape formopts {<x xmlns='jabber:x:data' type='form'><field var='v' type='list-single'>[rep $n {<option label='l$i'><value>o$i</value></option>}]</field></x>}
shape callinv {<invite xmlns='urn:xmpp:call-invites:0' id='c'>[rep $n {<jingle sid='s$i' jid='a$i@e.example/r'/>}]</invite>} -
shape propose {<propose xmlns='urn:xmpp:jingle-message:0' id='p'>[rep $n {<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'/>}]</propose>} -
shape poll {<poll xmlns='urn:fluux:poll:0'><title>t</title>[rep $n {<option emoji='$i'>o$i</option>}]</poll>}
shape geoloc {[rep $n {<geoloc xmlns='http://jabber.org/protocol/geoloc'><lat>1</lat><lon>$i</lon></geoloc>}]}
shape spoilers {[rep $n {<spoiler xmlns='urn:xmpp:spoiler:0'>h$i</spoiler>}]}
shape bob {[rep $n {<data xmlns='urn:xmpp:bob' cid='sha1+$i@bob.xmpp.org' type='image/png'>AAAA</data>}]}
shape matrixev {<event xmlns='https://ns.another.im/megolm/0' type='m.room.encrypted'>{&quot;a&quot;:{[string trimright [rep $n {&quot;b$i&quot;:$i,}] ,]}}</event>}
shape todevice {[rep $n {<to-device xmlns='https://ns.another.im/megolm/0' type='m.room_key' device='D$i'>{}</to-device>}]} -
shape webxdc {[rep $n {<x xmlns='urn:xmpp:webxdc:0'><json xmlns='urn:xmpp:json:0'>{}</json></x>}]}
shape threads {[rep $n {<thread>t$i</thread>}]}
shape muxmention {[rep $n {<mentions xmlns='https://ns.another.im/mux/0'><forwarded xmlns='urn:xmpp:forward:0'/></mentions>}]}
shape contact {[rep $n {<contact xmlns='https://ns.another.im/contact/0' jid='c$i@e.example'/>}]}
shape forwarded {[rep $n {<forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client' from='a@e.example'><body>x</body></message></forwarded>}]}
proc cost {type inner body n} {
    set ::ctr [incr ::cc]
    set b [expr {$body eq "-" ? "" : "<body>[string map {& &amp; < &lt;} [subst -nobackslashes $body]]</body>"}]
    set from [expr {$type eq "groupchat" ? "r@muc.example.com/al" : "alice@example.com/x"}]
    set x [subst -nobackslashes $inner]
    set node [::tacky::core::xml::parse "<message xmlns='jabber:client' from='$from' to='user@example.com/res' type='$type' id='g$::ctr'>$b$x</message>"]
    set ::units [expr {max([string length $b$x]/262144.0, ([regexp -all {<[^/]} $b$x])/8192.0)}]
    set t0 [clock microseconds]
    if {[catch {$::_client conn feed $node; update} e]} { puts stderr "bench: ERR $type $e" }
    set t1 [clock microseconds]
    set chat [expr {$type eq "groupchat" ? "r@muc.example.com?join" : "alice@example.com"}]
    catch {$::_client message messagestore get latest $chat 1}
    list [expr {$t1-$t0}] [expr {[clock microseconds]-$t1}]
}
test growth {} {*}[tacky_env -mock conn -account user@example.com -bound-jid user@example.com/res] -body {
    tacky setting set -key messages_from_strangers -value 1
    $::_client conn configure -bound-jid user@example.com/res
    foreach type {chat groupchat} {
        if {$type eq "groupchat"} {
            $::_client muc join -jid r@muc.example.com -nick me
            $::_client conn feed [j presence -from r@muc.example.com/me -to user@example.com/res { j x -ns http://jabber.org/protocol/muc#user { j item -affiliation member -role participant; j status -code 110 } }]
            update
        }
        foreach {name inner body} $::S {
            if {[info exists ::env(ONLY)] && $name ni [split $::env(ONLY) ,]} continue
            lassign [expr {[info exists ::env(BIG)] ? {400 1600} : {100 400}}] N1 N4
            foreach n [list $N1 $N4] {
                set b {1e9 1e9}
                for {set k 0} {$k < 3} {incr k} { set c [cost $type $inner $body $n]; set b [lmap x $b y $c { expr {min($x,$y)} }] }
                set r($n) $b
                set u($n) $::units
            }
            lassign $r($N1) a1 s1; lassign $r($N4) a4 s4
            set ra [expr {$a4/double(max($a1,300))}]; set rs [expr {$s4/double(max($s1,300))}]
            # What the same content would cost at the bound (256 KiB, 8192 elements), by the slope seen; more where it grows faster.
            set pa [expr {int(max(0, $a4-$a1)/($u($N4)-$u($N1))/1000)}]; set ps [expr {int(max(0, $s4-$s1)/($u($N4)-$u($N1))/1000)}]
            puts stderr "bench: [expr {$ra > 5.5 || $rs > 5.5 ? "GROWS" : $pa > 400 || $ps > 400 ? "DEAR " : "ok   "}] [format {%-9s %-11s read %6d -> %6d us (%.1f) at the bound %5d ms   show %6d -> %6d (%.1f) %5d ms} $type $name $a1 $a4 $ra $pa $s1 $s4 $rs $ps]"
        }
    }
} -result {}
cleanupTests
