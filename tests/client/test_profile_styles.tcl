# Tests for the installation setting profile_styles (client.tcl
# profileStyles, ProfileStylesChanged): at 0 the decorative PEP of everyone
# but us -- avatars (XEP-0084 and XEP-0153 vCards), mood, activity, tune and
# the shared items -- is not in our caps' +notify, not asked, not kept and
# not told; ours is as ever. Turned off at run time it drops what was kept
# of others and sends our presence once; on again, the +notify comes back.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require sha1

set ps_me user@test.example.com
set ps_shared https://ns.another.im/shared/0
set ps_decor [list urn:xmpp:avatar:metadata+notify http://jabber.org/protocol/mood+notify \
    http://jabber.org/protocol/activity+notify http://jabber.org/protocol/tune+notify \
    $ps_shared/open+notify $ps_shared/presence+notify $ps_shared/roster+notify \
    $ps_shared/whitelist+notify]

set ps_common [tacky_env -mock conn -account $ps_me -bound-jid $ps_me/res -extra-setup {
    foreach who {alice bob} {
        $::_client roster StoreItem [j item -jid $who@example.com -subscription both]
    }
    set ::ps_events {}
    foreach {mod ev} {avatar <Update> mood <Changed> tune <Changed> activity <Changed>
            shared <Update> status <Changed>} {
        tacky listen $mod $ev [list apply {{mod ev} {
            lappend ::ps_events [list $mod [dict getdef $ev -jid ""] [dict getdef $ev -hash ""] \
                [dict getdef $ev -mood ""] [dict getdef $ev -title ""] \
                [dict getdef $ev -activity ""] [dict getdef $ev -deleted ""] [dict getdef $ev -text ""]]
        }} $mod]
    }
} -extra-cleanup {
    catch {tacky setting set -key profile_styles -value ""}
    unset -nocomplain ::ps_events ::ps_refreshed
}]

# The installation setting to $v (the backend's SettingChanged tells each
# account's client).
proc ps_set {v} { tacky setting set -key profile_styles -value $v }

# Which of the decorative +notify features our caps carry.
proc ps_caps {} {
    set f [dict get [$::_client caps own] features]
    lmap n $::ps_decor { if {$n ni $f} continue; set n }
}

proc ps_pep {from node payload {id current}} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $node { j item -id $id { j #as-is $payload } }
        }
    }
}

proc ps_mood {from mood text} {
    ps_pep $from http://jabber.org/protocol/mood [j mood -ns http://jabber.org/protocol/mood {
        j $mood
        j text -body $text
    }]
}
proc ps_tune {from title} {
    ps_pep $from http://jabber.org/protocol/tune [j tune -ns http://jabber.org/protocol/tune {
        j title -body $title
    }]
}
proc ps_activity {from general} {
    ps_pep $from http://jabber.org/protocol/activity [j activity -ns http://jabber.org/protocol/activity {
        j $general
    }]
}
proc ps_avatar {from hash} {
    ps_pep $from urn:xmpp:avatar:metadata [j metadata -ns urn:xmpp:avatar:metadata {
        j info -id $hash -type image/png -bytes 10 -width 64 -height 64
    }] $hash
}
proc ps_item {from aud key value} {
    ps_pep $from $::ps_shared/$aud [j shared -ns $::ps_shared -ts 5 -type application/json {
        j value -body $value
    }] $key
}

# The iqs written since the last clear, as {to node-or-payload-tag}.
proc ps_iqs {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] ne "iq"} continue
        set node [lindex [xsearch $st pubsub items -get @node] 0]
        if {$node eq ""} { set node [lindex [lmap ch [dict get $st children] {dict get $ch tag}] 0] }
        lappend out [list [xsearch $st -get @to] $node]
    }
    return $out
}

proc ps_presences {} {
    llength [lmap st [$::_client conn get_written] {
        if {[dict get $st tag] ne "presence" || [xsearch $st -get @to] ne ""} continue
        set st
    }]
}

set ps_png "raw\x00png\xffbytes"
set ps_h1 [::sha1::sha1 -hex $ps_png]
set ps_h2 [::sha1::sha1 -hex "another picture"]

