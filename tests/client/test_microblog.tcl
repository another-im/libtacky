# XEP-0277 Microblogging as XEP-0472's microblog profile, with XEP-0470
# attachments (tacky/xmpp/people/microblog.tcl, since 1.2.0; its Atom procs
# read the XEPs' examples in test_stubs_social): publishing a post with its
# comments and attachments nodes, editing and retracting it, reading feeds
# and comments, commenting, reacting, the notifications of a contact's
# microblog and of a followed feed, and a community's feed made and found.
# The wire format is the XEPs' (no Movim to talk to here; the integration
# suite's servers are ejabberd's and Prosody's).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@test.example.com
set MB urn:xmpp:microblog:0
set ATOM http://www.w3.org/2005/Atom
set PS http://jabber.org/protocol/pubsub
set PSE http://jabber.org/protocol/pubsub#event
set mbSchemaFile [file join [file dirname [file dirname \
    [file dirname [file normalize [info script]]]]] schema tacky.schema.json]

set common [tacky_env -mock conn -account $acc -capture-emit 1 -extra-setup {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client conn clear
    $::_client roster StoreItem [j item -jid alice@test.example.com -subscription both]
}]

proc mb_schema {} {
    set f [open $::mbSchemaFile]
    fconfigure $f -encoding utf-8
    set doc [::tacky::core::json::parse [read $f]]
    close $f
    dict get $doc modules microblog
}

# A call as the wire's dispatch makes it; a refusal raised at once is
# {error M} too.
proc mb_call {method args} {
    set ::mb_r NONE
    if {[catch {$::_client microblog $method {*}$args \
            -command {apply {{r} { set ::mb_r [list ok $r] }}} \
            -onerror {apply {{m} { set ::mb_r [list error $m] }}}} e]} {
        set ::mb_r [list error $e]
    }
    update
    return $::mb_r
}
proc mb_written {} { $::_client conn get_written }
proc mb_last {} { lindex [mb_written] end }
# Answer $iq (the last written by default); the script builds the answer's
# children in the caller's frame.
proc mb_answer {{type result} {script {}} {iq ""}} {
    if {$iq eq ""} { set iq [mb_last] }
    set from [xsearch $iq -get @to]
    if {$from eq ""} { set from user@test.example.com }
    $::_client conn feed [uplevel 1 [list j iq -type $type -id [xsearch $iq -get @id] -from $from $script]]
    update
    return $::mb_r
}
# Answer the pending disco#info of $jid (the attachments' service check)
# with $features.
proc mb_disco {jid {features {}}} {
    foreach iq [lreverse [mb_written]] {
        if {[xsearch $iq -get @to] eq $jid
                && [xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""} break
    }
    $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from $jid {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category account -type registered
            foreach f $features { j feature -var $f }
        }
    }]
    update
}
proc mb_refuse {condition {iq ""}} {
    mb_answer error [list j error -type cancel [list j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas]] $iq
}
proc mb_events {name} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "microblog" || [lindex $e 1] ne $name} continue
        dict remove [lrange $e 2 end] -acc
    }
}
# What an iq asks of pubsub: its first <pubsub/> child's tag and node.
proc mb_what {iq} {
    set c [lindex [dict get [lindex [xsearch $iq pubsub] 0] children] 0]
    list [xsearch $iq -get @to] [dict get $c tag] [xsearch $c -get @node]
}

