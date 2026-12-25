# Tests for tacky_avatar against XEP-0084 on the wire: the stanzas our own
# publish writes (nodes, item ids, base64, <info/> attributes, the image/png
# every avatar offers), and which of several <info/>s a reader fetches, from
# the data node or over HTTPS.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require sha1

set av_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup {
    c configure -jid user@test.example.com/res
    # PEP nicks and avatars are taken from contacts only (pubsub.tcl -contacts).
    foreach who {alice bob carol mallory} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
    set ::av_updates {}
    tacky listen avatar <Update> {apply {{ev} {
        lappend ::av_updates [list [dict get $ev -jid] [dict get $ev -hash]]
    }}}
}]

set av_png "\x89PNG\r\n\x1a\n[string repeat \xff\x00 40]"
set av_jpg "\xff\xd8\xff\xe0jpeg[string repeat \x01 60]"
set av_hpng [::sha1::sha1 -hex $av_png]
set av_hjpg [::sha1::sha1 -hex $av_jpg]

proc av_last {} { lindex [c.conn get_written] end }

proc av_ok {} {
    c.conn feed [j iq -type result -id [xsearch [av_last] -get @id]]
    update idletasks
}

proc av_metadata {from infos} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:avatar:metadata {
                j item -id [lindex [lindex $infos 0] 1] {
                    j metadata -ns urn:xmpp:avatar:metadata {
                        foreach i $infos { j info {*}$i }
                    }
                }
            }
        }
    }
}

# -- our own publish ---------------------------------------------------------------

test avatar-publish-png-wire-shape \
    {a PNG publish writes the data item (id = SHA-1, one unbroken base64 line) and then the metadata item (id = SHA-1) with one info naming it} \
    {*}$av_common -body {
        c.conn clear
        c avatar publish -acc user@test.example.com -data $::av_png -width 96 -height 64
        set data [av_last]
        av_ok
        set meta [av_last]
        av_ok
        set b64 [xsearch $data pubsub publish item data -get body]
        set info [lindex [xsearch $meta pubsub publish item metadata info] 0]
        list [xsearch $data pubsub publish -get @node] \
            [expr {[xsearch $data pubsub publish item -get @id] eq $::av_hpng}] \
            [xsearch $data pubsub publish item data -get ns] \
            [expr {[string first \n $b64] < 0 && [binary decode base64 $b64] eq $::av_png}] \
            [xsearch $meta pubsub publish -get @node] \
            [expr {[xsearch $meta pubsub publish item -get @id] eq $::av_hpng}] \
            [xsearch $meta pubsub publish item metadata -get ns] \
            [expr {[dict get $info attrs id] eq $::av_hpng}] \
            [dict get $info attrs bytes] [dict get $info attrs type] \
            [dict get $info attrs width] [dict get $info attrs height] \
            [dict exists $info attrs url]
    } -result [list urn:xmpp:avatar:data 1 urn:xmpp:avatar:data 1 \
        urn:xmpp:avatar:metadata 1 urn:xmpp:avatar:metadata 1 \
        [string length $av_png] image/png 96 64 0]

test avatar-publish-without-a-png-is-refused \
    {-data that is not image/png, with no -png beside it, writes nothing and answers -onerror (XEP-0084 has every avatar offer an image/png)} \
    {*}$av_common -body {
        c.conn clear
        set ::err ""
        c avatar publish -acc user@test.example.com -data $::av_jpg -type image/jpeg \
            -onerror {apply {{m} { set ::err $m }}}
        list [llength [c.conn get_written]] [string match *image/png* $::err]
    } -result {0 1}

test avatar-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a publish refused before the wire (no image/png) is an error <MethodError> naming the method and the account, never silence} \
    {*}$av_common -body {
        c.conn clear
        set ::got NONE
        set me [method_errors {
            c avatar publish -acc user@test.example.com -data $::av_jpg -type image/jpeg \
                -command {apply {{r} { set ::got $r }}}
        }]
        set e [lindex $me 0]
        list $::got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] \
            [string match *image/png* [dict get $e -message]]
    } -result {NONE 1 avatar publish user@test.example.com 1}

