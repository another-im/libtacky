# The MIX family, a skeleton since 1.1.6 (tacky/xmpp/modules/mix.tcl and its
# tree mix/): XEP-0369 MIX-CORE, XEP-0403 MIX-PRESENCE, XEP-0404 MIX-ANON,
# XEP-0405 MIX-PAM, XEP-0406 MIX-ADMIN, XEP-0407 MIX-MISC and XEP-0408
# MIX-MUC interop. Every method of the mix module is on the wire and
# answers one error through the ordinary error path; nothing is sent,
# emitted or advertised. The builders and parsers of ::tacky::mix are held
# to the specifications' own examples (fetched from xmpp.org 2026-10-27):
# each example parses to what it says, and a builder fed what was parsed
# writes the example back, element for element.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc hag66@shakespeare.example

# method {wire arguments besides acc} reference. A value starting with {, an
# integer, true or false crosses as JSON as it is (a form, a count, a flag).
set ::mix_stubs {
    list          {}                                                         XEP-0405
    join          {channel coven@mix.shakespeare.example nick thirdwitch presence true} XEP-0405
    leave         {channel coven@mix.shakespeare.example}                    XEP-0405
    create        {service mix.shakespeare.example channel coven}            XEP-0369
    destroy       {channel coven@mix.shakespeare.example}                    XEP-0369
    info          {channel coven@mix.shakespeare.example}                    XEP-0369
    participants  {channel coven@mix.shakespeare.example}                    XEP-0369
    messages      {channel coven@mix.shakespeare.example max 20}             XEP-0369
    set_nick      {channel coven@mix.shakespeare.example nick thirdwitch}    XEP-0369
    register_nick {service mix.shakespeare.example nick thirdwitch}          XEP-0407
    config        {channel coven@mix.shakespeare.example}                    XEP-0406
    set_config    {channel coven@mix.shakespeare.example form {{"type":"submit","fields":[]}}} XEP-0406
    access        {channel coven@mix.shakespeare.example list banned}        XEP-0406
    set_access    {channel coven@mix.shakespeare.example list banned jid lear@shakespeare.example add true} XEP-0406
    invite        {channel coven@mix.shakespeare.example invitee cat@shakespeare.example} XEP-0407
    retract       {channel coven@mix.shakespeare.example id 77E07BB0}        XEP-0407
}

proc mix_parse {text} { ::tacky::core::xml::parse $text }

proc mix_reserved {method ref} {
    return "not implemented: mix $method ($ref; reserved in the API at 1.1.6)"
}

proc mix_frame {method acc wargs token} {
    set obj [list "\"acc\":\"$acc\""]
    foreach {k v} $wargs {
        if {[string match "\{*" $v] || [string is integer -strict $v] || $v in {true false}} {
            lappend obj "\"$k\":$v"
        } else {
            lappend obj "\"$k\":\"$v\""
        }
    }
    return "\[\"mix\",\"$method\",{[join $obj ,]},$token\]"
}

proc mix_traces {} {
    set events [lmap e $::_emitted {
        if {[lindex $e 0] eq "callback"} continue
        set e
    }]
    list [llength [$::_client.conn get_written]] $events
}

set mix_env [tacky_env -mock conn -account $acc]
set mix_captured [tacky_env -mock conn -capture-emit 1 -account $acc \
    -extra-setup {interp alias {} ::tacky::backend {} ::tacky} \
    -extra-cleanup {interp alias {} ::tacky::backend {}}]

proc mix_deliver {keep} {
    set ns [info object namespace ::tacky]
    foreach e $::_emitted {
        if {[lindex $e 0] ne "callback" || [dict get [lrange $e 2 end] -token] eq $keep} continue
        ${ns}::my _callback {*}[lrange $e 1 end]
    }
}

# ---------------------------------------------------------------------------
# The stubs.
# ---------------------------------------------------------------------------

foreach {method wargs ref} $::mix_stubs {
    test mix-$method-answers-the-reserved-error-on-the-onerror \
        "mix $method raises \"not implemented\" naming $ref, to the caller's -onerror" \
        {*}$mix_env -body {
            set opts [list -acc $acc]
            foreach {k v} $wargs {
                if {$k eq "form"} { set v {type submit fields {}} }
                lappend opts -$k $v
            }
            wait_call_error tacky mix $method {*}$opts
        } -result [mix_reserved $method $ref]

    test mix-$method-answers-the-reserved-error-on-the-frames-token \
        "a frame calling mix $method gets the reserved error on its token, and nothing is sent or emitted" \
        {*}$mix_captured -body {
            set before [mix_traces]
            ::tacky::core::wire::dispatch [mix_frame $method $acc $wargs 41]
            mix_deliver 41
            set reply [lsearch -inline -exact -index 3 $::_emitted 41]
            list [lrange $reply 1 end] [expr {[mix_traces] eq $before}]
        } -result [list [list <Error> -token 41 -result [mix_reserved $method $ref]] 1]
}

