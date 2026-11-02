# The connection, discovery and trust skeletons of 1.1.6: XEP-0390 Entity
# Capabilities 2.0 (tacky/xmpp/caps2.tcl, spoken by the caps module since
# 1.2.0), XEP-0509 Initial Authentication Pipelining
# (tacky/xmpp/session/iap.tcl; spoken since 1.2.0, test_session_iap.tcl),
# XEP-0495 Happy Eyeballs (tacky/xmpp/session/eyeballs.tcl; the core races
# since 1.2.0), XEP-0401 account invitations
# (tacky/xmpp/invite.tcl, `register invite` and `create_account`) and
# XEP-0450 automatic trust management over XEP-0434 trust messages
# (tacky/xmpp/atm.tcl, tm.tcl, `omemo set_auto_trust`, `auto_trust`,
# `trust_uri`, `apply_trust_uri`). The stubs answer "not implemented" and
# send nothing; the builders and parsers read the specs' own examples;
# nothing of it is advertised; the session's two knobs are accepted, off by
# default, and change nothing.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@example.com

# -- the stubs -----------------------------------------------------------------

# module method {wire arguments besides acc} reference, the release that
# reserved it
set stubs {
    register invite          {}                                   {XEP-0401 0.9.9-alpha6}
    register create_account  {username juliet roster 1}           {XEP-0401 1.1.6}
    omemo    set_auto_trust  {enabled 1}                          {XEP-0450 0.9.9-alpha6}
    omemo    auto_trust      {}                                   {XEP-0450 0.9.9-alpha6}
    omemo    trust_uri       {jid bob@example.com}                {XEP-0434 1.1.6}
    omemo    apply_trust_uri {uri xmpp:bob@example.com?trust-message;encryption=urn:xmpp:omemo:2;trust=00} {XEP-0434 1.1.6}
}

proc reserved_error {module method ref} {
    lassign $ref xep since
    return "not implemented: $module $method ($xep; reserved in the API at $since)"
}

proc stub_frame {module method acc wargs token} {
    set obj [list "\"acc\":\"$acc\""]
    foreach {k v} $wargs { lappend obj "\"$k\":\"$v\"" }
    return "\[\"$module\",\"$method\",{[join $obj ,]},$token\]"
}

proc stub_traces {} {
    set events [lmap e $::_emitted {
        if {[lindex $e 0] eq "callback"} continue
        set e
    }]
    list [llength [$::_client.conn get_written]] $events
}

set stubs_env [tacky_env -mock conn -account $acc]
set stubs_captured [tacky_env -mock conn -capture-emit 1 -account $acc \
    -extra-setup {interp alias {} ::tacky::backend {} ::tacky} \
    -extra-cleanup {interp alias {} ::tacky::backend {}}]

proc stub_deliver {keep} {
    set ns [info object namespace ::tacky]
    foreach e $::_emitted {
        if {[lindex $e 0] ne "callback" || [dict get [lrange $e 2 end] -token] eq $keep} continue
        ${ns}::my _callback {*}[lrange $e 1 end]
    }
}

foreach {module method wargs ref} $stubs {
    test conn-stub-$module-$method-answers-the-reserved-error-on-the-onerror \
        "$module $method raises \"not implemented\" naming [lindex $ref 0], to the caller's -onerror" \
        {*}$stubs_env -body {
            set opts [list -acc $acc]
            foreach {k v} $wargs { lappend opts -$k $v }
            wait_call_error tacky $module $method {*}$opts
        } -result [reserved_error $module $method $ref]

    test conn-stub-$module-$method-answers-on-the-frames-token-and-sends-nothing \
        "a frame calling $module $method gets the reserved error on its token, and nothing is sent or emitted" \
        {*}$stubs_captured -body {
            set before [stub_traces]
            ::tacky::core::wire::dispatch [stub_frame $module $method $acc $wargs 41]
            stub_deliver 41
            set reply [lsearch -inline -exact -index 3 $::_emitted 41]
            list [lrange $reply 1 end] [expr {[stub_traces] eq $before}]
        } -result [list [list <Error> -token 41 -result [reserved_error $module $method $ref]] 1]
}

