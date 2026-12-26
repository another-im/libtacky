# How large a received message may be (tacky/xmpp/base/msglimit.tcl, the setting
# message_max_kib; docs/using.md "Large messages"). An ordinary long text is
# what is over the bound here: the bound is set low, never the message made
# heavy.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set ml_env [tacky_env -mock conn -account $acc -bound-jid $acc/res -capture-emit 1 -extra-setup {
    [$::_client cget -owner] setting set -key message_max_kib -value 10
    $::_client setting set -key messages_from_strangers -value 1
}]
set ::ml_long [string repeat "a long letter, " 800]
set ::ml_notice "\[A message here was too large to be read.\]"

proc ml_msg {id body {from alice@example.com/phone} {to user@test.example.com}} {
    j message -type chat -from $from -to $to -id $id {
        j body -body $body
        j origin-id -ns urn:xmpp:sid:0 -id $id
    }
}
proc ml_rows {{chat alice@example.com}} {
    lmap r [$::_client message messagestore rows $chat] {
        if {[dict get $r kind] ne "message"} continue
        set b [dict get $r body]
        list [expr {$b eq $::ml_long ? "long" : $b eq $::ml_notice ? "notice" : $b}] [dict get $r encryption]
    }
}

test message-limit-a-larger-one-is-a-notice \
    {at 10 KiB a text of 12 000 characters is a notice in its place, with its sender and its encryption `unreadable:too-large`, told as any message; the ones beside it are read; under a bound of 20 KiB, and with none, it is read} \
    {*}$ml_env -body {
        $::_client conn feed [ml_msg m1 before]
        $::_client conn feed [ml_msg m2 $::ml_long]
        $::_client conn feed [ml_msg m3 after]
        [$::_client cget -owner] setting set -key message_max_kib -value 20
        $::_client conn feed [ml_msg m4 $::ml_long]
        [$::_client cget -owner] setting set -key message_max_kib -value 0
        $::_client conn feed [ml_msg m5 $::ml_long]
        update
        ml_rows
    } -result {{before {}} {notice unreadable:too-large} {after {}} {long {}} {long {}}}

test message-limit-inside-its-wrapper \
    {a carbon of a long message of ours and an archive result of the peer's: each a notice where the message belongs, the archive's page read on to its end} \
    {*}$ml_env -body {
        $::_client conn feed [j message -from $::acc -to $::acc/res {
            j sent -ns urn:xmpp:carbons:2 { j forwarded -ns urn:xmpp:forward:0 {
                j #as-is [dict replace [ml_msg c1 $::ml_long $::acc/other alice@example.com] ns jabber:client]
            } }
        }]
        update
        set n 0
        set page [lmap b [list one $::ml_long three] {
            set m [::tacky::xmpp::msglimit::take [j message -from $::acc -to $::acc/res {
                j result -ns urn:xmpp:mam:2 -id a[incr n] { j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-12-24T10:00:0${n}Z
                    j #as-is [dict replace [ml_msg r$n $b] ns jabber:client]
                } }
            }] 10]
            xsearch $m result -get node
        }]
        $::_client message CatchupPage [dict create messages $page] ""
        update
        ml_rows
    } -result {{one {}} {notice unreadable:too-large} {three {}} {notice unreadable:too-large}}

test message-limit-counts-no-more-than-the-wire \
    {pure: a message as written, with attributes, namespaces, escaped and non-ASCII text, is never counted larger than its bytes} \
    -body {
        set m [j message -from a@x.example/r -to b@x.example -id "a&b" {
            j body -body "<<< \u0416\u0416\u0416 & 😀 >>>"
            j encrypted -ns urn:example:long:namespace:of:an:element { foreach k {1 2 3 4} { j key -rid $k -body [string repeat x 50] } }
        }]
        set wire [string length [encoding convertto utf-8 [::tacky::core::xml::write $m]]]
        # Over at every bound of a KiB below it, and at none from the wire's own.
        set big [j message { for {set k 0} {$k < 40} {incr k} { j note -ns urn:example:n -n $k -body [string repeat \u0416 400] } }]
        set bytes [string length [encoding convertto utf-8 [::tacky::core::xml::write $big]]]
        list [expr {$wire > 0}] [::tacky::xmpp::msglimit::over $m 10] \
            [::tacky::xmpp::msglimit::over $big [expr {$bytes / 1024 + 1}]] [expr {[::tacky::xmpp::msglimit::over $big 10] > 0}]
    } -result {1 0 0 1}