test mix-a-stub-called-with-command-alone-reports-a-method-error \
    {without -onerror the reserved error is the <MethodError> every failing request raises, naming the module and method} \
    {*}$mix_env -body {
        set ev [wait_call_methoderror tacky mix join -acc $acc -channel coven@mix.shakespeare.example]
        list [dict get $ev -module] [dict get $ev -method] [dict get $ev -message]
    } -result [list mix join [mix_reserved join XEP-0405]]

test mix-the-module-is-installed-on-every-account \
    {mix is a module of the account's client, as the schema's modules are} \
    {*}$mix_env -body {
        expr {[info commands $::_client.mix] ne ""}
    } -result 1

test mix-no-feature-is-advertised \
    {our caps carry no MIX namespace (no urn:xmpp:mix:core:1, no urn:xmpp:mix:pam:2), so no peer or server is told we speak MIX} \
    {*}$mix_env -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        list [expr {[llength $vars] > 0}] [lsearch -all -inline -glob $vars urn:xmpp:mix*]
    } -result {1 {}}

test mix-the-hooks-do-nothing \
    {the skeleton's hooks take a channel's stanzas and leave no trace: nothing written, nothing emitted} \
    {*}$mix_captured -body {
        set before [mix_traces]
        set msg [mix_parse {<message xmlns='jabber:client' from='coven@mix.shakespeare.example/123456'
                 to='hecate@shakespeare.example' id='77E07BB0' type='groupchat'>
              <body>Harpier cries</body>
              <mix xmlns='urn:xmpp:mix:core:1'><nick>thirdwitch</nick><jid>hag66@shakespeare.example</jid></mix>
            </message>}]
        list [$::_client mix OnMessage $msg] [$::_client mix OnPresence $msg] \
            [$::_client mix OnNodeEvent coven@mix.shakespeare.example urn:xmpp:mix:nodes:participants {}] \
            [$::_client mix OnRosterItem {}] [$::_client mix Load] [$::_client mix Save] \
            [expr {[mix_traces] eq $before}]
    } -result {{} {} {} {} {} {} 1}

# ---------------------------------------------------------------------------
# The wire shapes, against the specifications' examples.
# ---------------------------------------------------------------------------

# A node with its namespaces resolved (each child's own, as the reader
# gives them), attributes sorted, text trimmed and an element's text
# dropped when it has children (indentation): what two equal elements
# share however they were written.
proc mix_canon {node} {
    set kids [lmap c [dict get $node children] { mix_canon $c }]
    set attrs [lsort -stride 2 -index 0 [dict get $node attrs]]
    set body [expr {[llength $kids] ? "" : [string trim [dict get $node body]]}]
    list [dict get $node tag] [dict get $node ns] $attrs $body $kids
}