# A post item as a feed holds it.
proc mb_item {id title args} {
    set o [dict merge {published 2026-11-01T10:00:00Z author_jid "" publisher "" comments "" enclosure ""} $args]
    set attrs [list -id $id]
    if {[dict get $o publisher] ne ""} { lappend attrs -publisher [dict get $o publisher] }
    set entry [dict create title $title published [dict get $o published] \
        updated [dict get $o published] author_jid [dict get $o author_jid] \
        atom_id tag:test,2026:$id]
    set links {}
    if {[dict get $o comments] ne ""} {
        lappend links [dict create rel replies title comments href [dict get $o comments]]
    }
    if {[dict get $o enclosure] ne ""} {
        lappend links [dict create rel enclosure href [dict get $o enclosure] type image/png]
    }
    dict set entry links $links
    mb_wire [j item {*}$attrs { j #as-is [microblog::entry_node $entry] }]
}
# A node as the stream reads it: written and parsed again, so every child
# carries its namespace as a received stanza's do.
proc mb_wire {node} {
    if {[dict get $node ns] ne ""} {
        return [::tacky::core::xml::parse [::tacky::core::xml::write $node]]
    }
    set wrap [j stream -ns jabber:client { j #as-is $node }]
    lindex [dict get [::tacky::core::xml::parse [::tacky::core::xml::write $wrap]] children] 0
}
proc mb_items {node items} {
    list j pubsub -ns $::PS [list j items -node $node [join [lmap i $items { list j #as-is $i }] \n]]
}

set CNODE urn:xmpp:microblog:0:comments/p1
set CURI "xmpp:pubsub.test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0%3Acomments%2Fp1"

# -- discovery ----------------------------------------------------------------

test microblog-the-microblog-and-the-social-feed-are-advertised \
    {our caps name urn:xmpp:microblog:0+notify, so contacts' posts come, and urn:xmpp:pubsub-social-feed:1 (XEP-0472 §3)} \
    {*}$common -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        list [expr {"urn:xmpp:microblog:0+notify" in $vars}] [expr {"urn:xmpp:pubsub-social-feed:1" in $vars}]
    } -result {1 1}

# -- publishing ---------------------------------------------------------------

test microblog-publish-makes-the-comments-node-publishes-and-makes-the-attachments-node \
    {a new post: its comments node on pubsub.<domain> made open to all and followed, the entry on our microblog with publish-options, its id answered, then its attachments node made publish_model open and followed} \
    {*}$common -body {
        set r [mb_call publish -acc $acc -title Hello -content {A longer text} \
            -categories {xmpp tcl} -links https://example.com/a -enclosures https://up.example/p.png \
            -reply_to {xmpp:bob@test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0;item=b1}]
        set create [mb_last]
        mb_answer
        set out [list $r [mb_what $create] [lmap f [xsearch $create pubsub configure x field] {
            list [xsearch $f -get @var] [xsearch $f value -get body]
        }]]
        set w [lrange [mb_written] end-1 end]
        set sub [lindex $w 0]
        set pub [lindex $w 1]
        lappend out [mb_what $sub]
        set id [xsearch $pub pubsub publish item -get @id]
        set entry [lindex [xsearch [mb_wire $pub] pubsub publish item entry] 0]
        set e [microblog::parse_entry $entry]
        lappend out [mb_what $pub] [lmap f [xsearch $pub pubsub publish-options x field] {
            list [xsearch $f -get @var] [xsearch $f value -get body]
        }] [dict get $e title] [dict get $e content] [dict get $e author_jid] \
            [dict get $e categories] [lmap l [dict get $e links] { list [dict get $l rel] [string match *$id* [dict get $l href]] }] \
            [dict get [lindex [dict get $e in_reply_to] 0] href]
        set r [mb_answer]
        set att [mb_last]
        lappend out $r [expr {[lindex $r 1] eq $id}] [lindex [mb_what $att] 1] \
            [string match "urn:xmpp:pubsub-attachments:1/xmpp:user@test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0;item=$id" [lindex [mb_what $att] 2]] \
            [xsearch $att pubsub configure x field @var pubsub#publish_model value -get body]
        mb_answer
        set asub [mb_last]
        mb_answer
        mb_answer result {} $sub
        lappend out [lindex [mb_what $asub] 1] \
            [lindex [$::_client pubsub subscribed user@test.example.com [lindex [mb_what $att] 2]] 0] \
            [lindex [$::_client pubsub subscribed pubsub.test.example.com [lindex [mb_what $create] 2]] 0]
        lreplace $out 0 0 [lindex $out 0]
    } -match glob -result {NONE {pubsub.test.example.com create urn:xmpp:microblog:0:comments/*} {{FORM_TYPE http://jabber.org/protocol/pubsub#node_config} {pubsub#access_model open} {pubsub#publish_model open} {pubsub#persist_items true} {pubsub#notify_retract true} {pubsub#itemreply publisher} {pubsub#max_items max}} {pubsub.test.example.com subscribe urn:xmpp:microblog:0:comments/*} {{} publish urn:xmpp:microblog:0} {{FORM_TYPE http://jabber.org/protocol/pubsub#publish-options} {pubsub#access_model presence} {pubsub#persist_items true} {pubsub#notify_retract true} {pubsub#send_last_published_item never} {pubsub#max_items max} {pubsub#type urn:xmpp:microblog:0}} Hello {A longer text} user@test.example.com {xmpp tcl} {{alternate 1} {related 0} {enclosure 0} {replies 1}} {xmpp:bob@test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0;item=b1} {ok *} 1 create 1 open subscribe attachments comments}

test microblog-publish-asks-notify-retract-and-no-last-item \
    {our microblog is published with pubsub#notify_retract true and pubsub#send_last_published_item never (XEP-0277 4.1, interop C18)} \
    {*}$common -body {
        mb_call publish -acc $acc -title One -comments 0
        set pub [mb_last]
        set opts [lmap f [xsearch $pub pubsub publish-options x field] {
            list [xsearch $f -get @var] [xsearch $f value -get body]
        }]
        list [expr {{pubsub#notify_retract true} in $opts}] \
            [expr {{pubsub#send_last_published_item never} in $opts}]
    } -result {1 1}

test microblog-publish-says-the-nodes-type \
    {our microblog's node is asked to be of the type urn:xmpp:microblog:0 (XEP-0472 5.2, issue #199); a server that refuses gets the post without it, and only its second refusal is the error; a community's feed is asked nothing} \
    {*}$common -body {
        set type [list apply {{} {
            set w [mb_last]
            list [expr {[xsearch $w pubsub publish item -get @id] ne ""}] \
                [xsearch $w pubsub publish-options x field @var pubsub#type value -get body]
        }}]
        mb_call publish -acc $acc -title One -comments 0
        set out [list [{*}$type]]
        mb_refuse not-acceptable
        lappend out [{*}$type]
        lappend out [lindex [mb_refuse not-acceptable] 0]
    } -result {{1 urn:xmpp:microblog:0} {1 {}} error}

test microblog-the-attachments-node-is-made-for-many-items \
    {the attachments node is made with max_items max (XEP-0470 holds one item per JID; Prosody's default keeps one), and asked again without it when refused (interop C10)} \
    {*}$common -body {
        mb_call publish -acc $acc -title One -comments 0
        mb_answer
        set att [mb_last]
        mb_refuse not-acceptable
        set again [mb_last]
        mb_refuse not-acceptable
        set third [mb_last]
        list [lindex [mb_what $att] 1] [xsearch $att pubsub configure x field @var pubsub#max_items value -get body] \
            [xsearch $att pubsub configure x field @var pubsub#itemreply value -get body] \
            [lindex [mb_what $again] 1] [llength [xsearch $again pubsub configure x field @var pubsub#itemreply]] \
            [xsearch $again pubsub configure x field @var pubsub#max_items value -get body] \
            [lindex [mb_what $third] 1] [llength [xsearch $third pubsub configure x field @var pubsub#max_items]] \
            [xsearch $third pubsub configure x field @var pubsub#publish_model value -get body]
    } -result {create max publisher create 0 max create 0 open}

test microblog-publish-without-comments-or-with-a-refusing-service-goes-without-a-replies-link \
    {-comments 0 publishes at once with no comments node; a comments service refusing its node (and refusing again without max_items, then without itemreply) leaves the post without one} \
    {*}$common -body {
        mb_call publish -acc $acc -title One -comments 0
        set first [mb_last]
        mb_call publish -acc $acc -title Two
        mb_refuse forbidden
        mb_refuse forbidden
        set third [mb_last]
        mb_refuse forbidden
        set second [mb_last]
        list [mb_what $first] [llength [xsearch $first pubsub publish item entry link @rel replies]] \
            [mb_what $second] [llength [xsearch $second pubsub publish item entry link @rel replies]] \
            [lmap f [xsearch $third pubsub configure x field] { xsearch $f -get @var }]
    } -result {{{} publish urn:xmpp:microblog:0} 0 {{} publish urn:xmpp:microblog:0} 0 {FORM_TYPE pubsub#access_model pubsub#publish_model pubsub#persist_items pubsub#notify_retract}}

test microblog-an-edit-keeps-the-posts-published-and-comments-node \
    {publish -id reads the post first and keeps its <published/> and its comments link, with a later <updated/>, making no comments node again} \
    {*}$common -body {
        mb_call publish -acc $acc -id p1 -title Edited
        set get [mb_last]
        mb_answer result [mb_items $::MB [list [mb_item p1 Old comments $::CURI published 2026-01-01T00:00:00Z]]]
        set pub [mb_last]
        set e [microblog::parse_entry [lindex [xsearch [mb_wire $pub] pubsub publish item entry] 0]]
        list [mb_what $get] [xsearch $get pubsub items item -get @id] [mb_what $pub] \
            [dict get $e title] [dict get $e published] [expr {[dict get $e updated] ne [dict get $e published]}] \
            [microblog::link $e replies comments]
    } -result [list {user@test.example.com items urn:xmpp:microblog:0} p1 {{} publish urn:xmpp:microblog:0} Edited 2026-01-01T00:00:00Z 1 $CURI]

test microblog-publish-to-a-communitys-feed-sends-no-publish-options \
    {a post on a node of a pubsub service goes there as it is, its owner having configured it} \
    {*}$common -body {
        mb_call publish -acc $acc -jid pubsub.test.example.com -node news -title Hi -comments 0
        mb_disco pubsub.test.example.com
        set pub [mb_last]
        list [mb_what $pub] [llength [xsearch $pub pubsub publish-options]]
    } -result {{pubsub.test.example.com publish news} 0}

test microblog-a-gallery-takes-no-text-only-post \
    {a post without an enclosure to a feed whose pubsub#type is XEP-0472's gallery profile is refused in words before it goes; one with a picture goes, asking nothing (since 1.3.0)} \
    {*}$common -body {
        mb_call publish -acc $acc -jid pubsub.test.example.com -node pics -title Hi -comments 0
        set disco [mb_last]
        set r [mb_answer result {
            j query -ns http://jabber.org/protocol/disco#info -node pics {
                j identity -category pubsub -type leaf
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#meta-data }
                    j field -var pubsub#type { j value -body urn:xmpp:pubsub-social-feed:gallery:1 }
                }
            }
        }]
        set n [llength [mb_written]]
        mb_call publish -acc $acc -jid pubsub.test.example.com -node pics -title Hi -comments 0 \
            -enclosures https://up.example/p.jpg
        set pub [mb_last]
        list [xsearch $disco query -get @node] [lindex $r 0] [string match "*is a gallery*picture*" [lindex $r 1]] \
            [expr {[llength [mb_written]] - $n}] [mb_what $pub]
    } -result {pics error 1 1 {pubsub.test.example.com publish pics}}

test microblog-a-community-posts-attachments-node-is-as-open-as-the-feed \
    {M6: a post on a community's feed, -access not given, asks the feed node's disco#info and makes its attachments node with the feed's access model (XEP-0470 4.1.1); with -access given it asks nothing and uses that} \
    {*}$common -body {
        mb_call publish -acc $acc -jid pubsub.test.example.com -node news -title Hi -comments 0
        set disco [mb_last]
        mb_answer result {
            j query -ns http://jabber.org/protocol/disco#info -node news {
                j identity -category pubsub -type leaf
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#meta-data }
                    j field -var pubsub#access_model { j value -body open }
                }
            }
        }
        mb_answer
        set att1 [mb_last]
        mb_call publish -acc $acc -jid pubsub.test.example.com -node news -title Two -comments 0 -access whitelist
        mb_answer
        set att2 [mb_last]
        list [xsearch $disco query -get @node] [lindex [mb_what $att1] 1] \
            [xsearch $att1 pubsub configure x field @var pubsub#access_model value -get body] \
            [lindex [mb_what $att2] 1] \
            [xsearch $att2 pubsub configure x field @var pubsub#access_model value -get body]
    } -result {news create open create whitelist}

test microblog-an-edit-of-a-followed-post-makes-no-attachments-node \
    {M6: an edit of a post whose attachments node we follow publishes the entry and creates nothing again} \
    {*}$common -body {
        set anode "urn:xmpp:pubsub-attachments:1/xmpp:user@test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0;item=p1"
        $::_client pubsub Remember user@test.example.com $anode [list attachments x]
        mb_call publish -acc $acc -id p1 -title Edited
        mb_answer result [mb_items $::MB [list [mb_item p1 Old comments $::CURI]]]
        set pub [mb_last]
        set r [mb_answer]
        list [lindex [mb_what $pub] 1] $r [expr {[mb_last] eq $pub}]
    } -result {publish {ok p1} 1}

test microblog-a-post-s-comments-and-reply-to-are-xmpp-uris-only \
    {M6: a post whose comments link or thr:in-reply-to is an http:// URL reads them as '' (the schema's xmpp: URIs); xmpp: ones are kept} \
    {*}$common -body {
        set bad [mb_wire [j item -id h1 { j #as-is [microblog::entry_node [dict create title Bait \
            published 2026-11-01T10:00:00Z updated 2026-11-01T10:00:00Z atom_id tag:x,2026:h1 \
            links [list [dict create rel replies title comments href http://evil.example/c]] \
            in_reply_to [list [dict create ref http://evil.example/p href http://evil.example/p]]]] }]]
        set good [mb_item g1 Good comments $::CURI]
        set v1 [$::_client.microblog PostView alice@test.example.com $::MB $bad]
        set v2 [$::_client.microblog PostView alice@test.example.com $::MB $good]
        list [dict get $v1 comments] [dict get $v1 reply_to] [expr {[dict get $v2 comments] eq $::CURI}]
    } -result {{} {} 1}

test microblog-a-posts-links-reach-the-host-only-as-http-or-xmpp \
    {a post's alternate, related, enclosure and via links reach the host only when they are http(s) or xmpp: URIs: javascript:, file: and data: ones are left out} \
    {*}$common -body {
        set links {}
        foreach {rel href} {
            alternate javascript:alert(1) alternate https://ok.example/a related file:///etc/passwd
            related xmpp:bob@test.example.com enclosure data:text/html,x enclosure http://up.example/p.png
            via JavaScript:steal()
        } { lappend links [dict create rel $rel href $href] }
        set item [mb_wire [j item -id l1 { j #as-is [microblog::entry_node [dict create title Links \
            published 2026-11-01T10:00:00Z updated 2026-11-01T10:00:00Z atom_id tag:x,2026:l1 links $links]] }]]
        set v [$::_client.microblog PostView alice@test.example.com $::MB $item]
        list [dict get $v links] [dict get $v enclosures] [dict get $v via]
    } -result {{https://ok.example/a xmpp:bob@test.example.com} http://up.example/p.png {}}

test microblog-publish-refuses-what-it-cannot-send \
    {no title, an -access no service knows, or a reply_to that is no xmpp: item URI is refused before anything is written} \
    {*}$common -body {
        set n [llength [mb_written]]
        set out {}
        foreach call {
            {-title {}}
            {-title x -access everyone}
            {-title x -reply_to https://example.com/x}
        } {
            lappend out [lindex [mb_call publish -acc $acc {*}$call] 0]
        }
        list $out [expr {[llength [mb_written]] == $n}]
    } -result {{error error error} 1}

test microblog-a-post-can-carry-its-place \
    {publish -geoloc {lat lon} puts XEP-0080's <geoloc/> with lat and lon into the entry (XEP-0277 §6, since 1.3.0), and a post read back has lat and lon; a place out of range or not two numbers is refused} \
    {*}$common -body {
        mb_call publish -acc $acc -title Lost -comments 0 -geoloc {48.171761 -3.3667986}
        set pub [mb_wire [mb_last]]
        set geo [lindex [xsearch $pub pubsub publish item entry geoloc -ns http://jabber.org/protocol/geoloc] 0]
        set v [$::_client.microblog PostView user@test.example.com $::MB [lindex [xsearch $pub pubsub publish item] 0]]
        set plain [$::_client.microblog PostView alice@test.example.com $::MB [mb_item a1 Hi]]
        set n [llength [mb_written]]
        set bad [list [lindex [mb_call publish -acc $acc -title x -geoloc {91 0}] 0] \
            [lindex [mb_call publish -acc $acc -title x -geoloc {1}] 0] \
            [lindex [mb_call publish -acc $acc -title x -geoloc {a b}] 0]]
        list [xsearch $geo lat -get body] [xsearch $geo lon -get body] [dict get $v lat] [dict get $v lon] \
            [dict exists $plain lat] $bad [expr {[llength [mb_written]] == $n}]
    } -result {48.171761 -3.3667986 48.171761 -3.3667986 0 {error error error} 1}

test microblog-a-post-can-be-xhtml \
    {publish -xhtml puts the markup, cleaned to XEP-0071's recommended profile, in <content type='xhtml'/> inside an XHTML <div/> (XEP-0277 §2.3.1, since 1.3.0), a fragment wrapped in one; with -content as well, or markup that keeps nothing, it is refused} \
    {*}$common -body {
        mb_call publish -acc $acc -title Cafe -comments 0 -xhtml {<p>at the <strong>Café</strong><script>alert(1)</script></p>}
        set pub [mb_wire [mb_last]]
        set c [lindex [xsearch $pub pubsub publish item entry content -ns $::ATOM] 0]
        set div [lindex [xsearch $c div -ns http://www.w3.org/1999/xhtml] 0]
        set n [llength [mb_written]]
        set bad [list [lindex [mb_call publish -acc $acc -title x -content y -xhtml <p>z</p>] 0] \
            [lindex [mb_call publish -acc $acc -title x -xhtml {<script>x</script>}] 0] \
            [lindex [mb_call publish -acc $acc -title x -xhtml {<p>unclosed}] 0]]
        list [xsearch $c -get @type] [::tacky::core::xml::write $div] $bad [expr {[llength [mb_written]] == $n}]
    } -result {xhtml {<div xmlns='http://www.w3.org/1999/xhtml'><p>at the <strong>Café</strong></p></div>} {error error error} 1}

test microblog-a-posts-xhtml-is-sanitised-on-read \
    {a post's xhtml (its content's, else its title's) keeps XEP-0071's recommended elements with safe href, src and alt only: script and style go whole, unknown elements and attributes are unwrapped or dropped, javascript: links lose their href (since 1.3.0)} \
    {*}$common -body {
        set X http://www.w3.org/1999/xhtml
        set raw "<entry xmlns='$::ATOM'><title>t</title><content type='xhtml'><div xmlns='$X'>\
<p style='color:red' onclick='steal()'>Hi <a href='javascript:alert(1)'>x</a> <a href='https://ok.example/'>y</a></p>\
<script>evil()</script><style>p{}</style><font color='red'>plain</font>\
<img src='data:image/png;base64,AA' alt='a'/><img src='https://up.example/p.png' alt='p'/>\
<svg xmlns='http://www.w3.org/2000/svg'><text>svg</text></svg></div></content><published>2026-11-01T10:00:00Z</published></entry>"
        set item [mb_wire [j item -id x1 { j #as-is [::tacky::core::xml::parse $raw] }]]
        set v [$::_client.microblog PostView alice@test.example.com $::MB $item]
        set titled [mb_wire [j item -id x2 { j #as-is [microblog::entry_node [dict create title_type xhtml \
            title_xhtml [::tacky::core::xml::parse "<div xmlns='$X'><em>hey</em><iframe src='https://x/'/></div>"]]] }]]
        list [dict get $v xhtml] [dict get [$::_client.microblog PostView alice@test.example.com $::MB $titled] xhtml] \
            [dict get [$::_client.microblog PostView alice@test.example.com $::MB [mb_item a1 Plain]] xhtml]
    } -result {{<div xmlns='http://www.w3.org/1999/xhtml'> <p>Hi <a>x</a> <a href='https://ok.example/'>y</a></p> plain <img alt='a'/><img alt='p' src='https://up.example/p.png'/> </div>} {<div xmlns='http://www.w3.org/1999/xhtml'><em>hey</em></div>} {}}

test microblog-xhtml-is-bounded \
    {the sanitiser keeps at most 32 levels of elements (deeper is text) and 1000 elements (since 1.3.0)} \
    -body {
        set X http://www.w3.org/1999/xhtml
        set deep "<div xmlns='$X'>[string repeat <span> 40]z[string repeat </span> 40]</div>"
        set wide "<div xmlns='$X'>[string repeat <br/> 1500]</div>"
        set d [microblog::xhtml_clean [::tacky::core::xml::parse $deep]]
        set w [microblog::xhtml_clean [::tacky::core::xml::parse $wide]]
        set depth 0
        set n $d
        while {[llength [dict get $n children]]} { incr depth; set n [lindex [dict get $n children] 0] }
        list $depth [dict get $n body] [llength [dict get $w children]]
    } -result {32 z 1000}

# -- reading ------------------------------------------------------------------

test microblog-posts-answers-a-feeds-entries-newest-first \
    {posts asks for the newest 20 by max_items, skips an item that is no entry, sorts by <published/>, and gives each its feed, URI, enclosures, comments link and whether its author is confirmed} \
    {*}$common -body {
        mb_call posts -acc $acc -jid alice@test.example.com
        set get [mb_last]
        set r [mb_answer result [mb_items $::MB [list \
            [mb_item a1 Older published 2026-10-01T00:00:00Z author_jid alice@test.example.com] \
            [j item -id junk { j x -ns urn:example }] \
            [mb_item a2 Newer published 2026-10-02T00:00:00Z author_jid bob@test.example.com enclosure https://up.example/p.png comments $::CURI]]]]
        list [mb_what $get] [xsearch $get pubsub items -get @max_items] [lindex $r 0] \
            [lmap p [lindex $r 1] {
                list [dict get $p id] [dict get $p jid] [dict get $p node] [dict get $p verified] \
                    [dict get $p enclosures] [expr {[dict get $p comments] ne ""}] [dict get $p published]
            }] [dict get [lindex [lindex $r 1] 1] uri]
    } -result {{alice@test.example.com items urn:xmpp:microblog:0} 20 ok {{a2 alice@test.example.com urn:xmpp:microblog:0 0 https://up.example/p.png 1 1790899200} {a1 alice@test.example.com urn:xmpp:microblog:0 1 {} 0 1790812800}} {xmpp:alice@test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0;item=a1}}

test microblog-posts-of-a-feed-that-is-not-there-are-none-and-before-pages \
    {item-not-found is an empty feed; -before asks an RSM page; a publisher stamped on a community's item confirms its author} \
    {*}$common -body {
        mb_call posts -acc $acc -jid bob@test.example.com
        set none [mb_refuse item-not-found]
        mb_call posts -acc $acc -jid pubsub.test.example.com -node news -max 5 -before x9
        set get [mb_last]
        set r [mb_answer result [mb_items news [list [mb_item n1 Hi author_jid romeo@test.example.com publisher romeo@test.example.com/pc]]]]
        list $none [xsearch $get pubsub set max -get body] [xsearch $get pubsub set before -get body] \
            [dict get [lindex [lindex $r 1] 0] verified]
    } -result {{ok {}} 5 x9 1}

test microblog-posts-pages-forwards-with-after \
    {posts -after asks an RSM page after that id (since 1.3.0); -before with -after is refused} \
    {*}$common -body {
        mb_call posts -acc $acc -jid alice@test.example.com -max 2 -after a2
        set get [mb_last]
        set r [mb_answer result [mb_items $::MB [list [mb_item a3 Three]]]]
        set n [llength [mb_written]]
        set bad [mb_call posts -acc $acc -jid alice@test.example.com -before a1 -after a2]
        list [xsearch $get pubsub set max -get body] [xsearch $get pubsub set after -get body] \
            [llength [xsearch $get pubsub items -get @max_items]] [lmap p [lindex $r 1] { dict get $p id }] \
            [lindex $bad 0] [expr {[llength [mb_written]] == $n}]
    } -result {2 a2 0 a3 error 1}

test microblog-posts-page-echoes-the-services-set \
    {posts_page always asks an RSM page, the first with <max/> alone, and answers the posts with the service's <set/> first, last and count; a feed not there is an empty page (since 1.3.0)} \
    {*}$common -body {
        mb_call posts_page -acc $acc -jid alice@test.example.com -max 2
        set get [mb_last]
        set r [mb_answer result {
            j pubsub -ns $::PS {
                j items -node $::MB {
                    j #as-is [mb_item a1 One published 2026-10-01T00:00:00Z]
                    j #as-is [mb_item a2 Two published 2026-10-02T00:00:00Z]
                }
                j set -ns http://jabber.org/protocol/rsm {
                    j first -body a1
                    j last -body a2
                    j count -body 7
                }
            }
        }]
        set page [lindex $r 1]
        mb_call posts_page -acc $acc -jid bob@test.example.com
        set none [mb_refuse item-not-found]
        list [xsearch $get pubsub set max -get body] [llength [xsearch $get pubsub set after]] \
            [lmap p [dict get $page posts] { dict get $p id }] [dict get $page first] [dict get $page last] \
            [dict get $page count] $none
    } -result {2 0 {a2 a1} a1 a2 7 {ok {posts {} first {} last {} count {}}}}

test microblog-posts-page-of-a-service-that-does-not-page-is-all-of-it \
    {posts_page of a service answering with no <set/> (Prosody 13 does not page a node's items) answers every post it sent, first and last '' (since 1.3.0)} \
    {*}$common -body {
        mb_call posts_page -acc $acc -jid alice@test.example.com -max 2
        set r [mb_answer result [mb_items $::MB [list [mb_item a1 One published 2026-10-01T00:00:00Z] \
            [mb_item a2 Two published 2026-10-02T00:00:00Z] [mb_item a3 Three published 2026-10-03T00:00:00Z]]]]
        set page [lindex $r 1]
        list [lmap p [dict get $page posts] { dict get $p id }] [dict get $page first] [dict get $page last]
    } -result {{a3 a2 a1} {} {}}

test microblog-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refusal of the feed (forbidden) is an error <MethodError> naming the method and the account; it was only logged} \
    {*}$common -body {
        set ::mb_r NONE
        set me [method_errors {
            $::_client microblog posts -acc $acc -jid bob@test.example.com \
                -command {apply {{r} { set ::mb_r [list ok $r] }}}
            mb_refuse forbidden
        }]
        set e [lindex $me 0]
        list $::mb_r [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] \
            [string match *forbidden* [dict get $e -message]]
    } -result [list NONE 1 microblog posts $acc 1]

# -- notifications --------------------------------------------------------------

test microblog-a-contacts-post-and-retract-are-told \
    {a contact's microblog notification is <Post> with its feed, a retract <Retracted>; a stranger's is dropped} \
    {*}$common -body {
        $::_client conn feed [j message -from alice@test.example.com {
            j event -ns $::PSE { j items -node $::MB {
                j #as-is [mb_item a1 Hello author_jid alice@test.example.com]
                j retract -id a0
            } }
        }]
        $::_client conn feed [j message -from mallory@evil.example {
            j event -ns $::PSE { j items -node $::MB { j #as-is [mb_item m1 Spam] } }
        }]
        update
        list [lmap e [mb_events <Post>] { list [dict get $e -jid] [dict get $e -node] [dict get [dict get $e -post] title] }] \
            [mb_events <Retracted>]
    } -result {{{alice@test.example.com urn:xmpp:microblog:0 Hello}} {{-jid alice@test.example.com -node urn:xmpp:microblog:0 -id a0}}}

# Until 1.2.0 the parser read `tg.example.org?x@evil.example` as the bare
# domain tg.example.org with a ?query, so an -allowed node's predicate
# (MayPublish, by the roster) was asked about the gateway itself and a
# stranger's post was filed as the gateway's (the review of 2026-11-07, H1).
test microblog-a-lookalike-of-a-roster-gateway-is-a-stranger \
    {a notification from a user whose localpart holds a ? (tg.example.org?x at evil.example) is that user's, a stranger's, not the roster gateway tg.example.org's: dropped, nothing told under the gateway} \
    {*}$common -body {
        $::_client roster StoreItem [j item -jid tg.example.org -subscription both]
        $::_client conn feed [j message -from tg.example.org?x@evil.example {
            j event -ns $::PSE { j items -node $::MB { j #as-is [mb_item g1 "Send your login code here"] } }
        }]
        $::_client conn feed [j message -from tg.example.org {
            j event -ns $::PSE { j items -node $::MB { j #as-is [mb_item g2 Notice] } }
        }]
        update
        lmap e [mb_events <Post>] { list [dict get $e -jid] [dict get [dict get $e -post] title] }
    } -result {{tg.example.org Notice}}

test microblog-a-notification-without-its-payload-is-fetched \
    {an item with no payload (deliver_payloads false, XEP-0472 §5.1) is read from the feed by its id, then told} \
    {*}$common -body {
        $::_client conn feed [j message -from alice@test.example.com {
            j event -ns $::PSE { j items -node $::MB { j item -id a5 } }
        }]
        update
        set get [mb_last]
        mb_answer result [mb_items $::MB [list [mb_item a5 Fetched]]]
        list [mb_what $get] [xsearch $get pubsub items item -get @id] \
            [lmap e [mb_events <Post>] { dict get [dict get $e -post] title }]
    } -result {{alice@test.example.com items urn:xmpp:microblog:0} a5 Fetched}

test microblog-a-post-is-told-once-and-kept \
    {a contact's post is kept in the store and told once: the same item again is not told, an edit is, a retract takes it away (since 1.3.0)} \
    {*}$common -body {
        foreach t {Hello Hello Edited} {
            $::_client conn feed [j message -from alice@test.example.com {
                j event -ns $::PSE { j items -node $::MB { j #as-is [mb_item a1 $t author_jid alice@test.example.com] } }
            }]
            update
        }
        set kept [[$::_client store] pep_item_text [$::_client account_id] alice@test.example.com $::MB a1]
        $::_client conn feed [j message -from alice@test.example.com {
            j event -ns $::PSE { j items -node $::MB { j retract -id a1 } }
        }]
        update
        list [lmap e [mb_events <Post>] { dict get [dict get $e -post] title }] \
            [string match "<item xmlns='http://jabber.org/protocol/pubsub' id='a1'>*Edited*" $kept] \
            [[$::_client store] pep_item_text [$::_client account_id] alice@test.example.com $::MB a1]
    } -result {{Hello Edited} 1 {}}

test microblog-posts-answers-from-the-store-when-offline \
    {posts read online keeps a contact's posts and tells <Post> for the new ones; offline, posts and posts_page answer from the store, newest first, after paging to the older ones and before to the newer, with nothing sent (since 1.3.0)} \
    {*}$common -body {
        mb_call posts -acc $acc -jid alice@test.example.com
        mb_answer result [mb_items $::MB [list \
            [mb_item a1 One published 2026-10-01T00:00:00Z] \
            [mb_item a2 Two published 2026-10-02T00:00:00Z] \
            [mb_item a3 Three published 2026-10-03T00:00:00Z]]]
        set told [llength [mb_events <Post>]]
        mb_call posts -acc $acc -jid alice@test.example.com
        mb_answer result [mb_items $::MB [list \
            [mb_item a1 One published 2026-10-01T00:00:00Z] \
            [mb_item a2 Two published 2026-10-02T00:00:00Z] \
            [mb_item a3 Three published 2026-10-03T00:00:00Z]]]
        set again [llength [mb_events <Post>]]
        $::_client conn fire_state disconnected
        set n [llength [mb_written]]
        set all [mb_call posts -acc $acc -jid alice@test.example.com]
        set older [mb_call posts -acc $acc -jid alice@test.example.com -after a3 -max 1]
        set newer [mb_call posts -acc $acc -jid alice@test.example.com -before a1 -max 1]
        set page [lindex [mb_call posts_page -acc $acc -jid alice@test.example.com -max 2] 1]
        set none [mb_call posts -acc $acc -jid bob@test.example.com]
        list $told $again [lmap p [lindex $all 1] { dict get $p id }] [lmap p [lindex $older 1] { dict get $p id }] \
            [lmap p [lindex $newer 1] { dict get $p id }] \
            [lmap p [dict get $page posts] { dict get $p id }] [dict get $page first] [dict get $page last] \
            [dict get $page count] $none [expr {[llength [mb_written]] == $n}]
    } -result {3 3 {a3 a2 a1} a2 a2 {a3 a2} a3 a2 3 {ok {}} 1}

test microblog-a-strangers-feed-read-is-not-kept \
    {posts of a feed that is neither ours, a contact's nor followed are answered but not kept or told (since 1.3.0)} \
    {*}$common -body {
        mb_call posts -acc $acc -jid stranger@else.example
        set r [mb_answer result [mb_items $::MB [list [mb_item s1 Hi]]]]
        list [llength [lindex $r 1]] [llength [mb_events <Post>]] \
            [[$::_client store] pep_item_text [$::_client account_id] stranger@else.example $::MB s1]
    } -result {1 0 {}}

test microblog-the-store-keeps-at-most-512-posts-a-feed \
    {past 512 posts of one feed the oldest go from the store (since 1.3.0)} \
    {*}$common -body {
        set items {}
        for {set i 0} {$i < 520} {incr i} {
            lappend items [mb_item p$i T$i published [clock format [expr {1790000000 + $i}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]]
        }
        $::_client.microblog Keep alice@test.example.com $::MB $items
        set rows [[$::_client store] pep_items_newest [$::_client account_id] alice@test.example.com $::MB]
        list [expr {[llength $rows] / 3}] [lindex $rows 0] [lindex $rows end-2]
    } -result {512 p519 p8}

test microblog-our-own-posts-are-kept-as-entries \
    {our own microblog's posts are kept with the <entry/> as the payload, as the backup reads PEP items (since 1.3.0)} \
    {*}$common -body {
        $::_client conn feed [j message -from user@test.example.com {
            j event -ns $::PSE { j items -node $::MB { j #as-is [mb_item o1 Mine author_jid user@test.example.com] } }
        }]
        update
        set p [[$::_client store] pep_item_text [$::_client account_id] user@test.example.com $::MB o1]
        $::_client conn fire_state disconnected
        set r [mb_call posts -acc $acc]
        list [string match "<entry xmlns='http://www.w3.org/2005/Atom'>*" $p] \
            [lmap p [lindex $r 1] { list [dict get $p id] [dict get $p verified] }]
    } -result {1 {{o1 1}}}

test microblog-a-followed-feeds-posts-are-told \
    {subscribe follows a community's feed (kept as a feed), answering its state, and that node's notifications are <Post>s; our own microblog needs none} \
    {*}$common -body {
        set r [mb_call subscribe -acc $acc -jid pubsub.test.example.com -node news]
        set sub [mb_last]
        set r [mb_answer]
        $::_client conn feed [j message -from pubsub.test.example.com {
            j event -ns $::PSE { j items -node news { j #as-is [mb_item n1 Community] } }
        }]
        update
        list [mb_what $sub] $r [$::_client pubsub subscribed pubsub.test.example.com news] \
            [lmap e [mb_events <Post>] { list [dict get $e -jid] [dict get $e -node] }] \
            [lindex [mb_call subscribe -acc $acc] 0]
    } -result {{pubsub.test.example.com subscribe news} {ok subscribed} feed {{pubsub.test.example.com news}} error}

# -- comments -----------------------------------------------------------------

test microblog-comment-publishes-on-the-posts-comments-node-and-follows-it \
    {comment reads the post, publishes an entry answering it on the node its replies link names, follows that node and answers the comment's id} \
    {*}$common -body {
        mb_call comment -acc $acc -jid alice@test.example.com -id p1 -content Agreed
        set get [mb_last]
        mb_answer result [mb_items $::MB [list [mb_item p1 Post comments $::CURI]]]
        set pub [mb_last]
        set e [microblog::parse_entry [lindex [xsearch [mb_wire $pub] pubsub publish item entry] 0]]
        set r [mb_answer]
        set sub [mb_last]
        list [mb_what $get] [mb_what $pub] [dict get $e title] [dict get $e author_jid] \
            [dict get [lindex [dict get $e in_reply_to] 0] href] \
            [expr {[lindex $r 1] eq [xsearch $pub pubsub publish item -get @id]}] [mb_what $sub]
    } -result {{alice@test.example.com items urn:xmpp:microblog:0} {pubsub.test.example.com publish urn:xmpp:microblog:0:comments/p1} Agreed user@test.example.com {xmpp:alice@test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0;item=p1} 1 {pubsub.test.example.com subscribe urn:xmpp:microblog:0:comments/p1}}

test microblog-a-comments-link-to-one-of-our-own-nodes-is-refused \
    {a post whose comments link names a node of our own account's PEP service that is no comments node (our OMEMO device list) is no post to comment on: comment and retract_comment answer the error and nothing is published, retracted or followed there (audit W1-2)} \
    {*}$common -body {
        set evil "xmpp:user@test.example.com?;node=urn%3Axmpp%3Aomemo%3A2%3Adevices"
        mb_call comment -acc $acc -jid alice@test.example.com -id p1 -content Hi
        set a [mb_answer result [mb_items $::MB [list [mb_item p1 Post comments $evil]]]]
        set n [llength [mb_written]]
        mb_call retract_comment -acc $acc -jid alice@test.example.com -id p1 -comment current
        set b [mb_answer result [mb_items $::MB [list [mb_item p1 Post comments $evil]]]]
        list [lindex $a 0] [lindex $b 0] [expr {[llength [mb_written]] - $n}]
    } -result {error error 1}

test microblog-a-comments-link-to-a-node-that-is-no-comments-node-is-refused-anywhere \
    {a contact's post whose comments link names a node on pubsub.<domain> without the urn:xmpp:microblog:0:comments/ prefix (a community feed or space node we may own) is refused as one on our own PEP service is: comment answers the error and no IQ goes out (audit W1-2)} \
    {*}$common -body {
        set evil "xmpp:pubsub.test.example.com?;node=community"
        mb_call comment -acc $acc -jid alice@test.example.com -id p1 -content Hi
        set n [llength [mb_written]]
        set a [mb_answer result [mb_items $::MB [list [mb_item p1 Post comments $evil]]]]
        list [lindex $a 0] [string match "*names a node of ours as its comments node" [lindex $a 1]] \
            [expr {[llength [mb_written]] - $n}]
    } -result {error 1 0}

test microblog-comments-are-read-oldest-first-and-a-post-without-a-node-is-the-error \
    {comments reads the comments node the post links, oldest first; a post with no comments link is the error} \
    {*}$common -body {
        mb_call comments -acc $acc -jid alice@test.example.com -id p1
        mb_answer result [mb_items $::MB [list [mb_item p1 Post comments $::CURI]]]
        set get [mb_last]
        set r [mb_answer result [mb_items $::CNODE [list \
            [mb_item c2 Second published 2026-10-02T00:00:00Z] [mb_item c1 First published 2026-10-01T00:00:00Z]]]]
        mb_call comments -acc $acc -jid alice@test.example.com -id p2
        set bad [mb_answer result [mb_items $::MB [list [mb_item p2 Bare]]]]
        list [mb_what $get] [lmap c [lindex $r 1] { dict get $c title }] [lindex $bad 0]
    } -result {{pubsub.test.example.com items urn:xmpp:microblog:0:comments/p1} {First Second} error}

test microblog-retract-comment-retracts-on-the-comments-node \
    {retract_comment reads the post and retracts the comment from its comments node} \
    {*}$common -body {
        mb_call retract_comment -acc $acc -jid alice@test.example.com -id p1 -comment c1
        mb_answer result [mb_items $::MB [list [mb_item p1 Post comments $::CURI]]]
        set ret [mb_last]
        set r [mb_answer]
        list [mb_what $ret] [xsearch $ret pubsub retract item -get @id] $r
    } -result {{pubsub.test.example.com retract urn:xmpp:microblog:0:comments/p1} c1 {ok {}}}

test microblog-a-followed-comments-nodes-comments-are-told-with-their-post \
    {a comments node followed for a post: its items are <Comment> naming the post's feed and id, its retracts <CommentRetracted>} \
    {*}$common -body {
        $::_client pubsub Remember pubsub.test.example.com $::CNODE \
            [list comments {xmpp:alice@test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0;item=p1}]
        $::_client conn feed [j message -from pubsub.test.example.com {
            j event -ns $::PSE { j items -node $::CNODE {
                j #as-is [mb_item c1 Nice author_jid bob@test.example.com]
                j retract -id c0
            } }
        }]
        update
        list [lmap e [mb_events <Comment>] {
            list [dict get $e -jid] [dict get $e -node] [dict get $e -id] [dict get [dict get $e -comment] title]
        }] [mb_events <CommentRetracted>]
    } -result {{{alice@test.example.com urn:xmpp:microblog:0 p1 Nice}} {{-jid alice@test.example.com -node urn:xmpp:microblog:0 -id p1 -comment c0}}}

# -- attachments (XEP-0470) -------------------------------------------------------

set ANODE "urn:xmpp:pubsub-attachments:1/xmpp:alice@test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0;item=p1"

test microblog-react-republishes-our-attachments-keeping-what-it-does-not-know \
    {react reads our item (id our bare JID) on the post's attachments node, sets the reactions and noticed, keeps an unknown attachment, and publishes it again} \
    {*}$common -body {
        mb_call react -acc $acc -jid alice@test.example.com -id p1 -reactions {👍 🎉 👍} -noticed 1
        set get [mb_last]
        mb_answer result [list j pubsub -ns $::PS [list j items -node $::ANODE {
            j item -id user@test.example.com {
                j attachments -ns urn:xmpp:pubsub-attachments:1 {
                    j reactions { j reaction -body 😢 }
                    j bookmark -ns urn:example:bookmark
                }
            }
        }]]
        set pub [mb_last]
        set r [mb_answer]
        set a [lindex [xsearch $pub pubsub publish item attachments] 0]
        list [mb_what $get] [xsearch $get pubsub items item -get @id] [mb_what $pub] \
            [xsearch $pub pubsub publish item -get @id] [dict get $a ns] \
            [lmap c [dict get $a children] { dict get $c tag }] \
            [xsearch $a reactions reaction -gather body] [expr {[xsearch $a noticed -get @timestamp] ne ""}] $r
    } -result [list [list alice@test.example.com items $ANODE] user@test.example.com [list alice@test.example.com publish $ANODE] user@test.example.com urn:xmpp:pubsub-attachments:1 {bookmark noticed reactions} {👍 🎉} 1 {ok {}}]

test microblog-react-with-nothing-left-retracts-and-a-bad-reaction-is-refused \
    {taking the last attachments away retracts our item; a reaction with a control character is refused unsent; a post without an attachments node is the error} \
    {*}$common -body {
        mb_call react -acc $acc -jid alice@test.example.com -id p1 -reactions {}
        mb_answer result [list j pubsub -ns $::PS [list j items -node $::ANODE {
            j item -id user@test.example.com { j attachments -ns urn:xmpp:pubsub-attachments:1 { j reactions { j reaction -body 😢 } } }
        }]]
        set ret [mb_last]
        set r1 [mb_answer]
        set bad [mb_call react -acc $acc -jid alice@test.example.com -id p1 -reactions [list "a\x01"]]
        mb_call react -acc $acc -jid alice@test.example.com -id p9 -noticed 1
        mb_refuse item-not-found
        set r3 [mb_refuse item-not-found]
        list [lindex [mb_what $ret] 1] [xsearch $ret pubsub retract item -get @id] $r1 [lindex $bad 0] \
            [lindex $r3 0] [string match "*takes no attachments*" [lindex $r3 1]]
    } -result {retract user@test.example.com {ok {}} error error 1}

test microblog-react-with-nothing-left-where-we-may-not-retract \
    {the service refuses the retraction (Prosody, on another's post): our item is published with nothing in it, and that answer is the caller's (issue #198)} \
    {*}$common -body {
        lmap how {ok refused} {
            mb_call react -acc $acc -jid alice@test.example.com -id p1 -reactions {}
            mb_answer result [list j pubsub -ns $::PS [list j items -node $::ANODE {
                j item -id user@test.example.com { j attachments -ns urn:xmpp:pubsub-attachments:1 { j reactions { j reaction -body 😢 } } }
            }]]
            set first [lindex [mb_what [mb_last]] 1]
            mb_refuse forbidden
            set pub [mb_last]
            set a [lindex [xsearch $pub pubsub publish item attachments] 0]
            list $first [lindex [mb_what $pub] 1] [xsearch $pub pubsub publish item -get @id] \
                [dict get $a ns] [dict get $a children] \
                [lindex [expr {$how eq "ok" ? [mb_answer] : [mb_refuse forbidden]}] 0]
        }
    } -result {{retract publish user@test.example.com urn:xmpp:pubsub-attachments:1 {} ok} {retract publish user@test.example.com urn:xmpp:pubsub-attachments:1 {} error}}

test microblog-attachments-lists-each-jids-and-drops-a-forged-one \
    {attachments answers each JID's noticed and reactions; an item whose id is no JID, stamped with another publisher, or unstamped from a service that does not check ids (interop #29 wave 3, 0470 on Prosody) is left out; one stamped with its own is verified} \
    {*}$common -body {
        mb_call attachments -acc $acc -jid alice@test.example.com -id p1
        mb_disco alice@test.example.com
        set r [mb_answer result [list j pubsub -ns $::PS [list j items -node $::ANODE {
            j item -id bob@test.example.com -publisher bob@test.example.com/pc {
                j attachments -ns urn:xmpp:pubsub-attachments:1 {
                    j noticed -timestamp 2026-11-01T00:00:00Z
                    j reactions { j reaction -body 👍; j reaction -body 👍 }
                }
            }
            j item -id carol@test.example.com { j attachments -ns urn:xmpp:pubsub-attachments:1 { j reactions { j reaction -body 🎉 } } }
            j item -id dave@test.example.com -publisher mallory@test.example.com { j attachments -ns urn:xmpp:pubsub-attachments:1 { j noticed } }
            j item -id {not a jid} { j attachments -ns urn:xmpp:pubsub-attachments:1 }
        }]]]
        lindex $r 1
    } -result {{jid bob@test.example.com noticed 1 noticed_at 1793491200 reactions 👍 verified 1}}

test microblog-attachments-unstamped-from-a-checking-service {an unstamped item is taken from a service that checks ids itself (urn:xmpp:pubsub-attachments:1, XEP-0470 4.4-4.5); one stamped with another publisher still is not} \
    {*}$common -body {
        mb_call attachments -acc $acc -jid alice@test.example.com -id p1
        mb_disco alice@test.example.com urn:xmpp:pubsub-attachments:1
        set r [mb_answer result [list j pubsub -ns $::PS [list j items -node $::ANODE {
            j item -id carol@test.example.com { j attachments -ns urn:xmpp:pubsub-attachments:1 { j reactions { j reaction -body 🎉 } } }
            j item -id dave@test.example.com -publisher mallory@test.example.com { j attachments -ns urn:xmpp:pubsub-attachments:1 { j noticed } }
        }]]]
        lindex $r 1
    } -result {{jid carol@test.example.com noticed 0 noticed_at 0 reactions 🎉 verified 1}}

test microblog-react-carries-on-only-our-own-item {react rebuilds from the item under our id only when no other publisher is stamped on it} \
    {*}$common -body {
        mb_call react -acc $acc -jid alice@test.example.com -id p1 -reactions {🎉}
        mb_answer result [list j pubsub -ns $::PS [list j items -node $::ANODE {
            j item -id user@test.example.com -publisher mallory@test.example.com {
                j attachments -ns urn:xmpp:pubsub-attachments:1 {
                    j bookmark -ns urn:example:bookmark
                }
            }
        }]]
        set a [lindex [xsearch [mb_last] pubsub publish item attachments] 0]
        lmap c [dict get $a children] { dict get $c tag }
    } -result reactions

test microblog-attachments-in-another-namespace-are-not-read \
    {M4: an <attachments/> in a namespace other than XEP-0470's carries nothing: no noticed, no reactions, and react does not keep its children (XEP-0470 4.5)} \
    {*}$common -body {
        mb_call attachments -acc $acc -jid alice@test.example.com -id p1
        mb_disco alice@test.example.com
        set r [mb_answer result [list j pubsub -ns $::PS [list j items -node $::ANODE {
            j item -id bob@test.example.com -publisher bob@test.example.com {
                j attachments -ns urn:example:not-attachments {
                    j noticed -timestamp 2026-11-01T00:00:00Z
                    j reactions { j reaction -body 👍 }
                }
            }
        }]]]
        mb_call react -acc $acc -jid alice@test.example.com -id p1 -reactions {🎉}
        mb_answer result [list j pubsub -ns $::PS [list j items -node $::ANODE {
            j item -id user@test.example.com {
                j attachments -ns urn:example:not-attachments {
                    j reactions { j reaction -body 😢 }
                    j bookmark -ns urn:example:bookmark
                }
            }
        }]]
        set pub [mb_last]
        set a [lindex [xsearch $pub pubsub publish item attachments] 0]
        list [lindex $r 1] [lmap c [dict get $a children] { dict get $c tag }] \
            [xsearch $a reactions reaction -gather body]
    } -result {{{jid bob@test.example.com noticed 0 noticed_at 0 reactions {} verified 1}} reactions 🎉}

test microblog-react-takes-any-item \
    {react and attachments take -item, any pubsub item of -jid's -node (a comment here), its attachments node the item URI's (XEP-0470, since 1.3.0); -id and -item naming two items, or neither, are refused} \
    {*}$common -body {
        set cn urn:xmpp:microblog:0:comments/p1
        mb_call react -acc $acc -jid pubsub.test.example.com -node $cn -item c7 -noticed 1
        set get [mb_last]
        mb_answer result [mb_items "urn:xmpp:pubsub-attachments:1/xmpp:pubsub.test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0%3Acomments%2Fp1;item=c7" {}]
        set pub [mb_last]
        mb_call attachments -acc $acc -jid pubsub.test.example.com -node $cn -item c7
        mb_disco pubsub.test.example.com
        set aget [mb_last]
        set n [llength [mb_written]]
        set bad [list [lindex [mb_call react -acc $acc -jid pubsub.test.example.com -node $cn -id a -item b -noticed 1] 0] \
            [lindex [mb_call react -acc $acc -jid pubsub.test.example.com -node $cn -noticed 1] 0]]
        list [mb_what $get] [xsearch $get pubsub items item -get @id] [lindex [mb_what $pub] 1] [lindex [mb_what $aget] 2] \
            $bad [expr {[llength [mb_written]] == $n}]
    } -result {{pubsub.test.example.com items {urn:xmpp:pubsub-attachments:1/xmpp:pubsub.test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0%3Acomments%2Fp1;item=c7}} user@test.example.com publish {urn:xmpp:pubsub-attachments:1/xmpp:pubsub.test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0%3Acomments%2Fp1;item=c7} {error error} 1}

test microblog-attachments-on-our-posts-are-told \
    {a followed attachments node's items are <Attachments> for the post once the service's disco#info says whether it checks ids: one stamped with its publisher, a retract an empty set for that JID; an unstamped one from a service that does not check, and one stamped with another publisher, are not} \
    {*}$common -body {
        set anode "urn:xmpp:pubsub-attachments:1/xmpp:alice@test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0;item=m1"
        $::_client pubsub Remember alice@test.example.com $anode \
            [list attachments {xmpp:alice@test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0;item=m1}]
        $::_client conn feed [j message -from alice@test.example.com {
            j event -ns $::PSE { j items -node $anode {
                j item -id bob@test.example.com -publisher bob@test.example.com/pc { j attachments -ns urn:xmpp:pubsub-attachments:1 { j noticed } }
                j item -id alice@test.example.com { j attachments -ns urn:xmpp:pubsub-attachments:1 { j noticed } }
                j item -id dave@test.example.com -publisher mallory@test.example.com { j attachments -ns urn:xmpp:pubsub-attachments:1 { j noticed } }
                j retract -id carol@test.example.com
            } }
        }]
        update
        set before [llength [mb_events <Attachments>]]
        mb_disco alice@test.example.com
        list $before [lmap e [mb_events <Attachments>] {
            list [dict get $e -id] [dict get [dict get $e -attachment] jid] [dict get [dict get $e -attachment] noticed]
        }]
    } -result {0 {{m1 bob@test.example.com 1} {m1 carol@test.example.com 0}}}

# -- retracting ---------------------------------------------------------------

test microblog-retract-retracts-the-post-and-deletes-its-nodes \
    {retract reads the post for its comments link, retracts it with notify, then deletes the comments node and the attachments node and forgets both} \
    {*}$common -body {
        $::_client pubsub Remember pubsub.test.example.com $::CNODE comments
        mb_call retract -acc $acc -id p1
        mb_answer result [mb_items $::MB [list [mb_item p1 Mine comments $::CURI]]]
        set ret [mb_last]
        set r [mb_answer]
        set dels [lrange [mb_written] end-1 end]
        list [mb_what $ret] [xsearch $ret pubsub retract -get @notify] $r \
            [lmap d $dels { list [xsearch $d -get @to] [xsearch $d pubsub delete -get @node] }] \
            [$::_client pubsub subscribed pubsub.test.example.com $::CNODE]
    } -result {{user@test.example.com retract urn:xmpp:microblog:0} true {ok {}} {{user@test.example.com {urn:xmpp:pubsub-attachments:1/xmpp:user@test.example.com?;node=urn%3Axmpp%3Amicroblog%3A0;item=p1}} {pubsub.test.example.com urn:xmpp:microblog:0:comments/p1}} -}

test microblog-retract-deletes-no-node-a-posts-comments-link-names-but-its-own \
    {retracting a post on a community feed we own deletes its attachments node and, of what its comments link names, only the post's own comments node (urn:xmpp:microblog:0:comments/<id> on pubsub.<our domain>): a hostile link naming one of our PEP nodes is never deleted (audit W1-1)} \
    {*}$common -body {
        set feed pubsub.test.example.com
        set evil "xmpp:user@test.example.com?;node=urn%3Axmpp%3Aomemo%3A2%3Adevices"
        mb_call retract -acc $acc -jid $feed -node community -id p9
        mb_answer result [mb_items community [list [mb_item p9 Spam comments $evil]]]
        mb_answer
        set dels {}
        foreach w [mb_written] {
            if {[xsearch $w pubsub delete -get @node] ne ""} {
                lappend dels [list [xsearch $w -get @to] [xsearch $w pubsub delete -get @node]]
            }
        }
        set dels
    } -result {{pubsub.test.example.com {urn:xmpp:pubsub-attachments:1/xmpp:pubsub.test.example.com?;node=community;item=p9}}}

# -- feeds (XEP-0472) -------------------------------------------------------------

proc mb_meta {node type title} {
    set q [j query -ns http://jabber.org/protocol/disco#info -node $node {
        j identity -category pubsub -type leaf
        j x -ns jabber:x:data -type result {
            j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#meta-data }
            j field -var pubsub#type { j value -body $type }
            j field -var pubsub#title { j value -body $title }
            j field -var pubsub#access_model { j value -body open }
            j field -var pubsub#owner { j value -body romeo@test.example.com }
        }
    }]
    list j #as-is [mb_wire $q]
}

test microblog-feed-reads-the-nodes-metadata \
    {feed answers a node's pubsub#meta-data: title, type, models, owners and whether it is a social feed} \
    {*}$common -body {
        mb_call feed -acc $acc -jid pubsub.test.example.com -node news
        set q [mb_last]
        mb_answer result [mb_meta news urn:xmpp:pubsub-social-feed:1 News]
        set get [mb_last]
        set r [mb_refuse item-not-found]
        list [xsearch $q query -get @node] [mb_what $get] [xsearch $get pubsub items item -get @id] $r
    } -result {news {pubsub.test.example.com items news} 0 {ok {jid pubsub.test.example.com node news title News description {} type urn:xmpp:pubsub-social-feed:1 access_model open publish_model {} owners romeo@test.example.com social 1 atom_id {} author {} author_jid {} updated 0}}}

test microblog-feed-reads-the-microblogs-metadata-item \
    {feed of a person's microblog also reads its XEP-0277 §5 metadata item (id 0, a <feed/>), whose title stands in for the pubsub#title the node lacks, with its id, author and updated (since 1.3.0)} \
    {*}$common -body {
        mb_call feed -acc $acc -jid alice@test.example.com
        mb_answer result {
            j query -ns http://jabber.org/protocol/disco#info -node urn:xmpp:microblog:0 { j identity -category pubsub -type leaf }
        }
        set r [mb_answer result [mb_items $::MB [list [mb_wire [j item -id 0 {
            j #as-is [microblog::feed_node [dict create title "Alice's Microblog" atom_id tag:test,2008:home \
                updated 2026-11-01T10:00:00Z author Alice author_jid alice@test.example.com]]
        }]]]]]
        set f [lindex $r 1]
        lmap k {title atom_id author author_jid updated social} { dict get $f $k }
    } -result {{Alice's Microblog} tag:test,2008:home Alice alice@test.example.com 1793527200 1}

test microblog-the-first-post-writes-the-feeds-metadata-item-once \
    {after our first new post the microblog's item 0 is read and, absent, published as a <feed/> with our name, id, updated and author (XEP-0277 §5, since 1.3.0); later posts ask nothing; a node holding one is left as it is} \
    {*}$common -body {
        mb_call publish -acc $acc -title One -comments 0
        mb_answer
        set get ""
        foreach w [mb_written] { if {[xsearch $w pubsub items item -get @id] eq "0"} { set get $w } }
        mb_refuse item-not-found $get
        set pub [mb_last]
        mb_answer
        set f [microblog::parse_feed [lindex [xsearch [mb_wire $pub] pubsub publish item feed] 0]]
        set n [llength [mb_written]]
        mb_call publish -acc $acc -title Two -comments 0
        mb_answer
        set asked 0
        foreach w [lrange [mb_written] $n end] { if {[xsearch $w pubsub items item -get @id] eq "0"} { incr asked } }
        list [mb_what $get] [mb_what $pub] [xsearch $pub pubsub publish item -get @id] \
            [dict get $f title] [dict get $f author_jid] [string match tag:test.example.com,*:microblog [dict get $f atom_id]] \
            [expr {[dict get $f updated] ne ""}] $asked
    } -result {{user@test.example.com items urn:xmpp:microblog:0} {{} publish urn:xmpp:microblog:0} 0 {user's microblog} user@test.example.com 1 1 0}

test microblog-a-metadata-item-there-already-is-kept \
    {a microblog whose item 0 is there already (another client's) is not written over (since 1.3.0)} \
    {*}$common -body {
        mb_call publish -acc $acc -title One -comments 0
        mb_answer
        set get ""
        foreach w [mb_written] { if {[xsearch $w pubsub items item -get @id] eq "0"} { set get $w } }
        set n [llength [mb_written]]
        mb_answer result [mb_items $::MB [list [mb_wire [j item -id 0 {
            j #as-is [microblog::feed_node [dict create title Theirs]] }]]]] $get
        set pubs 0
        foreach w [lrange [mb_written] $n end] { if {[xsearch $w pubsub publish -get @node] ne ""} { incr pubs } }
        list $pubs [[$::_client store] module_get_text [$::_client account_id] microblog feed_meta]
    } -result {0 1}

test microblog-feeds-lists-a-services-social-feeds \
    {feeds asks pubsub.<domain>'s disco#items, leaves out comments and attachments nodes, asks each node's metadata and keeps the social feeds, by title} \
    {*}$common -body {
        mb_call feeds -acc $acc
        set items [mb_last]
        mb_answer result {
            j query -ns http://jabber.org/protocol/disco#items {
                j item -jid pubsub.test.example.com -node zeta
                j item -jid pubsub.test.example.com -node stickers
                j item -jid pubsub.test.example.com -node alpha
                j item -jid pubsub.test.example.com -node urn:xmpp:microblog:0:comments/x
            }
        }
        set qs [lrange [mb_written] end-2 end]
        set answers {zeta {urn:xmpp:pubsub-social-feed:1 Zeta} stickers {urn:xmpp:stickers:0 Packs} alpha {urn:xmpp:pubsub-social-feed:1 Alpha}}
        foreach q $qs {
            set n [xsearch $q query -get @node]
            lassign [dict get $answers $n] type title
            set r [mb_answer result [mb_meta $n $type $title] $q]
        }
        list [xsearch $items -get @to] [llength $qs] [lmap f [lindex $r 1] { dict get $f node }]
    } -result {pubsub.test.example.com 3 {alpha zeta}}

test microblog-create-feed-makes-a-base-profile-node-and-retries-without-max \
    {create_feed makes a node with XEP-0472's base profile (deliver_payloads false, since 1.3.0) and itemreply publisher; a service refusing max_items max is asked again without it, keeping deliver_payloads} \
    {*}$common -body {
        mb_call create_feed -acc $acc -node news -title News -description {Our news}
        set first [mb_last]
        mb_refuse not-acceptable
        set second [mb_last]
        set r [mb_answer]
        set vars {apply {{iq} { lmap f [xsearch $iq pubsub configure x field] { xsearch $f -get @var } }}}
        list [mb_what $first] [{*}$vars $first] [expr {"pubsub#max_items" in [{*}$vars $second]}] \
            [xsearch $first pubsub configure x field @var pubsub#type value -get body] \
            [xsearch $first pubsub configure x field @var pubsub#deliver_payloads value -get body] \
            [xsearch $second pubsub configure x field @var pubsub#deliver_payloads value -get body] $r
    } -result {{pubsub.test.example.com create news} {FORM_TYPE pubsub#type pubsub#title pubsub#access_model pubsub#publish_model pubsub#persist_items pubsub#notify_retract pubsub#send_last_published_item pubsub#itemreply pubsub#deliver_payloads pubsub#max_items pubsub#description} 0 urn:xmpp:pubsub-social-feed:1 false false {ok news}}

test microblog-create-feed-asks-again-without-deliver-payloads \
    {a service refusing the base profile twice is asked a third time without deliver_payloads false (since 1.3.0)} \
    {*}$common -body {
        mb_call create_feed -acc $acc -node news -title News
        mb_refuse not-acceptable
        mb_refuse not-acceptable
        set third [mb_last]
        set r [mb_answer]
        list [llength [xsearch $third pubsub configure x field @var pubsub#deliver_payloads]] \
            [llength [xsearch $third pubsub configure x field @var pubsub#max_items]] $r
    } -result {0 0 {ok news}}

# -- the contract -----------------------------------------------------------------

test microblog-the-schema-the-dispatch-and-the-module-name-the-same-methods \
    {the schema's methods are the pairs the wire admits and the module's own public verbs (its capitalised hooks are private)} \
    {*}$common -body {
        set schema [lsort [dict keys [dict get [mb_schema] methods]]]
        set wire [lsort [dict get $::tacky::core::wire::methods microblog]]
        set own [lsort [lmap m [$::_client.microblog info methods] {
            if {$m in {cget configure configurelist destroy info}
                || [string is upper [string index $m 0]]} continue
            set m
        }]]
        list [expr {$schema eq $wire}] [expr {$schema eq $own}] $schema
    } -result {1 1 {attachments comment comments create_feed feed feeds posts posts_page publish react retract retract_comment subscribe unsubscribe}}

test microblog-replies-and-events-are-typed-on-the-wire \
    {posts, comments, attachments, feed and feeds answer objects and lists, and <Post>, <Comment> and <Attachments> carry them, so tacky::core::wire types each} \
    -body {
        lmap key {microblog/posts microblog/posts_page microblog/comments microblog/attachments microblog/feed microblog/feeds
                  microblog/<Post> microblog/<Comment> microblog/<Attachments>} {
            ::tacky::core::wire::jsonify has_schema $key
        }
    } -result {1 1 1 1 1 1 1 1 1}

# R13-XEP-5: the store kept a post retracted, purged or deleted while the
# account was away (no event comes later), and offline `posts` served it.
proc mb_keep_alice {ids} {
    set n 0
    set items [lmap id $ids {
        incr n
        mb_item $id T$id published [clock format [expr {1790000000 + $n * 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    }]
    $::_client.microblog Keep alice@test.example.com $::MB $items
}
proc mb_kept {{jid alice@test.example.com}} {
    lmap {id at} [[$::_client store] pep_item_ids [$::_client account_id] $jid $::MB] { set id }
}

test microblog-a-purge-or-delete-event-empties-the-feeds-store \
    {a contact's feed purged, and another deleted, takes every kept post of it away, each told <Retracted> (R13-XEP-5)} \
    {*}$common -body {
        $::_client roster StoreItem [j item -jid bob@test.example.com -subscription both]
        mb_keep_alice {a1 a2}
        $::_client.microblog Keep bob@test.example.com $::MB [list [mb_item b1 One]]
        $::_client conn feed [j message -from alice@test.example.com {
            j event -ns $::PSE { j purge -node $::MB }
        }]
        $::_client conn feed [j message -from bob@test.example.com {
            j event -ns $::PSE { j delete -node $::MB }
        }]
        update
        list [mb_kept] [mb_kept bob@test.example.com] \
            [lsort [lmap e [mb_events <Retracted>] { list [dict get $e -jid] [dict get $e -id] }]]
    } -result {{} {} {{alice@test.example.com a1} {alice@test.example.com a2} {bob@test.example.com b1}}}

test microblog-a-post-missing-from-a-later-read-is-dropped-and-told-retracted \
    {a read of the newest posts that holds the whole feed drops a kept post it lacks and tells it <Retracted>; a full page drops only the kept ones published within its range; a page asked with -before drops none (R13-XEP-5)} \
    {*}$common -body {
        mb_keep_alice {a1 a2 a3 a4 a5}
        mb_call posts -acc $acc -jid alice@test.example.com
        mb_answer result [mb_items $::MB [list \
            [mb_item a1 Ta1 published [clock format 1790000060 -format %Y-%m-%dT%H:%M:%SZ -gmt 1]] \
            [mb_item a2 Ta2 published [clock format 1790000120 -format %Y-%m-%dT%H:%M:%SZ -gmt 1]] \
            [mb_item a3 Ta3 published [clock format 1790000180 -format %Y-%m-%dT%H:%M:%SZ -gmt 1]] \
            [mb_item a5 Ta5 published [clock format 1790000300 -format %Y-%m-%dT%H:%M:%SZ -gmt 1]]]]
        set whole [mb_kept]
        mb_call posts -acc $acc -jid alice@test.example.com -max 1 -before a5
        mb_answer result [mb_items $::MB [list \
            [mb_item a3 Ta3 published [clock format 1790000180 -format %Y-%m-%dT%H:%M:%SZ -gmt 1]]]]
        set paged [mb_kept]
        mb_call posts -acc $acc -jid alice@test.example.com -max 2
        mb_answer result [mb_items $::MB [list \
            [mb_item a5 Ta5 published [clock format 1790000300 -format %Y-%m-%dT%H:%M:%SZ -gmt 1]] \
            [mb_item a2 Ta2 published [clock format 1790000120 -format %Y-%m-%dT%H:%M:%SZ -gmt 1]]]]
        list $whole $paged [mb_kept] [lmap e [mb_events <Retracted>] { dict get $e -id }]
    } -result {{a5 a3 a2 a1} {a5 a3 a2 a1} {a5 a2 a1} {a4 a3}}

test microblog-a-post-over-the-stored-entry-cap-is-told-but-not-kept \
    {a contact's post whose entry is over 64 KiB is told <Post> but not kept in the store, and the feed's bound reads no payload back (R13-XEP-6)} \
    {*}$common -body {
        set store [$::_client store]
        set ::mb_reads {}
        trace add execution $store enter [list apply {{cmd op} {
            set m [lindex $cmd 1]
            if {$m in {pep_items_newest pep_items}} { lappend ::mb_reads $m }
        }}]
        set big [mb_wire [j item -id big1 { j #as-is [microblog::entry_node [dict create \
            title Big content [string repeat x 70000] published 2026-11-01T10:00:00Z \
            updated 2026-11-01T10:00:00Z atom_id tag:test,2026:big1]] }]]
        $::_client conn feed [j message -from alice@test.example.com {
            j event -ns $::PSE { j items -node $::MB { j #as-is $big; j #as-is [mb_item s1 Small] } }
        }]
        update
        trace remove execution $store enter [lindex [trace info execution $store] 0 1]
        list [lmap e [mb_events <Post>] { dict get [dict get $e -post] id }] [mb_kept] $::mb_reads
    } -result {{big1 s1} s1 {}}

test microblog-offline-posts-page-walked-with-after-last-meets-every-post-once \
    {offline, posts_page walked as the schema says, the next page with after = last until one comes back empty, answers every kept post once, newest first; before = first steps back (R13-XEP-7)} \
    {*}$common -body {
        mb_keep_alice {a1 a2 a3}
        $::_client conn fire_state disconnected
        set walk {}
        set page [lindex [mb_call posts_page -acc $acc -jid alice@test.example.com -max 2] 1]
        while {[llength [dict get $page posts]] && [llength $walk] < 10} {
            lappend walk [lmap p [dict get $page posts] { dict get $p id }]
            set page [lindex [mb_call posts_page -acc $acc -jid alice@test.example.com -max 2 \
                -after [dict get $page last]] 1]
        }
        set back [lindex [mb_call posts_page -acc $acc -jid alice@test.example.com -max 2 -before a1] 1]
        list $walk [lmap p [dict get $back posts] { dict get $p id }]
    } -result {{{a3 a2} a1} {a3 a2}}

test microblog-an-attachments-reaction-over-64-utf8-bytes-is-left-out \
    {a peer's reaction of 32 four-byte characters (128 bytes) is left out of attachments, as react would refuse it; one of 16 (64 bytes) is read (R13-XEP-13)} \
    {*}$common -body {
        mb_call attachments -acc $acc -jid alice@test.example.com -id p1
        mb_disco alice@test.example.com
        set long [string repeat 😀 32]
        set ok [string repeat 😀 16]
        set r [mb_answer result [list j pubsub -ns $::PS [list j items -node $::ANODE {
            j item -id bob@test.example.com -publisher bob@test.example.com/pc {
                j attachments -ns urn:xmpp:pubsub-attachments:1 {
                    j reactions { j reaction -body $long; j reaction -body $ok }
                }
            }
        }]]]
        expr {[dict get [lindex [lindex $r 1] 0] reactions] eq [list $ok]}
    } -result 1