test avatar-publish-jpeg-carries-its-png \
    {a JPEG publish with -png writes the JPEG's data item first and the PNG's last (a node keeping one item keeps the PNG), then metadata named by the PNG's hash with both infos, the PNG first; the PNG is what we cache} \
    {*}$av_common -body {
        c.conn clear
        c avatar publish -acc user@test.example.com -data $::av_jpg -type image/jpeg \
            -width 64 -height 64 -png $::av_png
        set d1 [av_last]; av_ok
        set d2 [av_last]; av_ok
        set kept [av_last]; av_ok
        set meta [av_last]; av_ok
        list [expr {[xsearch $d1 pubsub publish item -get @id] eq $::av_hjpg}] \
            [expr {[xsearch $d2 pubsub publish item -get @id] eq $::av_hpng}] \
            [xsearch $kept pubsub configure -get @node] \
            [expr {[xsearch $meta pubsub publish item -get @id] eq $::av_hpng}] \
            [xsearch $meta pubsub publish item metadata info -gather @type] \
            [expr {[xsearch $meta pubsub publish item metadata info -gather @id] eq [list $::av_hpng $::av_hjpg]}] \
            [expr {[c avatar data -hash $::av_hpng] eq $::av_png}] \
            [expr {$::av_updates eq [list [list user@test.example.com $::av_hpng]]}]
    } -result {1 1 urn:xmpp:avatar:data 1 {image/png image/jpeg} 1 1 1}

# The publish-options of a publish iq, as {var value ...} without FORM_TYPE.
proc av_options {iq} {
    set out {}
    foreach f [xsearch $iq pubsub publish-options x field] {
        set var [dict get $f attrs var]
        if {$var eq "FORM_TYPE"} continue
        lappend out $var [xsearch $f value -get body]
    }
    return $out
}

