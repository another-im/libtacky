# tacky_schedule (tacky/xmpp/modules/schedule.tcl): scheduled messages,
# https://ns.another.im/schedule/0 (docs/protocol/schedule-0.md), and the sends' -at
# (message.tcl). One client on a mock connection; this file plays the
# account's server as a scheduler (::fs below): it answers disco#info with
# the feature and its limits, holds what is submitted, lists, replaces,
# cancels and releases, and at a release hands the client the copy the
# server would (a sent carbon from the account's bare JID, or the archive's).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set NS https://ns.another.im/schedule/0

namespace eval ::fs {
    variable NS https://ns.another.im/schedule/0
    variable Domain test.example.com
    variable Me user@test.example.com/res
    # id -> {to T type Y at US msg NODE status scheduled|failed error E}
    variable Items {}
    variable Next 0
    # The iq ids answered already.
    variable Answered {}
    # Entities that say they schedule, and their max-horizon.
    variable Schedulers {test.example.com 86400}
    # The next submit is refused so: {condition app-element-or-"" text}.
    variable RefuseNext ""
    # Iqs held unanswered (a scheduler that does not answer yet).
    variable Hold 0
    # Entities other than the account's server that answer disco#info as a
    # plain server (identity server/im) rather than as a gateway.
    variable Plain {}
    # The next submit is taken, but its answer is lost: a transient error
    # comes back instead (the link dropped, the iq timed out).
    variable LoseNext 0
    # 1: the next submit is answered with a bare result, no <scheduled/>.
    variable EmptyNext 0
}

proc ::fs::reset {} {
    set ::fs::Items {}
    set ::fs::Next 0
    set ::fs::Answered {}
    set ::fs::Schedulers {test.example.com 86400}
    set ::fs::RefuseNext ""
    set ::fs::Hold 0
    set ::fs::Plain {}
    set ::fs::LoseNext 0
    set ::fs::EmptyNext 0
}

proc ::fs::answer {iq type {payload ""}} {
    $::_client conn feed [j iq -type $type -id [xsearch $iq -get @id] \
        -from [xsearch $iq -get @to] -to $::fs::Me {
        if {$payload ne ""} { j #as-is $payload }
    }]
}

proc ::fs::refuse {iq cond {app ""} {text ""}} {
    set e [j error -type cancel {
        j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text
        if {$app ne ""} { j #as-is $app }
    }]
    answer $iq error $e
}

# Every iq the client wrote to a scheduler (or an entity it asks), answered
# once each, until nothing new comes.
proc ::fs::serve {} {
    if {$::fs::Hold} return
    set again 1
    while {$again} {
        set again 0
        foreach st [$::_client conn get_written] {
            if {[dict get $st tag] ne "iq"} continue
            set id [xsearch $st -get @id]
            set to [xsearch $st -get @to]
            if {$id in $::fs::Answered} continue
            if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                    && [xsearch $st query -get @node] eq ""
                    && $to ne "" && [string first @ $to] < 0} {
                lappend ::fs::Answered $id
                set again 1
                answer $st result [info_of $to]
                continue
            }
            set el [lindex [xsearch $st * -ns $::fs::NS] 0]
            if {$el eq "" || ![dict exists $::fs::Schedulers $to]} continue
            lappend ::fs::Answered $id
            set again 1
            handle $st $el $to
        }
    }
}

proc ::fs::info_of {entity} {
    j query -ns http://jabber.org/protocol/disco#info {
        if {$entity eq $::fs::Domain || $entity in $::fs::Plain} {
            j identity -category server -type im
        } else {
            j identity -category gateway -type telegram
        }
        if {[dict exists $::fs::Schedulers $entity]} {
            j feature -var https://ns.another.im/schedule/0
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/schedule/0 }
                j field -var max-horizon { j value -body [dict get $::fs::Schedulers $entity] }
                j field -var max-per-chat { j value -body 100 }
                j field -var max-total { j value -body 500 }
                j field -var max-bytes { j value -body 262144 }
            }
        }
    }
}

