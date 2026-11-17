# The plain methods the schema calls requests answer their caller: each one
# here once took only an iq's own -command, so a tokened call over the wire
# (tacky::core::wire hands it -command and -onerror) waited for a reply that never
# came. check-api's heuristic took that iq's -command for an answer; it now
# looks for a read of the caller's own (tools/api/tcl.py reads_command).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set answers_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup {
    c configure -jid user@test.example.com/res
    set ::ra_got {}
}]

proc ra_cmd {} { list apply {{r} { lappend ::ra_got [list ok $r] }} }
proc ra_err {} { list apply {{m} { lappend ::ra_got [list err $m] }} }

# Answer the last written iq; one with a -to is answered from it.
proc ra_answer {type script} {
    set req [lindex [c.conn get_written] end]
    set attrs [list -type $type -id [xsearch $req -get @id]]
    set from [xsearch $req -get @to]
    if {$from ne ""} { lappend attrs -from $from }
    c.conn feed [uplevel 1 [list j iq {*}$attrs $script]]
}

set ra_forbidden { j error -type cancel { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas } }

test answers-roster-request {roster request answers "" once the roster is stored, and -onerror with a refusal} \
    {*}$answers_common \
    -body {
        c roster request -command [ra_cmd] -onerror [ra_err]
        ra_answer result { j query -ns jabber:iq:roster -ver v1 { j item -jid a@example.com -subscription both } }
        c roster request -command [ra_cmd] -onerror [ra_err]
        ra_answer error $::ra_forbidden
        set ::ra_got
    } -result {{ok {}} {err {Could not fetch the roster: forbidden}}}

test answers-roster-request-unchanged {a versioned roster the server says is unchanged answers too} \
    {*}$answers_common \
    -body {
        c roster request -command [ra_cmd] -onerror [ra_err]
        ra_answer result {}
        set ::ra_got
    } -result {{ok {}}}

test answers-bookmarks-request {bookmarks request answers "" once the list is stored, and -onerror with a refusal} \
    {*}$answers_common \
    -body {
        c bookmarks request -command [ra_cmd] -onerror [ra_err]
        ra_answer result { j pubsub -ns http://jabber.org/protocol/pubsub { j items -node urn:xmpp:bookmarks:1 } }
        c bookmarks request -command [ra_cmd] -onerror [ra_err]
        ra_answer error $::ra_forbidden
        set ::ra_got
    } -result {{ok {}} {err {Could not fetch bookmarks: forbidden}}}

test answers-bookmarks-remove {bookmarks remove answers "" when the server takes the retract, and -onerror when it refuses} \
    {*}$answers_common \
    -body {
        c bookmarks remove -jid a@muc.example.com -leave 0 -command [ra_cmd] -onerror [ra_err]
        ra_answer result {}
        c bookmarks remove -jid b@muc.example.com -leave 0 -command [ra_cmd] -onerror [ra_err]
        ra_answer error $::ra_forbidden
        set ::ra_got
    } -result {{ok {}} {err {Could not remove bookmark for b@muc.example.com: forbidden}}}

test answers-bookmarks-remove-refusal-still-raises {a refused retract with no -onerror raises, as it did} \
    {*}$answers_common \
    -body {
        c bookmarks remove -jid b@muc.example.com -leave 0
        list [catch { ra_answer error $::ra_forbidden } msg] $msg
    } -result {1 {Could not remove bookmark for b@muc.example.com: forbidden}}

test answers-nick-fetch {nick fetch answers with the nick fetched, "" when none is published, and -onerror with a refusal} \
    {*}$answers_common \
    -body {
        c nick fetch -jid alice@example.com -command [ra_cmd] -onerror [ra_err]
        ra_answer result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node http://jabber.org/protocol/nick {
                    j item -id current { j nick -ns http://jabber.org/protocol/nick -body Alice }
                }
            }
        }
        c nick fetch -jid bob@example.com -command [ra_cmd] -onerror [ra_err]
        ra_answer result {}
        c nick fetch -jid carol@example.com -command [ra_cmd] -onerror [ra_err]
        ra_answer error $::ra_forbidden
        set ::ra_got
    } -result {{ok Alice} {ok {}} {err {Could not fetch the nick of carol@example.com: forbidden}}}

test answers-avatar-refresh {avatar refresh answers "" once the metadata is read, and -onerror with a refusal} \
    {*}$answers_common \
    -body {
        c avatar refresh -jid alice@example.com -command [ra_cmd] -onerror [ra_err]
        ra_answer result {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:avatar:metadata { j item -id x { j metadata -ns urn:xmpp:avatar:metadata } }
            }
        }
        c avatar refresh -jid bob@example.com -command [ra_cmd] -onerror [ra_err]
        ra_answer error $::ra_forbidden
        set ::ra_got
    } -result {{ok {}} {err {Could not refresh the avatar of bob@example.com: forbidden}}}

test answers-mam-discoverfields {mam discover_fields answers once the fields are known, and at once when they were} \
    {*}$answers_common \
    -body {
        c mam discover_fields -to room@muc.example.com -command [ra_cmd]
        set before [llength $::ra_got]
        ra_answer result { j query -ns urn:xmpp:mam:2 }
        # A form naming no fulltext field: the room's disco#info is asked
        # for XEP-0431 before the answer (mam.tcl CacheFields).
        ra_answer result { j query -ns http://jabber.org/protocol/disco#info }
        c mam discover_fields -to room@muc.example.com -command [ra_cmd]
        list $before $::ra_got
    } -result {0 {{ok {}} {ok {}}}}

test answers-iq-respond {iq respond answers once the response is written} \
    {*}$answers_common \
    -body {
        set in [j iq -type get -from a@example.com/r -id q1 { j query -ns jabber:iq:version }]
        c iq respond -for $in -payload [j query -ns jabber:iq:version] -command [ra_cmd]
        set out [lindex [c.conn get_written] end]
        list [llength $::ra_got] [xsearch $out -get @id] [xsearch $out -get @type]
    } -result {1 q1 result}

test answers-message-retryupload {message retry_upload answers, an error for an id no row has} \
    {*}$answers_common \
    -body {
        c message retry_upload -chat a@example.com -id no-such-row -command [ra_cmd] -onerror [ra_err]
        set ::ra_got
    } -result {{err {no message no-such-row in a@example.com}}}

test answers-message-sendfile {message send_file of an uploaded url answers once the row is stored, with the row's timestamp} \
    {*}$answers_common \
    -body {
        c message send_file -chat a@example.com -url https://up.example.com/f.png \
            -name f.png -size 4 -mime image/png -command [ra_cmd] -onerror [ra_err]
        set row [lindex [c message messagestore rows a@example.com] 0]
        list [llength $::ra_got] [lindex $::ra_got 0 0] \
            [expr {[lindex $::ra_got 0 1] == [dict get $row timestamp]}]
    } -result {1 ok 1}
