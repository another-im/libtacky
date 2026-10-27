# The social, media and call protocols skeletoned in 1.1.6 (area E): XEP-0277
# Microblogging with its comments, XEP-0501 Pubsub Stories (over XEP-0472),
# XEP-0491 WebXDC, XEP-0507 Jingle Content Category, XEP-0298 Coin and
# XEP-0483 HTTP Online Meetings. Their wire methods answer the reserved
# error ("reserved in the API at 1.1.6" for the ones added then) and nothing else (the ones reserved at 0.9.9-alpha6 are
# test_microblog's, test_stubs_messaging's and test_stubs_groups'; the ones
# added in 1.1.6 are here), nothing of them is advertised, and their pure
# builders and parsers read the XEPs' own examples and write what they read.
#
# The examples are the XEPs' as published on xmpp.org (XEP-0277 0.6.5,
# XEP-0472 0.2.1, XEP-0501 0.2.0, XEP-0491 0.1.4, XEP-0507 0.1.0, XEP-0298
# 0.2, XEP-0483 0.2.0), with two edits each named where it is made: XML
# comments are taken out (the stream refuses them, as restricted XML must),
# and XEP-0298's first example closes its <jingle> start tag one attribute
# early, a typo mended here.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@example.com
set ssSchemaFile [file join [file dirname [file dirname \
    [file dirname [file normalize [info script]]]]] schema tacky.schema.json]

proc ss_schema {} {
    set f [open $::ssSchemaFile]
    fconfigure $f -encoding utf-8
    set doc [::tacky::core::json::parse [read $f]]
    close $f
    return $doc
}

proc ss_reserved {module method ref} {
    return "not implemented: $module $method ($ref; reserved in the API at 1.1.6)"
}

# An example's text as a node: comments out, as the header says, and read
# inside a jabber:client parent as the stream reads a stanza (an example's
# <iq/> or <message/> names no namespace of its own).
proc ss_xml {text} {
    set text [regsub -all {<!--.*?-->} $text ""]
    set wrap [::tacky::core::xml::parse "<stream xmlns='jabber:client'>$text</stream>"]
    lindex [dict get $wrap children] 0
}

