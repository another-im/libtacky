# A page of the archive against rows the live stream stored a moment before.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
# Openfire stamps its offline copy and its archive's a millisecond apart.
test catchup-page-offline-copies-stamped-beside-the-archive's \
    {two lines from the server's offline store, then the archive's page with both, its stamps a millisecond or two later, earlier, or the same: the chat shows both, now and at the next sign-in} \
    {*}[tacky_env -mock conn -account user@test.example.com -bound-jid user@test.example.com/res -extra-setup {
        $::_client setting set -key messages_from_strangers -value 1
    }] -body {
        set ::acc user@test.example.com
        proc edge_stamp {us} {
            string cat [clock format [expr {$us / 1000000}] -format %Y-%m-%dT%H:%M:%S -gmt 1] [format .%03dZ [expr {$us / 1000 % 1000}]]
        }
        proc edge_msg {who id sid body} {
            j message -ns jabber:client -type chat -from $who/x -to $::acc -id $id {
                j body -body $body
                j origin-id -ns urn:xmpp:sid:0 -id $id
                j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::acc
            }
        }
        set out {}
        # (after the anchor row: a <delay/> below what is known is not taken)
        foreach {who d1 d2} {late@example.com 1000 2000 early@example.com -2000 -1000 same@example.com 0 0} {
            set t [expr {([clock seconds] - 60) * 1000000 + 635730}]
            set u [expr {$t + 603000}]
            set k [lindex [split $who @] 0]
            tacky_catchup_anchor
            $::_client conn fire_interrupted reset
            $::_client conn fire_ready 0
            foreach {id sid body at} [list $k-1 $k-s1 before $t $k-2 $k-s2 after $u] {
                set m [edge_msg $who $id $sid $body]
                dict lappend m children [j delay -ns urn:xmpp:delay -from test.example.com -stamp [edge_stamp $at]]
                $::_client conn feed $m
            }
            update
            set page [lmap {id sid body at} [list $k-1 $k-s1 before [expr {$t + $d1}] $k-2 $k-s2 after [expr {$u + $d2}]] {
                j result -ns urn:xmpp:mam:2 -id $sid { j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp [edge_stamp $at]
                    j #as-is [edge_msg $who $id $sid $body]
                } }
            }]
            foreach round {1 2} {
                tacky_catchup_run [dict create messages $page]
                update
                set got [$::_client message messagestore get latest $who 50]
                lappend out [lmap m [dict get $got messages] { dict get [$::_client message messagestore rowAt $who [dict get $m timestamp]] body }]
            }
        }
        set out
    } -result {{before after} {before after} {before after} {before after} {before after} {before after}}

# A chat with who@example.com by our clock and by the archive's, which writes
# whole seconds or runs a little apart from ours.
namespace eval ::stamps {
    variable who bob@example.com
    proc iso {us} { clock format [expr {$us / 1000000}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1 }
    proc now {} { clock microseconds }
    # A stamp of whole seconds with $ms put to it.
    proc part {stamp ms} { string cat [string range $stamp 0 end-1] .$ms Z }
    # A line as it comes live, or with STAMP from the offline store.
    proc line {body {stamp ""}} {
        variable who
        j message -ns jabber:client -type chat -from $who/x -to $::acc -id id-$body {
            j body -body $body
            j stanza-id -ns urn:xmpp:sid:0 -id sid-$body -by $::acc
            if {$stamp ne ""} { j delay -ns urn:xmpp:delay -from test.example.com -stamp $stamp }
        }
    }
    proc result {body stamp} {
        j result -ns urn:xmpp:mam:2 -id sid-$body { j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp $stamp
            j #as-is [line $body]
        } }
    }
    # Signed in, everything before read; then away and back.
    proc up {} {
        set ::acc user@test.example.com
        tacky_catchup_run {messages {}}
    }
    proc again {} {
        $::_client conn fire_interrupted reset
        $::_client conn fire_ready 0
    }
    proc shown {} {
        variable who
        update
        lmap m [dict get [$::_client message messagestore get latest $who 50] messages] {
            dict get [$::_client message messagestore rowAt $who [dict get $m timestamp]] body
        }
    }
}
set stampsEnv [tacky_env -mock conn -account user@test.example.com -bound-jid user@test.example.com/res -extra-setup {
    $::_client setting set -key messages_from_strangers -value 1
}]

