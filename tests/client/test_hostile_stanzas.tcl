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
set env_ [tacky_env -mock conn -account $acc -own-pep 1]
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
# Feed a stanza as text; 1 when it and what it left on the event loop took
# no longer than $max, else the milliseconds.
proc hs_quick {xml {max ""}} {
    if {$max eq ""} { set max $::HOLD_MS }
    set node [::tacky::core::xml::parse $xml]
    set t [clock milliseconds]
    $::_client conn feed $node
    update
    set ms [expr {[clock milliseconds] - $t}]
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