# What a builder made, as it would cross the wire: written inside a stanza
# of PARENTNS and read back.
proc mix_wire {node {parentns jabber:client}} {
    set w [::tacky::core::xml::write [j iq -ns $parentns {j #as-is $node}]]
    lindex [dict get [mix_parse $w] children] 0
}

proc mix_same {built spec {parentns jabber:client}} {
    set a [mix_canon [mix_wire $built $parentns]]
    set b [mix_canon $spec]
    if {$a eq $b} { return 1 }
    return [list built $a spec $b]
}

proc mix_child {node args} { xsearch $node {*}$args -get node }

# XEP-0369 §7.1.2 "MIX Service Returns Participant List".
set ::x369_participants {<iq xmlns='jabber:client' from='coven@mix.shakespeare.example'
    id='kl2fax27'
    to='hag66@shakespeare.example/UUID-c8y/1573'
    type='result'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <items node='urn:xmpp:mix:nodes:participants'>
      <item id='123456'>
        <participant xmlns='urn:xmpp:mix:core:1'>
          <nick>thirdwitch</nick>
          <jid>hag66@shakespeare.example</jid>
        </participant>
      </item>
      <item id='87123'>
        <participant xmlns='urn:xmpp:mix:core:1'>
          <nick>top witch</nick>
          <jid>hecate@shakespeare.example</jid>
        </participant>
      </item>
    </items>
  </pubsub>
</iq>}

test mix-core-participants-node-parses-and-each-participant-rebuilds \
    {XEP-0369's participant list reads as id, jid and nick per item, and participant rebuilds each one} \
    -body {
        set items [mix_child [mix_parse $::x369_participants] pubsub items]
        set got [::tacky::mix::parse_participants $items]
        set same [lmap p $got item [xsearch $items item -gather node] {
            mix_same [::tacky::mix::participant [dict get $p jid] [dict get $p nick]] \
                [mix_child $item participant] http://jabber.org/protocol/pubsub
        }]
        list $got $same
    } -result {{{id 123456 jid hag66@shakespeare.example nick thirdwitch} {id 87123 jid hecate@shakespeare.example nick {top witch}}} {1 1}}

test mix-core-a-retracted-participant-reads-as-retracted \
    {XEP-0369 "Participant Node Subscriber is Notified of Participant Removal": the retract names the participant gone} \
    -body {
        set m [mix_parse {<message xmlns='jabber:client' from='coven@mix.shakespeare.example'
                to='hecate@shakespeare.example' id='f5pp2toz'>
   <event xmlns='http://jabber.org/protocol/pubsub#event'>
    <items node='urn:xmpp:mix:nodes:participants'>
      <retract id='123456'/>
    </items>
  </event>
</message>}]
        ::tacky::mix::parse_participants [mix_child $m event items]
    } -result {{id 123456 retracted 1}}

test mix-core-information-node-parses \
    {XEP-0369 "MIX Service Returns Channel Information": name, description and contacts out of the info node's form} \
    -body {
        set iq [mix_parse {<iq xmlns='jabber:client' from='coven@mix.shakespeare.example' id='kl2fax27'
    to='hag66@shakespeare.example/UUID-c8y/1573' type='result'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <items node='urn:xmpp:mix:nodes:info'>
      <item id='2016-05-30T09:00:00'>
        <x xmlns='jabber:x:data' type='result'>
          <field var='FORM_TYPE' type='hidden'>
            <value>urn:xmpp:mix:core:1</value>
          </field>
          <field var='Name'>
            <value>Witches Coven</value>
          </field>
          <field var='Description'>
            <value>A location not far from the blasted heath</value>
          </field>
          <field var='Contact'>
            <value>greymalkin@shakespeare.example</value>
          </field>
        </x>
      </item>
    </items>
  </pubsub>
</iq>}]
        ::tacky::mix::parse_info [mix_child $iq pubsub items]
    } -result {name {Witches Coven} description {A location not far from the blasted heath} contact greymalkin@shakespeare.example}

test mix-core-join-answer-parses-and-rebuilds \
    {XEP-0369 "Channel Processes Join With Some Nodes Not Subscribed To": the nodes and nick read, and join writes the element back} \
    -body {
        set iq [mix_parse {<iq xmlns='jabber:client' type='result' from='hag66@shakespeare.example'
    to='coven@mix.shakespeare.example' id='E6E10350-76CF-40C6-B91B-1EA08C332FC7'>
  <join xmlns='urn:xmpp:mix:core:1' id='123456'>
    <subscribe node='urn:xmpp:mix:nodes:messages'/>
    <subscribe node='urn:xmpp:mix:nodes:participants'/>
    <subscribe node='urn:xmpp:mix:nodes:info'/>
    <nick>third witch</nick>
  </join>
</iq>}]
        set join [mix_child $iq join]
        set d [::tacky::mix::parse_join $join]
        # The example's id attribute is the channel's; join writes none.
        dict unset join attrs id
        list $d [mix_same [::tacky::mix::join [dict get $d nodes] [dict get $d nick]] $join]
    } -result {{jid {} nodes {urn:xmpp:mix:nodes:messages urn:xmpp:mix:nodes:participants urn:xmpp:mix:nodes:info} nick {third witch}} 1}

test mix-core-update-subscription-round-trips \
    {XEP-0369 "User Modifies Subscription Request": the request rebuilds, the answer names the participant} \
    -body {
        set req [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='coven@mix.shakespeare.example' id='E6E10350'>
  <update-subscription xmlns='urn:xmpp:mix:core:1'>
    <subscribe node='urn:xmpp:mix:nodes:messages'/>
    <unsubscribe node='urn:xmpp:mix:nodes:presence'/>
  </update-subscription>
</iq>}] update-subscription]
        set res [mix_child [mix_parse {<iq xmlns='jabber:client' type='result' from='coven@mix.shakespeare.example'
     to='hag66@shakespeare.example/UUID-a1j/7533' id='E6E10350'>
  <update-subscription xmlns='urn:xmpp:mix:core:1' jid='hag66@shakespeare.example'>
    <subscribe node='urn:xmpp:mix:nodes:messages'/>
    <unsubscribe node='urn:xmpp:mix:nodes:presence'/>
  </update-subscription>
</iq>}] update-subscription]
        set d [::tacky::mix::parse_update_subscription $req]
        list [mix_same [::tacky::mix::update_subscription [dict get $d subscribe] [dict get $d unsubscribe]] $req] \
            [::tacky::mix::parse_update_subscription $res]
    } -result {1 {jid hag66@shakespeare.example subscribe urn:xmpp:mix:nodes:messages unsubscribe urn:xmpp:mix:nodes:presence}}

test mix-core-setnick-round-trips \
    {XEP-0369 "User sets Nick on Channel"} \
    -body {
        set n [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='coven@mix.shakespeare.example' id='7nve413p'>
  <setnick xmlns='urn:xmpp:mix:core:1'>
    <nick>thirdwitch</nick>
  </setnick>
</iq>}] setnick]
        set nick [::tacky::mix::parse_setnick $n]
        list $nick [mix_same [::tacky::mix::setnick $nick] $n]
    } -result {thirdwitch 1}

