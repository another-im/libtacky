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

cleanupTests
