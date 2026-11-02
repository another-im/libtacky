# The room and group skeletons of 1.1.6: XEP-0488 MUC token invites
# (muctoken.tcl), XEP-0452 MUC mention notifications (mucmention.tcl),
# XEP-0463 MUC affiliations versioning (mucaffver.tcl), XEP-0317 hats
# (hats.tcl) and XEP-0503 spaces (spaces.tcl's ::tacky::spaces). Their wire
# methods answer the reserved "not implemented" error and send nothing; their
# builders and parsers read the specifications' own examples (fetched from
# xmpp.org: XEP-0488 0.1.0, XEP-0452 0.2.2, XEP-0463 0.2.0, XEP-0317 0.3.1,
# XEP-0503 0.3.0) and write what they read back; nothing of them is
# advertised, and a join is what it was.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@example.com

# module method {wire arguments besides acc} reference
set stubs {
}

# The release that reserved it: 1.1.6 for every method new there, and
# 0.9.9-alpha6 for spaces create, reserved then.
proc reserved_error {module method ref} {
    set at [expr {"$module $method" eq "spaces create" ? "0.9.9-alpha6" : "1.1.6"}]
    return "not implemented: $module $method ($ref; reserved in the API at $at)"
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
    test rooms-stub-$module-$method-answers-the-reserved-error-on-the-onerror \
        "$module $method raises \"not implemented\" naming $ref, to the caller's -onerror" \
        {*}$stubs_env -body {
            set opts [list -acc $acc]
            foreach {k v} $wargs { lappend opts -$k $v }
            wait_call_error tacky $module $method {*}$opts
        } -result [reserved_error $module $method $ref]

    test rooms-stub-$module-$method-answers-the-reserved-error-on-the-frames-token \
        "a frame calling $module $method gets the reserved error on its token, and nothing is sent or emitted" \
        {*}$stubs_captured -body {
            set before [stub_traces]
            ::tacky::core::wire::dispatch [stub_frame $module $method $acc $wargs 41]
            stub_deliver 41
            set reply [lsearch -inline -exact -index 3 $::_emitted 41]
            list [lrange $reply 1 end] [expr {[stub_traces] eq $before}]
        } -result [list [list <Error> -token 41 -result [reserved_error $module $method $ref]] 1]
}

test rooms-no-skeleton-namespace-is-advertised \
    {our caps carry none of the five specifications' namespaces} \
    {*}$stubs_env -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        set hits [lmap v $vars {
            if {[regexp {muc-token-invite|token-invite|urn:xmpp:mmn|muc:affiliations|urn:xmpp:hats|urn:xmpp:spaces} $v]} {
                set v
            } else continue
        }]
        list [expr {[llength $vars] > 0}] $hits
    } -result {1 {}}