# What a builder made, through the writer and the reader: the wire form (a
# stanza with no namespace of its own written inside jabber:client, as the
# session writes one).
proc ss_wire {node} {
    if {[dict get $node ns] ne ""} {
        return [::tacky::core::xml::parse [::tacky::core::xml::write $node]]
    }
    set wrap [j stream -ns jabber:client { j #as-is $node }]
    lindex [dict get [::tacky::core::xml::parse [::tacky::core::xml::write $wrap]] children] 0
}

# ---------------------------------------------------------------------------
# The stubs added in 1.1.6
# ---------------------------------------------------------------------------

# module method {wire arguments besides acc} reference
set ssStubs {
    microblog retract_comment {jid bob@example.com id post1 comment c1} XEP-0277
    webxdc    send_realtime   {jid bob@example.com app_id t1 data aGVsbG8K} XEP-0491
    calls     conference_info {sid tk-1}                               XEP-0298
    meetings  services        {}                                       XEP-0483
    meetings  create          {type jitsi id my_meeting desc Standards} XEP-0483
    meetings  invite          {jid bob@example.com url https://meet.example/x type jitsi} XEP-0483
    meetings  retract         {jid bob@example.com id invite_01}       XEP-0483
    meetings  accept          {jid bob@example.com id invite_01}       XEP-0483
    meetings  reject          {jid bob@example.com id invite_01}       XEP-0483
    meetings  leave           {jid bob@example.com id invite_01}       XEP-0483
}

proc ss_frame {module method acc wargs token} {
    set obj [list "\"acc\":\"$acc\""]
    foreach {k v} $wargs { lappend obj "\"$k\":\"$v\"" }
    return "\[\"$module\",\"$method\",{[join $obj ,]},$token\]"
}

proc ss_traces {} {
    set events [lmap e $::_emitted {
        if {[lindex $e 0] eq "callback"} continue
        set e
    }]
    list [llength [$::_client.conn get_written]] $events
}

set ssEnv [tacky_env -mock conn -account $acc]
set ssCaptured [tacky_env -mock conn -capture-emit 1 -account $acc \
    -extra-setup {interp alias {} ::tacky::backend {} ::tacky} \
    -extra-cleanup {interp alias {} ::tacky::backend {}}]

proc ss_deliver {keep} {
    set ns [info object namespace ::tacky]
    foreach e $::_emitted {
        if {[lindex $e 0] ne "callback" || [dict get [lrange $e 2 end] -token] eq $keep} continue
        ${ns}::my _callback {*}[lrange $e 1 end]
    }
}

foreach {module method wargs ref} $ssStubs {
    test stubs-social-$module-$method-answers-the-reserved-error-on-the-onerror \
        "$module $method raises \"not implemented\" naming $ref, to the caller's -onerror" \
        {*}$ssEnv -body {
            set opts [list -acc $acc]
            foreach {k v} $wargs { lappend opts -$k $v }
            wait_call_error tacky $module $method {*}$opts
        } -result [ss_reserved $module $method $ref]

    test stubs-social-$module-$method-answers-the-reserved-error-on-the-frames-token \
        "a frame calling $module $method gets the reserved error on its token, and nothing is sent or emitted" \
        {*}$ssCaptured -body {
            set before [ss_traces]
            ::tacky::core::wire::dispatch [ss_frame $module $method $acc $wargs 53]
            ss_deliver 53
            set reply [lsearch -inline -exact -index 3 $::_emitted 53]
            list [lrange $reply 1 end] [expr {[ss_traces] eq $before}]
        } -result [list [list <Error> -token 53 -result [ss_reserved $module $method $ref]] 1]
}

test stubs-social-the-meetings-module-names-the-same-methods-everywhere \
    {the schema's meetings methods are the pairs the wire admits and the module's own verbs, and the suite calls every one} \
    {*}$ssEnv -body {
        set schema [lsort [dict keys [dict get [ss_schema] modules meetings methods]]]
        set wire [lsort [dict get $::tacky::core::wire::methods meetings]]
        set own [lsort [lmap m [$::_client.meetings info methods] {
            if {$m in {cget configure configurelist destroy info} || [string is upper [string index $m 0]]} continue
            set m
        }]]
        set called [lsort [lmap {m v w r} $::ssStubs { if {$m ne "meetings"} continue; set v }]]
        list [expr {$schema eq $wire}] [expr {$schema eq $own}] \
            [expr {$schema eq $called}] $schema [dict get [ss_schema] modules meetings scope]
    } -result {1 1 1 {accept create invite leave reject retract services} account}

test stubs-social-the-new-events-are-reserved \
    {the events added in 1.1.6 are in the schema marked dead: a host may subscribe, nothing emits them} \
    -body {
        set mods [dict get [ss_schema] modules]
        lmap {m e} {stories Retracted webxdc Realtime calls ConferenceInfo
                    meetings Invited meetings Answered meetings Retracted} {
            list $m $e [dict get $mods $m events $e dead] [dict get $mods $m events $e since]
        }
    } -result {{stories Retracted true 1.1.6} {webxdc Realtime true 1.1.6} {calls ConferenceInfo true 1.1.6} {meetings Invited true 1.1.6} {meetings Answered true 1.1.6} {meetings Retracted true 1.1.6}}

test stubs-social-replies-and-events-are-typed-on-the-wire \
    {conference_info, services and create answer objects or lists, and the new events carry them or bytes, so tacky::core::wire types each rather than sending a Tcl value as text} \
    -body {
        lmap key {calls/conference_info meetings/services meetings/create
                  calls/<ConferenceInfo> meetings/<Invited> webxdc/<Realtime>} {
            ::tacky::core::wire::jsonify has_schema $key
        }
    } -result {1 1 1 1 1 1}

test stubs-social-nothing-of-the-area-is-advertised \
    {our caps name none of microblog, social feed or stories, WebXDC, content category, Coin or online meetings (XEP-0482's call-invites, live for Muji, stays as it was): a peer is told nothing we do not do} \
    {*}$ssEnv -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        set hits [lmap v $vars {
            if {[regexp {microblog|social-feed|stor(y|ies)|webxdc|category|coin|conference-info|online-meetings} $v]} {
                set v
            } else continue
        }]
        list [expr {[llength $vars] > 0}] $hits
    } -result {1 {}}

test stubs-social-the-modules-and-hooks-are-installed-and-silent \
    {meetings is a module of every account's client; its hooks, and microblog's, stories', webxdc's and calls', exist and do nothing when called} \
    {*}$ssEnv -body {
        set before [llength [$::_client.conn get_written]]
        set node [j message -from bob@example.com]
        $::_client.meetings OnMessage bob@example.com $node
        $::_client.microblog OnEvent bob@example.com $node
        $::_client.stories OnEvent bob@example.com $node
        $::_client.webxdc OnMessage bob@example.com bob@example.com $node
        $::_client.calls OnConferenceInfo tk-1 bob@example.com/x $node
        $::_client.calls OnFocus tk-1 bob@example.com/x $node
        $::_client.calls OnContentCategory tk-1 bob@example.com/x $node
        list [expr {[info commands $::_client.meetings] ne ""}] \
            [expr {[llength [$::_client.conn get_written]] - $before}]
    } -result {1 0}

# ---------------------------------------------------------------------------
# XEP-0277 Microblogging (0.6.5)
# ---------------------------------------------------------------------------

set ::mbPublishReply {<iq from='benvolio@montague.lit/mobile'
    id='uv2x37s5'
    to='benvolio@montague.lit'
    type='set'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='urn:xmpp:microblog:0'>
      <item id='c4145006-1c53-11dd-b2d5-000bcd82471e'>
        <entry xmlns='http://www.w3.org/2005/Atom'
               xmlns:thr='http://purl.org/syndication/thread/1.0'>
          <author>
            <name>Benvolio Montague</name>
            <uri>xmpp:romeo@montague.lit</uri>
          </author>
          <title type='text'>@romeo cappuccino this late in the day?</title>
          <link rel='alternate'
                type='text/html'
                href='http://montague.lit/benvolio/posts/c4145006-1c53-11dd-b2d5-000bcd82471e'/>
          <link rel='alternate'
                href='xmpp:benvolio@montague.lit?;
                      node=urn%3Axmpp%3Amicroblog%3A0;
                      item=c4145006-1c53-11dd-b2d5-000bcd82471e'/>
          <id>tag:montague.lit,2008-05-08:posts-c4145006-1c53-11dd-b2d5-000bcd82471e</id>
          <published>2008-05-08T18:31:21Z</published>
          <updated>2008-05-08T18:31:21Z</updated>
          <thr:in-reply-to
               ref='tag:montague.lit,2008-05-08:posts-1cb57d9c-1c46-11dd-838c-001143d5d5db'
               type='application/xhtml+xml'
               href='http://montague.lit/romeo/posts/1cb57d9c-1c46-11dd-838c-001143d5d5db'/>
          <thr:in-reply-to
               ref='tag:montague.lit,2008-05-08:posts-1cb57d9c-1c46-11dd-838c-001143d5d5db'
               href='xmpp:romeo@montague.lit?;node=urn%3Axmpp%3Amicroblog%3A0;item=1cb57d9c-1c46-11dd-838c-001143d5d5db'/>
        </entry>
      </item>
    </publish>
  </pubsub>
</iq>}

set ::mbRich {<iq from='romeo@montague.lit/pda'
    id='pub1'
    to='romeo@montague.lit'
    type='set'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='urn:xmpp:microblog:0'>
      <item id='1cb57d9c-1c46-11dd-838c-001143d5d5db'>
        <entry xmlns='http://www.w3.org/2005/Atom'>
          <title type='xhtml'>
            <div xmlns="http://www.w3.org/1999/xhtml">
              <p>hanging out at the <strong>Caf&#233; Napolitano</strong></p>
            </div>
          </title>
          <id>tag:montague.lit,2008-05-08:posts-1cb57d9c-1c46-11dd-838c-001143d5d5db</id>
          <published>2008-05-08T18:30:02Z</published>
          <updated>2008-05-08T18:30:02Z</updated>
          <generator uri='https://capu.chat' version='42'>CapuChat</generator>
        </entry>
      </item>
    </publish>
  </pubsub>
</iq>}

set ::mbRepeat {<iq from='benvolio@montague.lit/mobile'
    id='pub2'
    to='benvolio@montague.lit'
    type='set'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='urn:xmpp:microblog:0'>
      <item id='1re57d3c-1q46-11dd-748r-024943d2d5rt'>
        <entry xmlns='http://www.w3.org/2005/Atom'>
          <author>
            <name>Romeo Montague</name>
            <uri>xmpp:romeo@montague.lit</uri>
          </author>
          <title type='text'>hanging out at the Caf&#233; Napolitano</title>
          <link rel='alternate'
                type='text/html'
                href='http://montague.lit/benvolio/posts/1re57d3c-1q46-11dd-748r-024943d2d5rt'/>
          <link rel='alternate'
                href='xmpp:benvolio@montague.lit?;node=urn%3Axmpp%3Amicroblog%3A0;item=1re57d3c-1q46-11dd-748r-024943d2d5rt'/>
          <link rel='via'
                href='xmpp:romeo@montague.lit?;node=urn%3Axmpp%3Amicroblog%3A0;item=1cb57d9c-1c46-11dd-838c-001143d5d5db'
                ref='tag:montague.lit,2008-05-08:posts-1cb57d9c-1c46-11dd-838c-001143d5d5db'/>
          <id>tag:montague.lit,2008-05-08:posts-1re57d3c-1q46-11dd-748r-024943d2d5rt</id>
          <published>2008-05-08T18:30:02Z</published>
          <updated>2008-05-08T18:32:02Z</updated>
        </entry>
      </item>
    </publish>
  </pubsub>
</iq>}

set ::mbComments {<iq from='romeo@montague.lit/pda'
    id='pub4'
    to='romeo@montague.lit'
    type='set'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='urn:xmpp:microblog:0'>
      <item id='2ze57d9c-1c46-21df-830c-002143d3d2qgf'>
        <entry xmlns='http://www.w3.org/2005/Atom'>
          <title type='text'>hanging out at the Caf&#233; Napolitano</title>
          <link rel='replies'
                title='comments'
                href='xmpp:pubsub.montague.lit?;node=urn%3Axmpp%3Amicroblog%3A0%3Acomments%2Fdd88c9bc58886fce0049ed050df0c5f2'/>
          <id>tag:montague.lit,2008-05-08:posts-2ze57d9c-1c46-21df-830c-002143d3d2qgf</id>
          <published>2008-05-08T18:38:02Z</published>
          <updated>2008-05-08T18:38:02Z</updated>
        </entry>
      </item>
    </publish>
  </pubsub>
</iq>}

set ::mbComment {<iq from='juliet@capulet.lit/pc'
    id='comment1'
    to='pubsub.capulet.lit'
    type='set'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='urn:xmpp:microblog:0:comments/dd88c9bc58886fce0049ed050df0c5f2'>
      <item id='b2106a80de39ef5ec6b8f7b69cb610c2'>
        <entry xmlns='http://www.w3.org/2005/Atom'>
          <author>
            <name>Juliet Capulet</name>
            <uri>xmpp:juliet@capulet.lit</uri>
          </author>
          <title type='text'>She is so pretty!</title>
          <published>2008-05-08T18:39:02Z</published>
        </entry>
      </item>
    </publish>
  </pubsub>
</iq>}

set ::mbGeo {<iq from='romeo@montague.lit/mobile'
    id='pub7'
    to='romeo@montague.lit'
    type='set'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='urn:xmpp:microblog:0'>
      <item id='1zr23z8a-3g12-34fh-750b-120867gjc1sqh'>
        <entry xmlns='http://www.w3.org/2005/Atom'>
          <author>
            <name>Romeo Montague</name>
            <uri>xmpp:romeo@montague.lit</uri>
          </author>
          <title type='text'>Is lost in the forest. Need help!</title>
          <link rel='replies'
                title='comments'
                href='xmpp:pubsub.montague.lit?;node=urn%3Axmpp%3Amicroblog%3A0%3Acomments%2F36ec6dfe61e52b1e2cdb248823520233'/>
          <id>tag:montague.lit,2008-05-08:posts-1zr23z8a-3g12-34fh-750b-120867gjc1sqh</id>
          <published>2008-05-08T18:43:01Z</published>
          <updated>2008-05-08T18:43:01Z</updated>
          <geoloc xmlns="http://jabber.org/protocol/geoloc">
            <lat>48.171761</lat>
            <lon>-3.3667986</lon>
            <country>France</country>
            <countrycode>FR</countrycode>
            <region>Brittany</region>
          </geoloc>
        </entry>
      </item>
    </publish>
  </pubsub>
</iq>}

set ::mbReceived {<message from='romeo@montague.lit'
         to='juliet@capulet.lit'
         type='headline'>
  <body>hanging out at the Caf&#233; Napolitano</body>
  <event xmlns='http://jabber.org/protocol/pubsub#event'>
    <items node='urn:xmpp:microblog:0'>
      <item id='1cb57d9c-1c46-11dd-838c-001143d5d5db' publisher='romeo@montague.lit'>
        <entry xmlns='http://www.w3.org/2005/Atom'>
          <title type='text'>hanging out at the Caf&#233; Napolitano</title>
          <link rel='alternate'
                type='text/html'
                href='http://montague.lit/romeo/posts/1cb57d9c-1c46-11dd-838c-001143d5d5db'/>
          <link rel='alternate'
                href='xmpp:romeo@montague.lit?;node=urn%3Axmpp%3Amicroblog%3A0;item=1cb57d9c-1c46-11dd-838c-001143d5d5db'/>
          <id>tag:montague.lit,2008-05-08:posts-1cb57d9c-1c46-11dd-838c-001143d5d5db</id>
          <published>2008-05-08T18:30:02Z</published>
          <updated>2008-05-08T18:30:02Z</updated>
          <generator uri='https://capu.chat' version='42'>CapuChat</generator>
        </entry>
      </item>
    </items>
  </event>
</message>}

set ::mbFeed {<iq from='romeo@montague.lit/pc'
    id='pub8'
    to='pubsub.montague.lit'
    type='set'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <publish node='urn:xmpp:microblog:0'>
      <item id='0'>
        <feed xmlns='http://www.w3.org/2005/Atom'>
          <title>Comments to a post</title>
          <id>tag:pubsub.montague.lit,2008:comments-2ze57d9c-1c46-21df-830c-002143d3d2qgf</id>
          <updated>2008-05-08T18:30:02Z</updated>
          <link rel='start'
                href='xmpp:romeo@montague.lit?;node=urn%3Axmpp%3Amicroblog%3A0;item=1cb57d9c-1c46-11dd-838c-001143d5d5db'
                ref='tag:montague.lit,2008-05-08:posts-1cb57d9c-1c46-11dd-838c-001143d5d5db'/>
        </feed>
      </item>
    </publish>
  </pubsub>
</iq>}

# The <entry/> of a publish example.
proc mb_entry {xml} {
    lindex [xsearch [ss_xml $xml] pubsub publish item entry] 0
}

test microblog-every-example-entry-reads-back-as-it-was-written \
    {each of the XEP's published entries, parsed, built again and read off the wire, is the same entry} \
    -body {
        lmap name {mbPublishReply mbRich mbRepeat mbComments mbComment mbGeo} {
            set e1 [microblog::parse_entry [mb_entry [set ::$name]]]
            set e2 [microblog::parse_entry [ss_wire [microblog::entry_node $e1]]]
            list $name [expr {$e1 eq $e2}]
        }
    } -result {{mbPublishReply 1} {mbRich 1} {mbRepeat 1} {mbComments 1} {mbComment 1} {mbGeo 1}}

test microblog-a-reply-names-its-author-and-what-it-answers \
    {the reply example: the author's name and JID, both in-reply-to links (the xmpp: one with the whitespace inside its href gone) and the entry's own xmpp: URI} \
    -body {
        set e [microblog::parse_entry [mb_entry $::mbPublishReply]]
        list [dict get $e author] [dict get $e author_jid] [dict get $e title] \
            [lmap r [dict get $e in_reply_to] { dict get $r href }] \
            [microblog::parse_item_uri [lindex [lmap l [dict get $e links] {
                if {![string match xmpp:* [dict get $l href]]} continue
                dict get $l href
            }] 0]]
    } -result [list {Benvolio Montague} romeo@montague.lit {@romeo cappuccino this late in the day?} \
        [list http://montague.lit/romeo/posts/1cb57d9c-1c46-11dd-838c-001143d5d5db \
            {xmpp:romeo@montague.lit?;node=urn%3Axmpp%3Amicroblog%3A0;item=1cb57d9c-1c46-11dd-838c-001143d5d5db}] \
        {jid benvolio@montague.lit node urn:xmpp:microblog:0 item c4145006-1c53-11dd-b2d5-000bcd82471e}]

test microblog-an-xhtml-title-keeps-its-markup-and-its-text \
    {the rich example: title_type xhtml, the <div/> kept, the text its words; the generator read} \
    -body {
        set e [microblog::parse_entry [mb_entry $::mbRich]]
        list [dict get $e title_type] [dict get $e title] \
            [dict get $e title_xhtml tag] [dict get $e title_xhtml ns] [dict get $e generator]
    } -result [list xhtml "hanging out at the Café Napolitano" div http://www.w3.org/1999/xhtml {name CapuChat uri https://capu.chat version 42}]

test microblog-a-repost-and-the-comments-node-are-found-by-their-links \
    {link via is the original's URI, link replies/comments the comments node, which is comments_node of its id on the service} \
    -body {
        set rp [microblog::parse_entry [mb_entry $::mbRepeat]]
        set cm [microblog::parse_entry [mb_entry $::mbComments]]
        set u [microblog::parse_item_uri [microblog::link $cm replies comments]]
        list [dict get [microblog::parse_item_uri [microblog::link $rp via]] item] \
            [dict get $u jid] \
            [expr {[dict get $u node] eq [microblog::comments_node dd88c9bc58886fce0049ed050df0c5f2]}] \
            [microblog::link $rp replies comments]
    } -result {1cb57d9c-1c46-11dd-838c-001143d5d5db pubsub.montague.lit 1 {}}

test microblog-item-uris-are-written-as-the-xep-writes-them \
    {item_uri percent-encodes the node as the XEP's links do, and parse_item_uri reads it back; a URI with no node is not an item's} \
    -body {
        set u [microblog::item_uri romeo@montague.lit urn:xmpp:microblog:0 1cb57d9c-1c46-11dd-838c-001143d5d5db]
        list $u [microblog::parse_item_uri $u] [microblog::parse_item_uri xmpp:romeo@montague.lit] \
            [microblog::parse_item_uri {https://example.com/?;node=x}]
    } -result [list {xmpp:romeo@montague.lit?;node=urn%3Axmpp%3Amicroblog%3A0;item=1cb57d9c-1c46-11dd-838c-001143d5d5db} \
        {jid romeo@montague.lit node urn:xmpp:microblog:0 item 1cb57d9c-1c46-11dd-838c-001143d5d5db} {} {}]

test microblog-a-received-post-is-read-off-the-event \
    {the receiving example: one item, its id and publisher, its entry; items of another node are not microblog's} \
    -body {
        set items [microblog::parse_items [ss_xml $::mbReceived]]
        set other [microblog::parse_items [ss_xml [string map {urn:xmpp:microblog:0 urn:xmpp:avatar:metadata} $::mbReceived]]]
        set it [lindex $items 0]
        list [llength $items] [dict get $it id] [dict get $it publisher] \
            [dict get $it entry updated] [llength $other]
    } -result {1 1cb57d9c-1c46-11dd-838c-001143d5d5db romeo@montague.lit 2008-05-08T18:30:02Z 0}

test microblog-a-geotagged-post-keeps-its-geoloc \
    {the geotagging example's <geoloc/> rides the entry and is written back} \
    -body {
        set e [microblog::parse_entry [mb_entry $::mbGeo]]
        set item [ss_wire [microblog::item_node x $e]]
        set back [microblog::parse_entry [lindex [xsearch $item entry] 0]]
        list [xsearch [dict get $e geoloc] lat -get body] [xsearch [dict get $back geoloc] country -get body]
    } -result {48.171761 France}

test microblog-a-comments-nodes-feed-names-its-post \
    {the comments node's metadata example: title, id and the start link to its post, read back after a write} \
    -body {
        set f1 [microblog::parse_feed [lindex [xsearch [ss_xml $::mbFeed] pubsub publish item feed] 0]]
        set f2 [microblog::parse_feed [ss_wire [microblog::feed_node $f1]]]
        list [expr {$f1 eq $f2}] [dict get $f1 title] [dict get [microblog::parse_item_uri [dict get $f1 start href]] item]
    } -result {1 {Comments to a post} 1cb57d9c-1c46-11dd-838c-001143d5d5db}

# ---------------------------------------------------------------------------
# XEP-0501 Pubsub Stories (0.2.0) over XEP-0472 (0.2.1)
# ---------------------------------------------------------------------------

test stories-a-story-is-an-entry-with-one-enclosure \
    {XEP-0501's attached picture as a story's entry: url, type and caption read, written and read again; an entry without exactly one enclosure is no story} \
    -body {
        set link [ss_xml {<link xmlns='http://www.w3.org/2005/Atom' rel='enclosure' href='https://capulet.lit/upload/romeo-story.jpg' type='image/jpeg' title='Stories 03-02-1597'/>}]
        set entry [j entry -ns http://www.w3.org/2005/Atom {
            j title -body {Stories 03-02-1597}
            j #as-is $link
            j published -body 2025-02-03T10:00:00Z
        }]
        set s1 [stories::parse_entry [ss_wire $entry]]
        set s2 [stories::parse_entry [ss_wire [stories::entry_node $s1]]]
        set none [stories::parse_entry [mb_entry $::mbRich]]
        set two [stories::parse_entry [ss_wire [j entry -ns http://www.w3.org/2005/Atom {
            j #as-is $link
            j #as-is $link
        }]]]
        list [dict get $s1 url] [dict get $s1 mime] [dict get $s1 caption] \
            [expr {$s1 eq $s2}] $none $two
    } -result {https://capulet.lit/upload/romeo-story.jpg image/jpeg {Stories 03-02-1597} 1 {} {}}

test stories-the-node-is-configured-as-the-xep-says \
    {pubsub#type the stories namespace, access model presence, a day's item_expire unless told otherwise} \
    -body {
        list [stories::node_config] [dict get [stories::node_config 3600] pubsub#item_expire]
    } -result {{pubsub#type urn:xmpp:pubsub-social-feed:stories:0 pubsub#access_model presence pubsub#item_expire 86400} 3600}

# ---------------------------------------------------------------------------
# XEP-0491 WebXDC (0.1.4)
# ---------------------------------------------------------------------------

set ::wxApp {<message to='romeo@montague.lit' type='chat'>
  <thread>018fe972-ea89-7f4b-90f8-729b85b7f32d</thread>
  <media-sharing xmlns='urn:xmpp:sims:1'>
    <file xmlns='urn:xmpp:jingle:apps:file-transfer:5'>
      <media-type>application/webxdc+zip</media-type>
      <name>Calendar</name>
      <size>3032449</size>
      <hash xmlns='urn:xmpp:hashes:2' algo='sha3-256'>2XarmwTlNxDAMkvymloX3S5+VbylNrJt/l5QyPa+YoU=</hash>
      <thumbnail xmlns='urn:xmpp:thumbs:1' uri='cid:sha1+ffd7c8d28e9c5e82afea41f97108c6b4@bob.xmpp.org' media-type='image/png' width='96' height='96'/>
    </file>
    <sources>
      <reference xmlns='urn:xmpp:reference:0' type='data' uri='https://download.montague.lit/4a771ac1-f0b2-4a4a-9700-f2a26fa2bb67/calendar.xdc' />
    </sources>
  </media-sharing>
  <x xmlns='jabber:x:oob'>
    <url>https://download.montague.lit/4a771ac1-f0b2-4a4a-9700-f2a26fa2bb67/calendar.xdc</url>
  </x>
</message>}

set ::wxInfo {<message to='romeo@montague.lit' type='chat'>
  <thread>018fe972-ea89-7f4b-90f8-729b85b7f32d</thread>
  <x xmlns='urn:xmpp:webxdc:0' />
  <body>Juliet has added an event.</body>
</message>}

set ::wxDoc {<message to='romeo@montague.lit' type='chat'>
  <thread>018fe972-ea89-7f4b-90f8-729b85b7f32d</thread>
  <x xmlns='urn:xmpp:webxdc:0'>
    <document>Our Calendar</document>
    <summary>12 events</summary>
  </x>
</message>}

set ::wxPayload {<message to='romeo@montague.lit' type='chat'>
  <thread>018fe972-ea89-7f4b-90f8-729b85b7f32d</thread>
  <x xmlns='urn:xmpp:webxdc:0'>
    <json xmlns='urn:xmpp:json:0'>{}</json>
  </x>
</message>}

set ::wxRealtime {<message to='romeo@montague.lit' type='headline'>
  <thread>018fe972-ea89-7f4b-90f8-729b85b7f32d</thread>
  <no-store xmlns='urn:xmpp:hints' />
  <data xmlns='urn:xmpp:webxdc:0'>aGVsbG8K</data>
</message>}

# A message of the given children, through the wire.
proc wx_message {kids} {
    ss_wire [j message -to romeo@montague.lit -type chat {
        foreach k $kids { j #as-is $k }
    }]
}

test webxdc-a-widget-message-is-known-by-its-media-type-or-its-file \
    {the XEP's widget message names its instance by its thread, by SIMS media type and by the OOB .xdc alike; a message without a thread, or of another file, carries none} \
    -body {
        set sims [string map {jabber:x:oob jabber:x:nothing} $::wxApp]
        set oob [regsub {<media-sharing.*</media-sharing>} $::wxApp ""]
        list [webxdc::app_thread [ss_xml $::wxApp]] \
            [webxdc::app_thread [ss_xml $sims]] [webxdc::app_thread [ss_xml $oob]] \
            [webxdc::app_thread [ss_xml [regsub {<thread>.*</thread>} $::wxApp ""]]] \
            [webxdc::app_thread [ss_xml [string map {webxdc+zip zip calendar.xdc calendar.zip} $::wxApp]]]
    } -result {018fe972-ea89-7f4b-90f8-729b85b7f32d 018fe972-ea89-7f4b-90f8-729b85b7f32d 018fe972-ea89-7f4b-90f8-729b85b7f32d {} {}}

test webxdc-every-example-update-reads-back-as-it-was-written \
    {the info, document and summary, and payload examples, parsed, built again and read off the wire, are the same update} \
    -body {
        lmap name {wxInfo wxDoc wxPayload} {
            set u1 [webxdc::parse_update [ss_xml [set ::$name]]]
            set u2 [webxdc::parse_update [wx_message [webxdc::update_children $u1]]]
            list $name [expr {$u1 eq $u2}] [dict get $u1 info] [dict get $u1 document] \
                [dict get $u1 summary] [dict get $u1 payload] [dict get $u1 has_payload]
        }
    } -result {{wxInfo 1 {Juliet has added an event.} {} {} {} 0} {wxDoc 1 {} {Our Calendar} {12 events} {} 0} {wxPayload 1 {} {} {} {{}} 1}}

test webxdc-realtime-data-is-base64-in-a-no-store-message \
    {the realtime example's data decodes to its bytes; the builder's children carry the thread, no-store and the same base64; no <data/> is no realtime message} \
    -body {
        set r [webxdc::parse_realtime [ss_xml $::wxRealtime]]
        set kids [webxdc::realtime_children [dict get $r thread] [dict get $r data]]
        set back [webxdc::parse_realtime [wx_message $kids]]
        list [dict get $r data] [expr {$r eq $back}] \
            [lmap k $kids { dict get $k tag }] [dict get [lindex $kids 2] body] \
            [webxdc::parse_realtime [ss_xml $::wxDoc]]
    } -result [list "hello\n" 1 {thread no-store data} aGVsbG8K {}]

# ---------------------------------------------------------------------------
# XEP-0507 Jingle Content Category (0.1.0)
# ---------------------------------------------------------------------------

set ::jcInitiate {<iq from='stuart@studio.org/main'
    id='rg6s5134'
    to='noodle@home.tld/living'
    type='set'>
  <jingle xmlns='urn:xmpp:jingle:1'
          action='session-initiate'
          initiator='stuart@studio.org/main'
          sid='a73sjjvkla37jfea'>
    <content creator="initiator" name='video0'>
      <transport xmlns="urn:xmpp:jingle:transports:ice-udp:1"/>
      <description xmlns="urn:xmpp:jingle:apps:rtp:1" media="video">
        <category xmlns='urn:xmpp:jingle:apps:category:0' name='slides'/>
        <category xmlns='urn:xmpp:jingle:apps:category:0' name='alt'/>
        <payload-type id="31" name="H261" clockrate="9000"/>
      </description>
    </content>
    <content creator="initiator" name='video1'>
      <transport xmlns="urn:xmpp:jingle:transports:ice-udp:1"/>
      <description xmlns="urn:xmpp:jingle:apps:rtp:1" media="video">
        <category xmlns='urn:xmpp:jingle:apps:category:0' name='speaker'/>
        <payload-type id="31" name="H261" clockrate="9000"/>
      </description>
    </content>
    <content creator="initiator" name='video2'>
      <transport xmlns="urn:xmpp:jingle:transports:ice-udp:1"/>
      <description xmlns="urn:xmpp:jingle:apps:rtp:1" media="video">
        <category xmlns='urn:xmpp:jingle:apps:category:0' name='sl'/>
        <payload-type id="31" name="H261" clockrate="9000"/>
      </description>
    </content>
  </jingle>
</iq>}

test category-the-examples-contents-read-as-their-sdp-lines \
    {each content's categories, as the XEP maps the RFC 4796 SDP: slides,alt / speaker / sl, the SDP line written and read back, and the API's camera or screen} \
    -body {
        lmap c [xsearch [ss_xml $::jcInitiate] jingle content] {
            set names [jinglecategory::parse [lindex [xsearch $c description] 0]]
            set line [jinglecategory::sdp_attr $names]
            list $names $line [expr {[jinglecategory::parse_sdp_attr $line] eq $names}] \
                [jinglecategory::content $names]
        }
    } -result {{{slides alt} a=content:slides,alt 1 screen} {speaker a=content:speaker 1 camera} {sl a=content:sl 1 {}}}

test category-elements-are-built-for-known-names-only \
    {nodes leaves an unknown name out and the description reads back what was built; camera is speaker, a screen slides} \
    -body {
        set desc [ss_wire [j description -ns urn:xmpp:jingle:apps:rtp:1 -media video {
            foreach n [jinglecategory::nodes {slides bogus main}] { j #as-is $n }
        }]]
        list [jinglecategory::parse $desc] [jinglecategory::for_content screen] \
            [jinglecategory::for_content camera] [jinglecategory::content main] \
            [jinglecategory::parse_sdp_attr a=content:nope]
    } -result {{slides main} slides speaker camera {}}

# ---------------------------------------------------------------------------
# XEP-0298 Coin (0.2)
# ---------------------------------------------------------------------------

# XEP-0298 §3's first example, its <jingle> start tag mended (see the header).
set ::coinInitiate {<iq from='romeo@montague.lit/orchard'
    id='zid615d9'
    to='juliet@capulet.lit/balcony'
    type='set'>
  <jingle xmlns='urn:xmpp:jingle:1'
          action='session-initiate'
          initiator='romeo@montague.lit/orchard'
          sid='a73sjjvkla37jfea'>
    <content creator='initiator' name='this-is-a-stub'>
      <description xmlns='urn:xmpp:jingle:apps:stub:0'/>
      <transport xmlns='urn:xmpp:jingle:transports:stub:0'/>
    </content>
    <conference-info xmlns='urn:xmpp:coin:1' isfocus='true'/>
  </jingle>
</iq>}

set ::coinState {<iq from='romeo@montague.lit/orchard'
    id='zid615d9'
    to='juliet@capulet.lit/balcony'
    type='set'>
    <jingle xmlns='urn:xmpp:jingle:1' sid='a73sjjvkla37jfea'/>
    <conference-info xmlns="urn:ietf:params:xml:ns:conference-info"
                     entity="xmpp:romeo@monague.lit/orchard"
                     state="full"
                     version="1">
     <!-- CONFERENCE INFO -->
     <conference-description>
       <subject>Ending a relationship</subject>
     </conference-description>
     <!-- CONFERENCE STATE -->
     <conference-state>
       <user-count>3</user-count>
     </conference-state>
     <!-- USERS -->
     <users>
       <user entity="xmpp:romeo@montague.lit" state="full">
         <display-text>Romeo</display-text>
         <!-- ENDPOINTS -->
         <endpoint entity="xmpp:romeo@montague.lit/orchard">
           <display-text>Romeo's smartphone</display-text>
           <status>disconnected</status>
           <disconnection-info>
             <when>2011-01-31T20:00:00Z</when>
             <reason>poisoned</reason>
           </disconnection-info>
           <!-- MEDIA -->
           <media id="1">
             <display-text>main audio</display-text>
             <type>audio</type>
             <src-id>432424</src-id>
           </media>
         </endpoint>
       </user>
       <user entity="xmpp:juliet@capulet.lit" state="full">
         <display-text>Juliet</display-text>
         <!-- ENDPOINTS -->
         <endpoint entity="juliet@capulet.lit/balcony">
           <display-text>Juliet's netbook</display-text>
           <status>connected</status>
           <!-- MEDIA -->
           <media id="1">
             <type>audio</type>
             <src-id>2124</src-id>
           </media>
         </endpoint>
       </user>
       <!-- USER -->
       <user entity="sip:alice@example.com" state="full">
         <display-text>Alice</display-text>
         <!-- ENDPOINTS -->
         <endpoint entity="sip:4kfk4j392jsu@example.com;grid=433kj4j3u">
           <status>connected</status>
           <!-- MEDIA -->
           <media id="1">
             <type>audio</type>
             <src-id>534232</src-id>
           </media>
         </endpoint>
       </user>
     </users>
   </conference-info>
</iq>}

test coin-a-mixer-says-so-in-its-session-initiate \
    {the session-initiate example's <conference-info isfocus='true'/> reads 1, the builder's false 0, a Jingle without one ""} \
    -body {
        set jingle [lindex [xsearch [ss_xml $::coinInitiate] jingle] 0]
        set built [ss_wire [j jingle -ns urn:xmpp:jingle:1 { j #as-is [coin::focus_node 0] }]]
        list [coin::parse_focus $jingle] [coin::parse_focus $built] \
            [coin::parse_focus [ss_xml {<jingle xmlns='urn:xmpp:jingle:1'/>}]]
    } -result {1 0 {}}

test coin-the-conference-state-example-reads-back-as-it-was-written \
    {the mixer's RFC 4575 document: subject, count, three users with their endpoints and media; built again and read off the wire it is the same} \
    -body {
        set i1 [coin::parse_info [ss_xml $::coinState]]
        set i2 [coin::parse_info [ss_wire [coin::info_node $i1]]]
        set romeo [lindex [dict get $i1 users] 0]
        set ep [lindex [dict get $romeo endpoints] 0]
        list [expr {$i1 eq $i2}] [dict get $i1 subject] [dict get $i1 user_count] \
            [dict get $i1 version] [lmap u [dict get $i1 users] { dict get $u entity }] \
            [dict get $ep status] [dict get $ep reason] [dict get [lindex [dict get $ep media] 0] src_id]
    } -result {1 {Ending a relationship} 3 1 {xmpp:romeo@montague.lit xmpp:juliet@capulet.lit sip:alice@example.com} disconnected poisoned 432424}

test coin-a-document-is-bounded \
    {a mixer listing more users than MaxUsers has the rest left out; no document is ""} \
    -body {
        set info [dict create entity xmpp:m@example.com users [lrepeat 300 {entity xmpp:x@example.com}]]
        list [llength [dict get [coin::parse_info [ss_wire [coin::info_node $info]]] users]] \
            [coin::parse_info [ss_xml {<iq type='set'/>}]]
    } -result {256 {}}

# ---------------------------------------------------------------------------
# XEP-0483 HTTP Online Meetings (0.2.0)
# ---------------------------------------------------------------------------

set ::omDisco {<iq from='montague.tld'
    to='romeo@montague.tld/garden'
    id='disco_01'
    type='result'>
  <query xmlns='http://jabber.org/protocol/disco#info'>
    <identity
        category='server'
        type='im'
        name='Openfire Server'/>
    <feature var='urn:xmpp:http:online-meetings:initiate:0'/>
    <feature var='urn:xmpp:http:online-meetings#jitsi'/>
    <feature var='urn:xmpp:http:online-meetings#galene'/>
  </query>
</iq>}

set ::omRequest {<iq from='romeo@montague.tld/garden'
    id='initiate_03'
    to='montague.tld'
    type='get'>
  <query xmlns='urn:xmpp:http:online-meetings:0'
         type='jitsi'>
    <desc>Meeting room for Open Standards discussion</desc>
  </query>
</iq>}

set ::omRequestId {<iq from='romeo@montague.tld/garden'
    id='initiate_02'
    to='montague.tld'
    type='get'>
  <query xmlns='urn:xmpp:http:online-meetings:0'
         type='jitsi'
         id='my_meeting'/>
</iq>}

set ::omResult {<iq from='montague.tld'
    to='romeo@montague.tld/garden'
    id='initiate_03'
    type='result'>
  <query xmlns='urn:xmpp:http:online-meetings:0'>
    <initiate type='jitsi'>
      <url>https://meet.jit.si/OpenStandardsMuchGreatness</url>
      <desc>Meeting room for Open Standards discussion</desc>
    </initiate>
    <invite xmlns='urn:xmpp:call-invites:0'>
	  <external uri='https://meet.jit.si/OpenStandardsMuchGreatness' />
	  <meeting xmlns='urn:xmpp:http:online-meetings:0'
               type='jitsi'
               desc='Meeting room for Open Standards discussion' />
    </invite>
  </query>
</iq>}

set ::omQuota {<iq from='montague.tld'
    to='romeo@montague.tld/garden'
    id='initiate_01'
    type='error'>
  <query xmlns='urn:xmpp:http:online-meetings:0'
         type='jitsi'/>
  <error type='wait'>
    <resource-constraint xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>
    <text xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'>Quota reached. You can only request 5 meetings a day</text>
    <retry xmlns='urn:xmpp:http:online-meetings:0' stamp='2017-12-03T23:42:05Z'/>
  </error>
</iq>}

set ::omInvite {<message
    id='invite_01'
    from='romeo@montague.tld/garden'
    to='juliet@capulet.example/balcony'>
  <invite xmlns='urn:xmpp:call-invites:0'>
    <external uri='https://meet.jit.si/OpenStandardsMuchGreatness' />
    <meeting xmlns='urn:xmpp:http:online-meetings:0'
             type='jitsi'
             desc='Meeting room for Open Standards discussion' />
  </invite>
  <x xmlns='jabber:x:oob'>
    <url>https://meet.jit.si/OpenStandardsMuchGreatness</url>
    <desc>Meeting room for Open Standards discussion</desc>
  </x>
  <body>You are invited to join 'Meeting room for Open Standards discussion' at https://meet.jit.si/OpenStandardsMuchGreatness</body>
</message>}

set ::omAccept {<message to='romeo@montague.tld/garden'>
  <accept id='invite_01' xmlns='urn:xmpp:call-invites:0'>
    <external uri='https://meet.jit.si/OpenStandardsMuchGreatness' />
    <meeting type='jitsi' desc='Meeting room for Open Standards discussion' />
  </accept>
</message>}

test meetings-the-servers-types-are-read-from-its-features \
    {the disco example offers jitsi and galene; without the initiate feature the type features offer nothing} \
    -body {
        set f [xsearch [ss_xml $::omDisco] query feature -gather @var]
        list [meetings::types $f] [meetings::types [lrange $f 1 end]]
    } -result {{jitsi galene} {}}

test meetings-requests-read-back-as-they-were-written \
    {the requests with a description and with an id, parsed, built again and read off the wire, are the same} \
    -body {
        lmap name {omRequest omRequestId} {
            set q [lindex [xsearch [ss_xml [set ::$name]] query] 0]
            set r1 [meetings::parse_request $q]
            set r2 [meetings::parse_request [ss_wire [meetings::request_node \
                [dict get $r1 type] [dict get $r1 id] [dict get $r1 desc]]]]
            list [expr {$r1 eq $r2}] $r1
        }
    } -result {{1 {type jitsi id {} desc {Meeting room for Open Standards discussion}}} {1 {type jitsi id my_meeting desc {}}}}

test meetings-a-result-gives-the-meeting-and-a-quota-error-its-retry \
    {the HTTPS result: the meeting's type, URL, initiate URL and description; the quota error's retry stamp; a result without a URL is no meeting} \
    -body {
        list [meetings::parse_result [lindex [xsearch [ss_xml $::omResult] query] 0]] \
            [meetings::parse_retry [ss_xml $::omQuota]] \
            [meetings::parse_result [ss_xml {<query xmlns='urn:xmpp:http:online-meetings:0'/>}]]
    } -result {{type jitsi url https://meet.jit.si/OpenStandardsMuchGreatness initiate_url https://meet.jit.si/OpenStandardsMuchGreatness desc {Meeting room for Open Standards discussion}} 2017-12-03T23:42:05Z {}}

test meetings-the-invitation-example-is-what-the-builder-writes \
    {the invitation read off the example, built again, carries the same <invite/>, OOB link and body as the XEP's} \
    -body {
        set inv [meetings::parse_invite [ss_xml $::omInvite]]
        set msg [ss_wire [j message -id invite_01 {
            foreach k [meetings::invite_children [dict get $inv meeting]] { j #as-is $k }
        }]]
        list [dict get $inv id] [expr {[meetings::parse_invite $msg] eq $inv}] \
            [xsearch $msg body -get body] [xsearch [ss_xml $::omInvite] body -get body] \
            [xsearch $msg x url -get body]
    } -result {invite_01 1 {You are invited to join 'Meeting room for Open Standards discussion' at https://meet.jit.si/OpenStandardsMuchGreatness} {You are invited to join 'Meeting room for Open Standards discussion' at https://meet.jit.si/OpenStandardsMuchGreatness} https://meet.jit.si/OpenStandardsMuchGreatness}

test meetings-answers-read-back-as-they-were-written \
    {the accept example (its <meeting/> without a namespace) and reject, left and retract: each parsed, built again and read off the wire, is the same answer; an XEP-0482 Muji invite with no <external/> is not a meeting's} \
    -body {
        set out {}
        set a [meetings::parse_answer [ss_xml $::omAccept]]
        set back [meetings::parse_answer [ss_wire [j message {
            j #as-is [meetings::answer_node accept invite_01 [dict get $a meeting]]
        }]]]
        lappend out [dict get $a kind] [dict get $a meeting url] [expr {$a eq $back}]
        foreach kind {reject left retract} {
            set xml "<message to='romeo@montague.tld/garden'><$kind id='invite_01' xmlns='urn:xmpp:call-invites:0' /></message>"
            set p [meetings::parse_answer [ss_xml $xml]]
            set b [meetings::parse_answer [ss_wire [j message { j #as-is [meetings::answer_node $kind invite_01] }]]]
            lappend out [list [dict get $p kind] [dict get $p id] [expr {$p eq $b}]]
        }
        lappend out [meetings::parse_invite [ss_xml {<message id='m1'><invite xmlns='urn:xmpp:call-invites:0' video='true'><muji xmlns='urn:xmpp:jingle:muji:0' room='call@muc.example.com'/></invite></message>}]]
    } -result {accept https://meet.jit.si/OpenStandardsMuchGreatness 1 {reject invite_01 1} {left invite_01 1} {retract invite_01 1} {}}