test mix-core-create-and-destroy-round-trip \
    {XEP-0369 "Creating a Channel with Default Parameters", "for Ad Hoc Use" and "Client Destroys a Channel"} \
    -body {
        set named [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
    id='lx09df27' to='mix.shakespeare.example' type='set'>
  <create channel='coven' xmlns='urn:xmpp:mix:core:1'/>
</iq>}] create]
        set adhoc [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
    id='lx09df27' to='mix.shakespeare.example' type='set'>
  <create xmlns='urn:xmpp:mix:core:1'/>
</iq>}] create]
        set answer [mix_child [mix_parse {<iq xmlns='jabber:client' from='mix.shakespeare.example'
    id='lx09df27' to='hag66@shakespeare.example/UUID-a1j/7533' type='result'>
  <create channel='A1B2C345' xmlns='urn:xmpp:mix:core:1'/>
</iq>}] create]
        set destroy [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
    id='lx09df27' to='mix.shakespeare.example' type='set'>
  <destroy channel='coven' xmlns='urn:xmpp:mix:core:1'/>
</iq>}] destroy]
        list [mix_same [::tacky::mix::create [::tacky::mix::parse_create $named]] $named] \
            [mix_same [::tacky::mix::create] $adhoc] \
            [::tacky::mix::parse_create $answer] \
            [mix_same [::tacky::mix::destroy coven] $destroy]
    } -result {1 1 A1B2C345 1}

test mix-core-a-reflected-message-names-its-sender \
    {XEP-0369 "Channel Reflects Message to Participants": the <mix/> reads as nick and jid and rebuilds; the from is the sender's proxy JID} \
    -body {
        set m [mix_parse {<message xmlns='jabber:client' from='coven@mix.shakespeare.example/123456'
         to='hecate@shakespeare.example' id='77E07BB0-55CF-4BD4-890E-3F7C0E686BBD' type='groupchat'>
  <body>Harpier cries: 'tis time, 'tis time.</body>
  <mix xmlns='urn:xmpp:mix:core:1'>
    <nick>thirdwitch</nick>
    <jid>hag66@shakespeare.example</jid>
  </mix>
</message>}]
        set d [::tacky::mix::parse_mix_sender $m]
        list $d [mix_same [::tacky::mix::mix_sender [dict get $d nick] [dict get $d jid]] [mix_child $m mix]] \
            [::tacky::mix::parse_mix_sender [mix_parse {<message xmlns='jabber:client'><body>x</body></message>}]]
    } -result {{nick thirdwitch jid hag66@shakespeare.example} 1 {}}