test avatar-publish-of-two-renditions-asks-the-data-node-to-keep-both \
    {a JPEG publish with its PNG asks pubsub#max_items 2 on both data items, beside the access model, and the metadata nothing of max_items; a PNG alone asks no max_items (ejabberd's PEP nodes keep one item, and the second evicted the PNG)} \
    {*}$av_common -body {
        c vcard set_visibility -level contacts
        c.conn clear
        c avatar publish -acc user@test.example.com -data $::av_jpg -type image/jpeg -png $::av_png
        set d1 [av_last]; av_ok
        set d2 [av_last]; av_ok
        av_ok
        set meta [av_last]; av_ok
        # The card read and written with the picture: the next one waits.
        av_ok; av_ok
        c.conn clear
        c avatar publish -acc user@test.example.com -data $::av_png
        set p1 [av_last]
        list [av_options $d1] [av_options $d2] [av_options $meta] [av_options $p1]
    } -result {{pubsub#access_model presence pubsub#max_items 2} {pubsub#access_model presence pubsub#max_items 2} {pubsub#access_model presence} {pubsub#access_model presence}}

test avatar-publish-reconfigures-a-data-node-that-keeps-one-item \
    {a data node refusing max_items 2 with precondition-not-met is configured to keep 2 and the item published again with the options} \
    {*}$av_common -body {
        c.conn clear
        c avatar publish -acc user@test.example.com -data $::av_jpg -type image/jpeg -png $::av_png
        set d1 [av_last]
        c.conn feed [j iq -type error -id [xsearch $d1 -get @id] {
            j error -type modify {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
            }
        }]
        update idletasks
        set get [av_last]
        c.conn feed [j iq -type result -id [xsearch $get -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                j configure -node urn:xmpp:avatar:data {
                    j x -ns jabber:x:data -type form {
                        j field -var FORM_TYPE -type hidden {
                            j value -body http://jabber.org/protocol/pubsub#node_config
                        }
                        j field -var pubsub#max_items { j value -body 1 }
                    }
                }
            }
        }]
        update idletasks
        set set [av_last]
        av_ok
        set again [av_last]
        set kept {}
        foreach f [xsearch $set pubsub configure x field] {
            if {[dict get $f attrs var] eq "pubsub#max_items"} { set kept [xsearch $f value -get body] }
        }
        list [xsearch $set -get @type] $kept \
            [expr {[xsearch $again pubsub publish item -get @id] eq $::av_hjpg}] [av_options $again]
    } -result {set 2 1 {pubsub#max_items 2}}

# The data node's configuration as the server answers it, max_items $n.
proc av_config {n} {
    set req [av_last]
    c.conn feed [j iq -type result -id [xsearch $req -get @id] {
        j pubsub -ns http://jabber.org/protocol/pubsub#owner {
            j configure -node urn:xmpp:avatar:data {
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden {
                        j value -body http://jabber.org/protocol/pubsub#node_config
                    }
                    j field -var pubsub#max_items { j value -body $n }
                }
            }
        }
    }]
    update idletasks
}

test avatar-publish-names-the-png-alone-when-the-data-node-keeps-one \
    {a data node that took our max_items and still keeps one item (ejabberd's force_node_config) has the metadata name the PNG alone, and the next publish of the session sends the PNG alone; a node keeping both keeps both infos} \
    {*}$av_common -body {
        c.conn clear
        c avatar publish -acc user@test.example.com -data $::av_jpg -type image/jpeg -png $::av_png
        av_ok; av_ok
        set ask [av_last]
        av_config 1
        set meta [av_last]; av_ok
        # The card read and written with the picture: the next one waits.
        av_ok; av_ok
        c.conn clear
        c avatar publish -acc user@test.example.com -data $::av_jpg -type image/jpeg -png $::av_png
        set only [av_last]; av_ok
        set meta2 [av_last]; av_ok
        set n 0
        foreach w [c.conn get_written] {
            if {[xsearch $w pubsub publish -get @node] eq "urn:xmpp:avatar:data"} { incr n }
        }
        list [xsearch $ask pubsub configure -get @node] \
            [xsearch $meta pubsub publish item metadata info -gather @type] \
            [expr {[xsearch $only pubsub publish item -get @id] eq $::av_hpng}] [av_options $only] \
            [xsearch $meta2 pubsub publish -get @node] \
            [xsearch $meta2 pubsub publish item metadata info -gather @type] $n
    } -result {urn:xmpp:avatar:data image/png 1 {} urn:xmpp:avatar:metadata image/png 1}

test avatar-publish-keeps-both-infos-when-the-data-node-keeps-both \
    {a data node whose configuration keeps two items after a two-rendition publish leaves both infos in the metadata} \
    {*}$av_common -body {
        c.conn clear
        c avatar publish -acc user@test.example.com -data $::av_jpg -type image/jpeg -png $::av_png
        av_ok; av_ok
        av_config 2
        set meta [av_last]; av_ok
        xsearch $meta pubsub publish item metadata info -gather @type
    } -result {image/png image/jpeg}

# The stream's refusal of a stanza over the server's limit (XEP-0478), as
# the session raises it, in place of the mock conn's write for anything
# longer written than $max bytes.
proc av_limit {max} {
    rename ::c.conn ::c.conn__real
    proc ::c.conn {m args} [format {
        if {$m eq "write" && [string length [::tacky::core::xml::write [lindex $args 0]]] > %d} {
            return -code error -errorcode {TACKY tacky::core 1 ARG} "send: over the %d this stream's server accepts in one element"
        }
        tailcall ::c.conn__real $m {*}$args
    } $max $max]
}
proc av_unlimit {} {
    if {[info commands ::c.conn__real] eq ""} return
    rename ::c.conn {}
    rename ::c.conn__real ::c.conn
}

test avatar-publish-over-the-stream-limit-answers-onerror \
    {a PNG over the stream's limit, published after its JPEG was confirmed, is never written and answers -onerror with the refusal, once; nothing is cached} \
    {*}$av_common -body {
        av_limit 2048
        c.conn clear
        set ::errs {}
        set big "\x89PNG\r\n\x1a\n[string repeat \x02 3000]"
        c avatar publish -acc user@test.example.com -data $::av_jpg -type image/jpeg -png $big \
            -onerror {apply {{m} { lappend ::errs $m }}}
        set d1 [av_last]
        av_ok
        set n [llength [c.conn get_written]]
        set ::av_idle 0
        after 100 {set ::av_idle 1}
        vwait ::av_idle
        av_unlimit
        list [expr {[xsearch $d1 pubsub publish item -get @id] eq $::av_hjpg}] $n \
            [llength $::errs] [string match "*over the 2048 this stream's server accepts*" [lindex $::errs 0]] \
            $::av_updates
    } -result {1 1 1 1 {}}

test avatar-disable-publishes-empty-metadata \
    {disable publishes a <metadata/> with no info to the metadata node} \
    {*}$av_common -body {
        c.conn clear
        c avatar disable
        set iq [av_last]
        list [xsearch $iq pubsub publish -get @node] \
            [llength [xsearch $iq pubsub publish item metadata]] \
            [llength [xsearch $iq pubsub publish item metadata info]]
    } -result {urn:xmpp:avatar:metadata 1 0}

# -- reading several infos -------------------------------------------------------

test avatar-reader-prefers-the-png-info \
    {of a JPEG info listed before a PNG one, the PNG is recorded and fetched} \
    {*}$av_common -body {
        c avatar visible -jid alice@example.com
        c.conn clear
        c.conn feed [av_metadata alice@example.com [list \
            [list -id $::av_hjpg -type image/jpeg -bytes [string length $::av_jpg]] \
            [list -id $::av_hpng -type image/png -bytes [string length $::av_png]]]]
        set req [av_last]
        c.conn feed [j iq -type result -from alice@example.com -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data {
                    j item -id $::av_hpng {
                        j data -ns urn:xmpp:avatar:data -body [binary encode base64 $::av_png]
                    }
                }
            }
        }]
        list [expr {[dict get [c avatar metadata -jid alice@example.com] hash] eq $::av_hpng}] \
            [dict get [c avatar metadata -jid alice@example.com] type] \
            [expr {[c avatar data -hash $::av_hpng] eq $::av_png}]
    } -result {1 image/png 1}

test avatar-metadata-reply-is-the-schemas {the metadata reply's keys are the ones AvatarMeta names, the hash among them} \
    {*}$av_common -body {
        c avatar visible -jid alice@example.com
        c.conn clear
        c.conn feed [av_metadata alice@example.com [list \
            [list -id $::av_hpng -type image/png -bytes [string length $::av_png]]]]
        set req [av_last]
        c.conn feed [j iq -type result -from alice@example.com -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data {
                    j item -id $::av_hpng {
                        j data -ns urn:xmpp:avatar:data -body [binary encode base64 $::av_png]
                    }
                }
            }
        }]
        set f [open [file join [file dirname [file normalize [info script]]] \
                         .. .. schema tacky.schema.json]]
        fconfigure $f -encoding utf-8
        set schema [::tacky::core::json::parse [read $f]]
        close $f
        list [lsort [dict keys [c avatar metadata -jid alice@example.com]]] \
            [lsort [dict keys [dict get $schema types AvatarMeta fields]]]
    } -result {{bytes hash height type width} {bytes hash height type width}}

