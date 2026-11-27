# Tests for tacky_cover, the profile cover (https://ns.another.im/cover/0,
# docs/protocol/cover-0.md): our own publish and removal on the wire, and
# everyone else's taken from the metadata node and fetched while shown.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require sha1
package require tacky::core::wire

set cv_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup {
    c configure -jid user@test.example.com/res
    # Covers are taken from contacts only (pubsub.tcl -contacts).
    foreach who {alice bob} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
    set ::cv_updates {}
    tacky listen cover <Update> {apply {{ev} {
        lappend ::cv_updates [list [dict get $ev -jid] [dict get $ev -hash]]
    }}}
}]

set cv_DATA https://ns.another.im/cover/0#data
set cv_META https://ns.another.im/cover/0#metadata
set cv_img "\xff\xd8\xff\xe0cover[string repeat \x01\x02 50]"
set cv_img2 "RIFF\x00\x00WEBPcover two"
set cv_h [::sha1::sha1 -hex $cv_img]
set cv_h2 [::sha1::sha1 -hex $cv_img2]

proc cv_last {} { lindex [c.conn get_written] end }

proc cv_ok {} {
    c.conn feed [j iq -type result -id [xsearch [cv_last] -get @id]]
    update idletasks
}

proc cv_push {from hash {img ""}} {
    if {$img eq ""} { set img $::cv_img }
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::cv_META {
                j item -id $hash {
                    j metadata -ns $::cv_META {
                        j info -id $hash -type image/jpeg -bytes [string length $img] \
                            -width 1080 -height 360
                    }
                }
            }
        }
    }
}

# The last iq written asking node $node for items.
proc cv_request {node} {
    set found ""
    foreach s [c.conn get_written] {
        if {[xsearch $s pubsub items -get @node] eq $node} { set found $s }
    }
    return $found
}

# The answer to the data fetch $req, carrying $img.
proc cv_answer {req img} {
    c.conn feed [j iq -type result -id [xsearch $req -get @id] -from [xsearch $req -get @to] {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::cv_DATA {
                j item -id [::sha1::sha1 -hex $img] {
                    j data -ns $::cv_DATA -body [binary encode base64 $img]
                }
            }
        }
    }]
    update idletasks
}

# -- our own cover ---------------------------------------------------------

test cover-publish-writes-the-data-item-then-the-metadata \
    {a publish writes the data item (id = SHA-1, unbroken base64) and, once the server has it, the metadata item naming it with its type and size; our own cover is cached, <Update> goes out and -command hears ""} \
    {*}$cv_common -body {
        c.conn clear
        set ::got NONE
        c cover publish -acc user@test.example.com -data $::cv_img -type image/jpeg \
            -width 1080 -height 360 -command {apply {{r} { set ::got $r }}}
        set data [cv_last]
        set before [llength [c.conn get_written]]
        cv_ok
        set meta [cv_last]
        cv_ok
        set b64 [xsearch $data pubsub publish item data -get body]
        set info [lindex [xsearch $meta pubsub publish item metadata info] 0]
        list [xsearch $data pubsub publish -get @node] \
            [expr {[xsearch $data pubsub publish item -get @id] eq $::cv_h}] \
            [xsearch $data pubsub publish item data -get ns] \
            [expr {[string first \n $b64] < 0 && [binary decode base64 $b64] eq $::cv_img}] \
            $before \
            [xsearch $meta pubsub publish -get @node] \
            [expr {[xsearch $meta pubsub publish item -get @id] eq $::cv_h}] \
            [xsearch $meta pubsub publish item metadata -get ns] \
            [expr {[dict get $info attrs id] eq $::cv_h}] \
            [dict get $info attrs bytes] [dict get $info attrs type] \
            [dict get $info attrs width] [dict get $info attrs height] \
            [expr {[c cover data -hash $::cv_h] eq $::cv_img}] \
            [dict get [c cover metadata -jid user@test.example.com] type] \
            [expr {$::cv_updates eq [list [list user@test.example.com $::cv_h]]}] \
            [expr {$::got eq ""}]
    } -result [list $cv_DATA 1 $cv_DATA 1 1 $cv_META 1 $cv_META 1 \
        [string length $cv_img] image/jpeg 1080 360 1 image/jpeg 1 1]