test mix-core-proxy-jids-split-and-join \
    {a participant's proxy JID is id#channel with the client's resource; a plain JID is none} \
    -body {
        set d [::tacky::mix::parse_proxy_jid 123435#coven@mix.shakespeare.example/UUID-a1j/7533]
        list $d \
            [::tacky::mix::proxy_jid [dict get $d id] [dict get $d channel] [dict get $d resource]] \
            [::tacky::mix::parse_proxy_jid 989898#coven@mix.shakespeare.example] \
            [::tacky::mix::parse_proxy_jid coven@mix.shakespeare.example/123456] \
            [::tacky::mix::parse_proxy_jid a#b]
    } -result {{id 123435 channel coven@mix.shakespeare.example resource UUID-a1j/7533} 123435#coven@mix.shakespeare.example/UUID-a1j/7533 {id 989898 channel coven@mix.shakespeare.example resource {}} {} {}}

# XEP-0403 "Channel Distributes Presence"; the example closes <nick> with
# </jid>, corrected here.
test mix-presence-a-channels-presence-parses-and-its-mix-rebuilds \
    {XEP-0403: the participant, its channel and resource from the proxy JID, the real JID and nick from <mix/>, show and status} \
    -body {
        set p [mix_parse {<presence xmlns='jabber:client' from='123435#coven@mix.shakespeare.example/UUID-a1j/7533'
          to='hag99@shakespeare.example' id='77E07BB0-55CF-4BD4-890E-3F7C0E686BBD'>
  <mix xmlns='urn:xmpp:mix:presence:0'>
     <jid>hecate@shakespeare.example/UUID-x4r/2491</jid>
     <nick>thirdwitch</nick>
  </mix>
  <show>dnd</show>
  <status>Making a Brew</status>
</presence>}]
        set d [::tacky::mix::parse_presence $p]
        list $d [mix_same [::tacky::mix::presence_mix [dict get $d jid] [dict get $d nick]] [mix_child $p mix]] \
            [::tacky::mix::parse_presence [mix_parse {<presence xmlns='jabber:client' from='a@b/c'/>}]]
    } -result {{participant 123435 channel coven@mix.shakespeare.example resource UUID-a1j/7533 jid hecate@shakespeare.example/UUID-x4r/2491 nick thirdwitch type available show dnd status {Making a Brew}} 1 {}}

test mix-presence-an-unavailable-and-the-presence-node-parse \
    {XEP-0403 "Channel Distributes Notification of Client going Offline" and "Value of Presence Node" (</jid> on <nick> corrected)} \
    -body {
        set off [mix_parse {<presence xmlns='jabber:client' from='12345#coven@mix.shakespeare.example/UUID-a1j/7533'
          to='hecate@shakespeare.example' id='77E07BB0' type='unavailable'>
      <mix xmlns='urn:xmpp:mix:presence:0'>
        <jid>hecate@shakespeare.example/UUID-x4r/2491</jid>
        <nick>thirdwitch</nick>
      </mix>
</presence>}]
        set node [mix_parse {<items xmlns='http://jabber.org/protocol/pubsub' node='urn:xmpp:mix:nodes:presence'>
  <item id='123456#coven@mix.shakespeare.example/UUID-x4r/2491'>
    <presence xmlns='jabber:client'>
      <mix xmlns='urn:xmpp:mix:presence:0'>
        <jid>hecate@shakespeare.example/UUID-x4r/2491</jid>
        <nick>thirdwitch</nick>
      </mix>
      <show>dnd</show>
      <status>Making a Brew</status>
    </presence>
  </item>
</items>}]
        list [dict get [::tacky::mix::parse_presence $off] type] \
            [::tacky::mix::parse_presence_items $node]
    } -result {unavailable {{participant 123456 channel coven@mix.shakespeare.example resource UUID-x4r/2491 jid hecate@shakespeare.example/UUID-x4r/2491 nick thirdwitch type available show dnd status {Making a Brew}}}}

test mix-pam-client-join-round-trips \
    {XEP-0405 "Client sends request to local server to Join a MIX Channel" rebuilds; the server's answer gives our participant JID} \
    -body {
        set req [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='hag66@shakespeare.example' id='E6E10350-76CF-40C6-B91B-1EA08C332FC7'>
  <client-join xmlns='urn:xmpp:mix:pam:2' channel='coven@mix.shakespeare.example'>
    <join xmlns='urn:xmpp:mix:core:1'>
      <subscribe node='urn:xmpp:mix:nodes:messages'/>
      <subscribe node='urn:xmpp:mix:nodes:presence'/>
      <subscribe node='urn:xmpp:mix:nodes:participants'/>
      <subscribe node='urn:xmpp:mix:nodes:info'/>
    </join>
  </client-join>
</iq>}] client-join]
        set res [mix_child [mix_parse {<iq xmlns='jabber:client' type='result' from='hag66@shakespeare.example'
    to='hag66@shakespeare.example/UUID-a1j/7533' id='E6E10350-76CF-40C6-B91B-1EA08C332FC7'>
      <client-join xmlns='urn:xmpp:mix:pam:2'>
        <join xmlns='urn:xmpp:mix:core:1' jid='123456#coven@mix.shakespeare.example'>
          <subscribe node='urn:xmpp:mix:nodes:messages'/>
          <subscribe node='urn:xmpp:mix:nodes:presence'/>
          <subscribe node='urn:xmpp:mix:nodes:participants'/>
          <subscribe node='urn:xmpp:mix:nodes:info'/>
       </join>
     </client-join>
</iq>}] client-join]
        set d [::tacky::mix::parse_client_join $req]
        set r [::tacky::mix::parse_client_join $res]
        list [mix_same [::tacky::mix::client_join [dict get $d channel] [dict get $d nodes]] $req] \
            [dict get $d channel] [dict get $r jid] \
            [::tacky::mix::parse_proxy_jid [dict get $r jid]]
    } -result {1 coven@mix.shakespeare.example 123456#coven@mix.shakespeare.example {id 123456 channel coven@mix.shakespeare.example resource {}}}

test mix-pam-client-leave-round-trips \
    {XEP-0405 "Client Requests to Leave a Channel" rebuilds, and the server's confirmation reads as left} \
    -body {
        set req [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='hag66@shakespeare.example' id='E6E10350'>
  <client-leave xmlns='urn:xmpp:mix:pam:2' channel='coven@mix.shakespeare.example'>
    <leave xmlns='urn:xmpp:mix:core:1'/>
  </client-leave>
</iq>}] client-leave]
        set res [mix_child [mix_parse {<iq xmlns='jabber:client' type='result' from='hag66@shakespeare.example'
    to='hag66@shakespeare.example/UUID-a1j/7533' id='E6E10350'>
  <client-leave xmlns='urn:xmpp:mix:pam:2'>
    <leave xmlns='urn:xmpp:mix:core:1'/>
  </client-leave>
</iq>}] client-leave]
        list [mix_same [::tacky::mix::client_leave coven@mix.shakespeare.example] $req] \
            [::tacky::mix::parse_client_leave $res]
    } -result {1 {channel {} left 1}}

test mix-pam-roster-annotation-marks-channels-only \
    {XEP-0405 "Roster Item Encoding of a MIX Channel" gives the participant id, a standard item none; the roster get's <annotate/> rebuilds} \
    -body {
        set get [mix_parse {<iq xmlns='jabber:client' from='juliet@example.com/balcony' id='bv1bs71f' type='get'>
  <query xmlns='jabber:iq:roster'>
    <annotate xmlns='urn:xmpp:mix:roster:0'/>
  </query>
</iq>}]
        set q [mix_parse {<query xmlns='jabber:iq:roster'>
<item jid='balcony@example.net'>
  <channel xmlns='urn:xmpp:mix:roster:0' participant-id='123456'/>
</item>
<item jid='romeo@example.net'/>
</query>}]
        list [mix_same [::tacky::mix::roster_annotate] [mix_child $get query annotate] jabber:iq:roster] \
            [lmap item [xsearch $q item] { ::tacky::mix::roster_channel $item }]
    } -result {1 {{participant_id 123456} {}}}

test mix-admin-allowed-banned-and-config-nodes-parse \
    {XEP-0406 "Allowed Node", "Banned Node" and "Configuration Node"} \
    -body {
        set allowed [mix_parse {<items xmlns='http://jabber.org/protocol/pubsub' node='urn:xmpp:mix:nodes:allowed'>
  <item id='shakespeare.example'/>
  <item id='alice@wonderland.example'/>
</items>}]
        set banned [mix_parse {<items xmlns='http://jabber.org/protocol/pubsub' node='urn:xmpp:mix:nodes:banned'>
  <item id='lear@shakespeare.example'/>
  <item id='macbeth@shakespeare.example'/>
</items>}]
        set config [mix_parse {<items xmlns='http://jabber.org/protocol/pubsub' node='urn:xmpp:mix:nodes:config'>
  <item id='2016-05-30T09:00:00'>
      <x xmlns='jabber:x:data' type='result'>
        <field var='FORM_TYPE' type='hidden'>
             <value>urn:xmpp:mix:admin:0</value>
        </field>
        <field var='Owner'>
            <value>hecate@shakespeare.example</value>
            <value>greymalkin@shakespeare.example</value>
        </field>
        <field var='Messages Node Subscription'>
           <value>allowed</value>
         </field>
         <field var='No Private Messages'>
            <value>true</value>
         </field>
         </x>
  </item>
</items>}]
        set form [::tacky::mix::parse_config $config]
        list [::tacky::mix::parse_jid_list $allowed] [::tacky::mix::parse_jid_list $banned] \
            [dict get $form type] \
            [lmap f [dict get $form fields] { list [dict get $f var] [dict get $f value] }]
    } -result {{shakespeare.example alice@wonderland.example} {lear@shakespeare.example macbeth@shakespeare.example} result {{FORM_TYPE urn:xmpp:mix:admin:0} {Owner {hecate@shakespeare.example greymalkin@shakespeare.example}} {{Messages Node Subscription} allowed} {{No Private Messages} true}}}

test mix-admin-adding-and-removing-a-jid-round-trip \
    {XEP-0406 "Client Adds a JID to the Allowed Node" and "Client Removes a JID from the Banned Node"} \
    -body {
        set add [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
    id='lx09df27' to='mix.shakespeare.example' type='set'>
    <pubsub xmlns='http://jabber.org/protocol/pubsub'>
        <publish node='urn:xmpp:mix:nodes:allowed'>
            <item id='marlow.example'/>
         </publish>
    </pubsub>
</iq>}] pubsub]
        set remove [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
    id='lx09df27' to='mix.shakespeare.example' type='set'>
    <pubsub xmlns='http://jabber.org/protocol/pubsub'>
        <retract node='urn:xmpp:mix:nodes:banned'>
            <item id='lear@shakespeare.example'/>
        </retract>
    </pubsub>
</iq>}] pubsub]
        list [mix_same [::tacky::mix::access_add $::tacky::mix::NODE_ALLOWED marlow.example] $add] \
            [mix_same [::tacky::mix::access_remove $::tacky::mix::NODE_BANNED lear@shakespeare.example] $remove]
    } -result {1 1}