proc ::fs::handle {iq el entity} {
    switch -- [dict get $el tag] {
        schedule {
            if {$::fs::RefuseNext ne ""} {
                lassign $::fs::RefuseNext cond app text
                set ::fs::RefuseNext ""
                refuse $iq $cond $app $text
                return
            }
            set msg [lindex [xsearch $el forwarded -ns urn:xmpp:forward:0 message] 0]
            set at [ParseTimestamp [xsearch $el -get @at]]
            set sid S[incr ::fs::Next]
            dict set ::fs::Items $sid [dict create to [xsearch $msg -get @to] \
                type [xsearch $msg -get @type] at $at msg $msg status scheduled error ""]
            if {$::fs::LoseNext} {
                set ::fs::LoseNext 0
                set e [j error -type wait {
                    j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas
                }]
                answer $iq error $e
                return
            }
            if {$::fs::EmptyNext} {
                set ::fs::EmptyNext 0
                answer $iq result
                return
            }
            answer $iq result [j scheduled -ns $::fs::NS -id $sid -at [FormatTimestampISO $at]]
        }
        list {
            set with [xsearch $el -get @with]
            answer $iq result [j list -ns $::fs::NS {
                dict for {sid it} $::fs::Items {
                    if {$with ne "" && [jid bare [dict get $it to]] ne $with} continue
                    set m [dict get $it msg]
                    set attrs [list -id $sid -to [jid bare [dict get $it to]] -type [dict get $it type] \
                        -at [FormatTimestampISO [dict get $it at]]]
                    set oid [xsearch $m origin-id -ns urn:xmpp:sid:0 -get @id]
                    if {$oid ne ""} { lappend attrs -origin-id $oid }
                    if {[xsearch $m silent -ns https://ns.another.im/silent/0 -get node] ne ""} {
                        lappend attrs -silent true
                    }
                    if {[dict get $it status] eq "failed"} {
                        lappend attrs -status failed -error [dict get $it error]
                    }
                    j item {*}$attrs {
                        if {$with ne ""} {
                            j forwarded -ns urn:xmpp:forward:0 { j #as-is $m }
                        }
                    }
                }
            }]
        }
        replace {
            set sid [xsearch $el -get @id]
            if {![dict exists $::fs::Items $sid]} { refuse $iq item-not-found; return }
            set at [xsearch $el -get @at]
            if {$at ne ""} { dict set ::fs::Items $sid at [ParseTimestamp $at] }
            set m [lindex [xsearch $el forwarded -ns urn:xmpp:forward:0 message] 0]
            if {$m ne ""} { dict set ::fs::Items $sid msg $m }
            dict set ::fs::Items $sid status scheduled
            answer $iq result
        }
        cancel {
            set sid [xsearch $el -get @id]
            if {![dict exists $::fs::Items $sid]} { refuse $iq item-not-found; return }
            dict unset ::fs::Items $sid
            answer $iq result
        }
        release {
            set sid [xsearch $el -get @id]
            if {![dict exists $::fs::Items $sid]} { refuse $iq item-not-found; return }
            answer $iq result
            release $sid
        }
    }
}

# The server's release: the stored message from the account's bare JID, as
# the sent carbon every resource gets ($how carbon), or only kept for the
# archive ($how archive: answers the archive's <result/>), and the headline.
proc ::fs::release {sid {how carbon}} {
    set it [dict get $::fs::Items $sid]
    dict unset ::fs::Items $sid
    set m [dict get $it msg]
    dict set m attrs from user@test.example.com
    dict set m ns ""
    if {$how eq "carbon"} {
        $::_client conn feed [j message -from user@test.example.com -to $::fs::Me {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 { j #as-is $m }
            }
        }]
    }
    headline [jid bare [dict get $it to]] $sid released
    return $m
}

proc ::fs::headline {with sid what {from test.example.com}} {
    $::_client conn feed [j message -type headline -from $from -to user@test.example.com {
        j changed -ns https://ns.another.im/schedule/0 -with $with -id $sid -what $what
    }]
    serve
}

proc sch_ready {} {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    ::fs::serve
}

proc sch_list {{chat ""}} {
    if {$chat eq ""} { return [tacky schedule list -acc $::acc] }
    tacky schedule list -acc $::acc -chat $chat
}

proc sch_history {jid} {
    dict get [$::_client message messagestore get latest $jid] messages
}

# An async call's answer: {ok VALUE} or {error TEXT}.
proc sch_call {args} {
    set ::_sch_answer ""
    $::_client schedule {*}$args -acc $::acc \
        -command [list apply {{v} { set ::_sch_answer [list ok $v] }}] \
        -onerror [list apply {{e} { set ::_sch_answer [list error $e] }}]
    ::fs::serve
    set ::_sch_answer
}

# The last <schedule/> submit the client wrote.
proc sch_last_submit {} {
    set out ""
    foreach st [$::_client conn get_written] {
        if {[xsearch $st schedule -ns $::NS] ne ""} { set out $st }
    }
    return $out
}

proc sch_written_messages {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "message" && [xsearch $st body -get node] ne ""} { incr n }
    }
    return $n
}

proc sch_events {event} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "schedule" && [lindex $e 1] eq $event} { lappend out [lrange $e 2 end] }
    }
    return $out
}

set sch_env [tacky_env -mock conn -capture-emit 1 -account $acc -extra-setup {
    ::fs::reset
    $::_client omemo set_enabled -jid alice@example.com -value 0
    $::_client omemo set_enabled -jid bob@tg.example -value 0
    foreach j {x@evil.example x@other.example} { $::_client omemo set_enabled -jid $j -value 0 }
}]

set hour [expr {3600 * 1000000}]

test schedule-supported-asks-the-server-and-tells-the-horizon {supported asks the account's server by disco#info and answers its max-horizon as max_at} \
    {*}$sch_env -body {
        sch_ready
        set r [lindex [sch_call supported -chat alice@example.com] 1]
        set now [clock microseconds]
        list [dict get $r supported] [dict get $r reason] \
            [expr {abs([dict get $r max_at] - $now - 86400 * 1000000) < 5000000}]
    } -result {1 {} 1}