test profile-styles-off-takes-the-decorative-notify-out-of-our-caps \
    {profile_styles 0 takes the +notify of avatar metadata, mood, activity, tune and the four shared audiences out of our caps, keeps the others (nick, bookmarks), and sends our presence once; 1 puts them back with one presence more} \
    {*}$ps_common -body {
        $::_client conn fire_state connected
        set out [list [llength [ps_caps]]]
        $::_client conn clear
        ps_set 0
        set f [dict get [$::_client caps own] features]
        lappend out [ps_caps] [ps_presences] \
            [expr {"http://jabber.org/protocol/nick+notify" in $f}] \
            [expr {"urn:xmpp:bookmarks:1+notify" in $f}]
        $::_client conn clear
        ps_set 1
        lappend out [llength [ps_caps]] [ps_presences]
    } -result {8 {} 1 1 1 8 1}

test profile-styles-off-is-read-by-a-client-built-later \
    {a client built while profile_styles is 0 never advertises the decorative +notify} \
    {*}$ps_common -body {
        ps_set 0
        tacky account add -acc late@test.example.com
        set f [dict get [[tacky client late@test.example.com] caps own] features]
        list [lmap n $::ps_decor { if {$n ni $f} continue; set n }] \
            [expr {"http://jabber.org/protocol/nick+notify" in $f}]
    } -result {{} 1}

test profile-styles-off-asks-and-keeps-no-avatar-of-others \
    {with profile_styles 0 a contact's metadata notification, XEP-0153 presence hash, visible mark and refresh ask nothing and keep nothing, a room's ensureVCard asks nothing; our own metadata is still fetched} \
    {*}$ps_common -body {
        ps_set 0
        $::_client avatar visible -jid alice@example.com
        $::_client avatar visible -jid bob@example.com
        $::_client avatar visible -jid $::ps_me
        $::_client conn clear
        set ::ps_events {}
        $::_client conn feed [ps_avatar alice@example.com $::ps_h1]
        $::_client conn feed [j presence -from bob@example.com/phone {
            j x -ns vcard-temp:x:update { j photo -body $::ps_h2 }
        }]
        $::_client avatar visible -jid alice@example.com
        $::_client avatar refresh -jid alice@example.com -command {set ::ps_refreshed}
        $::_client avatar ensureVCard room@muc.example.com
        set out [list [ps_iqs] [$::_client avatar metadata -jid alice@example.com] \
            [$::_client avatar metadata -jid bob@example.com] [info exists ::ps_refreshed] $::ps_events]
        $::_client conn feed [ps_avatar $::ps_me $::ps_h1]
        lappend out [ps_iqs] [dict get [$::_client avatar metadata -jid $::ps_me] hash]
    } -result [list {} {} {} 1 {} [list [list $ps_me urn:xmpp:avatar:data]] $ps_h1]

test profile-styles-off-drops-a-contacts-mood-tune-activity-and-shared-items \
    {with profile_styles 0 a contact's mood, tune, activity and shared item are dropped unread (nothing kept, told or asked); ours are kept} \
    {*}$ps_common -body {
        ps_set 0
        $::_client conn clear
        set ::ps_events {}
        $::_client conn feed [ps_mood alice@example.com happy hi]
        $::_client conn feed [ps_tune alice@example.com Song]
        $::_client conn feed [ps_activity alice@example.com working]
        $::_client conn feed [ps_item alice@example.com presence profile-style {{"accent":"red"}}]
        update idletasks
        set out [list [dict get [$::_client mood get -jid alice@example.com] mood] \
            [dict get [$::_client tune get -jid alice@example.com] active] \
            [dict get [$::_client activity get -jid alice@example.com] activity] \
            [$::_client shared list -jid alice@example.com] [ps_iqs] $::ps_events]
        $::_client conn feed [ps_mood $::ps_me sad mine]
        $::_client conn feed [ps_tune $::ps_me Mine]
        $::_client conn feed [ps_activity $::ps_me relaxing]
        $::_client conn feed [ps_item $::ps_me presence profile-style {{"accent":"blue"}}]
        update idletasks
        lappend out [dict get [$::_client mood get -jid $::ps_me] mood] \
            [dict get [$::_client tune get -jid $::ps_me] title] \
            [dict get [$::_client activity get -jid $::ps_me] activity] \
            [dict get [$::_client shared get -jid $::ps_me -key profile-style] value]
    } -result {{} 0 {} {} {} {} sad Mine relaxing {{"accent":"blue"}}}