test avatar-reader-asks-by-id-when-the-newest-item-is-another-rendition \
    {when the data node's newest item is not the announced image, the item under its id is asked for} \
    {*}$av_common -body {
        c avatar visible -jid alice@example.com
        c.conn clear
        c.conn feed [av_metadata alice@example.com [list \
            [list -id $::av_hpng -type image/png -bytes [string length $::av_png]]]]
        set req [av_last]
        c.conn feed [j iq -type result -from alice@example.com -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data {
                    j item -id $::av_hjpg {
                        j data -ns urn:xmpp:avatar:data -body [binary encode base64 $::av_jpg]
                    }
                }
            }
        }]
        set again [av_last]
        c.conn feed [j iq -type result -from alice@example.com -id [xsearch $again -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data {
                    j item -id $::av_hpng {
                        j data -ns urn:xmpp:avatar:data -body [binary encode base64 $::av_png]
                    }
                }
            }
        }]
        list [expr {[xsearch $again pubsub items item -get @id] eq $::av_hpng}] \
            [expr {[c avatar data -hash $::av_hpng] eq $::av_png}] \
            [c avatar data -hash $::av_hjpg]
    } -result {1 1 {}}

# A data-node answer from $from to $req holding item $id with $bytes.
proc av_data_answer {from req id bytes} {
    c.conn feed [j iq -type result -from $from -id [xsearch $req -get @id] {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:avatar:data {
                j item -id $id {
                    j data -ns urn:xmpp:avatar:data -body [binary encode base64 $bytes]
                }
            }
        }
    }]
}

test avatar-reader-takes-only-raster-image-types \
    {of an SVG info listed before a PNG one, the PNG is taken; metadata naming only an SVG (or text/html) is no avatar: nothing is asked and nothing reaches the host, whose image view would run the SVG's script} \
    {*}$av_common -body {
        set svg {<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>}
        set hsvg [::sha1::sha1 -hex $svg]
        c avatar visible -jid alice@example.com
        c avatar visible -jid bob@example.com
        c.conn clear
        c.conn feed [av_metadata alice@example.com [list \
            [list -id $hsvg -type image/svg+xml -bytes [string length $svg]] \
            [list -id $::av_hpng -type image/png -bytes [string length $::av_png]]]]
        set req [av_last]
        av_data_answer alice@example.com $req $::av_hpng $::av_png
        set out [list [dict get [c avatar metadata -jid alice@example.com] type]]
        c.conn clear
        foreach type {image/svg+xml text/html} {
            c.conn feed [av_metadata bob@example.com [list \
                [list -id $hsvg -type $type -bytes [string length $svg]]]]
        }
        lappend out [llength [c.conn get_written]] [c avatar metadata -jid bob@example.com]
    } -result {image/png 0 {}}