test conn-stub-nothing-is-advertised \
    {our caps carry none of the skeletons' namespaces: no caps 2.0 optimisations, trust messages, ATM, invitations or IAP (caps 2.0 itself is spoken since 1.2.0)} \
    {*}$stubs_env -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        set hits [lmap v $vars {
            if {[regexp {^urn:xmpp:(caps:optimize|caps:gratuitous|tm:1|atm:1|invite.*|iap:0)$} $v]} {
                set v
            } else continue
        }]
        list [expr {[llength $vars] > 0}] $hits [expr {"urn:xmpp:caps" in $vars}]
    } -result {1 {} 1}

test conn-presence-carries-caps2-beside-xep-0115 \
    {since 1.2.0 the presence we send carries XEP-0115's <c/> and XEP-0390's, sha-256 and sha3-256} \
    {*}$stubs_env -body {
        set c [$::_client caps cNode]
        list [dict get $c ns] [dict keys [::tacky::caps2::parse [j presence { j #as-is [$::_client caps c2Node] }]]]
    } -result {http://jabber.org/protocol/caps {sha-256 sha3-256}}

# -- XEP-0390 ------------------------------------------------------------------

set ::caps2Simple {<query xmlns="http://jabber.org/protocol/disco#info">
  <identity category="client" name="BombusMod" type="mobile"/>
  <feature var="http://jabber.org/protocol/si"/>
  <feature var="http://jabber.org/protocol/bytestreams"/>
  <feature var="http://jabber.org/protocol/chatstates"/>
  <feature var="http://jabber.org/protocol/disco#info"/>
  <feature var="http://jabber.org/protocol/disco#items"/>
  <feature var="urn:xmpp:ping"/>
  <feature var="jabber:iq:time"/>
  <feature var="jabber:iq:privacy"/>
  <feature var="jabber:iq:version"/>
  <feature var="http://jabber.org/protocol/rosterx"/>
  <feature var="urn:xmpp:time"/>
  <feature var="jabber:x:oob"/>
  <feature var="http://jabber.org/protocol/ibb"/>
  <feature var="http://jabber.org/protocol/si/profile/file-transfer"/>
  <feature var="urn:xmpp:receipts"/>
  <feature var="jabber:iq:roster"/>
  <feature var="jabber:iq:last"/>
</query>}

set ::caps2Complex [string cat {<query xmlns="http://jabber.org/protocol/disco#info">
  <identity category="client" name="Tkabber" type="pc" xml:lang="en"/>
  <identity category="client" name="} "Ткаббер" {" type="pc" xml:lang="ru"/>
  <feature var="games:board"/>
  <feature var="http://jabber.org/protocol/activity"/>
  <feature var="http://jabber.org/protocol/activity+notify"/>
  <feature var="http://jabber.org/protocol/bytestreams"/>
  <feature var="http://jabber.org/protocol/chatstates"/>
  <feature var="http://jabber.org/protocol/commands"/>
  <feature var="http://jabber.org/protocol/disco#info"/>
  <feature var="http://jabber.org/protocol/disco#items"/>
  <feature var="http://jabber.org/protocol/evil"/>
  <feature var="http://jabber.org/protocol/feature-neg"/>
  <feature var="http://jabber.org/protocol/geoloc"/>
  <feature var="http://jabber.org/protocol/geoloc+notify"/>
  <feature var="http://jabber.org/protocol/ibb"/>
  <feature var="http://jabber.org/protocol/iqibb"/>
  <feature var="http://jabber.org/protocol/mood"/>
  <feature var="http://jabber.org/protocol/mood+notify"/>
  <feature var="http://jabber.org/protocol/rosterx"/>
  <feature var="http://jabber.org/protocol/si"/>
  <feature var="http://jabber.org/protocol/si/profile/file-transfer"/>
  <feature var="http://jabber.org/protocol/tune"/>
  <feature var="http://www.facebook.com/xmpp/messages"/>
  <feature var="http://www.xmpp.org/extensions/xep-0084.html#ns-metadata+notify"/>
  <feature var="jabber:iq:avatar"/>
  <feature var="jabber:iq:browse"/>
  <feature var="jabber:iq:dtcp"/>
  <feature var="jabber:iq:filexfer"/>
  <feature var="jabber:iq:ibb"/>
  <feature var="jabber:iq:inband"/>
  <feature var="jabber:iq:jidlink"/>
  <feature var="jabber:iq:last"/>
  <feature var="jabber:iq:oob"/>
  <feature var="jabber:iq:privacy"/>
  <feature var="jabber:iq:roster"/>
  <feature var="jabber:iq:time"/>
  <feature var="jabber:iq:version"/>
  <feature var="jabber:x:data"/>
  <feature var="jabber:x:event"/>
  <feature var="jabber:x:oob"/>
  <feature var="urn:xmpp:avatar:metadata+notify"/>
  <feature var="urn:xmpp:ping"/>
  <feature var="urn:xmpp:receipts"/>
  <feature var="urn:xmpp:time"/>
  <x xmlns="jabber:x:data" type="result">
    <field type="hidden" var="FORM_TYPE">
      <value>urn:xmpp:dataforms:softwareinfo</value>
    </field>
    <field var="software">
      <value>Tkabber</value>
    </field>
    <field var="software_version">
      <value>0.11.1-svn-20111216-mod (Tcl/Tk 8.6b2)</value>
    </field>
    <field var="os">
      <value>Windows</value>
    </field>
    <field var="os_version">
      <value>XP</value>
    </field>
  </x>
</query>}]

test caps2-simple-example-input-starts-with-the-features-string \
    {§4.1's Features String of the simple example: sorted by octet, each var ended by 0x1f, the string by 0x1c} \
    -body {
        set in [::tacky::caps2::input [::tacky::core::xml::parse $::caps2Simple]]
        list [string range $in 0 0x26] [string length $in] [string range $in end-27 end]
    } -result [list "http://jabber.org/protocol/bytestreams\x1f" \
                   [expr {0x1bd + 0x1b + 1}] \
                   "client\x1fmobile\x1f\x1fBombusMod\x1f\x1e\x1c\x1c"]

test caps2-simple-example-hash-set \
    {the simple example hashes to §4.5.1's sha-256 and sha3-256 values} \
    -body {
        ::tacky::caps2::hashset [::tacky::core::xml::parse $::caps2Simple]
    } -result {sha-256 kzBZbkqJ3ADrj7v08reD1qcWUwNGHaidNUgD7nHpiw8= sha3-256 79mdYAfU9rEdTOcWDO7UEAt6E56SUzk/g6TnqUeuD9Q=}

test caps2-complex-example-hash-set \
    {the complex example (two identities by xml:lang, a non-ASCII name, a softwareinfo form) hashes to §4.5.2's values} \
    -body {
        ::tacky::caps2::hashset [::tacky::core::xml::parse $::caps2Complex]
    } -result {sha-256 u79ZroNJbdSWhdSp311mddz44oHHPsEBntQ5b1jqBSY= sha3-256 XpUJzLAc93258sMECZ3FJpebkzuyNXDzRNwQog8eycg=}

test caps2-element-round-trips-the-presence-example \
    {§5's <c/> parses to its hash set, and the element built from that set parses back to it} \
    -body {
        set p [::tacky::core::xml::parse {<presence xmlns='jabber:client' from='juliet@capulet.lit'>
  <c xmlns="urn:xmpp:caps">
    <hash xmlns="urn:xmpp:hashes:2" algo="sha-256">u79ZroNJbdSWhdSp311mddz44oHHPsEBntQ5b1jqBSY=</hash>
    <hash xmlns="urn:xmpp:hashes:2" algo="sha3-256">XpUJzLAc93258sMECZ3FJpebkzuyNXDzRNwQog8eycg=</hash>
  </c>
</presence>}]
        set set [::tacky::caps2::parse $p]
        set again [::tacky::caps2::parse [::tacky::core::xml::parse \
            [::tacky::core::xml::write [::tacky::caps2::element $set]]]]
        list $set [expr {$again eq $set}]
    } -result {{sha-256 u79ZroNJbdSWhdSp311mddz44oHHPsEBntQ5b1jqBSY= sha3-256 XpUJzLAc93258sMECZ3FJpebkzuyNXDzRNwQog8eycg=} 1}

test caps2-hash-node-both-ways \
    {§4.3: the node of the example's sha-256 hash, and split back at the last full stop} \
    -body {
        set n [::tacky::caps2::node sha-256 u79ZroNJbdSWhdSp311mddz44oHHPsEBntQ5b1jqBSY=]
        list $n [::tacky::caps2::split_node $n] [catch {::tacky::caps2::split_node http://jabber.org/protocol/caps#x}]
    } -result {urn:xmpp:caps#sha-256.u79ZroNJbdSWhdSp311mddz44oHHPsEBntQ5b1jqBSY= {sha-256 u79ZroNJbdSWhdSp311mddz44oHHPsEBntQ5b1jqBSY=} 1}

test caps2-verify-and-the-refusals \
    {verify takes the example's hash and no other; §4.1 1-3 refuse a foreign child, a form with <item/>, a form with no FORM_TYPE; sha-1 is refused} \
    -body {
        set q [::tacky::core::xml::parse $::caps2Complex]
        set bad1 [::tacky::core::xml::parse {<query xmlns="http://jabber.org/protocol/disco#info"><feature var="a"/><foo xmlns="urn:x"/></query>}]
        set bad2 [::tacky::core::xml::parse {<query xmlns="http://jabber.org/protocol/disco#info"><x xmlns="jabber:x:data" type="result"><field var="FORM_TYPE" type="hidden"><value>u</value></field><item/></x></query>}]
        set bad3 [::tacky::core::xml::parse {<query xmlns="http://jabber.org/protocol/disco#info"><x xmlns="jabber:x:data" type="result"><field var="a"><value>u</value></field></x></query>}]
        list [::tacky::caps2::verify $q sha-256 u79ZroNJbdSWhdSp311mddz44oHHPsEBntQ5b1jqBSY=] \
             [::tacky::caps2::verify $q sha-256 kzBZbkqJ3ADrj7v08reD1qcWUwNGHaidNUgD7nHpiw8=] \
             [catch {::tacky::caps2::input $bad1} e1 o1] [dict get $o1 -errorcode] \
             [catch {::tacky::caps2::input $bad2}] [catch {::tacky::caps2::input $bad3}] \
             [::tacky::caps2::verify $q sha-1 x]
    } -result {1 0 1 {TACKY CAPS2 MALFORMED} 1 1 0}

# -- XEP-0434 and XEP-0450 -------------------------------------------------------

set ::tmExample {<trust-message xmlns='urn:xmpp:tm:1' usage='urn:xmpp:atm:1' encryption='urn:xmpp:omemo:2'>
  <key-owner jid='alice@example.org'>
    <trust>aFABnX7Q/rbTgjBySYzrT2FsYCVYb49mbca5yB734KQ=</trust>
    <trust>IhpPjiKLchgrAG5cpSfTvdzPjZ5v6vTOluHEUehkgCA=</trust>
  </key-owner>
  <key-owner jid='bob@example.com'>
    <trust>YjVI04NcbTPvXLaA95RO84HPcSvyOgEZ2r5cTyUs0C8=</trust>
    <distrust>tCP1CI3pqSTVGzFYFyPYUMfMZ9Ck/msmfD0wH/VtJBM=</distrust>
    <distrust>2fhJtrgoMJxfLI3084/YkYh9paqiSiLFDVL2m0qAgX4=</distrust>
  </key-owner>
</trust-message>}

proc tmB64 {parsed} {
    lmap o [dict get $parsed owners] {
        list [dict get $o jid] \
            [lmap k [dict get $o trust] { binary encode base64 $k }] \
            [lmap k [dict get $o distrust] { binary encode base64 $k }]
    }
}

test tm-example-parses-and-round-trips \
    {§4's trust message reads as its usage, encryption and two owners, and the element built from that reads back the same} \
    -body {
        set p [::tacky::tm::parse [::tacky::core::xml::parse $::tmExample]]
        set built [::tacky::tm::element [dict get $p usage] [dict get $p encryption] [dict get $p owners]]
        set again [::tacky::tm::parse [::tacky::core::xml::parse [::tacky::core::xml::write $built]]]
        list [dict get $p usage] [dict get $p encryption] [tmB64 $p] [expr {$again eq $p}] [::tacky::atm::is_atm $p]
    } -result {urn:xmpp:atm:1 urn:xmpp:omemo:2 {{alice@example.org {aFABnX7Q/rbTgjBySYzrT2FsYCVYb49mbca5yB734KQ= IhpPjiKLchgrAG5cpSfTvdzPjZ5v6vTOluHEUehkgCA=} {}} {bob@example.com YjVI04NcbTPvXLaA95RO84HPcSvyOgEZ2r5cTyUs0C8= {tCP1CI3pqSTVGzFYFyPYUMfMZ9Ck/msmfD0wH/VtJBM= 2fhJtrgoMJxfLI3084/YkYh9paqiSiLFDVL2m0qAgX4=}}} 1 1}

test tm-read-inside-the-sce-envelope-example \
    {§5.2's SCE envelope: the trust message in its <content/> is found and read} \
    -body {
        set envelope [::tacky::core::xml::parse [string cat {<envelope xmlns='urn:xmpp:sce:1'>
  <rpad>QHqW2arWFewoERL1a43wonBKpTmsrBWnc1d66HSDq85NgMLmjrDJV9lV</rpad>
  <time stamp='2020-01-01T00:00:00'/>
  <from jid='alice@example.org/notebook'/>
  <to jid='carol@example.com'/>
  <content>} $::tmExample {</content></envelope>}]]
        llength [dict get [::tacky::tm::parse $envelope] owners]
    } -result 2

test tm-the-atm-message-and-the-refusals \
    {atm::message makes usage atm:1 over OMEMO 2; no owner, no key, a key not in base64 and no usage are refused; a stanza without one reads as {}} \
    -body {
        set m [::tacky::atm::message [list [dict create jid bob@example.com trust [list [binary decode hex 00ff]]]]]
        list [xsearch $m -get {@usage @encryption}] \
            [catch {::tacky::tm::element u e {}}] \
            [catch {::tacky::tm::element u e [list [dict create jid a@b]]}] \
            [catch {::tacky::tm::parse [::tacky::core::xml::parse {<trust-message xmlns='urn:xmpp:tm:1' usage='u' encryption='e'><key-owner jid='a@b'><trust>!!</trust></key-owner></trust-message>}]} e o] \
            [dict get $o -errorcode] \
            [catch {::tacky::tm::parse [::tacky::core::xml::parse {<trust-message xmlns='urn:xmpp:tm:1' encryption='e'><key-owner jid='a@b'><trust>AA==</trust></key-owner></trust-message>}]}] \
            [::tacky::tm::parse [j message { j body -body hi }]]
    } -result {{urn:xmpp:atm:1 urn:xmpp:omemo:2} 1 1 1 {TACKY TM MALFORMED} 1 {}}

test tm-uri-example-both-ways \
    {§8.1.1's Trust Message URI for Bob's keys reads as the example element's base64 keys, and is written back character for character} \
    -body {
        set u {xmpp:bob@example.com?trust-message;encryption=urn:xmpp:omemo:2;trust=623548d3835c6d33ef5cb680f7944ef381cf712bf23a0119dabe5c4f252cd02f;distrust=b423f5088de9a924d51b31581723d850c7cc67d0a4fe6b267c3d301ff56d2413;distrust=d9f849b6b828309c5f2c8df4f38fd891887da5aaa24a22c50d52f69b4a80817e}
        set p [::tacky::tm::parse_uri $u]
        set bob [lindex [dict get [::tacky::tm::parse [::tacky::core::xml::parse $::tmExample]] owners] 1]
        list [dict get $p encryption] [expr {[dict get $p owner] eq $bob}] \
            [expr {[::tacky::tm::uri [dict get $p owner] [dict get $p encryption]] eq $u}] \
            [catch {::tacky::tm::parse_uri xmpp:bob@example.com?trust-message;trust=00}] \
            [catch {::tacky::tm::parse_uri xmpp:bob@example.com?roster}] \
            [catch {::tacky::tm::parse_uri xmpp:bob@example.com?trust-message;encryption=x;trust=0}]
    } -result {urn:xmpp:omemo:2 1 1 1 1 1}

test atm-hooks-are-empty \
    {the ATM hooks do nothing and keep nothing} \
    -body {
        list [::tacky::atm::Authenticated a@b c@d {} 1] [::tacky::atm::Received a@b c@d 1 {}] \
             [::tacky::atm::Postpone a@b c@d 1 {}] [::tacky::atm::Postponed a@b c@d 1]
    } -result {{} {} {} {}}

# -- XEP-0401 --------------------------------------------------------------------

test invite-discovery-and-requests \
    {§3's disco#items lists both commands; the execute and the create-account submission are the examples' shapes} \
    -body {
        set items [::tacky::core::xml::parse {<iq xmlns='jabber:client' type='result' to='romeo@example.com' from='example.com' id='disco'>
  <query xmlns='http://jabber.org/protocol/disco#items' node='http://jabber.org/protocol/commands'>
    <item jid='example.com' node='urn:xmpp:invite#invite' name='Invite user'/>
    <item jid='example.com' node='urn:xmpp:invite#create-account' name='Create account'/>
  </query>
</iq>}]
        set ex [::tacky::invite::execute example.com invite]
        set sub [::tacky::invite::submit example.com config:20020923T213616Z-700 -username juliet]
        list [::tacky::invite::available [lindex [xsearch $items query] 0]] \
            [xsearch $ex -get {@type @to}] [xsearch $ex command -get {ns @node @action}] \
            [xsearch $sub command -get {@node @sessionid}] \
            [xsearch $sub command x -get @type] [xsearch $sub command x field -gather @var] \
            [xsearch $sub command x field value -gather body] \
            [catch {::tacky::invite::execute example.com nope}]
    } -result {{invite create-account} {set example.com} {http://jabber.org/protocol/commands urn:xmpp:invite#invite execute} {urn:xmpp:invite#create-account config:20020923T213616Z-700} submit username juliet 1}

test invite-results-of-the-examples \
    {§3's completed answers read as their uri, landing url and expiry; the create-account form reads as executing with its session} \
    -body {
        set inv [::tacky::core::xml::parse {<iq xmlns='jabber:client' type='result' to='romeo@example.com' from='example.com' id='exec2'>
  <command xmlns='http://jabber.org/protocol/commands' node='urn:xmpp:invite#invite' status='completed'>
    <x xmlns='jabber:x:data' type='result'>
      <field type='hidden' var='FORM_TYPE'><value>urn:xmpp:invite#invitation</value></field>
      <field type='text-single' var='uri'><value>xmpp:inviter@example.com?roster;preauth=TOKEN;ibr=y</value></field>
      <field type='text-single' var='landing-url'><value>https://example.com/invite/#TOKEN</value></field>
      <field type='text-single' var='expire'><value>2017-11-06T02:56:15Z</value></field>
    </x>
  </command>
</iq>}]
        set form [::tacky::core::xml::parse {<iq xmlns='jabber:client' type='result' to='romeo@example.com' from='example.com' id='exec1'>
  <command xmlns='http://jabber.org/protocol/commands' sessionid='config:20020923T213616Z-700' node='urn:xmpp:invite#create-account' status='executing'>
    <actions execute='complete'><complete/></actions>
    <x xmlns='jabber:x:data' type='form'>
      <field var='username' label='Username' type='text-single'/>
      <field var='roster-subscription' label='Roster subscription' type='boolean'/>
    </x>
  </command>
</iq>}]
        set r [::tacky::invite::result $inv]
        set f [::tacky::invite::result $form]
        list [dict get $r status] [dict get $r uri] [dict get $r landing_url] [dict get $r expire] \
             [dict get $f status] [dict get $f sessionid] [dict get $f uri] \
             [catch {::tacky::invite::result [j iq -type error]}]
    } -result {completed {xmpp:inviter@example.com?roster;preauth=TOKEN;ibr=y} https://example.com/invite/#TOKEN 2017-11-06T02:56:15Z executing config:20020923T213616Z-700 {} 1}

# -- XEP-0509 and XEP-0495 (the session) -------------------------------------------

test iap-feature-element-and-mismatch \
    {§2.1's feature reads as its scheme and value, the element matches §2.2's, §4.3's failure is a mismatch and an ordinary one is not} \
    -body {
        set f [::tacky::core::xml::parse {<stream:features xmlns:stream='http://etherx.jabber.org/streams'>
  <authentication xmlns='urn:xmpp:sasl:2'><mechanism>SCRAM-SHA-1</mechanism></authentication>
  <config-version xmlns='urn:xmpp:iap:0' scheme='opaque' value='V2VsbCwgb2YgY291cnNl'/>
</stream:features>}]
        set fail [::tacky::core::xml::parse {<failure xmlns='urn:xmpp:sasl:2'>
  <aborted xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/>
  <config-version-mismatch xmlns='urn:xmpp:iap:0'/>
  <text>Configuration version mismatch</text>
</failure>}]
        set plain [::tacky::core::xml::parse {<failure xmlns='urn:xmpp:sasl:2'><not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-sasl'/></failure>}]
        set e [::tacky::xmpp::session::iap::Element opaque Tm9uLW1hdGNoaW5n]
        list [::tacky::xmpp::session::iap::Feature $f] \
             [::tacky::xmpp::session::iap::Feature [j features]] \
             [dict get $e tag] [dict get $e ns] [dict get $e attrs] \
             [::tacky::xmpp::session::iap::Mismatch $fail] [::tacky::xmpp::session::iap::Mismatch $plain]
    } -result {{scheme opaque value V2VsbCwgb2YgY291cnNl} {} config-version urn:xmpp:iap:0 {scheme opaque value Tm9uLW1hdGNoaW5n} 1 0}

test eyeballs-groups-and-interleave \
    {SRV records group by priority, heavier first; RFC 8305's order starts with one IPv6 address and alternates} \
    -body {
        set srvs [list \
            {priority 10 weight 5 target b.example port 5222} \
            {priority 5 weight 0 target a.example port 5222} \
            {priority 10 weight 60 target c.example port 5222}]
        list [lmap g [::tacky::xmpp::session::eyeballs::Groups $srvs] { lmap r $g { dict get $r target } }] \
             [::tacky::xmpp::session::eyeballs::Interleave {192.0.2.1 192.0.2.2 2001:db8::1 2001:db8::2 2001:db8::3}] \
             [::tacky::xmpp::session::eyeballs::Interleave {192.0.2.1 192.0.2.2}]
    } -result {{a.example {c.example b.example}} {2001:db8::1 192.0.2.1 2001:db8::2 192.0.2.2 2001:db8::3} {192.0.2.1 192.0.2.2}}

test session-knobs-are-off-and-change-nothing \
    {-iap and -happy-eyeballs are booleans, 0 unless set; with no config version kept nothing is pipelined} \
    -body {
        set S [::tacky::xmpp::session::open -command list]
        ::tacky::xmpp::session::configure $S -domain example.com
        set off [dict get [::tacky::xmpp::session::Get $S config] -iap]
        ::tacky::xmpp::session::configure $S -domain example.com -iap 1 -happy-eyeballs yes
        set cfg [::tacky::xmpp::session::Get $S config]
        set r [list $off [dict get $cfg -iap] [dict get $cfg -happy-eyeballs] \
            [catch {::tacky::xmpp::session::configure $S -domain example.com -iap maybe}] \
            [::tacky::xmpp::session::iap::Wanted $S]]
        ::tacky::xmpp::session::destroy $S
        set r
    } -result {0 1 1 1 0}

test eyeballs-the-knob-reaches-the-core-on-an-srv-dial \
    {since 1.2.0 -happy-eyeballs 1 puts happy_eyeballs 1 in the core's connect config for an SRV dial; off, or a named host, says nothing of it} \
    -body {
        set S [::tacky::xmpp::session::open -command list]
        ::tacky::xmpp::session::configure $S -domain example.com
        ::tacky::xmpp::session::Set $S dialled {kind srv}
        set off [dict exists [::tacky::xmpp::session::stream::ConnectDict $S] happy_eyeballs]
        ::tacky::xmpp::session::configure $S -domain example.com -happy-eyeballs 1
        ::tacky::xmpp::session::Set $S dialled {kind srv}
        set d [::tacky::xmpp::session::stream::ConnectDict $S]
        ::tacky::xmpp::session::Set $S dialled {kind starttls host h.example port 5222}
        set manual [dict exists [::tacky::xmpp::session::stream::ConnectDict $S] happy_eyeballs]
        ::tacky::xmpp::session::destroy $S
        list $off [dict get $d endpoint] [dict get $d happy_eyeballs] $manual
    } -result {0 srv 1 0}

cleanupTests