test mix-misc-nick-registration-and-retraction-round-trip \
    {XEP-0407 "User Registers with Service", "User Retracts a Message" and the tombstone in a MAM result} \
    -body {
        set reg [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='mix.shakespeare.example' id='7nve413p'>
  <register xmlns='urn:xmpp:mix:misc:0'>
    <nick>thirdwitch</nick>
  </register>
</iq>}] register]
        set retract [mix_parse {<message xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
         to='coven@mix.shakespeare.example' id='92vax143g'>
  <retract id='77E07BB0-55CF-4BD4-890E-3F7C0E686BBD' xmlns='urn:xmpp:mix:misc:0'/>
</message>}]
        set tomb [mix_parse {<message xmlns='jabber:client' from="hag66@shakespeare.example" to="macbeth@shakespeare.example">
        <retracted xmlns='urn:xmpp:mix:misc:0' by='hag66@shakespeare.example' time='2010-07-10T23:08:25Z'/>
      </message>}]
        set id [::tacky::mix::parse_retract $retract]
        list [::tacky::mix::parse_register $reg] \
            [mix_same [::tacky::mix::register_nick [::tacky::mix::parse_register $reg]] $reg] \
            $id [mix_same [::tacky::mix::retract $id] [mix_child $retract retract]] \
            [::tacky::mix::parse_retracted $tomb] [::tacky::mix::parse_retracted $retract]
    } -result {thirdwitch 1 77E07BB0-55CF-4BD4-890E-3F7C0E686BBD 1 {by hag66@shakespeare.example time 2010-07-10T23:08:25Z} {}}