test schedule-a-server-without-the-feature-schedules-nothing {a server whose disco#info lacks the feature: supported says unsupported and a send with -at is refused, nothing kept or sent} \
    {*}$sch_env -body {
        set ::fs::Schedulers {}
        sch_ready
        set r [lindex [sch_call supported -chat alice@example.com] 1]
        set n [sch_written_messages]
        set e [catch {tacky message send -acc $acc -chat alice@example.com -body hi \
            -at [expr {[clock microseconds] + $hour}]} msg opts]
        list [dict get $r supported] [dict get $r reason] $e [lrange [dict get $opts -errorcode] 0 1] \
            [expr {[sch_written_messages] - $n}] [llength [sch_list]] \
            [llength [sch_history alice@example.com]]
    } -result {0 unsupported 1 {SCHEDULE UNSUPPORTED} 0 0 0}

test schedule-a-send-at-goes-to-the-scheduler-not-the-stream {a send with -at submits the message (origin-id, body, no chat state) to the server, writes no message, stores nothing in the history, and lists it as scheduled} \
    {*}$sch_env -body {
        sch_ready
        set at [expr {[clock microseconds] + $hour}]
        set n [sch_written_messages]
        set ts [tacky message send -acc $acc -chat alice@example.com -body "good morning" -at $at]
        ::fs::serve
        set st [sch_last_submit]
        set m [lindex [xsearch $st schedule forwarded message] 0]
        set rows [sch_list alice@example.com]
        set row [lindex $rows 0]
        list [xsearch $st -get @to] [expr {[ParseTimestamp [xsearch $st schedule -get @at]] / 1000000 == $at / 1000000}] \
            [xsearch $m -get @to] [xsearch $m body -get body] \
            [expr {[xsearch $m origin-id -ns urn:xmpp:sid:0 -get @id] eq [dict get $row origin_id]}] \
            [xsearch $m active -ns http://jabber.org/protocol/chatstates -get node] \
            [expr {[sch_written_messages] - $n}] [llength [sch_history alice@example.com]] \
            [llength $rows] [dict get $row server_status] [dict get $row schedule_id] \
            [expr {[dict get $row timestamp] == $ts}] [dict get $row is_outgoing] \
            [dict get $row content body] [expr {[dict get $row scheduled_at] / 1000000 == $at / 1000000}]
    } -result {test.example.com 1 alice@example.com {good morning} 1 {} 0 0 1 scheduled S1 1 1 {good morning} 1}

test schedule-changes-are-told-as-changed-events {a scheduled send tells schedule <Changed> with the chat's count} \
    {*}$sch_env -body {
        sch_ready
        tacky message send -acc $acc -chat alice@example.com -body x -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        set evs [sch_events <Changed>]
        list [expr {[llength $evs] >= 1}] [dict get [lindex $evs end] -chat] [dict get [lindex $evs end] -count]
    } -result {1 alice@example.com 1}

test schedule-a-time-past-the-horizon-is-refused-now {an -at past the scheduler's max-horizon is refused at once, nothing kept} \
    {*}$sch_env -body {
        sch_ready
        sch_call supported -chat alice@example.com
        set e [catch {tacky message send -acc $acc -chat alice@example.com -body hi \
            -at [expr {[clock microseconds] + 2 * 86400 * 1000000}]} msg opts]
        list $e [lrange [dict get $opts -errorcode] 0 1] [llength [sch_list]]
    } -result {1 {SCHEDULE TOO_FAR} 0}

test schedule-a-room-needs-a-mucsub-subscription {a room we are not a MUC/Sub subscriber of is refused, and supported says not_subscribed} \
    {*}$sch_env -body {
        sch_ready
        set r [lindex [sch_call supported -chat room@muc.example.com?join] 1]
        set e [catch {tacky message send -acc $acc -chat room@muc.example.com?join -body hi \
            -at [expr {[clock microseconds] + $hour}]} msg opts]
        list [dict get $r supported] [dict get $r reason] $e [lrange [dict get $opts -errorcode] 0 1]
    } -result {0 not_subscribed 1 {SCHEDULE NOT_SUBSCRIBED}}

test schedule-the-release-by-carbon-moves-the-row-into-the-history {the server's release, a sent carbon from our bare JID with the origin-id, makes the scheduled row a sent message of the history and empties the list} \
    {*}$sch_env -body {
        sch_ready
        set ts [tacky message send -acc $acc -chat alice@example.com -body "at seven" \
            -at [expr {[clock microseconds] + $hour}]]
        ::fs::serve
        set before [clock microseconds]
        ::fs::release S1
        set h [sch_history alice@example.com]
        set row [lindex $h 0]
        list [llength $h] [dict get $row content body] [dict get $row is_outgoing] \
            [dict get $row server_status] [expr {[dict get $row timestamp] >= $before}] \
            [llength [sch_list]] [dict get [lindex [sch_events <Changed>] end] -count]
    } -result {1 {at seven} 1 {} 1 0 0}

test schedule-the-release-is-taken-before-any-decryption {a released copy whose payload is an OMEMO ciphertext this device cannot open becomes the row it holds, with its plaintext, and no placeholder} \
    {*}$sch_env -body {
        sch_ready
        tacky message send -acc $acc -chat alice@example.com -body "the plaintext" \
            -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        set oid [dict get [lindex [sch_list] 0] origin_id]
        dict unset ::fs::Items S1
        # The copy as an OMEMO send of ours would come back: sealed, our sid.
        $::_client conn feed [j message -from user@test.example.com -to $::fs::Me {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -to alice@example.com -id $oid {
                        j origin-id -ns urn:xmpp:sid:0 -id $oid
                        j encrypted -ns eu.siacs.conversations.axolotl {
                            j header -sid 4242 {
                                j key -rid 1 -body AAAA
                                j iv -body AAAAAAAAAAAAAAAA
                            }
                            j payload -body AAAAAAAA
                        }
                        j body -body "I sent you an OMEMO encrypted message"
                    }
                }
            }
        }]
        set h [sch_history alice@example.com]
        list [llength $h] [dict get [lindex $h 0] content body] [dict getdef [lindex $h 0] unreadable ""] \
            [llength [sch_list]]
    } -result {1 {the plaintext} {} 0}

test schedule-the-release-from-the-archive-moves-the-row {a release this device missed live comes back in the archive's catch-up and moves the row the same way} \
    {*}$sch_env -body {
        sch_ready
        tacky message send -acc $acc -chat alice@example.com -body "while away" \
            -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        set m [::fs::release S1 archive]
        set stamp [clock format [expr {[clock seconds] - 5}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
        set res [j result -ns urn:xmpp:mam:2 -id arch-1 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp $stamp
                j #as-is $m
            }
        }]
        set v [$::_client message ParseResultNode $res alice@example.com]
        list [dict get $v verdict] [dict get $v msg body] [dict get $v msg server_id] [llength [sch_list]]
    } -result {new {while away} arch-1 0}

test schedule-a-copy-naming-our-id-from-someone-else-is-not-ours {a message from a peer carrying the origin-id of a scheduled row of ours does not take that row} \
    {*}$sch_env -body {
        sch_ready
        tacky message send -acc $acc -chat alice@example.com -body "mine" \
            -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        set oid [dict get [lindex [sch_list] 0] origin_id]
        $::_client conn feed [j message -type chat -from alice@example.com/phone -id $oid {
            j origin-id -ns urn:xmpp:sid:0 -id $oid
            j body -body "forged"
        }]
        set h [sch_history alice@example.com]
        list [llength $h] [dict get [lindex $h 0] content body] [dict get [lindex $h 0] is_outgoing] \
            [llength [sch_list]]
    } -result {1 forged 0 1}

test schedule-another-devices-item-is-listed-on-its-headline {an item another device of ours submitted reaches this one by the headline's re-list, payload and all} \
    {*}$sch_env -body {
        sch_ready
        set at [expr {[clock microseconds] + $hour}]
        dict set ::fs::Items S9 [dict create to alice@example.com type chat at $at status scheduled error "" \
            msg [j message -ns jabber:client -to alice@example.com -type chat -id 777 {
                j origin-id -ns urn:xmpp:sid:0 -id 777
                j silent -ns https://ns.another.im/silent/0
                j body -body "from the phone"
            }]]
        ::fs::headline alice@example.com S9 added
        set row [lindex [sch_list alice@example.com] 0]
        list [dict get $row schedule_id] [dict get $row content body] [dict get $row silent] \
            [dict get $row origin_id] [dict get $row server_status]
    } -result {S9 {from the phone} 1 777 scheduled}