test avatar-reader-takes-the-jpeg-when-the-data-node-kept-only-it \
    {metadata naming a PNG and a JPEG, from a data node whose newest (and only) item is the JPEG, gives the JPEG rendition as the avatar at once: its hash, its type, its bytes, one <Update>} \
    {*}$av_common -body {
        c avatar visible -jid alice@example.com
        c.conn clear
        c.conn feed [av_metadata alice@example.com [list \
            [list -id $::av_hpng -type image/png -bytes [string length $::av_png]] \
            [list -id $::av_hjpg -type image/jpeg -bytes [string length $::av_jpg] -width 64 -height 64]]]
        set req [av_last]
        av_data_answer alice@example.com $req $::av_hjpg $::av_jpg
        set n [llength [c.conn get_written]]
        set m [c avatar metadata -jid alice@example.com]
        list $n [expr {[dict get $m hash] eq $::av_hjpg}] [dict get $m type] [dict get $m width] \
            [expr {[c avatar data -hash $::av_hjpg] eq $::av_jpg}] \
            [expr {$::av_updates eq [list [list alice@example.com $::av_hjpg]]}]
    } -result {1 1 image/jpeg 64 1 1}

test avatar-reader-asks-the-next-rendition-when-the-png-item-is-not-found \
    {when the PNG asked for by id answers item-not-found, the next rendition the metadata lists is asked for by its id and becomes the avatar; when none is left nothing more is asked} \
    {*}$av_common -body {
        set other "\x47\x49\x46\x38[string repeat \x03 30]"
        c avatar visible -jid alice@example.com
        c.conn clear
        c.conn feed [av_metadata alice@example.com [list \
            [list -id $::av_hpng -type image/png -bytes [string length $::av_png]] \
            [list -id $::av_hjpg -type image/jpeg -bytes [string length $::av_jpg]]]]
        set req [av_last]
        # The newest item is neither rendition (a third client's leftover).
        av_data_answer alice@example.com $req [::sha1::sha1 -hex $other] $other
        set byPng [av_last]
        c.conn feed [j iq -type error -from alice@example.com -id [xsearch $byPng -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        set byJpg [av_last]
        av_data_answer alice@example.com $byJpg $::av_hjpg $::av_jpg
        set n [llength [c.conn get_written]]
        list [expr {[xsearch $byPng pubsub items item -get @id] eq $::av_hpng}] \
            [expr {[xsearch $byJpg pubsub items item -get @id] eq $::av_hjpg}] $n \
            [expr {[dict get [c avatar metadata -jid alice@example.com] hash] eq $::av_hjpg}] \
            [expr {$::av_updates eq [list [list alice@example.com $::av_hjpg]]}]
    } -result {1 1 3 1 1}

test avatar-reader-gives-up-when-no-rendition-is-in-the-data-node \
    {item-not-found for the PNG and then for the JPEG asks nothing more and announces no avatar} \
    {*}$av_common -body {
        c avatar visible -jid alice@example.com
        c.conn clear
        c.conn feed [av_metadata alice@example.com [list \
            [list -id $::av_hpng -type image/png -bytes [string length $::av_png]] \
            [list -id $::av_hjpg -type image/jpeg -bytes [string length $::av_jpg]]]]
        set other "\x47\x49\x46\x38[string repeat \x03 30]"
        set req [av_last]
        av_data_answer alice@example.com $req [::sha1::sha1 -hex $other] $other
        foreach k {1 2} {
            set q [av_last]
            c.conn feed [j iq -type error -from alice@example.com -id [xsearch $q -get @id] {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
        list [llength [c.conn get_written]] $::av_updates \
            [expr {[dict get [c avatar metadata -jid alice@example.com] hash] eq $::av_hpng}]
    } -result {3 {} 1}

test avatar-reader-tries-at-most-four-other-renditions \
    {metadata listing ten renditions besides the PNG, none of them in the data node, costs the PNG's ask and four others by id, not one per rendition (RV26 L10)} \
    {*}$av_common -body {
        c avatar visible -jid alice@example.com
        c.conn clear
        set infos [list [list -id $::av_hpng -type image/png -bytes [string length $::av_png]]]
        foreach i {1 2 3 4 5 6 7 8 9 10} {
            lappend infos [list -id [::sha1::sha1 -hex "alt $i"] -type image/jpeg -bytes 100]
        }
        c.conn feed [av_metadata alice@example.com $infos]
        set other "\x47\x49\x46\x38[string repeat \x03 30]"
        set req [av_last]
        av_data_answer alice@example.com $req [::sha1::sha1 -hex $other] $other
        for {set k 0} {$k < 12} {incr k} {
            set q [av_last]
            set before [llength [c.conn get_written]]
            c.conn feed [j iq -type error -from alice@example.com -id [xsearch $q -get @id] {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            if {[llength [c.conn get_written]] == $before} break
        }
        llength [c.conn get_written]
    } -result 6

# The backend's http module, faked: the download asked for, answered with $::av_http.
proc av_fake_backend {args} {
    if {[lrange $args 0 1] ne {http download}} { return -code error "fake backend: $args" }
    set ::av_download [lrange $args 2 end]
    set o [dict create {*}[lrange $args 2 end]]
    {*}[dict get $o -command] $::av_http
}

test avatar-reader-fetches-a-url-info-as-an-automatic-https-download \
    {an info with only a url is fetched through http download -auto with the size cap, and its bytes kept under the announced id} \
    {*}$av_common -body {
        set ::av_http [dict create status 200 size 1 url "" path "" data $::av_png]
        set saved [c cget -owner]
        c configure -owner av_fake_backend
        try {
            c avatar visible -jid alice@example.com
            c.conn feed [av_metadata alice@example.com [list \
                [list -id $::av_hpng -type image/png -bytes [string length $::av_png] \
                    -url https://example.com/a.png]]]
        } finally {
            c configure -owner $saved
        }
        set o [dict create {*}$::av_download]
        list [dict get $o -url] [dict get $o -auto] [dict get $o -acc] [dict get $o -max_bytes] \
            [expr {[c avatar data -hash $::av_hpng] eq $::av_png}] \
            [expr {$::av_updates eq [list [list alice@example.com $::av_hpng]]}]
    } -result {https://example.com/a.png 1 user@test.example.com 1048576 1 1}

test avatar-reader-drops-url-bytes-that-are-not-the-image \
    {bytes fetched from a url whose SHA-1 is not the announced id are not stored} \
    {*}$av_common -body {
        set ::av_http [dict create status 200 size 1 url "" path "" data $::av_jpg]
        set saved [c cget -owner]
        c configure -owner av_fake_backend
        try {
            c avatar visible -jid alice@example.com
            c.conn feed [av_metadata alice@example.com [list \
                [list -id $::av_hpng -type image/png -bytes 10 -url https://example.com/a.png]]]
        } finally {
            c configure -owner $saved
        }
        list [c avatar data -hash $::av_hpng] $::av_updates
    } -result {{} {}}

test avatar-reader-never-fetches-a-plain-http-url \
    {an info whose url is not https is recorded and never fetched over HTTP; the data node is asked once by its id instead} \
    {*}$av_common -body {
        set ::av_download ""
        set saved [c cget -owner]
        c configure -owner av_fake_backend
        try {
            c avatar visible -jid alice@example.com
            c.conn clear
            c.conn feed [av_metadata alice@example.com [list \
                [list -id $::av_hpng -type image/png -bytes 10 -url http://example.com/a.png]]]
        } finally {
            c configure -owner $saved
        }
        list $::av_download [llength [c.conn get_written]] \
            [expr {[xsearch [av_last] pubsub items item -get @id] eq $::av_hpng}] \
            [expr {[dict get [c avatar metadata -jid alice@example.com] hash] eq $::av_hpng}]
    } -result {{} 1 1 1}

# H5 of the gateway review: a url that gives no image (a limiter's
# 429, a gateway reconnecting's 503) is followed by one try of the data
# node by the info's id, and its bytes are taken from there.
test avatar-reader-falls-back-to-the-data-node-when-the-url-fails \
    {a url answering 429 is followed by the data node's item under the announced id, whose image is stored and told} \
    {*}$av_common -body {
        set ::av_http [dict create status 429 size 0 url "" path "" data ""]
        set saved [c cget -owner]
        c configure -owner av_fake_backend
        try {
            c avatar visible -jid alice@example.com
            c.conn clear
            c.conn feed [av_metadata alice@example.com [list \
                [list -id $::av_hpng -type image/png -bytes 10 -url https://example.com/a.png]]]
        } finally {
            c configure -owner $saved
        }
        set req [av_last]
        c.conn feed [j iq -type result -from alice@example.com -id [xsearch $req -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data {
                    j item -id $::av_hpng {
                        j data -ns urn:xmpp:avatar:data -body [binary encode base64 $::av_png]
                    }
                }
            }
        }]
        list [llength [c.conn get_written]] [xsearch $req pubsub items -get @node] \
            [expr {[xsearch $req pubsub items item -get @id] eq $::av_hpng}] \
            [expr {[c avatar data -hash $::av_hpng] eq $::av_png}] \
            [expr {$::av_updates eq [list [list alice@example.com $::av_hpng]]}]
    } -result {1 urn:xmpp:avatar:data 1 1 1}

# The backend's http module, faked: every download fails on its error leg.
proc av_failing_backend {args} {
    if {[lrange $args 0 1] ne {http download}} { return -code error "fake backend: $args" }
    set o [dict create {*}[lrange $args 2 end]]
    {*}[dict get $o -onerror] "connection refused"
}

# The backend's http module, faked: every download held in ::av_held,
# answered by the test.
proc av_holding_backend {args} {
    if {[lrange $args 0 1] ne {http download}} { return -code error "fake backend: $args" }
    lappend ::av_held [dict create {*}[lrange $args 2 end]]
}

test avatar-reader-falls-back-once-when-the-download-errs \
    {a url download that fails outright, or brings other bytes, asks the data node once by id; its error answer ends it} \
    {*}$av_common -body {
        set saved [c cget -owner]
        c configure -owner av_failing_backend
        try {
            c avatar visible -jid alice@example.com
            c.conn clear
            c.conn feed [av_metadata alice@example.com [list \
                [list -id $::av_hpng -type image/png -bytes 10 -url https://example.com/a.png]]]
        } finally {
            c configure -owner $saved
        }
        set req [av_last]
        c.conn feed [j iq -type error -from alice@example.com -id [xsearch $req -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list [llength [c.conn get_written]] [expr {[xsearch $req pubsub items item -get @id] eq $::av_hpng}] \
            [c avatar data -hash $::av_hpng] $::av_updates
    } -result {1 1 {} {}}

# H5: at most four url fetches at once per account, the rest queued in
# order and started as places free.
test avatar-reader-runs-four-url-fetches-at-once \
    {six contacts' url avatars start four downloads; each one ending starts the next waiting} \
    {*}$av_common -body {
        set ::av_held {}
        set saved [c cget -owner]
        c configure -owner av_holding_backend
        try {
            set imgs {}
            foreach n {1 2 3 4 5 6} {
                set who u$n@example.com
                c roster StoreItem [j item -jid $who -subscription both]
                c avatar visible -jid $who
                set img "\x89PNG$n[string repeat \x02 30]"
                lappend imgs $img
                c.conn feed [av_metadata $who [list \
                    [list -id [::sha1::sha1 -hex $img] -type image/png -bytes 10 -url https://example.com/$n.png]]]
            }
            set first [llength $::av_held]
            {*}[dict get [lindex $::av_held 0] -command] [dict create status 200 size 1 url "" path "" data [lindex $imgs 0]]
            set second [llength $::av_held]
            {*}[dict get [lindex $::av_held 1] -onerror] "timeout"
            set third [llength $::av_held]
        } finally {
            c configure -owner $saved
        }
        list $first $second $third [lmap o $::av_held { file tail [dict get $o -url] }] \
            [expr {[c avatar data -hash [::sha1::sha1 -hex [lindex $imgs 0]]] eq [lindex $imgs 0]}]
    } -result {4 5 6 {1.png 2.png 3.png 4.png 5.png 6.png} 1}

# A1-L17 of the tackygram 0.5 audit: downloads refused at once, one after
# the other, drain the queue in a loop, not each inside the last; 400 of
# them went past Tcl's recursion limit (1000 levels) and left places held.
# The first four wait on a held download each; then every later one is
# refused as it starts.
proc av_refusing_after_four {args} {
    if {[lrange $args 0 1] ne {http download}} { return -code error "fake backend: $args" }
    set o [dict create {*}[lrange $args 2 end]]
    if {[llength $::av_held] < 4} { lappend ::av_held $o; return }
    incr ::av_refused
    {*}[dict get $o -onerror] "refused"
}

test avatar-reader-drains-a-queue-of-refusals-without-recursing \
    {four hundred url avatars refused one after the other each get their data-node fallback, the queue empties, and nothing is left running} \
    {*}$av_common -body {
        set ::av_held {}
        set ::av_refused 0
        set saved [c cget -owner]
        c configure -owner av_refusing_after_four
        try {
            for {set n 1} {$n <= 404} {incr n} {
                set who u$n@example.com
                c roster StoreItem [j item -jid $who -subscription both]
                c avatar visible -jid $who
                c.conn feed [av_metadata $who [list \
                    [list -id [format %040x $n] -type image/png -bytes 10 -url https://example.com/$n.png]]]
            }
            c.conn clear
            {*}[dict get [lindex $::av_held 0] -onerror] "timeout"
        } finally {
            c configure -owner $saved
        }
        set asked 0
        foreach w [c.conn get_written] {
            if {[xsearch $w pubsub items -get @node] eq "urn:xmpp:avatar:data"} { incr asked }
        }
        list $::av_refused $asked [llength [set [c avatar info vars UrlQueue]]] \
            [dict size [set [c avatar info vars UrlRunning]]]
    } -result {400 401 0 3}

test avatar-metadata-without-from-is-our-own \
    {a metadata event with no from is filed under our own bare JID} \
    {*}$av_common -body {
        c.conn feed [j message {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:avatar:metadata {
                    j item -id $::av_hpng {
                        j metadata -ns urn:xmpp:avatar:metadata {
                            j info -id $::av_hpng -type image/png -bytes 10
                        }
                    }
                }
            }
        }]
        list [expr {[dict get [c avatar metadata -jid user@test.example.com] hash] eq $::av_hpng}] \
            [c avatar Meta ""]
    } -result {1 {}}

# The data-node requests written since the last clear.
proc av_data_asks {} {
    lmap s [c.conn get_written] {
        if {[xsearch $s pubsub items -get @node] ne "urn:xmpp:avatar:data"} continue
        set s
    }
}

test avatar-double-notification-fetches-the-image-once \
    {the same metadata told twice before the bytes land (Prosody notifies our bare and our full JID) asks the data node once, and the image is told once} \
    {*}$av_common -body {
        c avatar visible -jid alice@example.com
        c.conn clear
        set ev [av_metadata alice@example.com [list \
            [list -id $::av_hpng -type image/png -bytes [string length $::av_png]]]]
        c.conn feed [dict set ev attrs to user@test.example.com]
        c.conn feed [dict set ev attrs to user@test.example.com/res]
        set asks [av_data_asks]
        c.conn feed [j iq -type result -from alice@example.com -id [xsearch [lindex $asks 0] -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:data {
                    j item -id $::av_hpng {
                        j data -ns urn:xmpp:avatar:data -body [binary encode base64 $::av_png]
                    }
                }
            }
        }]
        list [llength $asks] [llength [lsearch -all -exact $::av_updates \
            [list alice@example.com $::av_hpng]]]
    } -result {1 1}

test avatar-refused-fetch-is-asked-again-at-the-next-notification \
    {a data fetch the server refused is not held: the next notification of the same image asks again} \
    {*}$av_common -body {
        c avatar visible -jid alice@example.com
        c.conn clear
        set ev [av_metadata alice@example.com [list \
            [list -id $::av_hpng -type image/png -bytes [string length $::av_png]]]]
        c.conn feed $ev
        c.conn feed [j iq -type error -from alice@example.com -id [xsearch [av_last] -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        c.conn feed $ev
        llength [av_data_asks]
    } -result 2

# -- a removal other than an empty <metadata/> (interop #9 M30) -----------------
#
# Dino 0.5.1 removes its avatar by deleting the metadata node; a purge or a
# retraction of the current item says the same.

proc av_seed_alice {} {
    c avatar visible -jid alice@example.com
    c.conn feed [av_metadata alice@example.com [list \
        [list -id $::av_hpng -type image/png -bytes [string length $::av_png]]]]
    c.conn feed [j iq -type result -from alice@example.com -id [xsearch [av_last] -get @id] {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:avatar:data {
                j item -id $::av_hpng {
                    j data -ns urn:xmpp:avatar:data -body [binary encode base64 $::av_png]
                }
            }
        }
    }]
    set ::av_updates {}
}

proc av_event {from what node {retract ""}} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            if {$what eq "items"} {
                j items -node $node { j retract -id $retract }
            } else {
                j $what -node $node
            }
        }
    }
}

test avatar-metadata-node-delete-forgets-the-avatar \
    {a <delete/> of a contact's metadata node takes its avatar away, as an empty <metadata/> does} \
    {*}$av_common -body {
        av_seed_alice
        c.conn feed [av_event alice@example.com delete urn:xmpp:avatar:metadata]
        list [c avatar metadata -jid alice@example.com] $::av_updates
    } -result {{} {{alice@example.com {}}}}

test avatar-metadata-node-purge-forgets-the-avatar \
    {a <purge/> of a contact's metadata node takes its avatar away} \
    {*}$av_common -body {
        av_seed_alice
        c.conn feed [av_event alice@example.com purge urn:xmpp:avatar:metadata]
        list [c avatar metadata -jid alice@example.com] $::av_updates
    } -result {{} {{alice@example.com {}}}}

test avatar-metadata-retract-of-the-current-item-forgets-only-it \
    {a retraction of another item leaves the avatar; one of the current item takes it away} \
    {*}$av_common -body {
        av_seed_alice
        c.conn feed [av_event alice@example.com items urn:xmpp:avatar:metadata [string repeat 0 40]]
        set kept [expr {[dict get [c avatar metadata -jid alice@example.com] hash] eq $::av_hpng}]
        c.conn feed [av_event alice@example.com items urn:xmpp:avatar:metadata [string toupper $::av_hpng]]
        list $kept [c avatar metadata -jid alice@example.com] $::av_updates
    } -result {1 {} {{alice@example.com {}}}}
