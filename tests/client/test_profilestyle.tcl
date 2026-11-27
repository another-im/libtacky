# Tests for tacky_profilestyle, the profile style
# (https://ns.another.im/profile-style/0, docs/protocol/profile-style-0.md):
# our own publish (public and private) and removal on the wire, and
# everyone else's taken from the style node, the wallpaper fetched while
# shown.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require sha1
package require tacky::core::wire

set ps_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup {
    c configure -jid user@test.example.com/res
    foreach who {alice bob} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
    set ::ps_updates {}
    tacky listen profilestyle <Update> {apply {{ev} {
        lappend ::ps_updates [dict get $ev -jid]
    }}}
}]

set ps_NODE https://ns.another.im/profile-style/0
set ps_DATA https://ns.another.im/profile-style/0#wallpaper
set ps_me user@test.example.com
set ps_img "\xff\xd8\xff\xe0wall[string repeat \x03\x04 60]"
set ps_img2 "RIFF\x00\x00WEBPwall two"
set ps_h [::sha1::sha1 -hex $ps_img]
set ps_h2 [::sha1::sha1 -hex $ps_img2]

proc ps_last {} { lindex [c.conn get_written] end }

proc ps_ok {} {
    c.conn feed [j iq -type result -id [xsearch [ps_last] -get @id]]
    update idletasks
}

# Every publish written: {node access_model style-attrs-or-data-id}.
proc ps_publishes {} {
    set out {}
    foreach s [c.conn get_written] {
        set node [xsearch $s pubsub publish -get @node]
        if {$node eq ""} continue
        set model ""
        foreach f [xsearch $s pubsub publish-options x field] {
            if {[dict get $f attrs var] eq "pubsub#access_model"} {
                set model [xsearch $f value -get body]
            }
        }
        if {$node eq $::ps_NODE} {
            set st [lindex [xsearch $s pubsub publish item style] 0]
            set what [lsort -stride 2 [dict get $st attrs]]
            dict unset what xmlns
            if {[llength [xsearch $st wallpaper]]} { lappend what wallpaper }
        } else {
            set what [expr {[xsearch $s pubsub publish item -get @id] eq $::ps_h ? "h" : "?"}]
        }
        lappend out [list $node $model $what]
    }
    return $out
}

proc ps_push {from attrs {wall ""}} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $::ps_NODE {
                j item -id current {
                    j style -ns $::ps_NODE {*}$attrs {
                        if {$wall ne ""} {
                            j wallpaper -id [::sha1::sha1 -hex $wall] -type image/jpeg \
                                -bytes [string length $wall] -width 1080 -height 1920
                        }
                    }
                }
            }
        }
    }
}

proc ps_request {node} {
    set found ""
    foreach s [c.conn get_written] {
        if {[xsearch $s pubsub items -get @node] eq $node} { set found $s }
    }
    return $found
}

proc ps_answer {req img} {
    c.conn feed [j iq -type result -id [xsearch $req -get @id] -from [xsearch $req -get @to] {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::ps_DATA {
                j item -id [::sha1::sha1 -hex $img] {
                    j data -ns $::ps_DATA -body [binary encode base64 $img]
                }
            }
        }
    }]
    update idletasks
}

# -- our own style -----------------------------------------------------------