test catchup-stamps-live-line-goes-below-an-archived-one-stamped-after-now \
    {the server's clock two seconds ahead of ours: what comes live after a page of the archive stands below the page's lines} \
    {*}$stampsEnv -body {
        ::stamps::up
        ::stamps::again
        tacky_mam_answer [tacky_account_query] [list [::stamps::result one [::stamps::iso [expr {[::stamps::now] + 3000000}]]]] true
        $::_client conn feed [::stamps::line two]
        $::_client conn feed [::stamps::line three]
        ::stamps::shown
    } -result {one two three}

test catchup-stamps-newest-page-goes-below-the-line-read-live-before-it \
    {a line read live just before the link went, the next ones on the newest page at whole seconds a little before its arrival: they stand below it} \
    {*}$stampsEnv -body {
        ::stamps::up
        $::_client conn feed [::stamps::line one]
        set at [::stamps::iso [expr {[::stamps::now] - 1000000}]]
        ::stamps::again
        tacky_mam_answer [tacky_account_query] [list [::stamps::result two $at] [::stamps::result three $at]] false
        tacky_mam_answer [tacky_account_query] [lmap b {one two three} { ::stamps::result $b $at }] true
        ::stamps::shown
    } -result {one two three}

test catchup-stamps-walk-goes-between-the-line-read-live-and-the-newest-page \
    {the same, the newest page with the last line alone and the walk's two pages with those before it} \
    {*}$stampsEnv -body {
        ::stamps::up
        $::_client conn feed [::stamps::line one]
        set at [::stamps::iso [expr {[::stamps::now] - 1000000}]]
        ::stamps::again
        tacky_mam_answer [tacky_account_query] [list [::stamps::result four $at]] false
        tacky_mam_answer [tacky_account_query] [list [::stamps::result one $at] [::stamps::result two $at]] false
        tacky_mam_answer [tacky_account_query] [list [::stamps::result three $at] [::stamps::result four $at]] true
        ::stamps::shown
    } -result {one two three four}

test catchup-stamps-offline-line-goes-below-the-line-read-live-before-it \
    {what the offline store held came after what was read live before, whatever its stamp, two seconds behind our clock} \
    {*}$stampsEnv -body {
        ::stamps::up
        $::_client conn feed [::stamps::line one]
        set at [::stamps::iso [expr {[::stamps::now] - 2000000}]]
        ::stamps::again
        $::_client conn feed [::stamps::line two $at]
        $::_client conn feed [::stamps::line three $at]
        tacky_mam_answer [tacky_account_query] [lmap b {one two three} { ::stamps::result $b $at }] true
        ::stamps::shown
    } -result {one two three}

# A run the link cut after its peek (Openfire of anotherim-server, a burst while
# we were away): the newest rows are the peek's, and the offline store's come
# from before them.
foreach {run first text} {
    a-first-walk ""  "a new device's first walk"
    a-walk       zero "a walk"
} {
test catchup-stamps-offline-line-goes-above-the-newest-page-of-$run-cut-short \
    "$text: the newest page read and the link dropped before the walk; the offline store's lines from before that page come on the next stream: they stand above it" \
    {*}$stampsEnv -body {
        ::stamps::up
        set at [::stamps::iso [expr {[::stamps::now] - 1000000}]]
        if {$first ne ""} { $::_client conn feed [::stamps::line $first] }
        ::stamps::again
        tacky_mam_answer [tacky_account_query] [list [::stamps::result four [::stamps::part $at 500]] [::stamps::result five [::stamps::part $at 500]]] false
        ::stamps::again
        foreach b {one two three} { $::_client conn feed [::stamps::line $b [::stamps::part $at 400]] }
        tacky_mam_answer [tacky_account_query] [list [::stamps::result five [::stamps::part $at 500]]] false
        tacky_mam_answer [tacky_account_query] [lmap {b f} {one 4 two 4 three 4 four 5 five 5} { ::stamps::result $b [::stamps::part $at ${f}00] }] true
        ::stamps::shown
    } -result [list {*}$first one two three four five]
}

test catchup-stamps-page-goes-above-its-later-line-of-the-same-second \
    {the offline store brought the last line of a second and the page brings all of that second: they stand in the page's order} \
    {*}$stampsEnv -body {
        ::stamps::up
        set at [::stamps::iso [::stamps::now]]
        ::stamps::again
        $::_client conn feed [::stamps::line three $at]
        tacky_mam_answer [tacky_account_query] [lmap b {one two three} { ::stamps::result $b $at }] true
        ::stamps::shown
    } -result {one two three}

unset stampsEnv
namespace delete ::stamps
cleanupTests