test cover-publish-over-72-kib-is-refused-before-the-wire \
    {an image over 73,728 bytes writes nothing and is refused with errorcode TACKY COVER TOO_LARGE} \
    {*}$cv_common -body {
        c.conn clear
        set code [catch {c cover publish -acc user@test.example.com \
            -data [string repeat x 73729]} msg opts]
        list $code [dict get $opts -errorcode] [string match *KiB* $msg] \
            [llength [c.conn get_written]]
    } -result {1 {TACKY COVER TOO_LARGE} 1 0}

test cover-publish-of-exactly-72-kib-goes-out \
    {an image of exactly 73,728 bytes is published} \
    {*}$cv_common -body {
        c.conn clear
        c cover publish -acc user@test.example.com -data [string repeat x 73728]
        xsearch [cv_last] pubsub publish -get @node
    } -result $cv_DATA

test cover-publish-of-what-is-no-image-is-refused \
    {a -type that is not image/* writes nothing and is refused} \
    {*}$cv_common -body {
        c.conn clear
        set code [catch {c cover publish -acc user@test.example.com -data abc \
            -type text/html} msg opts]
        list $code [dict get $opts -errorcode] [llength [c.conn get_written]]
    } -result {1 {TACKY COVER TYPE} 0}

test cover-types-are-an-allowlist \
    {publish takes image/png, image/jpeg, image/webp and image/gif (any case) and refuses image/svg+xml or a type with parameters; a contact's svg, or an image type out of the list, reaches the host as ""} \
    {*}$cv_common -body {
        set out {}
        foreach t {image/png IMAGE/JPEG image/webp image/gif image/svg+xml image/x;anything image/avif} {
            c.conn clear
            set code [catch {c cover publish -acc user@test.example.com -data abc -type $t} msg opts]
            lappend out [expr {$code ? [lindex [dict get $opts -errorcode] 2] : "ok"}]
        }
        foreach t {image/svg+xml {image/jpeg; x=1} image/gif} {
            c.conn feed [j message -from alice@example.com {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node $::cv_META {
                        j item -id $::cv_h {
                            j metadata -ns $::cv_META { j info -id $::cv_h -type $t -bytes 9 }
                        }
                    }
                }
            }]
            lappend out [dict get [c cover metadata -jid alice@example.com] type]
        }
        set out
    } -result {ok ok ok ok TYPE TYPE TYPE {} {} image/gif}

test cover-publish-refused-by-the-server-publishes-no-metadata \
    {the data item refused: -onerror hears the server's text, no metadata is written and nothing is cached} \
    {*}$cv_common -body {
        c.conn clear
        set ::err ""
        c cover publish -acc user@test.example.com -data $::cv_img \
            -onerror {apply {{m} { set ::err $m }}}
        set data [cv_last]
        c.conn feed [j iq -type error -id [xsearch $data -get @id] {
            j error -type cancel {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "too big"
            }
        }]
        update idletasks
        list [llength [c.conn get_written]] [string match "*too big*" $::err] \
            [c cover metadata -jid user@test.example.com] $::cv_updates
    } -result {1 1 {} {}}

test cover-publish-carries-the-profile-visibility \
    {with a visibility chosen, both items carry its access model as the avatar's do} \
    {*}$cv_common -body {
        c vcard set_visibility -level contacts
        c.conn clear
        c cover publish -acc user@test.example.com -data $::cv_img
        set data [cv_last]
        cv_ok
        set meta [cv_last]
        lmap iq [list $data $meta] {
            set out {}
            foreach f [xsearch $iq pubsub publish-options x field] {
                set var [dict get $f attrs var]
                if {$var ne "FORM_TYPE"} { lappend out $var [xsearch $f value -get body] }
            }
            set out
        }
    } -result {{pubsub#access_model presence} {pubsub#access_model presence}}

test cover-disable-publishes-an-empty-metadata-and-forgets-ours \
    {disable writes an empty <metadata/> to the metadata node; once the server has it our cover is gone, <Update> says "" and -command hears ""} \
    {*}$cv_common -body {
        c cover publish -acc user@test.example.com -data $::cv_img
        cv_ok; cv_ok
        set ::cv_updates {}
        c.conn clear
        set ::got NONE
        c cover disable -acc user@test.example.com -command {apply {{r} { set ::got $r }}}
        set iq [cv_last]
        cv_ok
        list [xsearch $iq pubsub publish -get @node] \
            [llength [xsearch $iq pubsub publish item metadata]] \
            [llength [xsearch $iq pubsub publish item metadata info]] \
            [c cover metadata -jid user@test.example.com] \
            [expr {[c cover data -hash $::cv_h] eq ""}] $::cv_updates [expr {$::got eq ""}]
    } -result [list $cv_META 1 0 {} 1 {{user@test.example.com {}}} 1]

test cover-our-own-is-fetched-without-a-mark \
    {our own account's metadata (another device's publish) fetches the data at once, no `visible` needed} \
    {*}$cv_common -body {
        c.conn clear
        c.conn feed [cv_push user@test.example.com $::cv_h]
        set req [cv_request $::cv_DATA]
        cv_answer $req $::cv_img
        list [xsearch $req pubsub items item -get @id] \
            [expr {[c cover data -hash $::cv_h] eq $::cv_img}] $::cv_updates
    } -result [list $cv_h 1 [list [list user@test.example.com $cv_h]]]

test cover-the-caps-carry-notify \
    {the caps features ask for the cover's metadata by +notify} \
    {*}$cv_common -body {
        c.conn clear
        c.conn feed [j iq -type get -from alice@example.com/phone -id d1 {
            j query -ns http://jabber.org/protocol/disco#info
        }]
        expr {"https://ns.another.im/cover/0#metadata+notify"
            in [xsearch [cv_last] query feature -gather @var]}
    } -result 1

# -- everyone else's ---------------------------------------------------------

test cover-a-contact-not-shown-is-parked-until-visible \
    {a contact's metadata is kept but fetches nothing while the JID is not shown; `visible` fetches it by its id, and the bytes land with <Update>} \
    {*}$cv_common -body {
        c.conn clear
        c.conn feed [cv_push alice@example.com $::cv_h]
        set early [cv_request $::cv_DATA]
        set meta [c cover metadata -jid alice@example.com]
        c cover visible -acc user@test.example.com -jid alice@example.com
        set req [cv_request $::cv_DATA]
        cv_answer $req $::cv_img
        list $early [dict get $meta hash] [dict get $meta width] \
            [xsearch $req -get @to] [xsearch $req pubsub items item -get @id] \
            [expr {[c cover data -hash $::cv_h] eq $::cv_img}] $::cv_updates
    } -result [list {} $cv_h 1080 alice@example.com $cv_h 1 [list [list alice@example.com $cv_h]]]

test cover-a-contact-shown-is-fetched-at-once \
    {a contact marked visible has its new cover fetched as its metadata arrives} \
    {*}$cv_common -body {
        c cover visible -acc user@test.example.com -jid bob@example.com
        c.conn clear
        c.conn feed [cv_push bob@example.com $::cv_h2 $::cv_img2]
        set req [cv_request $::cv_DATA]
        cv_answer $req $::cv_img2
        list [xsearch $req -get @to] [expr {[c cover data -hash $::cv_h2] eq $::cv_img2}] $::cv_updates
    } -result [list bob@example.com 1 [list [list bob@example.com $cv_h2]]]

test cover-a-stranger-is-ignored \
    {cover metadata from a bare JID not in the roster is not recorded and fetches nothing, even for a JID on screen} \
    {*}$cv_common -body {
        c cover visible -acc user@test.example.com -jid stranger@example.com
        c.conn clear
        c.conn feed [cv_push stranger@example.com $::cv_h]
        list [c cover metadata -jid stranger@example.com] [cv_request $::cv_DATA] $::cv_updates
    } -result {{} {} {}}

test cover-bytes-that-are-not-the-announced-image-are-dropped \
    {a data answer whose SHA-1 is not the announced id stores nothing and tells nothing} \
    {*}$cv_common -body {
        c cover visible -acc user@test.example.com -jid alice@example.com
        c.conn clear
        c.conn feed [cv_push alice@example.com $::cv_h]
        cv_answer [cv_request $::cv_DATA] $::cv_img2
        list [expr {[c cover data -hash $::cv_h] eq ""}] [expr {[c cover data -hash $::cv_h2] eq ""}] $::cv_updates
    } -result {1 1 {}}

test cover-metadata-without-a-usable-info-changes-nothing \
    {an <info/> whose id is no SHA-1, or that names a url, is not taken} \
    {*}$cv_common -body {
        c.conn clear
        c.conn feed [j message -from alice@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::cv_META {
                    j item -id x {
                        j metadata -ns $::cv_META {
                            j info -id ../../etc -type image/jpeg -bytes 4
                            j info -id $::cv_h -type image/jpeg -bytes 4 -url https://evil.example/c.jpg
                        }
                    }
                }
            }
        }]
        list [c cover metadata -jid alice@example.com] [c.conn get_written]
    } -result {{} {}}

test cover-an-oversized-announcement-is-not-taken \
    {an <info/> announcing more than 1 MiB is not taken} \
    {*}$cv_common -body {
        c cover visible -acc user@test.example.com -jid alice@example.com
        c.conn clear
        c.conn feed [j message -from alice@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::cv_META {
                    j item -id $::cv_h {
                        j metadata -ns $::cv_META {
                            j info -id $::cv_h -type image/jpeg -bytes 1048577
                        }
                    }
                }
            }
        }]
        list [c cover metadata -jid alice@example.com] [cv_request $::cv_DATA]
    } -result {{} {}}

test cover-empty-metadata-removes-a-contacts-cover \
    {an empty <metadata/> from a contact drops its cover and says so with <Update> ""} \
    {*}$cv_common -body {
        c cover visible -acc user@test.example.com -jid alice@example.com
        c.conn feed [cv_push alice@example.com $::cv_h]
        cv_answer [cv_request $::cv_DATA] $::cv_img
        set ::cv_updates {}
        c.conn feed [j message -from alice@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::cv_META {
                    j item -id current { j metadata -ns $::cv_META }
                }
            }
        }]
        list [c cover metadata -jid alice@example.com] \
            [expr {[c cover data -hash $::cv_h] eq ""}] $::cv_updates
    } -result {{} 1 {{alice@example.com {}}}}

test cover-a-retract-or-purge-removes-it \
    {the current item retracted, or the node purged, leaves no cover} \
    {*}$cv_common -body {
        c.conn feed [cv_push alice@example.com $::cv_h]
        c.conn feed [cv_push bob@example.com $::cv_h2 $::cv_img2]
        c.conn feed [j message -from alice@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::cv_META { j retract -id [string toupper $::cv_h] }
            }
        }]
        c.conn feed [j message -from bob@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j purge -node $::cv_META
            }
        }]
        list [c cover metadata -jid alice@example.com] [c cover metadata -jid bob@example.com] $::cv_updates
    } -result {{} {} {{alice@example.com {}} {bob@example.com {}}}}

test cover-bytes-two-jids-name-stay-until-neither-does \
    {one stored image serves every JID naming it; it goes only when the last of them drops it} \
    {*}$cv_common -body {
        c cover visible -acc user@test.example.com -jid alice@example.com
        c.conn feed [cv_push alice@example.com $::cv_h]
        cv_answer [cv_request $::cv_DATA] $::cv_img
        c.conn feed [cv_push bob@example.com $::cv_h]
        set purge {apply {{who} {
            c.conn feed [j message -from $who {
                j event -ns http://jabber.org/protocol/pubsub#event { j purge -node $::cv_META }
            }]
        }}}
        {*}$purge alice@example.com
        set mid [expr {[c cover data -hash $::cv_h] eq $::cv_img}]
        {*}$purge bob@example.com
        list $mid [expr {[c cover data -hash $::cv_h] eq ""}]
    } -result {1 1}

test cover-visible-re-emits-what-the-cache-holds \
    {every mark of a JID whose cover is stored re-emits <Update> with no request} \
    {*}$cv_common -body {
        c cover visible -acc user@test.example.com -jid alice@example.com
        c.conn feed [cv_push alice@example.com $::cv_h]
        cv_answer [cv_request $::cv_DATA] $::cv_img
        c cover invisible -acc user@test.example.com -jid alice@example.com
        set ::cv_updates {}
        c.conn clear
        c cover visible -acc user@test.example.com -jid alice@example.com
        list [c.conn get_written] $::cv_updates
    } -result [list {} [list [list alice@example.com $cv_h]]]

test cover-refresh-reads-the-metadata-node \
    {refresh asks the JID's metadata node for its newest item; the answer is taken as a notification, and -command hears ""} \
    {*}$cv_common -body {
        c cover visible -acc user@test.example.com -jid alice@example.com
        c.conn clear
        set ::got NONE
        c cover refresh -acc user@test.example.com -jid alice@example.com \
            -command {apply {{r} { set ::got $r }}}
        set req [cv_last]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] -from alice@example.com {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $::cv_META {
                    j item -id $::cv_h {
                        j metadata -ns $::cv_META { j info -id $::cv_h -type image/webp -bytes 9 }
                    }
                }
            }
        }]
        update idletasks
        list [xsearch $req -get @to] [xsearch $req pubsub items -get @node] \
            [dict get [c cover metadata -jid alice@example.com] type] \
            [expr {[cv_request $::cv_DATA] ne ""}] [expr {$::got eq ""}]
    } -result [list alice@example.com $cv_META image/webp 1 1]

test cover-refresh-of-a-missing-node-is-no-cover \
    {item-not-found on refresh drops a cached cover and answers "" ; another refusal reaches -onerror and keeps it} \
    {*}$cv_common -body {
        c.conn feed [cv_push alice@example.com $::cv_h]
        c.conn feed [cv_push bob@example.com $::cv_h2 $::cv_img2]
        set ::got NONE; set ::err ""
        foreach {who cond} {alice@example.com item-not-found bob@example.com forbidden} {
            c cover refresh -acc user@test.example.com -jid $who \
                -command {apply {{r} { set ::got $r }}} -onerror {apply {{m} { set ::err $m }}}
            c.conn feed [j iq -type error -id [xsearch [cv_last] -get @id] -from $who {
                j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update idletasks
        }
        list [c cover metadata -jid alice@example.com] \
            [dict get [c cover metadata -jid bob@example.com] hash] \
            [expr {$::got eq ""}] [string match *forbidden* $::err]
    } -result [list {} $cv_h2 1 1]

test cover-the-wire-types-the-metadata \
    {over the wire, metadata is a CoverMeta: ints as numbers, a size not said as null} \
    {*}$cv_common -body {
        c.conn feed [j message -from alice@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::cv_META {
                    j item -id $::cv_h {
                        j metadata -ns $::cv_META { j info -id $::cv_h -type image/jpeg -bytes 12 }
                    }
                }
            }
        }]
        set m [c cover metadata -jid alice@example.com]
        ::tacky::core::wire::jsonify convert cover/metadata $m
    } -match glob -result "*\"bytes\":12*\"width\":null*"

cleanupTests