test profilestyle-publish-writes-one-open-item \
    {a publish without a wallpaper writes one item, id current, at access model open; ours is cached, <Update> goes out and -command hears ""} \
    {*}$ps_common -body {
        c.conn clear
        set ::got NONE
        c profilestyle publish -acc $::ps_me -accent #C9A0DC \
            -command {apply {{r} { set ::got $r }}}
        set iq [ps_last]
        ps_ok
        list [ps_publishes] [xsearch $iq pubsub publish item -get @id] \
            [c profilestyle get -jid $::ps_me] $::ps_updates [expr {$::got eq ""}]
    } -result [list [list [list $ps_NODE open {accent #c9a0dc access public}]] current \
        {accent #c9a0dc access public} [list $ps_me] 1]

test profilestyle-publish-sends-the-wallpaper-first \
    {a wallpaper goes to the data node under its SHA-1 first; the style naming it only once the server has the bytes} \
    {*}$ps_common -body {
        c.conn clear
        c profilestyle publish -acc $::ps_me -wallpaper $::ps_img -type image/jpeg -width 1080 -height 1920
        set data [ps_last]
        set n1 [llength [ps_publishes]]
        ps_ok
        set style [ps_last]
        ps_ok
        set w [lindex [xsearch $style pubsub publish item style wallpaper] 0]
        set b64 [xsearch $data pubsub publish item data -get body]
        list $n1 [ps_publishes] [expr {[binary decode base64 $b64] eq $::ps_img}] \
            [expr {[dict get $w attrs id] eq $::ps_h}] [dict get $w attrs bytes] \
            [dict get $w attrs width] \
            [expr {[c profilestyle wallpaper -hash $::ps_h] eq $::ps_img}] \
            [dict get [c profilestyle get -jid $::ps_me] wallpaper type]
    } -result [list 1 [list [list $ps_DATA open h] [list $ps_NODE open {access public wallpaper}]] \
        1 1 [string length $ps_img] 1080 1 image/jpeg]

test profilestyle-publish-keeps-what-is-not-given \
    {a second publish naming only the accent keeps the wallpaper and sends no bytes again; auto is an accent} \
    {*}$ps_common -body {
        c profilestyle publish -acc $::ps_me -accent #abc -wallpaper $::ps_img
        ps_ok; ps_ok
        c.conn clear
        c profilestyle publish -acc $::ps_me -accent auto
        ps_ok
        list [ps_publishes] [dict get [c profilestyle get -jid $::ps_me] wallpaper hash]
    } -result [list [list [list $ps_NODE open {accent auto access public wallpaper}]] $ps_h]

test profilestyle-publish-refuses-bad-values-before-the-wire \
    {a wallpaper over 128 KiB, a type that is no image, an accent that is no colour, an unknown access: each refused with its errorcode, nothing written} \
    {*}$ps_common -body {
        c.conn clear
        set out {}
        foreach a [list [list -wallpaper [string repeat x 131073]] \
                {-wallpaper abc -type text/html} {-accent red} \
                {-accent javascript:} {-access friends}] {
            catch {c profilestyle publish -acc $::ps_me {*}$a} msg opts
            lappend out [lindex [dict get $opts -errorcode] 2]
        }
        lappend out [llength [c.conn get_written]]
    } -result {TOO_LARGE TYPE COLOUR COLOUR ACCESS 0}

test profilestyle-a-wallpaper-of-exactly-128-kib-goes-out \
    {131,072 bytes are published} \
    {*}$ps_common -body {
        c.conn clear
        c profilestyle publish -acc $::ps_me -wallpaper [string repeat x 131072]
        xsearch [ps_last] pubsub publish -get @node
    } -result $ps_DATA

test profilestyle-going-private-empties-the-public-item-first \
    {public then private: an empty style at open first (contacts drop theirs), then the wallpaper and the style at whitelist; private again sends no empty one} \
    {*}$ps_common -body {
        c profilestyle publish -acc $::ps_me -accent #abc -wallpaper $::ps_img
        ps_ok; ps_ok
        c.conn clear
        c profilestyle publish -acc $::ps_me -access private
        ps_ok; ps_ok; ps_ok
        set first [ps_publishes]
        c.conn clear
        c profilestyle publish -acc $::ps_me -accent #123456
        ps_ok
        list $first [ps_publishes] [dict get [c profilestyle get -jid $::ps_me] access]
    } -result [list [list [list $ps_NODE open {}] [list $ps_DATA whitelist h] \
            [list $ps_NODE whitelist {accent #abc access private wallpaper}]] \
        [list [list $ps_NODE whitelist {accent #123456 access private wallpaper}]] private]

test profilestyle-going-public-resends-the-wallpaper-open \
    {private then public: the wallpaper bytes go up again at open, so its node is reconfigured, then the style} \
    {*}$ps_common -body {
        c profilestyle publish -acc $::ps_me -access private -wallpaper $::ps_img
        ps_ok; ps_ok
        c.conn clear
        c profilestyle publish -acc $::ps_me -access public
        ps_ok; ps_ok
        ps_publishes
    } -result [list [list $ps_DATA open h] [list $ps_NODE open {access public wallpaper}]]

test profilestyle-a-refused-step-stops-the-chain \
    {the wallpaper refused: -onerror hears the server's words, no style is written and nothing cached} \
    {*}$ps_common -body {
        c.conn clear
        set ::err ""
        c profilestyle publish -acc $::ps_me -wallpaper $::ps_img -onerror {apply {{m} { set ::err $m }}}
        c.conn feed [j iq -type error -id [xsearch [ps_last] -get @id] {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "too big"
            }
        }]
        update idletasks
        list [llength [c.conn get_written]] [string match "*too big*" $::err] \
            [c profilestyle get -jid $::ps_me] $::ps_updates
    } -result {1 1 {} {}}

test profilestyle-clear-publishes-an-empty-style \
    {clear writes an empty <style/> at the access ours had; once the server has it ours is gone and <Update> says so} \
    {*}$ps_common -body {
        c profilestyle publish -acc $::ps_me -access private -accent #abc
        ps_ok
        set ::ps_updates {}
        c.conn clear
        set ::got NONE
        c profilestyle clear -acc $::ps_me -command {apply {{r} { set ::got $r }}}
        ps_ok
        list [ps_publishes] [c profilestyle get -jid $::ps_me] $::ps_updates [expr {$::got eq ""}]
    } -result [list [list [list $ps_NODE whitelist {}]] {} [list $ps_me] 1]

test profilestyle-publish-background \
    {-background goes on the style as given and get says it; image needs a wallpaper (refused without, errorcode BACKGROUND); a removed wallpaper takes an image background with it; empty drops it; a word out of its set is refused} \
    {*}$ps_common -body {
        c.conn clear
        c profilestyle publish -acc $::ps_me -background plain -accent #f5a9d0
        ps_ok
        set one [list [ps_publishes] [c profilestyle get -jid $::ps_me]]
        set codes {}
        foreach a {{-background image} {-background tiles}} {
            catch {c profilestyle publish -acc $::ps_me {*}$a} msg opts
            lappend codes [lindex [dict get $opts -errorcode] 2]
        }
        c.conn clear
        c profilestyle publish -acc $::ps_me -background image -wallpaper $::ps_img
        ps_ok; ps_ok
        set two [list [ps_publishes] [dict get [c profilestyle get -jid $::ps_me] background]]
        c.conn clear
        c profilestyle publish -acc $::ps_me -wallpaper ""
        ps_ok; ps_ok
        set three [list [ps_publishes] [c profilestyle get -jid $::ps_me]]
        c profilestyle publish -acc $::ps_me -background none
        ps_ok
        c profilestyle publish -acc $::ps_me -background ""
        ps_ok
        list $one $codes $two $three [c profilestyle get -jid $::ps_me]
    } -result [list [list [list [list $ps_NODE open {accent #f5a9d0 access public background plain}]] \
            {accent #f5a9d0 access public background plain}] {BACKGROUND BACKGROUND} \
        [list [list [list $ps_DATA open h] [list $ps_NODE open {accent #f5a9d0 access public background image wallpaper}]] image] \
        [list [list [list $ps_NODE open {accent #f5a9d0 access public}]] {accent #f5a9d0 access public}] \
        {accent #f5a9d0 access public}]

test profilestyle-background-read \
    {a contact's background is taken in its set; a wallpaper without one (an older publisher's) reads as image; image without a wallpaper and a word out of the set are left out; a background alone is a style} \
    {*}$ps_common -body {
        c.conn feed [ps_push alice@example.com {-accent #abc} $::ps_img]
        c.conn feed [ps_push bob@example.com {-background pattern}]
        set one [list [dict get [c profilestyle get -jid alice@example.com] background] \
            [c profilestyle get -jid bob@example.com]]
        c.conn feed [ps_push alice@example.com {-accent #abc -background image}]
        c.conn feed [ps_push bob@example.com {-accent #def -background tiles}]
        lappend one [c profilestyle get -jid alice@example.com] [c profilestyle get -jid bob@example.com]
    } -result {image {background pattern} {accent #abc} {accent #def}}

test profilestyle-withdraw-empties-then-deletes \
    {withdraw writes an empty style without publish-options (the node keeps its access model), then deletes the wallpaper's data node and the style node (owner deletes, item-not-found taken as done); ours is forgotten, <Update> says so, -command hears ""} \
    {*}$ps_common -body {
        c profilestyle publish -acc $::ps_me -accent #abc -background image -wallpaper $::ps_img
        ps_ok; ps_ok
        set ::ps_updates {}
        c.conn clear
        set ::got NONE
        c profilestyle withdraw -acc $::ps_me -command {apply {{r} { set ::got $r }}}
        set empty [ps_publishes]
        ps_ok
        set del1 [xsearch [ps_last] pubsub delete -get @node]
        ps_ok
        set del2 [ps_last]
        c.conn feed [j iq -type error -id [xsearch $del2 -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        list $empty $del1 [xsearch $del2 pubsub delete -get @node] \
            [llength [c.conn get_written]] [c profilestyle get -jid $::ps_me] \
            [c profilestyle wallpaper -hash $::ps_h] $::ps_updates [expr {$::got eq ""}]
    } -result [list [list [list $ps_NODE "" {}]] $ps_DATA $ps_NODE 3 {} {} [list $ps_me] 1]

test profilestyle-withdraw-refused \
    {a delete refused otherwise than item-not-found reaches -onerror with the server's words; the empty publish refused stops the chain} \
    {*}$ps_common -body {
        set out {}
        foreach at {0 1} {
            c.conn clear
            set ::err ""
            c profilestyle withdraw -acc $::ps_me -onerror {apply {{m} { set ::err $m }}}
            if {$at} { ps_ok }
            c.conn feed [j iq -type error -id [xsearch [ps_last] -get @id] {
                j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update idletasks
            lappend out [llength [c.conn get_written]] [string match "*withdrawal failed*" $::err]
        }
        set out
    } -result {1 1 2 1}

test profilestyle-the-caps-carry-notify \
    {the caps features ask for the style by +notify} \
    {*}$ps_common -body {
        c.conn clear
        c.conn feed [j iq -type get -from alice@example.com/phone -id d1 {
            j query -ns http://jabber.org/protocol/disco#info
        }]
        expr {"https://ns.another.im/profile-style/0+notify"
            in [xsearch [ps_last] query feature -gather @var]}
    } -result 1

# -- withdraw never widens; refusals told; a removed wallpaper leaves -----

# What was written for the profile style's two nodes: {publish node model},
# {configure node model} or {delete node} each, model the access_model the
# stanza asks ("" for none).
proc ps_wire {} {
    set out {}
    foreach s [c.conn get_written] {
        set model ""
        foreach f [concat [xsearch $s pubsub publish-options x field] \
                [xsearch $s pubsub configure x field]] {
            if {[dict get $f attrs var] eq "pubsub#access_model"} {
                set model [xsearch $f value -get body]
            }
        }
        set node [xsearch $s pubsub publish -get @node]
        if {$node in [list $::ps_NODE $::ps_DATA]} { lappend out [list publish $node $model]; continue }
        set node [xsearch $s pubsub configure -get @node]
        if {$node in [list $::ps_NODE $::ps_DATA]} { lappend out [list configure $node $model]; continue }
        set node [xsearch $s pubsub delete -get @node]
        if {$node in [list $::ps_NODE $::ps_DATA]} { lappend out [list delete $node] }
    }
    return $out
}

# The last stanza written for the profile style's nodes.
proc ps_mine {} {
    set found ""
    foreach s [c.conn get_written] {
        foreach path {{pubsub publish} {pubsub configure} {pubsub delete}} {
            if {[xsearch $s {*}$path -get @node] in [list $::ps_NODE $::ps_DATA]} { set found $s }
        }
    }
    return $found
}

proc ps_mine_ok {} {
    c.conn feed [j iq -type result -id [xsearch [ps_mine] -get @id]]
    update idletasks
}

proc ps_mine_refuse {{cond internal-server-error} {type wait}} {
    c.conn feed [j iq -type error -id [xsearch [ps_mine] -get @id] {
        j error -type $type { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    update idletasks
}

test profilestyle-withdraw-of-a-private-style-only-deletes \
    {a private (whitelist) style is withdrawn by the two owner deletes alone: no publish, no configure, no access model open or presence on the wire} \
    {*}$ps_common -body {
        c profilestyle publish -acc $::ps_me -access private -accent #abc -wallpaper $::ps_img
        ps_ok; ps_ok
        c.conn clear
        set ::got NONE
        c profilestyle withdraw -acc $::ps_me -command {apply {{r} { set ::got $r }}}
        ps_mine_ok
        ps_mine_ok
        list [ps_wire] [c profilestyle get -jid $::ps_me] [expr {$::got eq ""}]
    } -result [list [list [list delete $ps_DATA] [list delete $ps_NODE]] {} 1]

test profilestyle-withdraw-unknown-never-reconfigures \
    {with no style of ours known, withdraw empties the node by a publish without publish-options; a precondition answer never leads to a configure; the deletes follow and nothing asks for access model open} \
    {*}$ps_common -body {
        c.conn clear
        set ::err ""
        c profilestyle withdraw -acc $::ps_me -onerror {apply {{m} { set ::err $m }}}
        set empty [ps_wire]
        c.conn feed [j iq -type error -id [xsearch [ps_mine] -get @id] {
            j error -type modify {
                j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j precondition-not-met -ns http://jabber.org/protocol/pubsub#errors
            }
        }]
        update idletasks
        ps_mine_ok
        ps_mine_ok
        list $empty [ps_wire] $::err
    } -result [list [list [list publish $ps_NODE ""]] \
        [list [list publish $ps_NODE ""] [list delete $ps_DATA] [list delete $ps_NODE]] {}]

test profilestyle-a-refusal-is-told \
    {a publish or a withdraw refused: -onerror hears it and <Failed> tells the op, the condition and the words; nothing is sent again, a minute or an hour on} \
    {*}$ps_common -body {
        set ::ps_failed {}
        tacky listen profilestyle <Failed> {apply {{ev} {
            lappend ::ps_failed [list [dict get $ev -op] [dict get $ev -condition] \
                [string match "*failed: internal-server-error" [dict get $ev -error]]]
        }}}
        set ::err ""
        c.conn clear
        c profilestyle publish -acc $::ps_me -accent #abc -onerror {apply {{m} { lappend ::err $m }}}
        ps_mine_refuse
        c profilestyle withdraw -acc $::ps_me -onerror {apply {{m} { lappend ::err $m }}}
        ps_mine_refuse
        set n [llength [ps_wire]]
        after 50
        update
        list $::ps_failed [llength $::err] $n [llength [ps_wire]]
    } -result {{{publish internal-server-error 1} {withdraw internal-server-error 1}} 2 2 2}

test profilestyle-a-wallpaper-taken-away-leaves-the-server \
    {a publish taking the wallpaper away (a background of pattern, plain or none) writes the style, then deletes the wallpaper's data node, item-not-found counted as done; a publish leaving the wallpaper as it is deletes nothing} \
    {*}$ps_common -body {
        c profilestyle publish -acc $::ps_me -accent #abc -background image -wallpaper $::ps_img
        ps_ok; ps_ok
        c.conn clear
        set ::got NONE
        c profilestyle publish -acc $::ps_me -accent #def
        ps_mine_ok
        set kept [ps_wire]
        c.conn clear
        c profilestyle publish -acc $::ps_me -background plain -wallpaper "" \
            -command {apply {{r} { set ::got $r }}}
        ps_mine_ok
        ps_mine_refuse item-not-found cancel
        list $kept [ps_wire] [expr {$::got eq ""}] [c profilestyle get -jid $::ps_me] \
            [c profilestyle wallpaper -hash $::ps_h]
    } -result [list [list [list publish $ps_NODE open]] \
        [list [list publish $ps_NODE open] [list delete $ps_DATA]] 1 \
        {accent #def access public background plain} {}]

test profilestyle-refresh-of-our-own-says-what-is-there \
    {refresh with our own JID reads our node: a style there is taken with its access word; item-not-found leaves get empty} \
    {*}$ps_common -body {
        c.conn clear
        c profilestyle refresh -acc $::ps_me -jid $::ps_me
        set req [ps_request $::ps_NODE]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] -from $::ps_me {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $::ps_NODE {
                    j item -id current { j style -ns $::ps_NODE -accent #abc -access public }
                }
            }
        }]
        update idletasks
        set one [c profilestyle get -jid $::ps_me]
        c.conn clear
        c profilestyle refresh -acc $::ps_me -jid $::ps_me
        c.conn feed [j iq -type error -id [xsearch [ps_last] -get @id] -from $::ps_me {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        list [xsearch $req -get @to] $one [c profilestyle get -jid $::ps_me]
    } -result [list $ps_me {accent #abc access public} {}]

# -- everyone else's ---------------------------------------------------------

test profilestyle-our-own-from-another-device-is-taken \
    {our own style published by another device is taken with its access word, and its wallpaper fetched at once} \
    {*}$ps_common -body {
        c.conn clear
        c.conn feed [ps_push $::ps_me {-accent #abc -access private} $::ps_img]
        set req [ps_request $::ps_DATA]
        ps_answer $req $::ps_img
        list [dict get [c profilestyle get -jid $::ps_me] access] \
            [expr {[c profilestyle wallpaper -hash $::ps_h] eq $::ps_img}] $::ps_updates
    } -result [list private 1 [list $ps_me $ps_me]]

test profilestyle-a-contact-is-taken-and-its-wallpaper-parked \
    {a contact's style is kept and told at once; its wallpaper waits for `visible`, then lands with <Update>; a contact's access word is not taken} \
    {*}$ps_common -body {
        c.conn clear
        c.conn feed [ps_push alice@example.com {-accent #112233 -access public} $::ps_img]
        set early [ps_request $::ps_DATA]
        set st [c profilestyle get -jid alice@example.com]
        c profilestyle visible -acc $::ps_me -jid alice@example.com
        set req [ps_request $::ps_DATA]
        ps_answer $req $::ps_img
        list $early [dict get $st accent] \
            [dict exists $st access] [xsearch $req -get @to] \
            [expr {[c profilestyle wallpaper -hash $::ps_h] eq $::ps_img}] $::ps_updates
    } -result {{} #112233 0 alice@example.com 1 alice@example.com}

test profilestyle-a-contact-without-wallpaper-is-told-at-once \
    {a style with no wallpaper fetches nothing and is told} \
    {*}$ps_common -body {
        c.conn clear
        c.conn feed [ps_push bob@example.com {-accent #abc}]
        list [ps_request $::ps_DATA] [c profilestyle get -jid bob@example.com] $::ps_updates
    } -result {{} {accent #abc} bob@example.com}

test profilestyle-a-stranger-is-ignored \
    {a style from a bare JID not in the roster is not kept} \
    {*}$ps_common -body {
        c.conn feed [ps_push stranger@example.com {-accent #abc}]
        list [c profilestyle get -jid stranger@example.com] $::ps_updates
    } -result {{} {}}

test profilestyle-values-out-of-their-sets-are-left-out \
    {an accent that is no colour is none, a wallpaper with a url or no SHA-1 is not taken, a contact's access word is not kept; nothing left: no style} \
    {*}$ps_common -body {
        c.conn feed [j message -from alice@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $::ps_NODE {
                    j item -id current {
                        j style -ns $::ps_NODE -access private -accent "#12345g" {
                            j wallpaper -id $::ps_h -type image/jpeg -url https://example.com/w.jpg
                            j wallpaper -id nothex -type image/jpeg
                        }
                    }
                }
            }
        }]
        c.conn feed [ps_push bob@example.com {-accent #ABCDEF}]
        list [c profilestyle get -jid alice@example.com] [c profilestyle get -jid bob@example.com]
    } -result {{} {accent #abcdef}}

test profilestyle-types-are-an-allowlist \
    {publish takes image/png, image/jpeg, image/webp and image/gif (any case) and refuses image/svg+xml or a type with parameters; a contact's svg wallpaper, or a type out of the list, reaches the host as type ""} \
    {*}$ps_common -body {
        set out {}
        foreach t {image/png IMAGE/JPEG image/webp image/gif image/svg+xml image/x;anything image/avif} {
            set code [catch {c profilestyle publish -acc $::ps_me -wallpaper $::ps_img -type $t} msg opts]
            lappend out [expr {$code ? [lindex [dict get $opts -errorcode] 2] : "ok"}]
        }
        foreach t {image/svg+xml {image/jpeg; x=1} image/gif} {
            c.conn feed [j message -from alice@example.com {
                j event -ns http://jabber.org/protocol/pubsub#event {
                    j items -node $::ps_NODE {
                        j item -id current {
                            j style -ns $::ps_NODE -accent #abc {
                                j wallpaper -id $::ps_h -type $t -bytes 9
                            }
                        }
                    }
                }
            }]
            lappend out [dict get [c profilestyle get -jid alice@example.com] wallpaper type]
        }
        set out
    } -result {ok ok ok ok TYPE TYPE TYPE {} {} image/gif}

test profilestyle-bytes-that-are-not-the-image-are-dropped \
    {a wallpaper answer whose SHA-1 is not the announced id stores nothing} \
    {*}$ps_common -body {
        c profilestyle visible -acc $::ps_me -jid alice@example.com
        c.conn clear
        c.conn feed [ps_push alice@example.com {} $::ps_img]
        set ::ps_updates {}
        ps_answer [ps_request $::ps_DATA] $::ps_img2
        list [c profilestyle wallpaper -hash $::ps_h] [c profilestyle wallpaper -hash $::ps_h2] $::ps_updates
    } -result {{} {} {}}

test profilestyle-empty-retract-or-purge-removes-it \
    {an empty style, a retract and a purge each drop a contact's style and its wallpaper's bytes} \
    {*}$ps_common -body {
        c profilestyle visible -acc $::ps_me -jid alice@example.com
        set out {}
        foreach how {empty retract purge} {
            c.conn clear
            c.conn feed [ps_push alice@example.com {-accent #abc} $::ps_img]
            ps_answer [ps_request $::ps_DATA] $::ps_img
            set had [expr {[c profilestyle wallpaper -hash $::ps_h] ne ""}]
            switch $how {
                empty { c.conn feed [ps_push alice@example.com {}] }
                retract {
                    c.conn feed [j message -from alice@example.com {
                        j event -ns http://jabber.org/protocol/pubsub#event {
                            j items -node $::ps_NODE { j retract -id current }
                        }
                    }]
                }
                purge {
                    c.conn feed [j message -from alice@example.com {
                        j event -ns http://jabber.org/protocol/pubsub#event {
                            j purge -node $::ps_NODE
                        }
                    }]
                }
            }
            lappend out $had [c profilestyle get -jid alice@example.com] \
                [c profilestyle wallpaper -hash $::ps_h]
        }
        set out
    } -result {1 {} {} 1 {} {} 1 {} {}}

test profilestyle-refresh-reads-the-node \
    {refresh asks the JID's style node; the answer is taken; item-not-found and forbidden (a private style) are no style; another refusal reaches -onerror and keeps what was known} \
    {*}$ps_common -body {
        set ::got NONE; set ::err ""
        c profilestyle refresh -acc $::ps_me -jid alice@example.com -command {apply {{r} { set ::got $r }}}
        set req [ps_last]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] -from alice@example.com {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $::ps_NODE {
                    j item -id current { j style -ns $::ps_NODE -accent #abc }
                }
            }
        }]
        update idletasks
        set first [list [xsearch $req pubsub items -get @node] [c profilestyle get -jid alice@example.com] $::got]
        c.conn feed [ps_push bob@example.com {-accent #def}]
        foreach {who cond} {alice@example.com forbidden bob@example.com internal-server-error} {
            c profilestyle refresh -acc $::ps_me -jid $who \
                -command {apply {{r} { set ::got $r }}} -onerror {apply {{m} { set ::err $m }}}
            c.conn feed [j iq -type error -id [xsearch [ps_last] -get @id] -from $who {
                j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update idletasks
        }
        list $first [c profilestyle get -jid alice@example.com] \
            [c profilestyle get -jid bob@example.com] [string match *internal-server-error* $::err]
    } -result [list [list $ps_NODE {accent #abc} {}] {} {accent #def} 1]

test profilestyle-the-wire-types-the-style \
    {over the wire, get is a ProfileStyle: the wallpaper's sizes as numbers} \
    {*}$ps_common -body {
        c.conn feed [ps_push alice@example.com {-accent #abc} $::ps_img]
        set m [c profilestyle get -jid alice@example.com]
        ::tacky::core::wire::jsonify convert profilestyle/get $m
    } -match glob -result "*\"accent\":\"#abc\"*\"bytes\":[string length $ps_img]*\"width\":1080*"

cleanupTests