# Until the fix of RV26 L17 a row another device changed was made afresh,
# its timestamp now for an origin-id that is no number (a UUID), so the
# host's handle for it named nothing any more.
test schedule-another-devices-change-keeps-the-rows-timestamp \
    {an item of another device's with a UUID origin-id, changed there, is listed with its new text and the timestamp it had, by which edit still finds it} \
    {*}$sch_env -body {
        sch_ready
        set at [expr {[clock microseconds] + $hour}]
        set oid 3f1c0e9a-7b2d-4e51-9a6f-0c2b8d4e1f00
        foreach {text what} {"from the phone" added "fixed on the phone" changed} {
            dict set ::fs::Items S9 [dict create to alice@example.com type chat at $at status scheduled error "" \
                msg [j message -ns jabber:client -to alice@example.com -type chat -id $oid {
                    j origin-id -ns urn:xmpp:sid:0 -id $oid
                    j body -body $text
                }]]
            ::fs::headline alice@example.com S9 $what
            set row [lindex [sch_list alice@example.com] 0]
            lappend seen [dict get $row timestamp] [dict get $row content body]
            after 2
        }
        set edited [sch_call edit -chat alice@example.com -timestamp [lindex $seen 0] -body "from here"]
        list [expr {[lindex $seen 0] == [lindex $seen 2]}] [lindex $seen 3] [lindex $edited 0]
    } -result {1 {fixed on the phone} ok}

