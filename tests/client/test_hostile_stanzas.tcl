# One stanza never holds the client: what a contact, a stranger, a room or
# its members may send is read in time that grows with its size, not faster,
# and a large but honest stanza is still read whole.
#
# A case feeds a stanza of the size a server lets through and gives it
# $::HOLD_MS, many times what it takes and a small part of what it took
# before the bound it tests.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
# What the modules bound on their own is what these cases are of, so the size a
# message is read up to (message_max_kib, test_message_limit.tcl) is off.
set env_ [tacky_env -mock conn -account $acc -own-pep 1 -extra-setup {
    [$::_client cget -owner] setting set -key message_max_kib -value 0
}]
set ::HOLD_MS 1500

proc hs_msg {inner {body hi} {from alice@example.com/x} {type chat}} {
    return "<message xmlns='jabber:client' from='$from' to='$::acc' type='$type' id='m[incr ::hs_id]'>[expr {
        $body eq "-" ? "" : "<body>$body</body>"}]$inner</message>"
}
proc hs_rep {n s} { string repeat $s $n }
# SCRIPT's results for $var from 0 to $n - 1, joined.
proc hs_each {n var script} {
    upvar 1 $var v
    set out ""
    for {set v 0} {$v < $n} {incr v} { append out [uplevel 1 [list subst $script]] }
    return $out
}
# What the process has spent of the processor so far, in ms (in steps of 10):
# what a loaded machine takes from it by letting others run is not its own.
# (Not the commands run, `info cmdcount`: half of what is held here to its
# bounds is one command over a long text.) By the clock where the system does
# not say.
proc hs_cpu {} {
    if {[catch {open /proc/self/stat} f]} { return [clock milliseconds] }
    set v [split [lindex [split [read $f] )] end]]
    close $f
    expr {([lindex $v 12] + [lindex $v 13]) * 10}
}
# Feed a stanza as text; 1 when it and what it left on the event loop took
# no more than $max ms of the processor, else how many.
proc hs_quick {xml {max ""}} {
    if {$max eq ""} { set max $::HOLD_MS }
    set node [::tacky::core::xml::parse $xml]
    set t [hs_cpu]
    $::_client conn feed $node
    update
    set ms [expr {[hs_cpu] - $t}]
    expr {$ms <= $max ? 1 : $ms}
}
proc hs_rows {{chat alice@example.com}} { $::_client message messagestore rows $chat }
proc hs_up {} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
    update
}
# alice@example.com in the roster, subscribed both ways.
proc hs_contact {} {
    hs_up
    $::_client conn feed [::tacky::core::xml::parse "<iq xmlns='jabber:client' type='set' id='r1' from='$::acc' to='$::acc/res'><query xmlns='jabber:iq:roster'><item jid='alice@example.com' subscription='both'/></query></iq>"]
    update
}
proc hs_strangers_out {} { tacky setting set -key messages_from_strangers -value 0 }
proc hs_test {name desc body args} {
    uplevel 1 [list test $name $desc {*}$::env_ -body $body {*}$args]
}
proc hs_file {thumbs {name a.png}} {
    return "<file-sharing xmlns='urn:xmpp:sfs:0' id='$name'><file xmlns='urn:xmpp:file:metadata:0'><name>$name</name>$thumbs</file><sources><url-data xmlns='http://jabber.org/protocol/url-data' target='https://up.example.com/$name'/></sources></file-sharing>"
}
proc hs_bob {cid b64} { return "<data xmlns='urn:xmpp:bob' cid='$cid' type='image/png'>$b64</data>" }

# --- thumbnails a message carries -----------------------------------------