test message-limit-an-event-is-no-message \
    {a node's news (a sticker pack, a large list) over the size, from a contact's account or in an archive's result, with no type as Prosody sends it: passed on whole, no row; a room's long message in such an event is a notice there; one over the count of elements is dropped, with no notice} \
    {*}$ml_env -body {
        set news [j message -from alice@example.com -to $::acc -id e1 {
            j event -ns http://jabber.org/protocol/pubsub#event { j items -node urn:example:pack { j item -id 1 { j pack -ns urn:example -body $::ml_long } } }
        }]
        set res [j message -from $::acc { j result -ns urn:xmpp:mam:2 -id a1 { j forwarded -ns urn:xmpp:forward:0 { j #as-is $news } } }]
        set room [j message -from r@muc.example.com -id e2 {
            j event -ns http://jabber.org/protocol/pubsub#event { j items -node urn:xmpp:mucsub:nodes:messages { j item -id 1 { j #as-is [ml_msg g1 $::ml_long r@muc.example.com/al $::acc] } } }
        }]
        $::_client conn feed $news
        update
        set out [list [expr {[::tacky::xmpp::msglimit::take $news 10] eq $news}] \
            [expr {[string length [xsearch [::tacky::xmpp::msglimit::take $res 10] result forwarded message event items item pack -get body]] == [string length $::ml_long]}] \
            [dict getdef [xsearch [::tacky::xmpp::msglimit::take $room 10] event items item message -get node] unreadable -] [ml_rows]]
        namespace upvar ::tacky::xmpp::msglimit ELEMENTS E
        set was $E
        try {
            set E 4
            set left [::tacky::xmpp::msglimit::take $news 10]
            lappend out [dict get $left children] [dict exists $left unreadable]
        } finally { set E $was }
    } -result {1 1 unreadable:too-large {} {} 0}

test message-limit-elements-and-what-is-kept \
    {pure: with the count of elements set to six a message of seven is over it and one of six is not, and no bound at 0; what is left has the addresses, the ids and the stamp, not the text; one that says nothing leaves no words, an error none either; a bound under 10 KiB is 10} \
    -body {
        namespace upvar ::tacky::xmpp::msglimit ELEMENTS E
        set was $E
        proc ml_n {n args} {
            j message -type chat -from a@x.example/r -id i1 {*}$args {
                j body -body hi
                j delay -ns urn:xmpp:delay -stamp 2026-12-24T10:00:00Z -body word
                j stanza-id -ns urn:xmpp:sid:0 -id s1 -by x.example
                for {set k 4} {$k < $n} {incr k} { j note -ns urn:example:n }
            }
        }
        try {
            set E 6
            set six [ml_n 6]
            set t [::tacky::xmpp::msglimit::take [ml_n 7] 256]
            set mute [j message -from a@x.example -id i2 { foreach k {1 2 3 4 5 6 7} { j note -ns urn:example:n } }]
            list [expr {[::tacky::xmpp::msglimit::take $six 256] eq $six}] \
                [expr {[::tacky::xmpp::msglimit::take [ml_n 7] 0] eq [ml_n 7]}] \
                [lmap c [dict get $t children] { dict get $c tag }] [dict get $t attrs] [dict get $t unreadable] \
                [xsearch $t stanza-id -ns urn:xmpp:sid:0 -get @id] \
                [dict get [::tacky::xmpp::msglimit::take $mute 256] children] \
                [xsearch [::tacky::xmpp::msglimit::take [ml_n 7 -type error] 256] body -gather body] \
                [::tacky::xmpp::msglimit::over [j message { j body -body [string repeat x 9000] }] 1]
        } finally { set E $was }
    } -result {1 1 {delay stanza-id body} {type chat from a@x.example/r id i1} unreadable:too-large s1 {} {} 0}