test schedule-a-changed-from-anyone-but-the-scheduler-is-ignored {a <changed/> headline from an entity that is neither our server nor a gateway we are registered with is ignored before anything is asked: no disco#info, no list, to it or to the domains it names} \
    {*}$sch_env -body {
        set ::fs::Schedulers {test.example.com 86400 evil.example 86400}
        sch_ready
        set before [llength [$::_client conn get_written]]
        ::fs::headline alice@example.com S1 added evil.example
        ::fs::headline x@evil.example S1 added evil.example
        ::fs::headline y@elsewhere.example S1 added evil.example
        lmap st [lrange [$::_client conn get_written] $before end] {
            if {[dict get $st tag] ne "iq"} continue
            xsearch $st -get @to
        }
    } -result {}

test schedule-a-ready-lists-every-chat-of-the-account {on <Ready> the module lists the server without `with`, then each chat it holds items for} \
    {*}$sch_env -body {
        set at [expr {[clock microseconds] + $hour}]
        dict set ::fs::Items S5 [dict create to bob@example.net type chat at $at status scheduled error "" \
            msg [j message -ns jabber:client -to bob@example.net -type chat -id 555 {
                j origin-id -ns urn:xmpp:sid:0 -id 555
                j body -body "listed at sign-in"
            }]]
        sch_ready
        lmap r [sch_list] { dict get $r content body }
    } -result {{listed at sign-in}}

test schedule-edit-replaces-the-text-and-the-time {edit sends <replace/> with the new message and time, and the list shows both} \
    {*}$sch_env -body {
        sch_ready
        set ts [tacky message send -acc $acc -chat alice@example.com -body "first words" \
            -at [expr {[clock microseconds] + $hour}]]
        ::fs::serve
        set at2 [expr {[clock microseconds] + 2 * $hour}]
        set a [sch_call edit -chat alice@example.com -timestamp $ts -body "second words" -at $at2]
        set row [lindex [sch_list alice@example.com] 0]
        set it [dict get $::fs::Items S1]
        list $a [dict get $row content body] [expr {[dict get $row scheduled_at] / 1000000 == $at2 / 1000000}] \
            [xsearch [dict get $it msg] body -get body] \
            [expr {[xsearch [dict get $it msg] origin-id -get @id] eq [dict get $row origin_id]}]
    } -result {{ok {}} {second words} 1 {second words} 1}

test schedule-cancel-deletes-it-at-the-scheduler-and-here {cancel sends <cancel/>, and the row is gone, never in the history} \
    {*}$sch_env -body {
        sch_ready
        set ts [tacky message send -acc $acc -chat alice@example.com -body gone \
            -at [expr {[clock microseconds] + $hour}]]
        ::fs::serve
        set a [sch_call cancel -chat alice@example.com -timestamp $ts]
        list $a [dict size $::fs::Items] [llength [sch_list]] [llength [sch_history alice@example.com]]
    } -result {{ok {}} 0 0 0}

test schedule-send-now-releases-it {send_now sends <release/>; the release's copy makes it a sent message} \
    {*}$sch_env -body {
        sch_ready
        set ts [tacky message send -acc $acc -chat alice@example.com -body "right now" \
            -at [expr {[clock microseconds] + $hour}]]
        ::fs::serve
        set a [sch_call send_now -chat alice@example.com -timestamp $ts]
        set h [sch_history alice@example.com]
        list $a [llength $h] [dict get [lindex $h 0] content body] [llength [sch_list]]
    } -result {{ok {}} 1 {right now} 0}

test schedule-a-failed-release-shows-as-failed {an item the server failed to release (blocked) is listed failed with its reason after the headline} \
    {*}$sch_env -body {
        sch_ready
        tacky message send -acc $acc -chat alice@example.com -body blocked \
            -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        dict set ::fs::Items S1 status failed
        dict set ::fs::Items S1 error blocked
        ::fs::headline alice@example.com S1 failed
        set row [lindex [sch_list alice@example.com] 0]
        list [dict get $row server_status] [dict get $row error]
    } -result {failed blocked}

test schedule-a-refused-submit-fails-the-row-with-the-reason {a submit the scheduler refuses (too many) leaves the row failed with the refusal's words} \
    {*}$sch_env -body {
        sch_ready
        set ::fs::RefuseNext [list resource-constraint [j too-many -ns https://ns.another.im/schedule/0] ""]
        tacky message send -acc $acc -chat alice@example.com -body x -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        set row [lindex [sch_list] 0]
        list [dict get $row server_status] [dict get $row error] [dict get $row schedule_id]
    } -result {failed too-many {}}

test schedule-a-result-without-scheduled-fails-the-row {a scheduler's result carrying no <scheduled/> is its bad answer: the row fails with bad-answer and nothing throws out of the stanza dispatcher} \
    {*}$sch_env -body {
        sch_ready
        set ::fs::EmptyNext 1
        set ::__sched_errors {}
        set ::__sched_bg [interp bgerror {}]
        interp bgerror {} [list apply {{m o} { lappend ::__sched_errors $m }}]
        try {
            tacky message send -acc $acc -chat alice@example.com -body x -at [expr {[clock microseconds] + $hour}]
            ::fs::serve
            update
        } finally {
            interp bgerror {} $::__sched_bg
        }
        set row [lindex [sch_list] 0]
        list [dict get $row server_status] [dict get $row error] [dict get $row schedule_id] $::__sched_errors
    } -result {failed {the scheduler answered no id} {} {}}

test schedule-a-redirect-goes-to-the-named-scheduler {a server that passes a gateway's contacts through answers redirect, and the submit goes to the gateway it names, asked afresh} \
    {*}$sch_env -body {
        $::_client roster StoreItem [j item -jid tg.example -subscription both]
        sch_ready
        # The gateway did not say it schedules when this device asked.
        sch_call supported -chat bob@tg.example
        set ::fs::Schedulers {test.example.com 86400 tg.example 31536000}
        set ::fs::RefuseNext [list redirect "" xmpp:tg.example]
        tacky message send -acc $acc -chat bob@tg.example -body hi -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        set tos [lmap st [$::_client conn get_written] {
            if {[xsearch $st schedule -ns $::NS] eq ""} continue
            xsearch $st -get @to
        }]
        set row [lindex [sch_list bob@tg.example] 0]
        list $tos [dict get $row server_status] [dict get $row schedule_id]
    } -result {{test.example.com tg.example} scheduled S1}

test schedule-a-gateway-that-schedules-takes-its-own-contacts {a chat at a gateway the account is registered with (in the roster at both, identity gateway) that advertises the feature is submitted to that gateway, not the account's server} \
    {*}$sch_env -body {
        set ::fs::Schedulers {test.example.com 86400 tg.example 31536000}
        $::_client roster StoreItem [j item -jid tg.example -subscription both]
        sch_ready
        set r [lindex [sch_call supported -chat bob@tg.example] 1]
        tacky message send -acc $acc -chat bob@tg.example -body hi -at [expr {[clock microseconds] + 30 * 86400 * 1000000}]
        ::fs::serve
        list [dict get $r supported] [xsearch [sch_last_submit] -get @to] \
            [dict get [lindex [sch_list bob@tg.example] 0] server_status]
    } -result {1 tg.example scheduled}

test schedule-a-list-without-our-item-in-the-future-means-cancelled {an item another device cancelled is gone from the list here; one whose time has passed waits hidden for its copy} \
    {*}$sch_env -body {
        sch_ready
        set ts1 [tacky message send -acc $acc -chat alice@example.com -body later \
            -at [expr {[clock microseconds] + $hour}]]
        set ts2 [tacky message send -acc $acc -chat alice@example.com -body soon \
            -at [expr {[clock microseconds] + 20000000}]]
        ::fs::serve
        # Elsewhere: S1 cancelled; S2 released while this device was away
        # (its time is moved past to say so).
        dict unset ::fs::Items S1
        dict unset ::fs::Items S2
        set db [[$::_client store] db]
        $db eval {UPDATE scheduled_message SET at_us = 1 WHERE msg LIKE '%soon%'}
        ::fs::headline alice@example.com S1 cancelled
        set states [$db eval {SELECT state FROM scheduled_message ORDER BY at_us}]
        list [llength [sch_list]] $states
    } -result {0 released}

test schedule-a-file-is-uploaded-then-submitted {send_file with -at uploads the file first, then submits the message with its url, never sending it on the stream} \
    {*}$sch_env -body {
        sch_ready
        set f [makeFile "picture bytes" sched.png]
        set ::uploads {}
        mock_rename ::tacky_file upload upload.real
        mock_proc ::tacky_file upload {args} {
            lappend ::uploads $args
        }
        try {
            set ts [tacky message send_file -acc $acc -chat alice@example.com -path $f \
                -at [expr {[clock microseconds] + $hour}]]
            set before [list [llength [sch_last_submit]] [dict get [lindex [sch_list] 0] server_status]]
            set up [lindex $::uploads 0]
            {*}[dict get $up -command] https://up.example/sched.png
        } finally {
            mock_rename ::tacky_file upload {}
            mock_rename ::tacky_file upload.real upload
        }
        ::fs::serve
        set m [lindex [xsearch [sch_last_submit] schedule forwarded message] 0]
        set row [lindex [sch_list] 0]
        list $before [expr {[dict get $up -id] == $ts}] \
            [xsearch $m body -get body] [xsearch $m x -ns jabber:x:oob url -get body] \
            [dict get $row server_status] [dict get $row content type] [sch_written_messages]
    } -result {{0 uploading} 1 https://up.example/sched.png https://up.example/sched.png scheduled media 0}

test schedule-a-files-local-copy-is-a-pending-upload-until-it-is-up {message pending_uploads lists a scheduled file while it uploads and after its upload failed, so a host that trims its outbox keeps it, and not once it is up} \
    {*}$sch_env -body {
        sch_ready
        set f [makeFile "picture bytes" pend.png]
        set ::uploads {}
        mock_rename ::tacky_file upload upload.real
        mock_proc ::tacky_file upload {args} {
            lappend ::uploads $args
        }
        try {
            set ts [tacky message send_file -acc $acc -chat alice@example.com -path $f \
                -at [expr {[clock microseconds] + $hour}]]
            set going [tacky message pending_uploads -acc $acc]
            {*}[dict get [lindex $::uploads 0] -onerror] "HTTP 503"
            set failed [tacky message pending_uploads -acc $acc]
            # send_now uploads it again, and this time it goes up.
            sch_call send_now -chat alice@example.com -timestamp $ts
            {*}[dict get [lindex $::uploads 1] -command] https://up.example/pend.png
        } finally {
            mock_rename ::tacky_file upload {}
            mock_rename ::tacky_file upload.real upload
        }
        ::fs::serve
        set one [lindex $going 0]
        list [llength $going] [dict get $one chat] [expr {[dict get $one timestamp] == $ts}] \
            [expr {[dict get $one path] eq $f}] [dict get $one server_status] \
            [lmap e $failed { dict get $e server_status }] \
            [tacky message pending_uploads -acc $acc]
    } -result {1 alice@example.com 1 1 uploading failed {}}

test schedule-a-chat-with-a-resource-is-never-scheduled {a send with -at to a full JID (a secret chat, a room's private message) is refused UNSUPPORTED} \
    {*}$sch_env -body {
        sch_ready
        set e [catch {tacky message send -acc $acc -chat alice@example.com/phone -body x \
            -at [expr {[clock microseconds] + $hour}]} msg opts]
        list $e [lrange [dict get $opts -errorcode] 0 1]
    } -result {1 {SCHEDULE UNSUPPORTED}}


# -- the audit of 2026-10-26 ----------------------------------------------------

proc sch_iqs_to {entity {from 0}} {
    set out {}
    foreach st [lrange [$::_client conn get_written] $from end] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $entity} {
            lappend out [dict get [lindex [dict get $st children] 0] tag]
        }
    }
    return $out
}

proc sch_submits {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st schedule -ns $::NS] ne ""} { incr n }
    }
    return $n
}