hs_test hostile-thumbs-of-one-cid \
    {many thumbnails naming one cid beside many <data/>s under it: read once, the file is there} {
        hs_up
        set cid sha1+[hs_rep 40 0]@bob.xmpp.org
        set q [hs_quick [hs_msg [hs_file [hs_rep 1000 "<thumbnail xmlns='urn:xmpp:thumbs:1' uri='cid:$cid'/>"]][hs_rep 1000 [hs_bob $cid AAAA]]]]
        list $q [llength [dict get [lindex [hs_rows] 0] attachments]]
    } -result {1 1}

hs_test hostile-thumbs-of-many-files \
    {many files whose thumbnails name one large <data/>: it is read once} {
        hs_up
        set cid sha1+[hs_rep 40 0]@bob.xmpp.org
        set files [hs_each 400 i {[hs_file "<thumbnail xmlns='urn:xmpp:thumbs:1' uri='cid:$cid'/>" $i.png]}]
        set q [hs_quick [hs_msg $files[hs_bob $cid [hs_rep 12000 AAAA]]]]
        list $q [llength [dict get [lindex [hs_rows] 0] attachments]]
    } -result {1 400}

hs_test honest-album-with-thumbnails \
    {thirty pictures, each with a thumbnail of its own in the message: every one is shown} {
        hs_up
        set files ""
        set datas ""
        for {set i 0} {$i < 30} {incr i} {
            set bytes "\x89PNG\r\n\x1a\n[hs_rep 100 [format %c%c $i 7]]"
            set cid [::tacky::bob::cid $bytes]
            append files [hs_file "<thumbnail xmlns='urn:xmpp:thumbs:1' uri='cid:$cid' media-type='image/png' width='10' height='20'/>" $i.png]
            append datas [hs_bob $cid [binary encode base64 $bytes]]
        }
        set q [hs_quick [hs_msg $files$datas]]
        set thumbs [lmap a [dict get [lindex [hs_rows] 0] attachments] { dict get $a thumb }]
        list $q [llength $thumbs] [llength [lsort -unique $thumbs]] [lsearch -exact $thumbs ""]
    } -result {1 30 30 -1}


# --- pubsub events ----------------------------------------------------------

proc hs_event {inner {beside ""} {from alice@example.com}} {
    return "<message xmlns='jabber:client' from='$from' to='$::acc' type='headline'><event xmlns='http://jabber.org/protocol/pubsub#event'>$inner</event>$beside</message>"
}

hs_test hostile-event-of-many-items-elements \
    {a contact's event of many <items/> beside many elements: the last ones are read} {
        hs_contact
        set nick http://jabber.org/protocol/nick
        set q [hs_quick [hs_event [hs_rep 1500 "<items node='urn:xmpp:avatar:metadata'/>"]<items\ node='$nick'><item\ id='1'><nick\ xmlns='$nick'>Alice</nick></item></items> [hs_rep 30000 <a/>]]]
        list $q [$::_client nick get -jid alice@example.com]
    } -result {1 Alice}

hs_test hostile-event-of-a-stranger \
    {the same on a node anyone may publish, from a stranger's bare JID, strangers shut out} {
        hs_up
        hs_strangers_out
        hs_quick [hs_event [hs_rep 3000 "<items node='urn:xmpp:stickers:0'/>"] [hs_rep 30000 <a/>] evil.example]
    } -result 1

hs_test hostile-event-reads-the-last-children \
    {of many <items/> in one event the last sixteen are handed on, in their order} {
        hs_contact
        set ::hs_seen {}
        $::_client pubsub handler urn:example:node -contacts {apply {{stanza} {
            lappend ::hs_seen [xsearch $stanza event items item -get @id]
        }}}
        set q [hs_quick [hs_event [hs_each 1300 i {<items node='urn:example:node'><item id='$i'/></items>}]]]
        list $q [llength $::hs_seen] [lindex $::hs_seen 0] [lindex $::hs_seen end]
    } -result {1 16 1284 1299}