set ::x407_invitation {inviter hag66@shakespeare.example invitee cat@shakespeare.example channel coven@mix.shakespeare.example token ABCDEF}

test mix-misc-invitations-round-trip \
    {XEP-0407 "Inviter Requests and Receives Invitation" (its closing </invite> corrected) and "Inviter sends Invitation to Invitee"} \
    -body {
        set ask [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-h5z/0253'
    id='kl2fax27' to='coven@mix.shakespeare.example' type='get'>
  <invite xmlns='urn:xmpp:mix:misc:0'>
      <invitee>cat@shakespeare.example</invitee>
  </invite>
</iq>}] invite]
        set answer [mix_child [mix_parse {<iq xmlns='jabber:client' from='coven@mix.shakespeare.example'
    id='kl2fax27' to='hag66@shakespeare.example/UUID-h5z/0253' type='result'>
  <invite xmlns='urn:xmpp:mix:misc:0'>
     <invitation>
        <inviter>hag66@shakespeare.example</inviter>
        <invitee>cat@shakespeare.example</invitee>
        <channel>coven@mix.shakespeare.example</channel>
        <token>ABCDEF</token>
      </invitation>
  </invite>
</iq>}] invite]
        set msg [mix_parse {<message xmlns='jabber:client' from='hag66@shakespeare.example/UUID-h5z/0253'
    id='f5pp2toz' to='cat@shakespeare.example'>
    <body>Would you like to join the coven?</body>
    <invitation xmlns='urn:xmpp:mix:misc:0'>
        <inviter>hag66@shakespeare.example</inviter>
        <invitee>cat@shakespeare.example</invitee>
        <channel>coven@mix.shakespeare.example</channel>
        <token>ABCDEF</token>
   </invitation>
</message>}]
        set inv [::tacky::mix::parse_invitation $msg]
        list [mix_same [::tacky::mix::invite_request cat@shakespeare.example] $ask] \
            [expr {[::tacky::mix::parse_invitation $answer] eq $::x407_invitation}] \
            [expr {$inv eq $::x407_invitation}] \
            [mix_same [::tacky::mix::invitation $inv $::tacky::mix::NS_MISC] [mix_child $msg invitation]] \
            [::tacky::mix::parse_invitation [mix_parse {<message xmlns='jabber:client'><body>x</body></message>}]]
    } -result {1 1 1 1 {}}

test mix-misc-an-invitation-ack-round-trips \
    {XEP-0407 "Invitee sends Acknowledgement to Inviter" (its unclosed <body> and </iq> corrected)} \
    -body {
        set msg [mix_parse {<message xmlns='jabber:client' from='cat@shakespeare.example/UUID-l1w/8813'
    id='b6p9llze' to='hag66@shakespeare.example/UUID-h5z/0253'>
    <body>No Thanks - too busy chasing mice....</body>
    <invitation-ack xmlns='urn:xmpp:mix:misc:0'>
        <value>Declined</value>
        <invitation>
           <inviter>hag66@shakespeare.example</inviter>
           <invitee>cat@shakespeare.example</invitee>
           <channel>coven@mix.shakespeare.example</channel>
           <token>ABCDEF</token>
         </invitation>
     </invitation-ack>
</message>}]
        set d [::tacky::mix::parse_invitation_ack $msg]
        list [dict get $d value] [expr {[dict get $d invitation] eq $::x407_invitation}] \
            [mix_same [::tacky::mix::invitation_ack [dict get $d value] [dict get $d invitation]] \
                 [mix_child $msg invitation-ack]]
    } -result {Declined 1 1}