test schedule-a-foreign-domain-that-says-it-schedules-is-no-scheduler {a chat at a domain the account is not registered with is scheduled at the account's server, whatever that domain advertises (identity gateway and the feature): it is never asked, and its <changed/> and lists are ignored (#1)} \
    {*}$sch_env -body {
        set ::fs::Schedulers {test.example.com 86400 evil.example 31536000}
        sch_ready
        set r [lindex [sch_call supported -chat x@evil.example] 1]
        tacky message send -acc $acc -chat x@evil.example -body hi -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        ::fs::headline x@evil.example S1 cancelled evil.example
        list [dict get $r supported] [xsearch [sch_last_submit] -get @to] [sch_iqs_to evil.example] \
            [dict get [lindex [sch_list x@evil.example] 0] server_status]
    } -result {1 test.example.com {} scheduled}

test schedule-a-registered-domain-that-is-no-gateway-is-no-scheduler {a domain in the roster at both that lists the feature but says it is a plain server (another server running the scheduler) is no scheduler for its users' chats: the account's server is (#1)} \
    {*}$sch_env -body {
        set ::fs::Schedulers {test.example.com 86400 other.example 31536000}
        set ::fs::Plain {other.example}
        $::_client roster StoreItem [j item -jid other.example -subscription both]
        sch_ready
        tacky message send -acc $acc -chat x@other.example -body hi -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        set asked [sch_iqs_to other.example]
        list [xsearch [sch_last_submit] -get @to] [expr {"schedule" in $asked || "list" in $asked}]
    } -result {test.example.com 0}

test schedule-a-gateway-at-from-only-is-no-scheduler {a gateway in the roster only at subscription from (not registered: it vouches for nobody) is never asked} \
    {*}$sch_env -body {
        set ::fs::Schedulers {test.example.com 86400 tg.example 31536000}
        $::_client roster StoreItem [j item -jid tg.example -subscription from]
        sch_ready
        tacky message send -acc $acc -chat bob@tg.example -body hi -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        list [xsearch [sch_last_submit] -get @to] [sch_iqs_to tg.example]
    } -result {test.example.com {}}

test schedule-our-server-cannot-speak-for-a-gateways-chat {a <changed/> from our own server about a chat a registered gateway schedules is not the gateway's word: no list of that chat goes anywhere} \
    {*}$sch_env -body {
        set ::fs::Schedulers {test.example.com 86400 tg.example 31536000}
        $::_client roster StoreItem [j item -jid tg.example -subscription both]
        sch_ready
        sch_call supported -chat bob@tg.example
        set before [llength [$::_client conn get_written]]
        ::fs::headline bob@tg.example S1 added test.example.com
        set lists 0
        foreach st [lrange [$::_client conn get_written] $before end] {
            if {[xsearch $st list -ns $::NS] ne ""} { incr lists }
        }
        set lists
    } -result {0}

test schedule-a-redirect-to-a-gateway-we-are-not-registered-with-fails {a redirect naming a domain the account is not registered with is not followed: the row fails, nothing is asked of that domain (#1)} \
    {*}$sch_env -body {
        set ::fs::Schedulers {test.example.com 86400 tg.example 31536000}
        sch_ready
        set ::fs::RefuseNext [list redirect "" xmpp:tg.example]
        tacky message send -acc $acc -chat bob@tg.example -body hi -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        set row [lindex [sch_list bob@tg.example] 0]
        list [sch_iqs_to tg.example] [dict get $row server_status]
    } -result {{} failed}

test schedule-send-now-retries-a-refused-submit {send_now on a row the scheduler refused submits it again (Resubmit writes the msg column), and it is scheduled (#3)} \
    {*}$sch_env -body {
        sch_ready
        set ::fs::RefuseNext [list resource-constraint [j too-many -ns https://ns.another.im/schedule/0] ""]
        set ts [tacky message send -acc $acc -chat alice@example.com -body retry \
            -at [expr {[clock microseconds] + $hour}]]
        ::fs::serve
        set first [dict get [lindex [sch_list] 0] server_status]
        set a [sch_call send_now -chat alice@example.com -timestamp $ts]
        set row [lindex [sch_list] 0]
        list $first $a [sch_submits] [dict get $row server_status] [dict get $row content body] \
            [dict size $::fs::Items]
    } -result {failed {ok {}} 2 scheduled retry 1}

test schedule-edit-of-a-row-never-taken-resubmits-it {an edit of a row whose submit was never taken writes the new text (the msg column) and submits it once the chat's list has answered (#3, #4)} \
    {*}$sch_env -body {
        sch_ready
        set ::fs::LoseNext 1
        set ts [tacky message send -acc $acc -chat alice@example.com -body "old text" \
            -at [expr {[clock microseconds] + $hour}]]
        ::fs::serve
        set ::fs::Items {}
        set a [sch_call edit -chat alice@example.com -timestamp $ts -body "new text"]
        set row [lindex [sch_list] 0]
        list $a [dict get $row content body] [dict get $row server_status] [sch_submits] \
            [lmap {k it} $::fs::Items { xsearch [dict get $it msg] body -get body }]
    } -result {{ok {}} {new text} scheduled 2 {{new text}}}

test schedule-edit-of-a-submit-whose-answer-was-lost-replaces-the-item {an edit of a row whose submit the scheduler took, its answer lost, is not submitted twice: the list takes the item back by origin-id and the new text replaces it there (#4)} \
    {*}$sch_env -body {
        sch_ready
        set ::fs::LoseNext 1
        set ts [tacky message send -acc $acc -chat alice@example.com -body "old text" \
            -at [expr {[clock microseconds] + $hour}]]
        ::fs::serve
        set a [sch_call edit -chat alice@example.com -timestamp $ts -body "new text"]
        set row [lindex [sch_list] 0]
        list $a [dict get $row content body] [dict get $row server_status] [dict get $row schedule_id] \
            [sch_submits] [lmap {k it} $::fs::Items { xsearch [dict get $it msg] body -get body }]
    } -result {{ok {}} {new text} scheduled S1 1 {{new text}}}

test schedule-an-edit-while-the-submit-is-in-flight-reaches-the-scheduler {an edit made while the first submit's answer is still out is put to the item once the answer names it (the item held the old text), and the list read meanwhile does not take the old text back; one submit, one replace (the audit of 2026-10-27 N4, after #4)} \
    {*}$sch_env -body {
        sch_ready
        set ::fs::Hold 1
        set ts [tacky message send -acc $acc -chat alice@example.com -body "meet at 5" \
            -at [expr {[clock microseconds] + $hour}]]
        set a [sch_call edit -chat alice@example.com -timestamp $ts -body "meet at 6"]
        set ::fs::Hold 0
        ::fs::serve
        set row [lindex [sch_list] 0]
        list $a [dict get $row content body] [dict get $row server_status] [dict get $row schedule_id] \
            [sch_submits] [dict size $::fs::Items] [lmap {k it} $::fs::Items { xsearch [dict get $it msg] body -get body }]
    } -result {{ok {}} {meet at 6} scheduled S1 1 1 {{meet at 6}}}

test schedule-a-submit-whose-answer-was-lost-is-not-sent-twice {a submit the scheduler took but whose answer was lost (a transient error) is not submitted again at the next sign-in: the chat's list answers first and its item is the row's by origin-id (#4)} \
    {*}$sch_env -body {
        sch_ready
        set ::fs::LoseNext 1
        tacky message send -acc $acc -chat alice@example.com -body once \
            -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        set waiting [dict get [lindex [sch_list] 0] server_status]
        sch_ready
        set row [lindex [sch_list] 0]
        list $waiting [sch_submits] [dict size $::fs::Items] [dict get $row server_status] \
            [dict get $row schedule_id]
    } -result {pending 1 1 scheduled S1}

test schedule-a-submit-that-never-arrived-goes-at-the-next-sign-in {a submit that never reached the scheduler (no item there) is submitted again once the chat's list has answered (#4)} \
    {*}$sch_env -body {
        sch_ready
        set ::fs::LoseNext 1
        tacky message send -acc $acc -chat alice@example.com -body again \
            -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        set ::fs::Items {}
        sch_ready
        set row [lindex [sch_list] 0]
        list [sch_submits] [dict size $::fs::Items] [dict get $row server_status]
    } -result {2 1 scheduled}

test schedule-an-item-gone-from-the-list-ahead-of-its-time-waits-for-its-copy {an item a list no longer has, its time still ahead (send_now on another device), is kept hidden as released, and its copy moves it into the history (#5)} \
    {*}$sch_env -body {
        sch_ready
        tacky message send -acc $acc -chat alice@example.com -body "sent elsewhere" \
            -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        set m [::fs::release S1 archive]
        ::fs::headline alice@example.com S1 changed
        set db [[$::_client store] db]
        set state [$db eval {SELECT state FROM scheduled_message}]
        set stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
        set res [j result -ns urn:xmpp:mam:2 -id arch-9 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp $stamp
                j #as-is $m
            }
        }]
        set v [$::_client message ParseResultNode $res alice@example.com]
        list $state [llength [sch_list]] [dict get $v verdict] [dict get $v msg body]
    } -result {released 0 new {sent elsewhere}}

test schedule-a-cancel-that-finds-the-item-gone-keeps-the-row-for-its-copy {cancel answered item-not-found (released meanwhile) keeps the row hidden as released, not deleted (#5)} \
    {*}$sch_env -body {
        sch_ready
        set ts [tacky message send -acc $acc -chat alice@example.com -body raced \
            -at [expr {[clock microseconds] + $hour}]]
        ::fs::serve
        dict unset ::fs::Items S1
        set a [sch_call cancel -chat alice@example.com -timestamp $ts]
        set db [[$::_client store] db]
        list $a [$db eval {SELECT state FROM scheduled_message}] [llength [sch_list]]
    } -result {{ok {}} released 0}

test schedule-a-cancelled-headline-drops-the-row {a <changed what='cancelled'/> from the scheduler naming the item drops its row at once (#5)} \
    {*}$sch_env -body {
        sch_ready
        tacky message send -acc $acc -chat alice@example.com -body dropped \
            -at [expr {[clock microseconds] + $hour}]
        ::fs::serve
        dict unset ::fs::Items S1
        ::fs::headline alice@example.com S1 cancelled
        set db [[$::_client store] db]
        $db eval {SELECT COUNT(*) FROM scheduled_message}
    } -result {0}


# -- MLS (mls-0 §5): nothing scheduled goes into a room MLS seals ------------------

set ::sch_room room@muc.example.com
# Rooms whose MLS group seals them (mls seals, mocked) and rooms we are a
# MUC/Sub subscriber of (muc Subscribed, mocked).
set ::sch_sealed {}
proc sch_mls_env {} {
    mock_rename ::tacky_mls seals seals.real
    mock_proc ::tacky_mls seals {chatJid} {
        expr {[regsub {\?join$} $chatJid ""] in $::sch_sealed}
    }
    mock_rename ::tacky_muc Subscribed Subscribed.real
    mock_proc ::tacky_muc Subscribed {roomJid} { return 1 }
    $::_client omemo set_enabled -jid $::sch_room -value 0
}
proc sch_mls_restore {} {
    set ::sch_sealed {}
    mock_rename ::tacky_mls seals {}
    mock_rename ::tacky_mls seals.real seals
    mock_rename ::tacky_muc Subscribed {}
    mock_rename ::tacky_muc Subscribed.real Subscribed
}
proc sch_seal {} {
    lappend ::sch_sealed $::sch_room
    $::_client emit mls <Status> -jid $::sch_room -on 1 -ready 0
    ::fs::serve
}
proc sch_notices {chat} {
    lmap m [sch_history $chat] {
        if {[dict getdef [dict getdef $m content {}] type ""] ne "schedule_cancelled"} continue
        list [dict get $m content count] [dict get $m content reason] [dict get $m content body]
    }
}
proc sch_groupchats {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "message" && [xsearch $st -get @type] eq "groupchat"} { incr n }
    }
    return $n
}

test schedule-a-room-mls-seals-is-never-scheduled {in a room MLS seals, supported says mls and a send with -at (and a silent one) is refused SCHEDULE MLS, nothing kept, submitted or sent; the same room without MLS is scheduled} \
    {*}$sch_env -body {
        sch_mls_env
        try {
            if {![$::_client has mls]} { return skipped }
            sch_ready
            set chat $::sch_room?join
            set plain [lindex [sch_call supported -chat $chat] 1]
            set ::sch_sealed [list $::sch_room]
            set r [lindex [sch_call supported -chat $chat] 1]
            set n [sch_submits]
            set e1 [catch {tacky message send -acc $acc -chat $chat -body hi \
                -at [expr {[clock microseconds] + $hour}]} m1 o1]
            set e2 [catch {tacky message send -acc $acc -chat $chat -body hush -silent 1 \
                -at [expr {[clock microseconds] + $hour}]} m2 o2]
            ::fs::serve
            list [dict get $plain supported] [dict get $r supported] [dict get $r reason] \
                $e1 [lrange [dict get $o1 -errorcode] 0 1] [string match *unencrypted* $m1] \
                $e2 [lrange [dict get $o2 -errorcode] 0 1] \
                [expr {[sch_submits] - $n}] [llength [sch_list $chat]] [sch_groupchats]
        } finally { sch_mls_restore }
    } -result {1 0 mls 1 {SCHEDULE MLS} 1 1 {SCHEDULE MLS} 0 0 0}

test schedule-mls-coming-on-cancels-what-waits-and-says-so {MLS coming on in a room (mls <Status>) cancels its messages at the scheduler, none of them ever released in the clear, and files one schedule_cancelled notice with the count; a chat MLS does not seal keeps its own} \
    {*}$sch_env -body {
        sch_mls_env
        try {
            if {![$::_client has mls]} { return skipped }
            sch_ready
            set chat $::sch_room?join
            tacky message send -acc $acc -chat $chat -body one -at [expr {[clock microseconds] + $hour}]
            tacky message send -acc $acc -chat $chat -body two -silent 1 -at [expr {[clock microseconds] + 2 * $hour}]
            tacky message send -acc $acc -chat alice@example.com -body kept -at [expr {[clock microseconds] + $hour}]
            ::fs::serve
            set before [list [llength [sch_list $chat]] [dict size $::fs::Items]]
            sch_seal
            # MLS says its status again: nothing counted twice.
            $::_client emit mls <Status> -jid $::sch_room -on 1 -ready 1
            ::fs::serve
            set left [lmap {sid it} $::fs::Items { jid bare [dict get $it to] }]
            list $before [lrange [sch_iqs_to test.example.com] end-4 end] $left [llength [sch_list $chat]] \
                [llength [sch_list alice@example.com]] [sch_notices $chat] [sch_groupchats] \
                [dict get [lindex [sch_events <Changed>] end] -count]
        } finally { sch_mls_restore }
    } -result [list {2 3} {schedule schedule schedule cancel cancel} alice@example.com 0 1 \
        {{2 mls {2 scheduled messages were cancelled: they would have been sent unencrypted}}} 0 0]

test schedule-mls-coming-on-while-a-submit-is-out-cancels-it-once-taken {a submit still unanswered when MLS comes on is cancelled as soon as the scheduler answers it, counted once} \
    {*}$sch_env -body {
        sch_mls_env
        try {
            if {![$::_client has mls]} { return skipped }
            sch_ready
            set chat $::sch_room?join
            set ::fs::Hold 1
            tacky message send -acc $acc -chat $chat -body racing -at [expr {[clock microseconds] + $hour}]
            sch_seal
            set during [llength [sch_list $chat]]
            set ::fs::Hold 0
            ::fs::serve
            list $during [dict size $::fs::Items] [llength [sch_list $chat]] [lindex [sch_notices $chat] 0 0] \
                [llength [sch_notices $chat]] [lrange [sch_iqs_to test.example.com] end-1 end]
        } finally { sch_mls_restore }
    } -result {1 0 0 1 1 {schedule cancel}}

test schedule-mls-a-room-with-mls-on-loses-another-devices-items-at-sign-in {an item another device scheduled into a room MLS seals now, found in the scheduler's list at sign-in, is cancelled there before its time, and the notice says so} \
    {*}$sch_env -body {
        sch_mls_env
        try {
            if {![$::_client has mls]} { return skipped }
            set ::sch_sealed [list $::sch_room]
            set m [j message -type groupchat -to $::sch_room -id other-1 {
                j origin-id -ns urn:xmpp:sid:0 -id other-1
                j body -body "from the laptop"
            }]
            dict set ::fs::Items S9 [dict create to $::sch_room type groupchat \
                at [expr {[clock microseconds] + $hour}] msg $m status scheduled error ""]
            sch_ready
            list [dict size $::fs::Items] [llength [sch_list $::sch_room?join]] \
                [lindex [sch_notices $::sch_room?join] 0 0] [sch_groupchats]
        } finally { sch_mls_restore }
    } -result {0 0 1 0}

test schedule-mls-a-row-not-handed-over-is-dropped-at-its-submit {a row still waiting for its scheduler (the account was offline) when its room is sealed is dropped at the submit, never handed over, and the notice says so} \
    {*}$sch_env -body {
        sch_mls_env
        try {
            if {![$::_client has mls]} { return skipped }
            sch_ready
            set chat $::sch_room?join
            set ::fs::LoseNext 1
            tacky message send -acc $acc -chat $chat -body waiting -at [expr {[clock microseconds] + $hour}]
            ::fs::serve
            # The scheduler took nothing (its answer was lost, and it forgot).
            set ::fs::Items {}
            set ::sch_sealed [list $::sch_room]
            set n [sch_submits]
            sch_ready
            list [expr {[sch_submits] - $n}] [llength [sch_list $chat]] [lindex [sch_notices $chat] 0 0]
        } finally { sch_mls_restore }
    } -result {0 0 1}

test schedule-mls-send-now-and-edit-are-refused-once-sealed {send_now and edit of a room's row refuse once MLS seals it (its release would go in the clear), and the row is cancelled} \
    {*}$sch_env -body {
        sch_mls_env
        try {
            if {![$::_client has mls]} { return skipped }
            sch_ready
            set chat $::sch_room?join
            set ts [tacky message send -acc $acc -chat $chat -body later -at [expr {[clock microseconds] + $hour}]]
            ::fs::serve
            # Sealed with no <Status> seen yet (another path turned it on).
            set ::sch_sealed [list $::sch_room]
            set a [sch_call send_now -chat $chat -timestamp $ts]
            set b [sch_call edit -chat $chat -timestamp $ts -body other]
            list [lindex $a 0] [string match *unencrypted* [lindex $a 1]] [lindex $b 0] \
                [dict size $::fs::Items] [llength [sch_list $chat]] [sch_groupchats]
        } finally { sch_mls_restore }
    } -result {error 1 error 0 0 0}