test profile-styles-turned-off-forgets-what-was-kept-of-others \
    {turning profile_styles off drops the contacts' avatars, moods, tunes, activities and shared items kept, each told as its change with nothing; ours stay} \
    {*}$ps_common -body {
        $::_client avatar inject -jid alice@example.com -data $::ps_png
        $::_client avatar inject -jid $::ps_me -data "my picture"
        $::_client conn feed [ps_mood alice@example.com happy hi]
        $::_client conn feed [ps_mood $::ps_me sad mine]
        $::_client conn feed [ps_tune alice@example.com Song]
        $::_client conn feed [ps_activity alice@example.com working]
        $::_client conn feed [ps_item alice@example.com presence profile-style {{"accent":"red"}}]
        $::_client conn feed [ps_item $::ps_me presence profile-style {{"accent":"blue"}}]
        update idletasks
        set before [list [dict get [$::_client mood get -jid alice@example.com] mood] \
            [llength [$::_client shared list -jid alice@example.com]]]
        set ::ps_events {}
        ps_set 0
        set told [lsort [lmap e $::ps_events {
            if {[lindex $e 0] eq "status"} continue
            lindex $e 0
        }]]
        list $before $told [$::_client avatar metadata -jid alice@example.com] \
            [$::_client avatar data -hash $::ps_h1] \
            [dict get [$::_client mood get -jid alice@example.com] mood] \
            [dict get [$::_client tune get -jid alice@example.com] active] \
            [dict get [$::_client activity get -jid alice@example.com] activity] \
            [$::_client shared list -jid alice@example.com] \
            [expr {[$::_client avatar metadata -jid $::ps_me] ne ""}] \
            [dict get [$::_client mood get -jid $::ps_me] mood] \
            [llength [$::_client shared list -jid $::ps_me]]
    } -result {{happy 1} {activity avatar mood shared tune} {} {} {} 0 {} {} 1 sad 1}

test profile-styles-off-leaves-a-contacts-status-to-their-presence \
    {a contact's one status is their mood's text while profile styles are shown; turned off, it is their presence <status/>, and a mood they publish then changes nothing} \
    {*}$ps_common -body {
        $::_client conn feed [j presence -from alice@example.com/phone {
            j status -body "at lunch"
            j priority -body 0
        }]
        $::_client conn feed [ps_mood alice@example.com happy "on holiday"]
        update idletasks
        set out [list [dict get [$::_client status get -jid alice@example.com] text] \
            [dict get [$::_client status get -jid alice@example.com] source]]
        ps_set 0
        update idletasks
        lappend out [dict get [$::_client status get -jid alice@example.com] text] \
            [dict get [$::_client status get -jid alice@example.com] source]
        $::_client conn feed [ps_mood alice@example.com sad "back home"]
        update idletasks
        lappend out [dict get [$::_client status get -jid alice@example.com] text]
    } -result {{on holiday} pep {at lunch} presence {at lunch}}

test profile-styles-off-reads-our-own-nodes-after-a-sign-in \
    {with profile_styles 0 the server tells us nothing of our own nodes, so a fresh sign-in reads our own mood, activity and tune (none kept) and our avatar metadata once, and our mood from another device is taken} \
    {*}$ps_common -body {
        ps_set 0
        $::_client conn clear
        $::_client conn fire_ready 0
        update idletasks
        set asked [lsort [lmap q [ps_iqs] {
            if {[lindex $q 1] ni {http://jabber.org/protocol/mood http://jabber.org/protocol/activity
                http://jabber.org/protocol/tune urn:xmpp:avatar:metadata}} continue
            set q
        }]]
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq "http://jabber.org/protocol/mood"} {
                $::_client conn feed [j iq -type result -id [xsearch $st -get @id] -from $::ps_me {
                    j pubsub -ns http://jabber.org/protocol/pubsub {
                        j items -node http://jabber.org/protocol/mood {
                            j item -id current {
                                j mood -ns http://jabber.org/protocol/mood { j calm; j text -body "from the phone" }
                            }
                        }
                    }
                }]
            }
        }
        update idletasks
        list $asked [dict get [$::_client mood get -jid $::ps_me] text]
    } -result [list [list [list $ps_me urn:xmpp:avatar:metadata] {{} http://jabber.org/protocol/activity} \
        {{} http://jabber.org/protocol/mood} {{} http://jabber.org/protocol/tune}] {from the phone}]