hs_test honest-event-of-our-own-account \
    {our own account's event may carry as many <items/> as it likes: every bookmark is taken} {
        hs_up
        set q [hs_quick [hs_event [hs_each 40 i {<items node='urn:xmpp:bookmarks:1'><item id='r$i@muc.example.com'><conference xmlns='urn:xmpp:bookmarks:1' name='n$i'/></item></items>}] "" $::acc]]
        list $q [llength [$::_client bookmarks Rows]]
    } -result {1 40}

# --- numbers ----------------------------------------------------------------

hs_test hostile-status-code \
    {a room status whose code is a very long number is no status, from a stranger's service or a room} {
        hs_up
        hs_strangers_out
        set x "<x xmlns='http://jabber.org/protocol/muc#user'><status code='[hs_rep 125000 7]'/><status code='110'/></x>"
        list [hs_quick [hs_msg $x - evil.example normal]] \
            [$::_client muc ParseStatusCodes [::tacky::core::xml::parse $x]]
    } -result {1 110}

# --- the log ----------------------------------------------------------------

hs_test hostile-stanza-in-the-log \
    {an event from a stranger's full JID with many elements: dropped, logged once and cut} {
        hs_up
        hs_strangers_out
        set ::hs_log {}
        jlog configure -logproc {apply {{rec} { lappend ::hs_log $rec }}}
        set q [hs_quick [hs_event "<items node='urn:xmpp:avatar:metadata'/>" [hs_rep 58000 <a/>] evil@example.net/x] 700]
        set recs [lmap r $::hs_log { if {![dict exists $r -stanza]} continue; dict get $r -stanza }]
        set last [lindex [dict get [lindex $recs 0] children] end]
        list $q [llength $recs] [dict get $last tag] [expr {[dict get $last attrs elements] > 50000}]
    } -result {1 1 cut 1}

hs_test hostile-omemo-element-in-the-log \
    {a malformed <encrypted/> of many elements: a placeholder, and the log line is cut} {
        hs_contact
        set q [hs_quick [hs_msg "<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='x'>[hs_rep 45000 <a/>]</header></encrypted>"] 700]
        list $q [llength [hs_rows]]
    } -result {1 1}

test log-cut-node {the first elements and texts stay; what is past the bounds is counted, no part of a text kept} -body {
    set n [::tacky::core::xml::parse "<a xmlns='urn:x' x='12345'><b>12345</b><c><d/><e/><f/></c><g/></a>"]
    list [expr {[log_cut_node $n] eq $n}] \
        [::tacky::core::xml::write [log_cut_node $n 4 8]]
} -result {1 {<a xmlns='urn:x' x='12345'><b>[5 characters cut]</b><c><d/><cut elements='2'/></c><cut elements='1'/></a>}}

# A very long number wherever a stanza from a contact has one: each message
# is shown as though the number were not there.
set ::LONG [string repeat 7 150000]
foreach {name inner result} [list \
    fallback    "<reply xmlns='urn:xmpp:reply:0' to='bob@example.com' id='q'/><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reply:0'><body start='0' end='$::LONG'/></fallback>" {{hi there} {} {}} \
    mention     "<reference xmlns='urn:xmpp:reference:0' type='mention' begin='0' end='$::LONG' uri='xmpp:bob@example.com'/>" {{hi there} {} {}} \
    markup      "<markup xmlns='urn:xmpp:markup:0'><span start='0' end='$::LONG'><strong/></span></markup>" {{hi there} {} {}} \
    link        "<spans xmlns='https://ns.another.im/spans/0'><link start='0' end='$::LONG' href='https://a.example/'/></spans>" {{hi there} {} {}} \
    file-length "<file-sharing xmlns='urn:xmpp:sfs:0' id='f'><file xmlns='urn:xmpp:file:metadata:0'><name>x.ogg</name><size>5</size><length>$::LONG</length><width>$::LONG</width></file><sources><url-data xmlns='http://jabber.org/protocol/url-data' target='https://up.example.com/x.ogg'/></sources></file-sharing>" {{hi there} {{0 0}} {}} \
    place       "<geoloc xmlns='http://jabber.org/protocol/geoloc'><lat>$::LONG</lat><lon>1</lon></geoloc>" {{hi there} {} {}} \
    accuracy    "<geoloc xmlns='http://jabber.org/protocol/geoloc'><lat>1</lat><lon>1</lon><accuracy>$::LONG</accuracy></geoloc>" {{hi there} {} {}} \
    timer       "<ephemeral xmlns='urn:xmpp:ephemeral:0' timer='$::LONG'/>" {{hi there} {} {}} \
] {
    hs_test hostile-number-$name "a very long number as a message's $name" [string map [list INNER [list $inner]] {
        hs_contact
        set q [hs_quick [hs_msg INNER "hi there"] 600]
        set row [lindex [hs_rows] 0]
        list $q [dict get $row body] \
            [lmap a [dict get $row attachments] { list [dict get $a duration] [dict get $a width] }] \
            [concat [dict get $row mentions] [dict get $row spans]]
    }] -result [list 1 {*}$result]
}

