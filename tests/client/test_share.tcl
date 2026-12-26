# ::tacky::xmpp::share::* (tacky/xmpp/files/share.tcl): the files a message shares,
# read and written with no client; what is read is a stranger's.
package require tcltest
namespace import ::tcltest::*
package require tacky::core
package require tacky::xmpp

proc msg {xml} { tacky::core::xml::parse "<message xmlns='jabber:client'>$xml</message>" }
proc files {xml args} { ::tacky::xmpp::share::read [msg $xml] {*}$args }
proc sfs {meta {sources {<url-data xmlns='http://jabber.org/protocol/url-data' target='https://h.example/a'/>}} {attrs {}}} {
    return "<file-sharing xmlns='urn:xmpp:sfs:0' $attrs><file xmlns='urn:xmpp:file:metadata:0'>$meta</file><sources>$sources</sources></file-sharing>"
}
proc xml {nodes} { join [lmap n $nodes { tacky::core::xml::write $n }] "" }

test share-read-sfs {XEP-0447 with all XEP-0446 says} -body {
    lsort -stride 2 [lindex [files [sfs {<media-type>image/png</media-type><name> a b.png </name><desc>A cat</desc><size>12345</size>
        <width>640</width><height>480</height><length>1500</length><date>2026-01-01T00:00:00Z</date>
        <hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>QUJD</hash><hash xmlns='urn:xmpp:hashes:2' algo='SHA-256'>WFla</hash>
        <animation xmlns='https://ns.another.im/animation/0'/>} \
        {<url-data xmlns='http://jabber.org/protocol/url-data' target='https://h.example/a?b=c'/>} "disposition='inline' id='f1'"]] 0]
} -result {animation 1 desc {A cat} disposition inline duration 1500 hashes {{sha-256 QUJD}} height 480 id f1 mime image/png name {a b.png} size 12345 url https://h.example/a?b=c width 640}

test share-read-absent {what is not said is no key; the older <dimensions/> count, not beside a <width/>} -body {
    list [files [sfs {}]] [files [sfs {<dimensions>32x16</dimensions>}]] \
        [files [sfs {<dimensions>32x16</dimensions><width>5</width>}]] [files {<body>hello</body>}]
} -result {{{url https://h.example/a}} {{url https://h.example/a width 32 height 16}} {{url https://h.example/a width 5 height 16}} {}}

test share-read-order {a file said three times over is one: XEP-0447, else XEP-0385, else XEP-0066; several of a kind are several} -body {
    set sims {<reference xmlns='urn:xmpp:reference:0' type='data'><media-sharing xmlns='urn:xmpp:sims:1'>
        <file xmlns='urn:xmpp:jingle:apps:file-transfer:5'><media-type>audio/ogg</media-type><size>7</size></file>
        <sources><reference xmlns='urn:xmpp:reference:0' type='data' uri='https://h.example/s'/></sources></media-sharing></reference>}
    set oob {<x xmlns='jabber:x:oob'><url>https://h.example/o</url></x><x xmlns='jabber:x:oob'><url> http://h.example/p </url></x>}
    list [files $oob$sims[sfs {}][sfs {<name>x</name>}]] [files $oob$sims] [files $oob]
} -result {{{url https://h.example/a} {url https://h.example/a name x}} {{url https://h.example/s mime audio/ogg size 7}} {{url https://h.example/o} {url http://h.example/p}}}

test share-read-meeting {the address of a XEP-0483 meeting is no file} -body {
    files {<x xmlns='jabber:x:oob'><url>https://meet.example/r</url></x>
        <invite xmlns='urn:xmpp:call-invites:0'><external uri='https://meet.example/r'/></invite>}
} -result {}

test share-read-schemes {an address that is none, or of a scheme not asked for, is passed over; XEP-0454's count when asked for, alone in the body too} -body {
    set u {<url-data xmlns='http://jabber.org/protocol/url-data' target='%s'/>}
    set out {}
    foreach t {file:///etc/passwd javascript:alert(1) https:// https:///x {https://h.example/a b} mxc://m.example/x aesgcm://h.example/a#00 HTTPS://H.example/a} {
        lappend out [dict getdef [lindex [files [sfs {} [format $u $t]]] 0] url -]
    }
    list $out [files [sfs {} "[format $u file:///x][format $u https://h.example/2]"]] \
        [files {<body> aesgcm://h.example/a#00 </body>}] \
        [files {<body> aesgcm://h.example/a#00 </body>} -schemes {https aesgcm}] \
        [files {<body>see aesgcm://h.example/a#00</body>} -schemes {https aesgcm}]
} -result {{- - - - - - - HTTPS://H.example/a} {{url https://h.example/2}} {} {{url aesgcm://h.example/a#00}} {}}

test share-read-encrypted {a XEP-0448 share with no other source is told as such, without its key} -body {
    files [sfs {<name>a</name>} {<encrypted xmlns='urn:xmpp:esfs:0' cipher='x'><key>AAAA</key></encrypted>}]
} -result {{encrypted 1 name a}}

test share-read-sticker {a <sticker/> beside the share is the first file's; a jid that is none is left out} -body {
    list [files "[sfs {<desc>cat</desc>}]<sticker xmlns='urn:xmpp:stickers:0' pack='P' jid='pubsub.example' node='n'/>"] \
        [files "[sfs {}]<sticker xmlns='urn:xmpp:stickers:0' jid='a@@b'/>"] \
        [files {<sticker xmlns='urn:xmpp:stickers:0' pack='P'/>}]
} -result {{{url https://h.example/a desc cat sticker {pack P jid pubsub.example node n}}} {{url https://h.example/a sticker {}}} {}}

test share-read-numbers {a number that is negative, no number, over 64 bits or without end is not said, and costs nothing to refuse} -body {
    set endless [string repeat 9 200000]
    set out {}
    set start [clock milliseconds]
    foreach v [list -1 1e3 0x10 abc 99999999999999999999 $endless " 12 " 007] {
        lappend out [dict remove [lindex [files [sfs "<size>$v</size><width>$v</width><length>$v</length><dimensions>${v}x$v</dimensions>"]] 0] url]
    }
    list $out [expr {[clock milliseconds] - $start < 2000}] [files [sfs {<size>0</size><width>0</width><width>5</width>}]]
} -result {{{} {} {} {} {} {} {size 12 width 12 duration 12} {width 7 height 7 size 7 duration 7}} 1 {{url https://h.example/a size 0}}}

test share-read-bounds {files, sources, hashes and texts without end are cut, a wrong type and a hash that is none left out} -body {
    set many [files [string repeat [sfs {}] 500]]
    set deep [files [sfs {} "[string repeat {<url-data xmlns='http://jabber.org/protocol/url-data' target='ftp://x'/>} 50]<url-data xmlns='http://jabber.org/protocol/url-data' target='https://h.example/late'/>"]]
    set h ""
    for {set i 0} {$i < 100} {incr i} { append h "<hash xmlns='urn:xmpp:hashes:2' algo='a$i'>QUJD</hash>" }
    set f [lindex [files [sfs "<name>[string repeat n 10000]</name><desc>[string repeat d 10000]</desc><media-type>text/html; x=y</media-type>$h"]] 0]
    list [llength $many] $deep [string length [dict get $f name]] [string length [dict get $f desc]] \
        [dict exists $f mime] [llength [dict get $f hashes]] \
        [files [sfs {<hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>not base64!</hash>}]] \
        [files [sfs {} "<url-data xmlns='http://jabber.org/protocol/url-data' target='https://h.example/[string repeat x 9000]'/>"]]
} -result {64 {} 4096 4096 0 16 {{url https://h.example/a}} {}}

test share-read-malformed {elements with nothing in them, and of another namespace, are no shares and no error} -body {
    list [files {<file-sharing xmlns='urn:xmpp:sfs:0'/>}] [files {<file-sharing xmlns='x'><sources/></file-sharing>}] \
        [files {<x xmlns='jabber:x:oob'/>}] [files {<reference xmlns='urn:xmpp:reference:0'><media-sharing xmlns='urn:xmpp:sims:1'/></reference>}] \
        [files {<file-sharing xmlns='urn:xmpp:sfs:0'><sources><url-data xmlns='http://jabber.org/protocol/url-data' target='https://h.example/a'/></sources></file-sharing>}]
} -result {{} {} {} {} {{url https://h.example/a}}}

test share-write {the elements for a file: XEP-0066, XEP-0447 and the fallback over the body} -body {
    xml [::tacky::xmpp::share::nodes {url https://h.example/a name a.ogg mime audio/ogg size 5 duration 900 hashes {{sha-256 QUJD}}} -id i1]
} -result [string cat {<x xmlns='jabber:x:oob'><url>https://h.example/a</url></x>} \
    {<file-sharing xmlns='urn:xmpp:sfs:0' disposition='attachment' id='i1'><file xmlns='urn:xmpp:file:metadata:0'>} \
    {<media-type>audio/ogg</media-type><name>a.ogg</name><size>5</size><length>900</length><hash xmlns='urn:xmpp:hashes:2' algo='sha-256'>QUJD</hash></file>} \
    {<sources><url-data xmlns='http://jabber.org/protocol/url-data' target='https://h.example/a'/></sources></file-sharing>} \
    {<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:sfs:0'><body/></fallback>}]

test share-write-read {what is written is read back the same, a sticker too, whichever parts are left out} -body {
    set out {}
    set f {url https://h.example/a name {a & b.png} mime image/png size 0 width 3 height 4 desc <cat> disposition inline animation 1}
    foreach {opts more} {
        {} {} {-oob 0} {} {-fallback none} {} {-id i} {id i} {-sticker {pack P jid a.example node N}} {sticker {pack P jid a.example node N}} {-sticker {}} {sticker {}}
    } {
        set got [lindex [::tacky::xmpp::share::read [j message { foreach n [::tacky::xmpp::share::nodes $f {*}$opts] { j #as-is $n } }]] 0]
        lappend out [expr {[lsort -stride 2 $got] eq [lsort -stride 2 [dict merge $f $more]]}]
    }
    return $out
} -result {1 1 1 1 1 1}

test share-write-forms {no sources yet (XEP-0447 4.2) wants no url; a range of the body; a sticker's shape, both features falling back} -body {
    list [xml [::tacky::xmpp::share::nodes {name a} -id i -sources 0 -fallback none]] \
        [xml [lrange [::tacky::xmpp::share::nodes {url https://h.example/a} -fallback {3 9}] end end]] \
        [lmap n [::tacky::xmpp::share::nodes {url https://h.example/a width 3 height 4 desc :-)} -sticker {}] { dict get $n tag }] \
        [string match *<dimensions>3x4</dimensions>* [xml [::tacky::xmpp::share::nodes {url https://h.example/a width 3 height 4} -sticker {}]]] \
        [catch {::tacky::xmpp::share::nodes {name a}}] [catch {::tacky::xmpp::share::nodes {url x} -fallback {a b}}] \
        [catch {::tacky::xmpp::share::nodes {url x} -nope 1}]
} -result [list {<file-sharing xmlns='urn:xmpp:sfs:0' disposition='attachment' id='i'><file xmlns='urn:xmpp:file:metadata:0'><name>a</name></file></file-sharing>} \
    {<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:sfs:0'><body end='9' start='3'/></fallback>} \
    {x sticker file-sharing fallback fallback} 1 1 1 1]