test rooms-a-join-carries-no-affiliations-version \
    {a room join is what it was before the XEP-0463 skeleton: no <mav/> in its muc <x/>} \
    {*}$stubs_env -body {
        $::_client muc join -jid room@muc.example.com -nick me
        set p [lindex [$::_client.conn get_written] end]
        set x [lindex [xsearch $p x -ns http://jabber.org/protocol/muc] 0]
        list [dict get $p tag] [expr {$x ne ""}] \
            [llength [xsearch $x mav -ns urn:xmpp:muc:affiliations:1]]
    } -result {presence 1 0}

# Every built node written as XML and read back, as the stream would: a
# stanza in jabber:client, its children inheriting what they do not set.
proc rt {node} {
    if {[dict get $node ns] eq ""} { dict set node ns jabber:client }
    ::tacky::core::xml::parse [::tacky::core::xml::write $node]
}
# A specification's example as the stream hands it over: the examples print
# their stanzas without the stream's jabber:client, which is put on the root.
proc px {xml} {
    set xml [string trim $xml]
    regexp {^<[^>]*>} $xml start
    if {![string match "*xmlns=*" $start]} {
        regsub {^<([^\s/>]+)} $xml "<\\1 xmlns='jabber:client'" xml
    }
    ::tacky::core::xml::parse $xml
}

# -- XEP-0488 --------------------------------------------------------------

test rooms-muctoken-request-is-the-specs-example \
    {request with delay and counter is §3.3's <request/>, and a bare one has no limits} \
    -body {
        set iq [rt [::tacky::muctoken::request news@commons.example.org -delay 2678400 -counter 5]]
        set r [lindex [xsearch $iq request -ns urn:xmpp:muc-token-invite:0] 0]
        set bare [rt [::tacky::muctoken::request news@commons.example.org]]
        list [xsearch $iq -get {@type @to}] [xsearch $r -get {@delay @counter}] \
            [dict get [lindex [xsearch $bare request] 0] attrs]
    } -result {{set news@commons.example.org} {2678400 5} {}}

test rooms-muctoken-request-refuses-a-limit-that-is-not-a-count \
    {a negative or non-numeric delay is refused before anything is built} \
    -body {
        list [catch {::tacky::muctoken::request r@m.example -delay -1}] \
             [catch {::tacky::muctoken::request r@m.example -counter x}]
    } -result {1 1}

test rooms-muctoken-reads-the-specs-token-replies \
    {the plain and the limited token replies of §3.2 and §3.3 read into token, delay and counter} \
    -body {
        set a [::tacky::muctoken::parse_token [px {<iq type='result' from='news@commons.example.org' to='louise@example.org' id='request1'>
  <token xmlns='urn:xmpp:muc-token-invite:0'>lyQZ1RzacYTlf3svGODYq1xVabNnMc2x</token>
</iq>}]]
        set b [::tacky::muctoken::parse_token [px {<iq type='result' from='news@commons.example.org' to='louise@example.org' id='request2'>
  <token xmlns='urn:xmpp:muc-token-invite:0'
         delay='604800'
         counter='5'
         >lyQZ1RzacYTlf3svGODYq1xVabNnMc2x</token>
</iq>}]]
        list $a $b [::tacky::muctoken::parse_token [px {<iq type='result' id='x'/>}]]
    } -result {{token lyQZ1RzacYTlf3svGODYq1xVabNnMc2x delay {} counter {} creator {}} {token lyQZ1RzacYTlf3svGODYq1xVabNnMc2x delay 604800 counter 5 creator {}} {}}

test rooms-muctoken-reads-the-specs-token-list \
    {§3.6's listing reads into both tokens with what is left of their limits} \
    -body {
        ::tacky::muctoken::parse_tokens [px {<iq type='result' to='louise@example.org' id='request3'>
  <tokens xmlns='urn:xmpp:muc-token-invite:0'>
    <token counter='3'>lyQZ1RzacYTlf3svGODYq1xVabNnMc2x</token>
    <token delay='183'>HIFac1EUx3gDA1TEXlblwQ2izGIqAUab</token>
  </tokens>
</iq>}]
    } -result {{token lyQZ1RzacYTlf3svGODYq1xVabNnMc2x delay {} counter 3 creator {}} {token HIFac1EUx3gDA1TEXlblwQ2izGIqAUab delay 183 counter {} creator {}}}

test rooms-muctoken-list-and-revoke-are-the-specs-examples \
    {the listing request is §3.6's <tokens/> get, the revocation §3.7's <revoke/> set} \
    -body {
        set l [rt [::tacky::muctoken::list_request news@commons.example.org]]
        set r [rt [::tacky::muctoken::revoke news@commons.example.org lyQZ1RzacYTlf3svGODYq1xVabNnMc2x]]
        list [xsearch $l -get @type] [xsearch $l tokens -get ns] \
            [xsearch $r -get @type] [xsearch $r revoke -ns urn:xmpp:muc-token-invite:0 -get body]
    } -result {get urn:xmpp:muc-token-invite:0 set lyQZ1RzacYTlf3svGODYq1xVabNnMc2x}

test rooms-muctoken-an-expired-token-is-told-from-a-wrong-password \
    {<expired-token/> beside <not-authorized/> in a join error reads 1, the error alone 0} \
    -body {
        set e [px {<presence type='error' from='news@commons.example.org/louise'><error type='auth'><not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/><expired-token xmlns='urn:xmpp:muc-token-invite:0'/></error></presence>}]
        set w [px {<presence type='error' from='news@commons.example.org/louise'><error type='auth'><not-authorized xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></presence>}]
        list [::tacky::muctoken::expired $e] [::tacky::muctoken::expired $w]
    } -result {1 0}

test rooms-muctoken-the-uri-round-trips \
    {§3.4's xmpp:ROOM?join;password=TOKEN is written and read back, an escaped token too; a URI without a password reads ""} \
    -body {
        set u [::tacky::muctoken::uri news@commons.example lyQZ1RzacYTlf3svGODYq1xVabNnMc2x]
        set v [::tacky::muctoken::uri news@commons.example {a+b/c=;d}]
        list $u [::tacky::muctoken::parse_uri $u] $v [::tacky::muctoken::parse_uri $v] \
            [::tacky::muctoken::parse_uri xmpp:news@commons.example?join] \
            [::tacky::muctoken::parse_uri xmpp:news@commons.example?message\;password=x]
    } -result {{xmpp:news@commons.example?join;password=lyQZ1RzacYTlf3svGODYq1xVabNnMc2x} {room news@commons.example token lyQZ1RzacYTlf3svGODYq1xVabNnMc2x} {xmpp:news@commons.example?join;password=a%2Bb%2Fc%3D%3Bd} {room news@commons.example token {a+b/c=;d}} {} {}}

# -- XEP-0452 --------------------------------------------------------------

set MMN_EXAMPLE {<message to='hag66@shakespeare.lit' from='coven@chat.shakespeare.lit'>
  <mentions xmlns='urn:xmpp:mmn:0'>
    <forwarded xmlns='urn:xmpp:forward:0'>
      <delay xmlns='urn:xmpp:delay' stamp='2020-12-03T14:45:56Z'/>
      <message type='groupchat' id='ad22c55c-5a20-4185-8735-af2eb8d459a9'
          to='coven@chat.shakespeare.lit'
          from='coven@chat.shakespeare.lit/firstwitch'
          xml:lang='en'>
        <body>secondwitch: Thrice the brinded cat hath mew'd.</body>
        <reference xmlns='urn:xmpp:reference:0'
            type='mention'
            begin='0'
            uri='xmpp:hag66@shakespeare.lit'
            end='11'/>
        <stanza-id xmlns='urn:xmpp:sid:0'
                   id='5f3dbc5e-e1d3-4077-a492-693f3769c7ad'
                   by='coven@chat.shakespeare.lit'/>
      </message>
    </forwarded>
  </mentions>
</message>}

test rooms-mucmention-reads-the-specs-notification \
    {§3.2's forwarded message reads into the room, the delay stamp and the groupchat message with its reference} \
    -body {
        set n [::tacky::mucmention::parse [px $MMN_EXAMPLE]]
        set m [dict get $n message]
        list [dict get $n room] [dict get $n stamp] [xsearch $m -get @id] \
            [xsearch $m reference -ns urn:xmpp:reference:0 -get @uri]
    } -result {coven@chat.shakespeare.lit 2020-12-03T14:45:56Z ad22c55c-5a20-4185-8735-af2eb8d459a9 xmpp:hag66@shakespeare.lit}

test rooms-mucmention-a-notification-not-from-its-room-is-not-one \
    {a forwarded message from another room, a sender with a resource, or a forwarded chat message reads ""} \
    -body {
        set other [string map {from='coven@chat.shakespeare.lit/firstwitch' from='other@chat.shakespeare.lit/firstwitch'} $MMN_EXAMPLE]
        set full [string map {"to='hag66@shakespeare.lit' from='coven@chat.shakespeare.lit'" "to='hag66@shakespeare.lit' from='coven@chat.shakespeare.lit/x'"} $MMN_EXAMPLE]
        set chat [string map {type='groupchat' type='chat'} $MMN_EXAMPLE]
        lmap x [list $other $full $chat {<message from='coven@chat.shakespeare.lit'><body>hi</body></message>}] {
            ::tacky::mucmention::parse [px $x]
        }
    } -result {{} {} {} {}}

test rooms-mucmention-wrap-round-trips \
    {what wrap builds, written and read back, parses into what the spec's example does} \
    -body {
        set n [::tacky::mucmention::parse [px $MMN_EXAMPLE]]
        set w [rt [::tacky::mucmention::wrap coven@chat.shakespeare.lit hag66@shakespeare.lit \
            [dict get $n message] 2020-12-03T14:45:56Z]]
        set n2 [::tacky::mucmention::parse $w]
        list [expr {[dict get $n2 room] eq [dict get $n room]}] [dict get $n2 stamp] \
            [xsearch [dict get $n2 message] body -get body] [::tacky::mucmention::config_field true]
    } -result {1 2020-12-03T14:45:56Z {secondwitch: Thrice the brinded cat hath mew'd.} {muc#roomconfig_forwardmentions 1}}

# -- XEP-0463 --------------------------------------------------------------

test rooms-mucaffver-request-is-a-bootstrap-or-since-a-version \
    {request with no version is §5.1's bootstrap <mav/>, with one it carries since} \
    -body {
        set a [rt [::tacky::mucaffver::request]]
        set b [rt [::tacky::mucaffver::request 9pacabr2q1]]
        list [dict get $a ns] [dict get $a attrs] [dict get $b attrs]
    } -result {urn:xmpp:muc:affiliations:1 {} {since 9pacabr2q1}}

test rooms-mucaffver-reads-the-specs-answers \
    {§5.2's full response, versioned diff, empty full response and self-presence statement read into their kinds and items} \
    -body {
        set full [px {<message from='news@chat.commons.example' to='louise@commons.example/desktop'>
  <x xmlns='http://jabber.org/protocol/muc#user'>
    <mav xmlns='urn:xmpp:muc:affiliations:1' until='ruz41312vw' />
    <item jid='louise@commons.example' affiliation='owner' />
    <item jid='peter@commons.example' affiliation='owner' />
    <item jid='rosa@commons.example' affiliation='owner' />
  </x>
</message>}]
        set diff [px {<message from='news@chat.commons.example' to='louise@commons.example/desktop'>
  <x xmlns='http://jabber.org/protocol/muc#user'>
    <mav xmlns='urn:xmpp:muc:affiliations:1' since='9pacabr2q1' until='ruz41312vw' />
    <item jid='vladimir@commons.example' affiliation='none' />
    <item jid='rosa@commons.example' affiliation='owner' />
  </x>
</message>}]
        set empty [px {<message from='news@chat.commons.example' to='louise@commons.example/desktop'>
  <x xmlns='http://jabber.org/protocol/muc#user'>
    <mav xmlns='urn:xmpp:muc:affiliations:1' until='ruz41312vw' />
  </x>
</message>}]
        set self [px {<presence from='news@chat.commons.example' to='louise@commons.example/desktop'>
  <x xmlns='http://jabber.org/protocol/muc#user'>
    <mav xmlns='urn:xmpp:muc:affiliations:1' until='ruz41312vw' />
    <item affiliation='member' role='participant'/>
    <status code='110'/>
  </x>
</presence>}]
        set f [::tacky::mucaffver::parse $full]
        set d [::tacky::mucaffver::parse $diff]
        set e [::tacky::mucaffver::parse $empty]
        set s [::tacky::mucaffver::parse $self]
        list [dict get $f kind] [dict get $f until] [lmap i [dict get $f items] {dict get $i jid}] \
            [dict get $d kind] [dict get $d since] [lmap i [dict get $d items] {dict get $i affiliation}] \
            [dict get $e kind] [dict get $e items] [dict get $s kind] [dict get $s until] [dict get $s items]
    } -result {full ruz41312vw {louise@commons.example peter@commons.example rosa@commons.example} diff 9pacabr2q1 {none owner} full {} version ruz41312vw {}}

test rooms-mucaffver-a-stanza-with-no-version-reads-nothing \
    {a muc#user <x/> with no <mav/>, and an iq, read ""} \
    -body {
        list [::tacky::mucaffver::parse [px {<presence from='r@m.example/a'><x xmlns='http://jabber.org/protocol/muc#user'><item affiliation='member' role='participant'/></x></presence>}]] \
             [::tacky::mucaffver::parse [px {<iq type='result' id='a'/>}]]
    } -result {{} {}}

test rooms-mucaffver-a-diff-is-laid-over-the-cache \
    {a full response replaces the cache, a diff changes and removes, a version statement keeps it} \
    -body {
        set full [dict create kind full since "" until v1 items [list \
            {jid louise@commons.example affiliation owner role {}} \
            {jid vladimir@commons.example affiliation member role {}}]]
        set c [::tacky::mucaffver::apply {old@x.example member} $full]
        set diff [dict create kind diff since v1 until v2 items [list \
            {jid vladimir@commons.example affiliation none role {}} \
            {jid rosa@commons.example affiliation admin role {}}]]
        set c2 [::tacky::mucaffver::apply $c $diff]
        list $c $c2 [::tacky::mucaffver::apply $c2 {kind version since {} until v2 items {}}]
    } -result {{louise@commons.example owner vladimir@commons.example member} {louise@commons.example owner rosa@commons.example admin} {louise@commons.example owner rosa@commons.example admin}}

# -- XEP-0317 --------------------------------------------------------------

set HATS_PRESENCE {<presence
    from='meeting123@meetings.example.com/Harry'
    id='D568A74F-E062-407C-83E9-531E91526516'
    to='someone@example.com/foo'>
  <x xmlns='http://jabber.org/protocol/muc#user'>
    <item affiliation='owner' role='moderator'/>
  </x>
  <hats xmlns='urn:xmpp:hats:0'>
    <hat title='Host' uri='http://schemas.example.com/hats#host' hue='327.255249' xml:lang='en-us'>
      <badge xmlns="urn:example:badges" level="3"/>
    </hat>
    <hat title='Presenter' uri='http://schemas.example.com/hats#presenter' hue='171.430664' xml:lang='en-us'>
      <badge xmlns="urn:example:badges" level="5"/>
    </hat>
  </hats>
</presence>}

test rooms-hats-reads-the-specs-presence \
    {§3.1's presence with two hats reads into both, with title, hue and language} \
    -body { ::tacky::hats::parse [px $HATS_PRESENCE] } \
    -result {{uri http://schemas.example.com/hats#host title Host hue 327.255249 lang en-us} {uri http://schemas.example.com/hats#presenter title Presenter hue 171.430664 lang en-us}}

test rooms-hats-build-round-trips \
    {what build makes of the parsed hats, written and read back, parses into the same hats} \
    -body {
        set hats [::tacky::hats::parse [px $HATS_PRESENCE]]
        set back [::tacky::hats::parse [j presence { j #as-is [rt [::tacky::hats::build $hats]] }]]
        expr {$back eq $hats}
    } -result 1

test rooms-hats-a-hat-without-uri-or-title-is-left-out \
    {a hat missing its uri or title is skipped, and a hue out of range reads ""} \
    -body {
        ::tacky::hats::parse [px {<presence from='r@m.example/a'><hats xmlns='urn:xmpp:hats:0'><hat title='No uri'/><hat uri='u:1'/><hat uri='u:2' title='T' hue='400'/></hats></presence>}]
    } -result {{uri u:2 title T hue {} lang {}}}

test rooms-hats-reads-the-rooms-hash \
    {§2's muc#roominfo form gives hats#hash} \
    -body {
        set iq [px {<iq from='physicsforpoets@courses.example.edu' id='p87Ne' to='professor@example.edu/office' type='result'>
  <query xmlns='http://jabber.org/protocol/disco#info'>
    <identity category='conference' type='text' name='Shakespearean Chat Service'/>
    <feature var='urn:xmpp:hats:0'/>
    <x xmlns='jabber:x:data' type='result'>
      <field var='FORM_TYPE' type='hidden'>
        <value>http://jabber.org/protocol/muc#roominfo</value>
      </field>
      <field var='hats#hash' type='text-single' label='Hats hash'>
        <value>d0f8d96ef806c440d4d2bce0bb56244540fd292f</value>
      </field>
    </x>
  </query>
</iq>}]
        ::tacky::hats::hash [::tacky::forms::parse [lindex [xsearch $iq query x] 0]]
    } -result d0f8d96ef806c440d4d2bce0bb56244540fd292f

test rooms-hats-the-assign-command-is-the-specs-submission \
    {command assign with values is §3.5's submitted form; a bare one executes alone; an unknown name is refused} \
    -body {
        set iq [rt [::tacky::hats::command physicsforpoets@courses.example.edu assign \
            {hats#jid terry.anderson@example.edu hats#uri http://tech.example.edu/hats#TeacherAssistant}]]
        set cmd [lindex [xsearch $iq command -ns http://jabber.org/protocol/commands] 0]
        set form [::tacky::forms::parse [lindex [xsearch $cmd x] 0]]
        set bare [rt [::tacky::hats::command physicsforpoets@courses.example.edu list]]
        list [xsearch $iq -get @type] [xsearch $cmd -get {@node @action}] [dict get $form type] \
            [lmap f [dict get $form fields] {list [dict get $f var] [dict get $f value]}] \
            [xsearch $bare command -get @node] [llength [xsearch $bare command x]] \
            [catch {::tacky::hats::command r@m.example wear}]
    } -result {set {urn:xmpp:hats:commands:assign execute} submit {{FORM_TYPE urn:xmpp:hats:commands} {hats#jid terry.anderson@example.edu} {hats#uri http://tech.example.edu/hats#TeacherAssistant}} urn:xmpp:hats:commands:list 0 1}

test rooms-hats-reads-the-specs-lists \
    {§3.4's list and §3.7's list-assigned results read into hats, the assigned ones with their JID} \
    -body {
        set list [px {<iq from='physicsforpoets@courses.example.edu' id='fdi3n2b6' to='professor@example.edu/office' type='result' xml:lang='en'>
  <command xmlns='http://jabber.org/protocol/commands' node='urn:xmpp:hats:commands:list' status='completed' sessionid='A971D19A-2226-4DAD-B261-9D0886B9A026'>
    <x xmlns='jabber:x:data' type='result'>
      <title>Hats List</title>
      <reported>
        <field var='hats#title'/>
        <field var='hats#uri'/>
        <field var='hats#hue'/>
      </reported>
      <item>
        <field var='hats#title'><value>Host</value></field>
        <field var='hats#uri'><value>http://schemas.example.com/hats#host</value></field>
        <field var='hats#hue'><value>327.255249</value></field>
      </item>
      <item>
        <field var='hats#title'><value>Presenter</value></field>
        <field var='hats#uri'><value>http://schemas.example.com/hats#presenter</value></field>
        <field var='hats#hue'><value>171.430664</value></field>
      </item>
    </x>
  </command>
</iq>}]
        set assigned [px {<iq from='physicsforpoets@courses.example.edu' id='fdi3n2b6' to='professor@example.edu/office' type='result' xml:lang='en'>
  <command xmlns='http://jabber.org/protocol/commands' node='urn:xmpp:hats:commands:list-assigned' status='completed' sessionid='A971D19A-2226-4DAD-B261-9D0886B9A026'>
    <x xmlns='jabber:x:data' type='result'>
      <title>Assigned Hats List</title>
      <reported>
        <field var='hats#jid'/>
        <field var='hats#uri'/>
        <field var='hats#title'/>
        <field var='hats#hue'/>
      </reported>
      <item>
        <field var='hats#jid'><value>terry.anderson@example.edu</value></field>
        <field var='hats#uri'><value>http://tech.example.edu/hats#TeacherAssistant</value></field>
        <field var='hats#title'><value>Assistant</value></field>
        <field var='hats#hue'><value>327.255249</value></field>
      </item>
    </x>
  </command>
</iq>}]
        list [::tacky::hats::parse_list $list] [::tacky::hats::parse_list $assigned]
    } -result {{{uri http://schemas.example.com/hats#host title Host hue 327.255249} {uri http://schemas.example.com/hats#presenter title Presenter hue 171.430664}} {{uri http://tech.example.edu/hats#TeacherAssistant title Assistant hue 327.255249 jid terry.anderson@example.edu}}}

# -- XEP-0503 --------------------------------------------------------------

test rooms-spaces-node-config-follows-the-specs-table \
    {§3's configuration: the space type, the MUST and SHOULD notifications, open for public and authorize for private} \
    -body {
        set pub [::tacky::spaces::node_config public]
        set priv [::tacky::spaces::node_config private]
        list [dict get $pub pubsub#type] [dict get $pub pubsub#notify_retract] \
            [dict get $pub pubsub#persist_items] [dict get $pub pubsub#purge_offline] \
            [dict get $pub pubsub#access_model] [dict get $priv pubsub#access_model] \
            [expr {[dict get $pub pubsub#publish_model] ne "open"}] \
            [catch {::tacky::spaces::node_config secret}]
    } -result {urn:xmpp:spaces:0 1 1 0 open authorize 1 1}

test rooms-spaces-reads-the-specs-node-list \
    {§5.1's answer reads into the three spaces' service, node and name} \
    -body {
        ::tacky::spaces::parse_items [px {<iq type='result' to='emacs-user@megacorp.example.com/cool-client' from='megacorp-pubsub.example.com' id='spaces-items'>
  <item jid='megacorp-pubsub.example.com' node='dev' name='The developers corner'/>
  <item jid='megacorp-pubsub.example.com' node='sales' name='Sales team'/>
  <item jid='megacorp-pubsub.example.com' node='management' name='The bosses lounge'/>
</iq>}]
    } -result {{jid megacorp-pubsub.example.com node dev name {The developers corner}} {jid megacorp-pubsub.example.com node sales name {Sales team}} {jid megacorp-pubsub.example.com node management name {The bosses lounge}}}

test rooms-spaces-reads-the-specs-metadata \
    {§5.2's disco#info reads into node, title, creator and owners; a node of another type reads ""} \
    -body {
        set xml {<iq type='result' from='megacorp-pubsub.example.com' to='emacs-user@megacorp.example.com/cool-client' id='space-metadata'>
  <query xmlns='http://jabber.org/protocol/disco#info' node='dev'>
    <identity category='pubsub' type='leaf'/>
    <feature var='http://jabber.org/protocol/pubsub'/>
    <x xmlns='jabber:x:data' type='result'>
      <field var='FORM_TYPE' type='hidden'>
        <value>http://jabber.org/protocol/pubsub#meta-data</value>
      </field>
      <field var='pubsub#type'>
        <value>urn:xmpp:spaces:0</value>
      </field>
      <field var='pubsub#creator' label='Node creator' type='jid-single'>
        <value>lead-dev@megacorp.example.com</value>
      </field>
      <field var='pubsub#title'>
        <value>The developers corner</value>
      </field>
      <field var='pubsub#owner' label='Node owners' type='jid-multi'>
        <value>lead-dev@megacorp.example.com</value>
        <value>lead-dev-friend@megacorp.example.com</value>
      </field>
    </x>
  </query>
</iq>}
        list [::tacky::spaces::parse_meta [px $xml]] \
             [::tacky::spaces::parse_meta [px [string map {urn:xmpp:spaces:0 urn:xmpp:microblog:0} $xml]]]
    } -result {{node dev title {The developers corner} creator lead-dev@megacorp.example.com owners {lead-dev@megacorp.example.com lead-dev-friend@megacorp.example.com}} {}}

test rooms-spaces-reads-the-specs-content \
    {§5.4's items read into three rooms (autojoin and pinned kept) and one node; the link item is ignored; §5.2.1's avatar and banner (the banner's stray self-closing item as one well-formed) read into their infos} \
    -body {
        set c [::tacky::spaces::parse_content [px {<iq type='result' from='megacorp-pubsub.example.com' to='emacs-user@megacorp.example.com/cool-client' id='space-items'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <items node='dev'>
      <item id='boring-software@conference.megacorp.example.com'>
        <conference xmlns='urn:xmpp:bookmarks:1' name='ERP 3000' autojoin='true' />
      </item>
      <item id='programming-socks@conference.megacorp.example.com'>
        <conference xmlns='urn:xmpp:bookmarks:1' name='Share your best programming socks deal HERE'>
          <extensions>
            <pinned xmlns='urn:xmpp:bookmarks-pinning:0'/>
          </extensions>
        </conference>
      </item>
      <item id='editors@conference.megacorp.example.com'>
        <conference xmlns='urn:xmpp:bookmarks:1' name='Settling the text editor wars'>
        </conference>
      </item>
      <item id='https://megacorp.example.com/dev-team-presentation'>
        <x xmlns='jabber:x:oob'>
          <url>https://megacorp.example.com/dev-team-presentation</url>
        </x>
      </item>
      <item id='some-hash'>
        <subscription xmlns="urn:xmpp:pubsub:subscription:0" server="megacorp-pubsub.example.com" node="dev-announcements" />
      </item>
      <item id="urn:xmpp:spaces:avatar:metadata:0">
        <metadata xmlns='urn:xmpp:avatar:metadata'>
          <info bytes='420' height='64' width='64' type='image/jpeg' url='https://permanent-uploads.megacorp.example.com/dev/avatar.jpg' id='sha1-of-dev.jpg' />
        </metadata>
      </item>
      <item id="urn:xmpp:spaces:banner:metadata:0">
        <metadata xmlns='urn:xmpp:avatar:metadata'>
          <info bytes='4242' height='64' width='256' type='image/jpeg' url='https://permanent-uploads.megacorp.example.com/dev/banner.jpg' id='sha1-of-banner.jpg' />
        </metadata>
      </item>
    </items>
  </pubsub>
</iq>}]]
        list [lmap r [dict get $c rooms] {list [dict get $r jid] [dict get $r autojoin] [dict get $r pinned]}] \
            [dict get $c nodes] \
            [dict get [lindex [dict get $c avatar] 0] url] [dict get [lindex [dict get $c banner] 0] width]
    } -result {{{boring-software@conference.megacorp.example.com 1 0} {programming-socks@conference.megacorp.example.com 0 1} {editors@conference.megacorp.example.com 0 0}} {{server megacorp-pubsub.example.com node dev-announcements}} https://permanent-uploads.megacorp.example.com/dev/avatar.jpg 256}

test rooms-spaces-a-room-item-round-trips \
    {room_item, written and read back inside an items answer, reads as the room it names} \
    -body {
        set iq [j iq -type result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node dev { j #as-is [rt [::tacky::spaces::room_item editors@conference.megacorp.example.com Editors]] }
            }
        }]
        dict get [::tacky::spaces::parse_content [rt $iq]] rooms
    } -result {{jid editors@conference.megacorp.example.com name Editors autojoin 0 pinned 0}}

test rooms-spaces-reads-a-rooms-parent \
    {§5.5's room disco#info names its space through the spaces form; muc#roomconfig_pubsub alone does too; neither reads ""} \
    -body {
        set xml {<iq from='programming-socks@conference.megacorp.example.com' to='emacs-user@megacorp.example.com/cool-client' type='result'>
  <query xmlns='http://jabber.org/protocol/disco#info'>
  <feature var='urn:xmpp:spaces:0'/>
  <x xmlns='jabber:x:data' type='result'>
    <field var='FORM_TYPE' type='hidden'>
      <value>urn:xmpp:spaces:0</value>
    </field>
    <field var='parent' label='Space parent'>
      <value>xmpp:megacorp-pubsub.example.com?;node=dev</value>
    </field>
  </x>
  <x xmlns='jabber:x:data' type='result'>
    <field var='FORM_TYPE' type='hidden'>
      <value>http://jabber.org/protocol/muc#roominfo</value>
    </field>
    <field var='muc#roomconfig_pubsub' label='Associated pubsub node'>
      <value>xmpp:megacorp-pubsub.example.com?;node=legacy</value>
    </field>
  </x>
</query>
</iq>}
        # The same answer with the spaces form left out: the first <x/>.
        set from [string first "<x xmlns='jabber:x:data'" $xml]
        set to [expr {[string first </x> $xml $from] + 3}]
        set legacy [string replace $xml $from $to]
        list [::tacky::spaces::parent [px $xml]] [::tacky::spaces::parent [px $legacy]] \
            [::tacky::spaces::parent [px {<iq type='result'><query xmlns='http://jabber.org/protocol/disco#info'/></iq>}]]
    } -result {{service megacorp-pubsub.example.com node dev} {service megacorp-pubsub.example.com node legacy} {}}

# muc#roomconfig_pubsub is XEP-0045's associated node, which a room may
# name for anything: it is the space only in a room that says it takes part
# in spaces (urn:xmpp:spaces:0), and a parent whose service is no JID is
# none (the audit of 2026-11-02, W2-4).
test rooms-spaces-a-pubsub-node-alone-is-no-parent \
    {muc#roomconfig_pubsub in a room without the spaces feature names no space; a parent naming no JID is none} \
    -body {
        set plain {<iq type='result'><query xmlns='http://jabber.org/protocol/disco#info'>
  <x xmlns='jabber:x:data' type='result'>
    <field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/muc#roominfo</value></field>
    <field var='muc#roomconfig_pubsub'><value>xmpp:pubsub.example.com?;node=blog</value></field>
  </x>
</query></iq>}
        set bad {<iq type='result'><query xmlns='http://jabber.org/protocol/disco#info'>
  <feature var='urn:xmpp:spaces:0'/>
  <x xmlns='jabber:x:data' type='result'>
    <field var='FORM_TYPE' type='hidden'><value>urn:xmpp:spaces:0</value></field>
    <field var='parent'><value>xmpp:a@b@c?;node=dev</value></field>
  </x>
</query></iq>}
        list [::tacky::spaces::parent [px $plain]] [::tacky::spaces::parent [px $bad]] \
            [::tacky::spaces::parse_uri {xmpp:a@b@c?;node=dev}]
    } -result {{} {} {}}

test rooms-spaces-the-node-uri-round-trips \
    {uri writes xmpp:SERVICE?;node=NODE and parse_uri reads it back; a join URI names no node} \
    -body {
        set u [::tacky::spaces::uri megacorp-pubsub.example.com {dev team}]
        list $u [::tacky::spaces::parse_uri $u] [::tacky::spaces::parse_uri xmpp:r@m.example?join]
    } -result {{xmpp:megacorp-pubsub.example.com?;node=dev%20team} {service megacorp-pubsub.example.com node {dev team}} {}}

test rooms-spaces-the-content-request-asks-the-node \
    {content_request is §5.4's pubsub <items node/> get, items_request a disco#items get} \
    -body {
        set c [rt [::tacky::spaces::content_request megacorp-pubsub.example.com dev]]
        set i [rt [::tacky::spaces::items_request megacorp-pubsub.example.com]]
        list [xsearch $c -get {@type @to}] [xsearch $c pubsub items -get @node] \
            [xsearch $i query -get ns]
    } -result {{get megacorp-pubsub.example.com} dev http://jabber.org/protocol/disco#items}