hs_test hostile-number-geo-uri {and as a geo: URI of the text} {
    hs_contact
    list [hs_quick [hs_msg "" "geo:$::LONG,1"] 600] [dict get [lindex [hs_rows] 0] location]
} -result {1 {}}

hs_test hostile-number-devices {and as a device id, of a message and of a list} {
    hs_contact
    list [hs_quick [hs_msg "<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='$::LONG'/></encrypted>"] 600] \
        [hs_quick [hs_event "<items node='eu.siacs.conversations.axolotl.devicelist'><item id='current'><list xmlns='eu.siacs.conversations.axolotl'><device id='$::LONG'/></list></item></items>"] 600]
} -result {1 1}

hs_test hostile-number-file-offer {and as the size of a file a stranger offers: refused} {
    hs_up
    hs_strangers_out
    hs_quick "<iq xmlns='jabber:client' type='set' id='j1' from='evil@example.net/x' to='$::acc/res'><jingle xmlns='urn:xmpp:jingle:1' action='session-initiate' sid='s1'><content creator='initiator' name='f'><description xmlns='urn:xmpp:jingle:apps:file-transfer:5'><file><name>x</name><size>$::LONG</size></file></description><transport xmlns='urn:xmpp:jingle:transports:s5b:1' sid='z'/></content></jingle></iq>" 600
} -result 1

test hostile-number-call-offer {and in a call's offer: no offer} -body {
    set t [clock milliseconds]
    set c [catch {::jinglesdp::to_sdp [::tacky::core::xml::parse "<jingle xmlns='urn:xmpp:jingle:1'><content name='a'><description xmlns='urn:xmpp:jingle:apps:rtp:1' media='audio'><payload-type id='$::LONG' name='x'/></description><transport xmlns='urn:xmpp:jingle:transports:ice-udp:1' ufrag='a' pwd='b'/></content></jingle>"]}]
    list $c [expr {[clock milliseconds] - $t < 300}]
} -result {1 1}

test hostile-number-matrix-json {a Matrix event's JSON with a very long number is no event's; ordinary numbers are read} -body {
    package require tacky::xmpp::matrix
    list [catch {::tacky::xmpp::matrix::jparse "{\"ts\":$::LONG}"}] \
        [::tacky::xmpp::matrix::jparse {{"a":1766570000123,"b":-1.5e3}}]
} -result {1 {o {a {n 1766570000123} b {n -1.5e3}}}}
test hostile-oob-files-are-bounded {a message naming very many files by XEP-0066 has 64 of them} -body {
    set m [j message { for {set i 0} {$i < 100} {incr i} { j x -ns jabber:x:oob { j url -body https://e.example/$i.png } } }]
    list [llength [ExtractAttachments $m ""]] [dict get [lindex [ExtractAttachments $m ""] 63] url]
} -result {64 https://e.example/63.png}