test mix-muc-mirrors-are-read-from-disco-info \
    {XEP-0408: a MIX service's muc-mirror form and a MUC service's mix-mirror form name the other service; a plain answer names none} \
    -body {
        set mix [mix_parse {<iq xmlns='jabber:client' from='mix.shakespeare.example' id='lx09df27'
    to='hag66@shakespeare.example/UUID-c8y/1573' type='result'>
  <query xmlns='http://jabber.org/protocol/disco#info'>
    <identity category='conference' name='Shakespearean Chat Service' type='text'/>
    <feature var='urn:xmpp:mix:core:1'/>
    <x xmlns='jabber:x:data' type='result'>
      <field var='FORM_TYPE' type='hidden'>
        <value>urn:xmpp:mix:muc:0#muc-mirror</value>
      </field>
      <field var='muc-mirror' type='jid-single' label='Location of MUC mirror service'>
        <value>chat.shakespeare.example</value>
      </field>
    </x>
  </query>
</iq>}]
        set muc [mix_parse {<iq xmlns='jabber:client' from='chat.shakespeare.example' id='lx09df27'
    to='hag66@shakespeare.example/UUID-c8y/1573' type='result'>
  <query xmlns='http://jabber.org/protocol/disco#info'>
    <identity category='conference' name='Shakespearean Chat Service' type='text'/>
    <feature var='http://jabber.org/protocol/muc'/>
    <x xmlns='jabber:x:data' type='result'>
      <field var='FORM_TYPE' type='hidden'>
        <value>urn:xmpp:mix:muc:0#mix-mirror</value>
      </field>
      <field var='mix-mirror' type='jid-single' label='Location of MUC mirror service'>
        <value>mix.shakespeare.example</value>
      </field>
    </x>
  </query>
</iq>}]
        set plain [mix_parse {<query xmlns='http://jabber.org/protocol/disco#info'><feature var='urn:xmpp:mix:core:1'/></query>}]
        list [::tacky::mix::parse_mirror [mix_child $mix query]] \
            [::tacky::mix::parse_mirror [mix_child $muc query]] \
            [::tacky::mix::parse_mirror $plain]
    } -result {{muc_mirror chat.shakespeare.example mix_mirror {}} {muc_mirror {} mix_mirror mix.shakespeare.example} {muc_mirror {} mix_mirror {}}}

test mix-anon-jidmap-and-preferences-round-trip \
    {XEP-0404 "Value of JID Map Node", "User Requests and Recieves Preferences Template Form" and "User Updates Preferences"} \
    -body {
        set map [mix_parse {<items xmlns='http://jabber.org/protocol/pubsub' node='urn:xmpp:mix:nodes:jidmap'>
  <item id='123456'>
      <participant xmlns='urn:xmpp:mix:anon:0'>
         <jid>hecate@mix.shakespeare.example</jid>
      </participant>
  </item>
</items>}]
        set ask [mix_child [mix_parse {<iq xmlns='jabber:client' type='get' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='coven@mix.shakespeare.example' id='E6E10350'>
    <user-preference xmlns='urn:xmpp:mix:anon:0'/>
</iq>}] user-preference]
        set set [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='coven@mix.shakespeare.example' id='E6E10350'>
  <user-preference xmlns='urn:xmpp:mix:anon:0'>
    <x xmlns='jabber:x:data' type='submit'>
      <field var='FORM_TYPE' type='hidden'>
        <value>urn:xmpp:mix:anon:0</value>
      </field>
      <field var='JID Visibility'>
        <value>never</value>
      </field>
      <field var='Private Messages'>
        <value>allow</value>
      </field>
      <field var='vCard'>
        <value>block</value>
       </field>
     </x>
  </user-preference>
</iq>}] user-preference]
        set form [::tacky::mix::parse_user_preference $set]
        # The spec's untyped fields come back typed text-single from the
        # form helpers; the element and its values are the same otherwise.
        set built [mix_canon [mix_wire [::tacky::mix::user_preference $form]]]
        set spec [mix_canon $set]
        regsub -all {type text-single } $built {} built
        list [::tacky::mix::parse_jidmap $map] \
            [mix_same [::tacky::mix::user_preference] $ask] \
            [lmap f [dict get $form fields] { list [dict get $f var] [dict get $f value] }] \
            [expr {$built eq $spec}]
    } -result {{{id 123456 jid hecate@mix.shakespeare.example}} 1 {{FORM_TYPE urn:xmpp:mix:anon:0} {{JID Visibility} never} {{Private Messages} allow} {vCard block}} 1}

test mix-anon-join-takes-its-namespace \
    {XEP-0404 "User Joins a Channel and Specifies a preference": the join of urn:xmpp:mix:anon:0 is the core join's shape} \
    -body {
        set node [::tacky::mix::join {urn:xmpp:mix:nodes:messages urn:xmpp:mix:nodes:presence} "" $::tacky::mix::NS_ANON]
        list [dict get $node ns] [::tacky::mix::parse_join $node]
    } -result {urn:xmpp:mix:anon:0 {jid {} nodes {urn:xmpp:mix:nodes:messages urn:xmpp:mix:nodes:presence} nick {}}}
