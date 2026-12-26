# Unit tests for tacky_notify
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com

# The delay only exists to lose a race with the user reading a live
# arrival; zero it so tests don't wait on the event loop.
set notify_common [tacky_env -mock conn -account $acc -extra-setup {
    [$::_client cget -owner] setting set -key notify_delay_ms -value 0
    set ::alerts {}
    tacky listen notify <Notify> {apply {{ev} {
        lappend ::alerts [list [dict get $ev -jid] [dict get $ev -mention] \
            [dict get $ev -unread] [dict get $ev -nick] [dict get $ev -body]]
    }}}
}]

# Helper: an inbound 1:1 message.
proc notify_incoming {body {id m1}} {
    $::_client conn feed [j message -type chat -id $id \
        -from alice@example.com/phone {
            j body -body $body
        }]
}

# Helper: an inbound room message from another occupant.
# A body that opens with "me" or "@me" (our nick in these tests) marks
# that span as a XEP-0372 mention of room/me, as a client's picker sends
# it: our nick in plain text is no mention (libtacky#55).
proc notify_room_message {room nick body {id r1}} {
    set end 0
    if {[regexp {^@?me(?=\W|$)} $body m]} { set end [string length $m] }
    $::_client conn feed [j message -type groupchat -id $id \
        -from $room/$nick {
            j body -body $body
            if {$end} {
                j reference -ns urn:xmpp:reference:0 -type mention -begin 0 -end $end \
                    -uri xmpp:$room/me
            }
        }]
}

# Helper: join a room - send it, then feed the self-presence that makes muc
# emit <Joined>, so my_nick resolves for mention detection.
proc notify_join {room nick} {
    $::_client muc join -jid $room -nick $nick
    $::_client conn feed [j presence -from $room/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
}

# Helper: local timestamp of a chat's newest stored message.
proc notify_newest_ts {jid} {
    set res [$::_client message messagestore get latest $jid]
    return [dict get [lindex [dict get $res messages] end] timestamp]
}

# Helper: just the chat jids that alerted.
proc notify_jids {} {
    return [lmap a $::alerts {lindex $a 0}]
}

test notify-incoming-alerts {an inbound 1:1 message alerts} \
    {*}$notify_common -body {
        notify_incoming "hello"
        notify_jids
    } -result {alice@example.com}

test notify-service-notice-is-no-alert {a service message from the chat (service-0 §4: never unread, never notified) raises no <Notify>; the message before it does} \
    {*}$notify_common -body {
        notify_incoming "see you at 8" s0
        $::_client conn feed [j message -type chat -id s1 -from alice@example.com {
            j body -body {Alice pinned "see you at 8"}
            j service -ns https://ns.another.im/service/0 -kind pin -actor alice@example.com
            j fallback -ns urn:xmpp:fallback:0 -for https://ns.another.im/service/0
        }]
        list [lmap a $::alerts {lindex $a 4}] \
             [dict get [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] end] content type]
    } -result {{{see you at 8}} service}

test notify-carries-the-message-ids {<Notify> names the message's origin-id and its archive id, which a push's summary names too} \
    {*}$notify_common -body {
        set ::ids {}
        tacky listen notify <Notify> {apply {{ev} {
            lappend ::ids [dict get $ev -id] [dict get $ev -server_id]
        }}}
        $::_client conn feed [j message -type chat -id m7 -from alice@example.com/phone {
            j body -body "hi"
            j origin-id -ns urn:xmpp:sid:0 -id orig-7
            j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com -id arch-7
        }]
        set ::ids
    } -result {orig-7 arch-7}

test notify-sealed-notice-carries-the-message-ids {the call tier's notice (callinbox notice) names the id and the stanza-id of our archive, or the room's, and never a foreign one} \
    -body {
        set chat [j message -type chat -id m8 -from alice@example.com/phone {
            j body -body "hi"
            j stanza-id -ns urn:xmpp:sid:0 -by alice@example.com -id forged
            j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com -id arch-8
        }]
        set room [j message -type groupchat -id r9 -from room@conf.example.com/bob {
            j body -body "hi"
            j origin-id -ns urn:xmpp:sid:0 -id orig-9
            j stanza-id -ns urn:xmpp:sid:0 -by room@conf.example.com -id room-9
        }]
        set bare [j message -type chat -from alice@example.com/phone { j body -body "hi" }]
        lmap s [list $chat $room $bare] {
            set n [::tacky::callinbox::notice $s user@test.example.com/res ""]
            list [dict get $n id] [dict get $n server_id]
        }
    } -result {{m8 arch-8} {orig-9 room-9} {{} {}}}

# An XEP-0447 share of a file of $mime, $length ms long ("" for none).
proc notify_share {id mime {length ""} {inline 0} {extra {}}} {
    j message -type chat -id $id -from alice@example.com/phone {
        j body -body https://up.example.com/$id
        j file-sharing -ns urn:xmpp:sfs:0 {*}[if {$inline} {list -disposition inline}] {
            j file -ns urn:xmpp:file:metadata:0 {
                j media-type -body $mime
                j name -body $id
                j size -body 10
                if {$length ne ""} { j length -body $length }
            }
            j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://up.example.com/$id }
        }
        foreach e $extra { j #as-is $e }
    }
}
proc notify_files {} {
    list [notify_share f1 image/jpeg] [notify_share f2 video/mp4 61000] [notify_share f3 audio/ogg 4200 1] \
        [notify_share f4 application/pdf 5] [notify_share f5 image/png "" 0 [list [j spoiler -ns urn:xmpp:spoiler:0]]] \
        [j message -type chat -id f6 -from alice@example.com/phone { j body -body words }]
}
proc notify_file_of {ev} { list [dict getdef $ev -file_kind none] [dict getdef $ev -file_duration none] }

test notify-sealed-says-the-kind-of-a-clear-file {the call tier's notice names the file of a clear message as <Notify> does, and says nothing of what stands beside an encrypted one} \
    -body {
        set enc [notify_share e1 audio/ogg 4200 1 [list [j encrypted -ns eu.siacs.conversations.axolotl { j payload -body AAAA }]]]
        lmap s [concat [notify_files] [list $enc]] {
            dict getdef [::tacky::callinbox::notice $s user@test.example.com/res ""] file {}
        }
    } -result {{-file_kind picture} {-file_kind video -file_duration 61000} {-file_kind voice -file_duration 4200} {-file_kind file} {} {} {}}

test notify-sealed-captcha-challenge-is-no-notice {a room's XEP-0158 challenge kept by the call tier tells nothing: it named the room as a person's chat (since 1.2.15)} \
    -body {
        set ch [j message -id c1 -from discuss@conference.example.com -to user@test.example.com/res {
            j body -body "Your subscription request and/or messages to discuss@conference.example.com have been blocked. To unblock your subscription request, solve the proof of work"
            j no-store -ns urn:xmpp:hints
            j captcha -ns urn:xmpp:captcha {
                j x -ns jabber:x:data -type form {
                    j field -type hidden -var FORM_TYPE { j value -body urn:xmpp:captcha }
                }
            }
        }]
        set plain [j message -id c2 -from discuss@conference.example.com -to user@test.example.com/res {
            j body -body "hello"
        }]
        list [::tacky::callinbox::notice $ch user@test.example.com/res ""] \
            [dict get [::tacky::callinbox::notice $plain user@test.example.com/res ""] kind]
    } -result {{} chat}

test notify-own-send-silent {our own message never alerts} \
    {*}$notify_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        notify_jids
    } -result {}

test notify-muted-chat-silent {a muted 1:1 chat does not alert} \
    {*}$notify_common -body {
        tacky notify set -acc $acc -chat alice@example.com -muted 1
        notify_incoming "hello"
        notify_jids
    } -result {}

test notify-already-read-silent {a message behind the watermark never alerts} \
    {*}$notify_common -body {
        notify_incoming "first"
        set ts [notify_newest_ts alice@example.com]
        tacky message mark_own_read -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com $ts]
        set ::alerts {}
        notify_incoming "second" m2
        tacky message mark_own_read -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com [notify_newest_ts alice@example.com]]
        set ::alerts {}
        # Re-announcing a watermark we already passed changes nothing.
        tacky message mark_own_read -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com $ts]
        notify_jids
    } -result {}

test notify-read-cancels-pending {reading inside the delay window cancels the alert} \
    {*}$notify_common -body {
        [$::_client cget -owner] setting set -key notify_delay_ms -value 5000
        notify_incoming "hello"
        tacky message mark_own_read -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com [notify_newest_ts alice@example.com]]
        notify_jids
    } -result {}

test notify-looking-silent {a chat the user is looking at never alerts, read or not} \
    {*}$notify_common -body {
        tacky chats show -acc $acc -jid alice@example.com
        notify_incoming "hello"
        list [notify_jids] [dict get \
            [tacky message own_read -acc $acc -chat alice@example.com] unread]
    } -result {{} 1}

test notify-shown-inactive-alerts {a shown chat in an app in the background still alerts} \
    {*}$notify_common -body {
        tacky chats show -acc $acc -jid alice@example.com
        tacky conn set_active -acc $acc -active 0
        notify_incoming "hello"
        notify_jids
    } -result {alice@example.com}

test notify-hidden-alerts {hiding the chat lets its messages alert again} \
    {*}$notify_common -body {
        tacky chats show -acc $acc -jid alice@example.com
        tacky chats hide -acc $acc -jid alice@example.com
        notify_incoming "hello"
        notify_jids
    } -result {alice@example.com}

test notify-looking-cancels-pending {showing the chat inside the delay window cancels the alert} \
    {*}$notify_common -body {
        [$::_client cget -owner] setting set -key notify_delay_ms -value 1
        notify_incoming "hello"
        tacky chats show -acc $acc -jid alice@example.com
        after 20 {set ::waited 1}
        vwait ::waited
        notify_jids
    } -result {}

test notify-unread-count-rides-alert {the alert carries the chat's unread total} \
    {*}$notify_common -body {
        notify_incoming "one" m1
        notify_incoming "two" m2
        lmap a $::alerts {lindex $a 2}
    } -result {1 2}

# Rooms default to muted, so only a nick match gets through.
test notify-room-default-mentions-only {ordinary room traffic is silent} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        notify_room_message room@conf.example.com bob "good morning all"
        notify_jids
    } -result {}

test notify-room-mention-alerts {a room message naming our nick alerts} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        notify_room_message room@conf.example.com bob "me: are you there?"
        list [notify_jids] [lindex [lindex $::alerts 0] 1]
    } -result {room@conf.example.com?join 1}

# An invite sits in a room we are not in, which is muted by default; it is
# addressed to us, so it alerts as a mention would.
test notify-room-invite-alerts {an invite relayed by a room alerts} \
    {*}$notify_common -body {
        $::_client conn feed [j message -from room@conf.example.com -to $::acc {
            j x -ns http://jabber.org/protocol/muc#user {
                j invite -from bob@example.com/phone
            }
            j body -body "bob invites you"
        }]
        list [notify_jids] [lindex [lindex $::alerts 0] 1]
    } -result {room@conf.example.com?join 1}

# ejabberd writes the room's password into a relayed invite's body
# (interop vm/batch-2, issue 28): the alert reads our words, not that.
test notify-room-invite-no-password {an invite's alert text carries no room password} \
    {*}$notify_common -body {
        $::_client conn feed [j message -from room@conf.example.com -to $::acc {
            j x -ns http://jabber.org/protocol/muc#user {
                j invite -from bob@example.com/phone
                j password -body s3cret
            }
            j body -body "bob@example.com/phone invites you to the room room@conf.example.com, the password is 's3cret'"
        }]
        lindex [lindex $::alerts 0] 4
    } -result {bob@example.com invites you to the room room@conf.example.com}

test notify-carries-room-nick {a room notification names the occupant who spoke} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        tacky notify set -acc $acc -chat room@conf.example.com?join -muted 0
        notify_room_message room@conf.example.com bob "good morning all"
        lindex [lindex $::alerts 0] 3
    } -result {bob}

test notify-carries-contact-name {a 1:1 notification names the contact} \
    {*}$notify_common -body {
        $::_client roster StoreItem \
            [j item -jid alice@example.com -name "Alice R" -subscription both]
        notify_incoming "hello"
        lindex [lindex $::alerts 0] 3
    } -result {Alice R}

test notify-me-localpart {a 1:1 /me from a peer with no name reads by the local part, nick and body (since 1.2.17)} \
    {*}$notify_common -body {
        notify_incoming "/me bites"
        lrange [lindex $::alerts 0] 3 4
    } -result {alice {* alice bites}}

test notify-me-contact-name {a 1:1 /me from a named contact reads by the name} \
    {*}$notify_common -body {
        $::_client roster StoreItem \
            [j item -jid alice@example.com -name "Alice R" -subscription both]
        notify_incoming "/me bites"
        lrange [lindex $::alerts 0] 3 4
    } -result {{Alice R} {* Alice R bites}}

test notify-me-room-nick {a room /me keeps the nick} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        tacky notify set -acc $acc -chat room@conf.example.com?join -muted 0
        notify_room_message room@conf.example.com bob "/me waves"
        lrange [lindex $::alerts 0] 3 4
    } -result {bob {* bob waves}}

test notify-carries-body {the alert carries the message text} \
    {*}$notify_common -body {
        notify_incoming "are you around later?"
        lindex [lindex $::alerts 0] 4
    } -result {are you around later?}

# A body that reads as a number is still the text: expr's ?: answered
# 0x10 as 16 and an EVM address as its decimal value, and threw on NaN.
set notify_numeric_bodies {0x10 1e5 0b101 0o7 007 NaN Inf 1.50 { 42 } 0xb0fe05a77cd019554564bb6fff3b3c90d7370ea3}

test notify-numeric-body-verbatim {a body that reads as a number alerts as its text} \
    {*}$notify_common -body {
        set i 0
        foreach body $::notify_numeric_bodies {
            notify_incoming $body m[incr i]
        }
        lmap a $::alerts {lindex $a 4}
    } -result $notify_numeric_bodies

test notify-room-mentions-off-silent {mentions=0 silences even a nick match} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        tacky notify set -acc $acc -chat room@conf.example.com?join -mentions 0
        notify_room_message room@conf.example.com bob "me: hello"
        notify_jids
    } -result {}

test notify-room-unmuted-alerts-all {an unmuted room alerts on ordinary traffic} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        tacky notify set -acc $acc -chat room@conf.example.com?join -muted 0
        notify_room_message room@conf.example.com bob "good morning all"
        notify_jids
    } -result {room@conf.example.com?join}

# Catch-up: messages that landed while we were away. Stored directly and
# settled by hand - the MAM machinery that produces <CatchupDone> is covered
# in test_message.tcl; what matters here is the sweep it triggers.
proc notify_store_unread {jid count} {
    set base [clock microseconds]
    set msgs {}
    for {set i 0} {$i < $count} {incr i} {
        lappend msgs [dict create \
            timestamp [expr {$base + $i}] chat_jid $jid \
            from_jid $jid/phone body "backlog $i" \
            server_id "" own_id "" raw_xml "" server_status ""]
    }
    $::_client message messagestore store $msgs
}

proc notify_catchup_done {jid} {
    $::_client bus publish message:<CatchupDone> -jid $jid -count 0
}

# A fresh stream whose XEP-0490 fetch is still out: the backlog a catch-up
# brought is held until the node answers (the owner's report, 2026-12-08:
# ejabberd answered the archive walk first, and 62 messages the laptop had
# read alerted on the phone as 62 unread). Rows with stanza-ids by our
# account, stored after the ready (notify_floor).
proc notify_fresh_backlog {jid count} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
    set base [clock microseconds]
    set msgs {}
    for {set i 0} {$i < $count} {incr i} {
        lappend msgs [dict create \
            timestamp [expr {$base + 1000 + $i}] chat_jid $jid \
            from_jid $jid/phone body "backlog $i" \
            server_id s$i own_id "" raw_xml "" server_status ""]
    }
    $::_client message messagestore store $msgs
}

# The answer to the ready's fetch of the node: $jid read up to $sid.
proc notify_mds_answer {jid sid} {
    set id ""
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq "urn:xmpp:mds:displayed:0"} { set id [xsearch $st -get @id] }
    }
    $::_client iq feed [j iq -type result -id $id -from $::acc {
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node urn:xmpp:mds:displayed:0 {
                j item -id $jid {
                    j displayed -ns urn:xmpp:mds:displayed:0 {
                        j stanza-id -ns urn:xmpp:sid:0 -id $sid -by $::acc
                    }
                }
            }
        }
    }]
}

test notify-catchup-waits-for-the-read-points {a backlog settled before the node's answer alerts nothing while the fetch is out, and nothing once the answer reads the chat through} \
    {*}$notify_common -body {
        notify_fresh_backlog alice@example.com 3
        notify_catchup_done alice@example.com
        set held [llength $::alerts]
        notify_mds_answer alice@example.com s2
        list $held [llength $::alerts] \
            [dict get [$::_client message own_read -chat alice@example.com] unread]
    } -result {0 0 0}

test notify-catchup-after-the-read-points-tells-the-rest {the node read the chat part way: once it answers, what lies past its read point alerts, carrying that count} \
    {*}$notify_common -body {
        notify_fresh_backlog alice@example.com 3
        notify_catchup_done alice@example.com
        notify_mds_answer alice@example.com s0
        list [llength $::alerts] [lsort -unique [lmap a $::alerts {lindex $a 2}]] \
            [lmap a $::alerts {lindex $a 4}]
    } -result {2 2 {{backlog 1} {backlog 2}}}

test notify-catchup-read-points-error-releases {a fetch the server refuses (no node yet) releases the held backlog} \
    {*}$notify_common -body {
        notify_fresh_backlog alice@example.com 3
        notify_catchup_done alice@example.com
        set held [llength $::alerts]
        set id ""
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq "urn:xmpp:mds:displayed:0"} { set id [xsearch $st -get @id] }
        }
        $::_client iq feed [j iq -type error -id $id -from $::acc {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list $held [llength $::alerts]
    } -result {0 3}

test notify-catchup-read-points-never-answered {a fetch that never answers holds the backlog ReadPointsWaitMs at most} \
    {*}$notify_common -body {
        set waitMs $::tacky_notify::ReadPointsWaitMs
        set ::tacky_notify::ReadPointsWaitMs 50
        try {
            notify_fresh_backlog alice@example.com 3
            notify_catchup_done alice@example.com
        } finally {
            set ::tacky_notify::ReadPointsWaitMs $waitMs
        }
        set held [llength $::alerts]
        after 200 { set ::_waited 1 }
        vwait ::_waited
        list $held [llength $::alerts]
    } -result {0 3}

test notify-catchup-alerts {a backlog alerts once settled, carrying the true total} \
    {*}$notify_common -body {
        notify_store_unread alice@example.com 3
        notify_catchup_done alice@example.com
        list [llength $::alerts] [lindex [lindex $::alerts end] 2]
    } -result {3 3}

test notify-catchup-alert-covers-the-words-of-a-spoiler-span {a backlog message with a spoiler over some of its words alerts with them out of sight; a file's caption with one is covered whole} \
    {*}$notify_common -body {
        set ts [clock microseconds]
        $::_client message messagestore store [list \
            [dict create timestamp $ts chat_jid alice@example.com \
                from_jid alice@example.com/phone body "ending: the butler did it" \
                spans {{kind spoiler begin 8 end 25}} \
                server_id "" own_id "" raw_xml "" server_status ""] \
            [dict create timestamp [expr {$ts + 1}] chat_jid alice@example.com \
                from_jid alice@example.com/phone \
                body "https://up.example.com/a.jpg the butler" \
                attachments {{url https://up.example.com/a.jpg mime image/jpeg}} \
                spans {{kind spoiler begin 29 end 39}} \
                server_id "" own_id "" raw_xml "" server_status ""]]
        notify_catchup_done alice@example.com
        lmap a $::alerts {lindex $a 4}
    } -result [list "ending: \u2588\u2588\u2588" \u2588\u2588\u2588]

test notify-says-the-kind-of-a-file {<Notify> names the message's file by a fixed word and its running time in milliseconds, live and after a catch-up, and says nothing of a spoiler's or of a message with none} \
    {*}$notify_common -body {
        set ::files {}
        tacky listen notify <Notify> {apply {{ev} { lappend ::files [notify_file_of $ev] }}}
        foreach m [notify_files] { $::_client conn feed $m }
        set live $::files
        # The same from an archive's walk, by the sweep of the unread rows.
        set ::files {}
        set ts [clock microseconds]
        set i 0
        $::_client message messagestore store [lmap att {
            {url https://up.example.com/a.jpg mime image/jpeg}
            {url https://up.example.com/b.ogg mime audio/ogg kind voice duration 4200}
            {url https://up.example.com/c.bin mime application/zip}
        } {
            dict create timestamp [expr {$ts + [incr i]}] chat_jid bob@example.com from_jid bob@example.com/phone \
                body [dict get $att url] attachments [list $att] server_id "" own_id "" raw_xml "" server_status ""
        }]
        notify_catchup_done bob@example.com
        list $live $::files
    } -result {{{picture none} {video 61000} {voice 4200} {file none} {none none} {none none}} {{picture none} {voice 4200} {file none}}}

test notify-catchup-looking-silent {a backlog for a chat being looked at stays quiet} \
    {*}$notify_common -body {
        tacky chats show -acc $acc -jid alice@example.com
        notify_store_unread alice@example.com 3
        notify_catchup_done alice@example.com
        llength $::alerts
    } -result 0

test notify-catchup-carries-body {a backlog alert carries its message text} \
    {*}$notify_common -body {
        notify_store_unread alice@example.com 3
        notify_catchup_done alice@example.com
        lmap a $::alerts {lindex $a 4}
    } -result {{backlog 0} {backlog 1} {backlog 2}}

test notify-catchup-numeric-body-verbatim {a backlog body that reads as a number alerts as its text} \
    {*}$notify_common -body {
        set base [clock microseconds]
        set msgs {}
        foreach body $::notify_numeric_bodies {
            lappend msgs [dict create timestamp [incr base] \
                chat_jid alice@example.com from_jid alice@example.com/phone \
                body $body server_id "" own_id "" raw_xml "" server_status ""]
        }
        $::_client message messagestore store $msgs
        notify_catchup_done alice@example.com
        lmap a $::alerts {lindex $a 4}
    } -result $notify_numeric_bodies

# The stored body of an attachment send is the URL itself, which is not
# something to put in front of the user.
test notify-catchup-attachment-body-empty {an attachment backlog alerts with no text} \
    {*}$notify_common -body {
        set url https://files.example.com/cat.png
        $::_client message messagestore store [list [dict create \
            timestamp [clock microseconds] chat_jid alice@example.com \
            from_jid alice@example.com/phone body $url \
            attachments [list [dict create url $url type image \
                name cat.png size 12 mime image/png]] \
            server_id "" own_id "" raw_xml "" server_status ""]]
        notify_catchup_done alice@example.com
        lindex [lindex $::alerts 0] 4
    } -result {}

test notify-catchup-caps-burst {a large backlog is capped, but the total is not} \
    {*}$notify_common -body {
        notify_store_unread alice@example.com 15
        notify_catchup_done alice@example.com
        list [llength $::alerts] [lindex [lindex $::alerts end] 2]
    } -result {10 15}

test notify-catchup-no-realert {settling twice does not announce the backlog again} \
    {*}$notify_common -body {
        notify_store_unread alice@example.com 3
        notify_catchup_done alice@example.com
        set first [llength $::alerts]
        notify_catchup_done alice@example.com
        list $first [llength $::alerts]
    } -result {3 3}

test notify-catchup-carries-the-message-ids {a backlog alert names the message's origin-id and archive id, as a live one does} \
    {*}$notify_common -body {
        set ::ids {}
        tacky listen notify <Notify> {apply {{ev} {
            lappend ::ids [dict get $ev -id] [dict get $ev -server_id]
        }}}
        $::_client message messagestore store [list [dict create \
            timestamp [clock microseconds] chat_jid alice@example.com \
            from_jid alice@example.com/phone body "backlog" \
            server_id arch-9 own_id "" origin_id orig-9 raw_xml "" server_status ""]]
        notify_catchup_done alice@example.com
        set ::ids
    } -result {orig-9 arch-9}

test notify-catchup-respects-mute {a muted chat's backlog stays silent} \
    {*}$notify_common -body {
        tacky notify set -acc $acc -chat alice@example.com -muted 1
        notify_store_unread alice@example.com 3
        notify_catchup_done alice@example.com
        notify_jids
    } -result {}

test notify-catchup-skips-read {a backlog already read elsewhere stays silent} \
    {*}$notify_common -body {
        notify_store_unread alice@example.com 3
        tacky message mark_own_read -acc $acc -chat alice@example.com \
            -id [row_id $acc alice@example.com [notify_newest_ts alice@example.com]]
        set ::alerts {}
        notify_catchup_done alice@example.com
        notify_jids
    } -result {}

test notify-policy-defaults {rooms default muted, 1:1 does not; both keep mentions} \
    {*}$notify_common -body {
        set direct [tacky notify get -acc $acc -chat alice@example.com]
        set room [tacky notify get -acc $acc -chat room@conf.example.com?join]
        list [dict get $direct muted] [dict get $direct mentions] \
            [dict get $room muted] [dict get $room mentions]
    } -result {0 1 1 1}

test notify-set-emits-settings {changing policy announces it} \
    {*}$notify_common -body {
        set ::ev {}
        tacky listen notify <Settings> {apply {{e} { set ::ev $e }}}
        tacky notify set -acc $acc -chat alice@example.com -muted 1
        list [dict get $::ev -jid] [dict get $::ev -muted] \
            [dict get $::ev -mentions]
    } -result {alice@example.com 1 1}

test notify-set-keeps-untouched-field {setting one field leaves the other alone} \
    {*}$notify_common -body {
        tacky notify set -acc $acc -chat alice@example.com -mentions 0
        set p [tacky notify get -acc $acc -chat alice@example.com]
        list [dict get $p muted] [dict get $p mentions]
    } -result {0 0}

# -- a room's XEP-0492 setting (bookmarks get_notification) -------------------

test notify-room-xep0492-always-alerts-on-ordinary-traffic \
    {a room with no local policy follows its bookmark's XEP-0492 always: ordinary traffic alerts} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        $::_client bookmarks set_notification -jid room@conf.example.com -value always
        notify_room_message room@conf.example.com bob "good morning all"
        notify_jids
    } -result {room@conf.example.com?join}

test notify-room-xep0492-never-silences-a-mention \
    {XEP-0492 never on the bookmark silences even a nick match} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        $::_client bookmarks set_notification -jid room@conf.example.com -value never
        notify_room_message room@conf.example.com bob "me: hello"
        notify_jids
    } -result {}

test notify-room-xep0492-for-another-client-kind-does-not-apply \
    {a XEP-0492 setting scoped to client/phone is not this pc client's: the room keeps its default} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        # The account-wide setting first, the room's default: a scoped
        # write with none would add it with its own value (XEP-0492 §3's
        # fallback, since 1.2.4), which is every client's.
        $::_client bookmarks set_notification -jid room@conf.example.com -value on-mention
        $::_client bookmarks set_notification -jid room@conf.example.com \
            -category client -type phone -value always
        notify_room_message room@conf.example.com bob "good morning all"
        notify_room_message room@conf.example.com bob "me: there?" r2
        lmap a $::alerts { lindex $a 1 }
    } -result {1}

test notify-room-local-policy-wins-over-xep0492 \
    {a policy set here for the room outranks its bookmark's XEP-0492 setting} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        $::_client bookmarks set_notification -jid room@conf.example.com -value never
        tacky notify set -acc $acc -chat room@conf.example.com?join -muted 0
        notify_room_message room@conf.example.com bob "good morning all"
        notify_jids
    } -result {room@conf.example.com?join}

# The precedence again, as notify get (and so the chat list's muted and
# notify fields) reports it, beside what the alerts do: our own policy, else
# the bookmark's XEP-0492 setting, else the room default.

proc notify_policy {room} {
    set p [tacky notify get -acc $::acc -chat $room?join]
    list [dict get $p muted] [dict get $p mentions]
}

# A room's backlog fetched while we were away, settled by hand.
proc notify_room_backlog {room nick body} {
    $::_client message messagestore store [list [dict create \
        timestamp [clock microseconds] chat_jid $room?join \
        from_jid $room/$nick body $body \
        server_id "" own_id "" raw_xml "" server_status ""]]
    $::_client bus publish message:<CatchupDone> -jid $room?join -count 0
}

test notify-room-own-mute-outranks-xep0492-always \
    {a room we muted outranks its bookmark's XEP-0492 always: notify get says muted and ordinary traffic does not alert} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        $::_client bookmarks set_notification -jid room@conf.example.com -value always
        tacky notify set -acc $acc -chat room@conf.example.com?join -muted 1 -mentions 0
        notify_room_message room@conf.example.com bob "good morning all"
        list [notify_policy room@conf.example.com] [notify_jids]
    } -result {{1 0} {}}

test notify-room-xep0492-never-silences-a-fetched-message \
    {with no policy of our own a bookmark's XEP-0492 never governs: notify get says muted without mentions, and a fetched message does not alert} \
    {*}$notify_common -body {
        $::_client bookmarks set_notification -jid room@conf.example.com -value never
        notify_room_backlog room@conf.example.com bob "me: while you were out"
        list [notify_policy room@conf.example.com] [notify_jids]
    } -result {{1 0} {}}

test notify-room-timed-mute-lapses-to-mentions-only \
    {a room muted for a time (even with mentions off) is back on mentions only once the time has passed: ordinary traffic stays silent, a mention alerts; a 1:1 chat's lapsed mute lets everything through} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        set gone [expr {[clock seconds] - 5}]
        tacky notify set -acc $acc -chat room@conf.example.com?join -muted 1 -mentions 0 -until $gone
        tacky notify set -acc $acc -chat alice@example.com -muted 1 -until $gone
        notify_room_message room@conf.example.com bob "good morning all"
        notify_room_message room@conf.example.com bob "me: there?" r2
        notify_incoming "hello"
        list [notify_policy room@conf.example.com] [notify_jids] [lmap a $::alerts { lindex $a 1 }]
    } -result {{1 1} {room@conf.example.com?join alice@example.com} {1 0}}

test notify-room-unmute-is-mentions-only \
    {chats unmute on a muted room returns it to mentions only, not to every message} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        tacky chats mute -acc $acc -jid room@conf.example.com?join
        tacky chats unmute -acc $acc -jid room@conf.example.com?join
        notify_room_message room@conf.example.com bob "good morning all"
        notify_room_message room@conf.example.com bob "me: there?" r2
        list [notify_policy room@conf.example.com] [lmap a $::alerts { lindex $a 1 }]
    } -result {{1 1} 1}

test notify-room-xep0492-always-is-shown-unmuted \
    {with no policy of our own a bookmark's XEP-0492 always governs: notify get says unmuted, and every message alerts, live or fetched} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        $::_client bookmarks set_notification -jid room@conf.example.com -value always
        notify_room_message room@conf.example.com bob "good morning all"
        notify_room_backlog room@conf.example.com carol "anyone?"
        list [notify_policy room@conf.example.com] [notify_jids]
    } -result {{0 1} {room@conf.example.com?join room@conf.example.com?join}}

test notify-room-neither-policy-is-mentions-only \
    {with neither our own policy nor a XEP-0492 setting the room default holds: muted with mentions, so only a mention alerts} \
    {*}$notify_common -body {
        notify_join room@conf.example.com me
        notify_room_message room@conf.example.com bob "good morning all"
        notify_room_message room@conf.example.com bob "me: there?" r2
        list [notify_policy room@conf.example.com] [lmap a $::alerts { lindex $a 1 }]
    } -result {{1 1} 1}

test notify-chatlist-row-follows-xep0492 \
    {a bookmarked room with no policy of our own shows its XEP-0492 setting in its chat-list row} \
    {*}$notify_common -body {
        $::_client bookmarks item -jid room@conf.example.com -nick me
        $::_client bookmarks set_notification -jid room@conf.example.com -value always
        foreach row [$::_client chatlist get] {
            if {[dict get $row jid] ne "room@conf.example.com?join"} continue
            return [list [dict get $row muted] [dict get $row notify]]
        }
    } -result {0 all}

# Grace period: busy on another device of ours, nothing alerts here.

# Helper: a sent carbon - another device of ours wrote in $chat.
proc notify_sent_elsewhere {chat body {id s1}} {
    $::_client conn feed [j message -type chat -from $::acc {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -type chat -id $id -from $::acc/desktop -to $chat {
                    j body -body $body
                }
            }
        }
    }]
}

# Helper: an inbound 1:1 message from bob.
proc notify_incoming_bob {body {id b1}} {
    $::_client conn feed [j message -type chat -id $id \
        -from bob@example.com/phone { j body -body $body }]
}

test notify-grace-after-sent-carbon {a reply written on another device silences what follows, and reads nothing here (XEP-0490 §5.1: that device's own item does)} \
    {*}$notify_common -body {
        notify_incoming "first"
        set ::alerts {}
        notify_sent_elsewhere alice@example.com "my reply"
        notify_incoming "second" m2
        list [notify_jids] [$::_client message messagestore unreadCount alice@example.com]
    } -result {{} 2}

# Our own message from another device of ours, live as its sent carbon,
# never alerts here and is filed as ours: with no id at all, or an
# origin-id alone, too (the user, 2026-11-27: the connected phone rang for
# what was just sent on another device). The grace period is off, so only
# the row's direction keeps it quiet.
foreach {name extra} {
    no-id {}
    origin-id-only {j origin-id -ns urn:xmpp:sid:0 -id o-1}
    archive-id-only {j stanza-id -ns urn:xmpp:sid:0 -by user@test.example.com -id arch-1}
} {
    test notify-own-carbon-$name-is-ours-and-silent "a sent carbon of ours ($name) is an outgoing row and alerts nothing" \
        {*}$notify_common -body [string map [list @EXTRA@ $extra] {
            [$::_client cget -owner] setting set -key notify_grace_ms -value 0
            $::_client conn feed [j message -type chat -from $::acc {
                j sent -ns urn:xmpp:carbons:2 {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j message -type chat -from $::acc/desktop -to alice@example.com {
                            j body -body "sent on the desktop"
                            @EXTRA@
                        }
                    }
                }
            }]
            list [notify_jids] \
                [lmap m [dict get [$::_client message messagestore get latest alice@example.com] messages] {
                    dict get $m is_outgoing
                }] [$::_client message messagestore unreadCount alice@example.com]
        }] -result {{} 1 0}
}

test notify-grace-any-chat {the grace period covers every chat of the account} \
    {*}$notify_common -body {
        notify_sent_elsewhere alice@example.com "busy here"
        notify_incoming_bob "hello"
        notify_jids
    } -result {}

test notify-grace-after-own-marker {another device's displayed marker starts the grace period} \
    {*}$notify_common -body {
        notify_incoming "first"
        set ::alerts {}
        $::_client conn feed [j message -type chat -from $::acc {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -from $::acc/desktop -to alice@example.com {
                        j displayed -ns urn:xmpp:chat-markers:0 -id m1
                    }
                }
            }
        }]
        notify_incoming_bob "hello"
        notify_jids
    } -result {}

test notify-grace-zero-disables {notify_grace_ms 0 keeps every alert} \
    {*}$notify_common -body {
        [$::_client cget -owner] setting set -key notify_grace_ms -value 0
        notify_sent_elsewhere alice@example.com "busy here"
        notify_incoming_bob "hello"
        notify_jids
    } -result {bob@example.com}

test notify-grace-expires {once the grace period is over, alerts come again} \
    {*}$notify_common -body {
        # Inside the default two minutes, then a period of 1 ms that has
        # certainly run out: no race with a loaded machine's clock.
        notify_sent_elsewhere alice@example.com "busy here"
        notify_incoming_bob "during" b1
        [$::_client cget -owner] setting set -key notify_grace_ms -value 1
        after 5
        notify_incoming_bob "after" b2
        lmap a $::alerts {lindex $a 4}
    } -result {after}

test notify-grace-held-alerts-at-catchup {a message held back in the grace period is not counted as announced: the catch-up after it tells of it} \
    {*}$notify_common -body {
        notify_sent_elsewhere alice@example.com "busy here"
        notify_incoming_bob "hello"
        set during [notify_jids]
        [$::_client cget -owner] setting set -key notify_grace_ms -value 0
        $::_client bus publish message:<CatchupDone> -jid bob@example.com -count 0
        list $during [lmap a $::alerts {lindex $a 4}]
    } -result {{} hello}

# Helper: a sent carbon of ours whose copy the server held, stamped
# $agoSec seconds ago by our own account (a resumed queue's replay, the
# offline flush): the stamp TrustedStamp believes.
proc notify_sent_elsewhere_stamped {chat body agoSec {id s1}} {
    set stamp [clock format [expr {[clock seconds] - $agoSec}] \
        -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    $::_client conn feed [j message -type chat -from $::acc {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j message -type chat -id $id -from $::acc/desktop -to $chat {
                    j body -body $body
                    j delay -ns urn:xmpp:delay -from $::acc -stamp $stamp
                }
            }
        }
    }]
}

test notify-grace-not-from-stale-carbon {a carbon of ours an hour old, replayed now, starts no grace period} \
    {*}$notify_common -body {
        notify_sent_elsewhere_stamped alice@example.com "an hour ago" 3600
        notify_incoming_bob "hello"
        notify_jids
    } -result {bob@example.com}

test notify-grace-from-recent-stamped-carbon {a carbon of ours stamped a few seconds ago still starts the grace period} \
    {*}$notify_common -body {
        notify_sent_elsewhere_stamped alice@example.com "just now" 5
        notify_incoming_bob "hello"
        notify_jids
    } -result {}

test notify-grace-not-from-stale-own-marker {another device's displayed marker an hour old, replayed now, starts no grace period} \
    {*}$notify_common -body {
        notify_incoming "first"
        set ::alerts {}
        set stamp [clock format [expr {[clock seconds] - 3600}] \
            -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        $::_client conn feed [j message -type chat -from $::acc {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -from $::acc/desktop -to alice@example.com {
                        j displayed -ns urn:xmpp:chat-markers:0 -id m1
                        j delay -ns urn:xmpp:delay -from $::acc -stamp $stamp
                    }
                }
            }
        }]
        notify_incoming_bob "hello"
        notify_jids
    } -result {bob@example.com}

# Using this device ends the grace period another device started.
foreach {name here} {
    chat-shown {tacky chats show -acc $::acc -jid carol@example.com}
    app-active {
        tacky conn set_active -acc $::acc -active 0
        tacky conn set_active -acc $::acc -active 1
    }
    local-send {tacky message send -acc $::acc -chat carol@example.com -body "here"}
} {
    test notify-grace-ended-by-$name "using this device ($name) ends the grace period" \
        {*}$notify_common -body [string map [list @HERE@ $here] {
            notify_sent_elsewhere alice@example.com "busy here"
            notify_incoming_bob "during" b1
            @HERE@
            notify_incoming_bob "after" b2
            lmap a $::alerts {lindex $a 4}
        }] -result {after}
}

test notify-grace-not-from-own-send {a send from this device starts no grace period} \
    {*}$notify_common -body {
        tacky message send -acc $acc -chat alice@example.com -body "hi"
        notify_incoming_bob "hello"
        notify_jids
    } -result {bob@example.com}

# -- Missed calls --

# A JMI action from alice's phone; a propose offers audio.
proc notify_jmi {action sid} {
    $::_client conn feed [j message -type chat -from alice@example.com/phone {
        j $action -ns urn:xmpp:jingle-message:0 -id $sid {
            if {$action eq "propose"} {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
            }
        }
    }]
}

set notify_calls [tacky_env -mock conn -account $acc -extra-setup {
    set ::missed {}
    tacky listen notify <MissedCall> {apply {{ev} {
        lappend ::missed [list [dict get $ev -jid] [dict get $ev -nick] \
            [dict get $ev -sid] [dict get $ev -reason] [dict get $ev -video] \
            [string is entier -strict [dict get $ev -timestamp]]]
    }}}
}]

test notify-missed-call-alerts {a call the caller gave up on alerts as missed, at once} \
    {*}$notify_calls -body {
        notify_jmi propose tk-m1
        notify_jmi retract tk-m1
        set ::missed
    } -result {{alice@example.com alice tk-m1 retracted 0 1}}

test notify-missed-call-names-the-contact {the alert carries the contact's name, as a message's does} \
    {*}$notify_calls -body {
        $::_client roster StoreItem [j item -jid alice@example.com -name Alice -subscription both]
        notify_jmi propose tk-m1b
        notify_jmi retract tk-m1b
        lindex $::missed 0 1
    } -result Alice

test notify-declined-call-silent {a call we turned down ourselves is not missed} \
    {*}$notify_calls -body {
        notify_jmi propose tk-m2
        tacky calls reject -acc $acc -sid tk-m2
        set ::missed
    } -result {}

test notify-missed-call-muted-silent {a muted chat stays quiet about missed calls too} \
    {*}$notify_calls -body {
        tacky notify set -acc $acc -chat alice@example.com -muted 1
        notify_jmi propose tk-m3
        notify_jmi retract tk-m3
        set ::missed
    } -result {}

test notify-rang-out-call-alerts {a ring that ran out alerts, saying so} \
    {*}$notify_calls -body {
        set ::tacky_calls::RING_TIMEOUT_MS 40
        try {
            notify_jmi propose tk-m4
            after 120 {set ::rang 1}; vwait ::rang
            set ::missed
        } finally { set ::tacky_calls::RING_TIMEOUT_MS 60000 }
    } -result {{alice@example.com alice tk-m4 timeout 0 1}}

test notify-busy-call-alerts {a call turned away because another was up alerts, saying so} \
    {*}$notify_calls -body {
        notify_jmi propose tk-m5
        $::_client conn feed [j message -type chat -from bob@example.com/desk {
            j propose -ns urn:xmpp:jingle-message:0 -id tk-m6 {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media video
            }
        }]
        set ::missed
    } -result {{bob@example.com bob tk-m6 busy 1 1}}

test notify-logged-call-row-is-no-alert {the call's row in the chat alerts as no message} \
    {*}$notify_calls -body {
        set ::alerts {}
        tacky listen notify <Notify> {apply {{ev} { lappend ::alerts [dict get $ev -jid] }}}
        notify_jmi propose tk-m7
        notify_jmi retract tk-m7
        list $::alerts [llength $::missed]
    } -result {{} 1}

# -- quiet (since 1.3.0, libtacky#57) ------------------------------------------

test notify-quiet-chat-alerts-quietly {a quiet chat still alerts on every message, -quiet 1, and a mention in a quiet room rings (-quiet 0)} \
    {*}$notify_common -body {
        set ::q {}
        tacky listen notify <Notify> {apply {{ev} { lappend ::q [list [dict get $ev -jid] [dict get $ev -quiet]] }}}
        notify_join room@conf.example.com me
        tacky notify set -acc $acc -chat alice@example.com -quiet 1
        tacky notify set -acc $acc -chat room@conf.example.com?join -muted 0 -quiet 1
        notify_incoming "hello" q1
        notify_room_message room@conf.example.com bob "good morning all" q2
        notify_room_message room@conf.example.com bob "@me look" q3
        set ::q
    } -result {{alice@example.com 1} {room@conf.example.com?join 1} {room@conf.example.com?join 0}}

test notify-quiet-in-get-settings-and-the-row {notify get, <Settings> and the chat row say quiet; a mute ends it, and an unmute brings it back (issue #149)} \
    {*}$notify_common -body {
        set ::ev {}
        notify_incoming "hello" q0
        tacky listen notify <Settings> {apply {{e} { lappend ::ev [dict get $e -quiet] }}}
        tacky notify set -acc $acc -chat alice@example.com -quiet 1
        set got [dict get [tacky notify get -acc $acc -chat alice@example.com] quiet]
        set level [dict get [$::_client notify ownLevel alice@example.com] level]
        set row [lindex [lmap e [$::_client chatlist get] {
            if {[dict get $e jid] ne "alice@example.com"} continue
            list [dict get $e notify] [dict get $e quiet]
        }] 0]
        tacky chats mute -acc $acc -jid alice@example.com
        set muted [dict get [tacky notify get -acc $acc -chat alice@example.com] quiet]
        tacky chats unmute -acc $acc -jid alice@example.com
        list $got $level $row $muted [dict get [tacky notify get -acc $acc -chat alice@example.com] quiet] $::ev
    } -result {1 quiet {all 1} 0 1 {1 0 1}}

test notify-quiet-room-timed-mute-lapses-back-to-quiet {a quiet room muted for a time goes back to quiet when the mute lapses} \
    {*}$notify_common -body {
        set room room@conf.example.com?join
        tacky notify set -acc $acc -chat $room -muted 0 -quiet 1
        tacky chats mute -acc $acc -jid $room -until 3600
        set back [$::_client notify Back $room]
        set all [$::_client setting get -key notify_until]
        dict set all $room [expr {[clock seconds] - 5}]
        $::_client setting set -key notify_until -value $all
        set p [tacky notify get -acc $acc -chat $room]
        list $back [dict get $p muted] [dict get $p quiet] [dict get [$::_client notify ownLevel $room] level]
    } -result {quiet 0 1 quiet}
# -- told once, over a restart (since 1.5-rc3) ---------------------------------
#
# A message told by a push the host showed (`notify told`), by the call tier or
# by an earlier run rings no second time at a start; one never told rings once.

# Another process on the same store.
proc notify_restart {} {
    update
    foreach v {Told ToldNew ToldSealed EditTold EditLeft} { set [$::_client notify info vars $v] {} }
    foreach v {LastAlerted Pending} { set [$::_client notify info vars $v] [dict create] }
    set [$::_client notify info vars ToldRead] 0
    set ::alerts {}
}
# Unread rows {BODY STAMP SID ID MENTION} of $chat.
proc notify_rows {chat args} {
    foreach r $args {
        lassign $r body ts sid id mention
        $::_client message messagestore store [list [dict create timestamp $ts chat_jid $chat \
            from_jid [regsub {\?join$} $chat {}]/x body $body server_id $sid origin_id $id own_id "" raw_xml "" \
            server_status "" mentions_me [expr {$mention eq "" ? 0 : $mention}]]]
    }
}
proc notify_bodies {} { lmap a $::alerts { lindex $a 4 } }
proc notify_at {n} { expr {[clock microseconds] - 1000000 + $n} }

foreach {name rows ids want} {
    archive-id {{a 1 s1 o1} {b 2 s2 o2}} s2 a
    sender-id {{a 1 s1 o1} {b 2 s2 o2}} o2 a
    older-untold-beside-newer-told {{a 1 s1 o1} {b 2 s2 o2} {c 3 s3 o3}} {s3 s2} a
    unknown-kept {{a 1 s1 o1}} {nowhere s1} {}
} {
    test notify-told-by-the-host-$name \
        "what a push showed ($name) is not told by the catch-up nor after a restart; the rest is, once" \
        {*}$notify_common -body [string map [list @ROWS@ [list $rows] @IDS@ [list $ids]] {
            set n [tacky notify told -acc $acc -chat alice@example.com -ids @IDS@]
            set again [tacky notify told -acc $acc -chat alice@example.com -ids @IDS@]
            # The row comes after it.
            notify_rows alice@example.com {*}[lmap r @ROWS@ { lset r 1 [notify_at [lindex $r 1]] }]
            notify_catchup_done alice@example.com
            set out [list [expr {$n == [llength @IDS@]}] $again [notify_bodies] [$::_client message messagestore unreadCount alice@example.com]]
            notify_restart
            notify_catchup_done alice@example.com
            lappend out [notify_bodies]
        }] -result [list 1 0 $want [llength $rows] {}]
}

test notify-told-by-an-earlier-run \
    {told live and by a catch-up, with ids and without: no restart tells it again, still unread; one that came while the app was off is told once} \
    {*}$notify_common -body {
        notify_rows alice@example.com [list swept [notify_at 5] s5 o5] [list bare [notify_at 6] "" ""]
        notify_catchup_done alice@example.com
        notify_incoming live l1
        set out [list [lsort [notify_bodies]]]
        notify_restart
        notify_rows alice@example.com [list new [clock microseconds] s9 o9]
        foreach _ {1 2} {
            notify_catchup_done alice@example.com
            lappend out [notify_bodies]
            notify_restart
        }
        lappend out [$::_client message messagestore unreadCount alice@example.com]
    } -result {{bare live swept} new {} 4}

test notify-told-a-burst-is-over-with-the-start-that-told-it \
    {of a backlog past the burst's bound the newest are told and the rest passed over for good: a restart brings no more of it} \
    {*}$notify_common -body {
        notify_rows alice@example.com {*}[lmap i [lseq 1 25] { list m$i [notify_at $i] s$i o$i }]
        notify_catchup_done alice@example.com
        set out [list [llength $::alerts] [lindex [notify_bodies] end]]
        notify_restart
        notify_catchup_done alice@example.com
        lappend out [notify_bodies]
    } -result {10 m25 {}}

test notify-catchup-policy-by-row \
    {of 200 rows a room on mentions only tells its one mention; a quiet room tells its rows quietly and rings for the mention among them; one set to nothing tells none; the policy is asked twice a chat, however many rows} \
    {*}$notify_common -body {
        set ::q {}
        tacky listen notify <Notify> {apply {{ev} { lappend ::q [list [dict get $ev -body] [dict get $ev -mention] [dict get $ev -quiet]] }}}
        set ::asked 0
        mock_rename ::tacky_notify ShouldNotify ShouldNotify.real
        mock_proc ::tacky_notify ShouldNotify {args} { incr ::asked; $self ShouldNotify.real {*}$args }
        set out {}
        try {
            foreach {name set count at} {
                default {}                          200 57
                quiet   {-muted 0 -quiet 1}         4   2
                none    {-muted 1 -mentions 0}      4   2
            } {
                set chat $name@conf.example.com?join
                if {[llength $set]} { tacky notify set -acc $acc -chat $chat {*}$set }
                set ::q {}
                set ::asked 0
                notify_rows $chat {*}[lmap i [lseq 1 $count] { list $name$i [notify_at $i] s$i o$i [expr {$i == $at}] }]
                notify_catchup_done $chat
                lappend out $::q $::asked
            }
        } finally {
            mock_rename ::tacky_notify ShouldNotify {}
            mock_rename ::tacky_notify ShouldNotify.real ShouldNotify
        }
        set out
    } -result {{{default57 1 0}} 2 {{quiet1 0 1} {quiet2 1 0} {quiet3 0 1} {quiet4 0 1}} 2 {} 2}

test notify-told-an-encrypted-rooms-mention \
    {a room's sealed message the call tier or a push told of as naming nobody rings when it opens naming us, once over restarts; one told of as a mention does not, and nor does one the host showed} \
    {*}$notify_common -body {
        set room room@muc.example.com
        notify_restart
        set key {{sid} { ::tacky::callinbox::told_key SALT room@muc.example.com $sid "" }}
        set sealed [dict create [apply $key s1] 0 [apply $key s2] 1]
        set out {}
        $::_client notify told -chat $room -ids s3
        notify_rows $room?join [list one [notify_at 1] s1 o1 1] [list two [notify_at 2] s2 o2 1] [list three [notify_at 3] s3 o3 1]
        foreach _ {1 2} {
            $::_client notify ToldLoad
            set [$::_client notify info vars ToldSealed] $sealed
            set [$::_client notify info vars ToldSalt] SALT
            notify_catchup_done $room?join
            lappend out [notify_bodies]
            notify_restart
        }
        set out
    } -result {one {}}

test notify-told-the-same-senders-id-of-another-message \
    {an id of its own a sender uses twice is two messages where the archive's ids say so} \
    {*}$notify_common -body {
        notify_rows alice@example.com [list one [notify_at 1] s1 same]
        notify_catchup_done alice@example.com
        notify_restart
        $::_client message messagestore store [list [dict create timestamp [notify_at 2] chat_jid alice@example.com \
            from_jid alice@example.com/x body two server_id s2 origin_id same2 own_id "" raw_xml "" server_status ""]]
        list [$::_client notify ToldBefore [dict create jid alice@example.com ts 1 server_id s1 id same]] \
            [$::_client notify ToldBefore [dict create jid alice@example.com ts 1 server_id s7 id same]] \
            [$::_client notify ToldBefore [dict create jid bob@example.com ts 1 server_id s1 id same]]
    } -result {1 0 0}

# Unread rows {BODY STAMP SID ID MENTION NICK}, each a row of its own whatever
# the store takes for a copy by the id.
proc notify_apart {chat args} {
    foreach r $args {
        lassign $r body ts sid id mention nick
        if {$nick eq ""} { set nick x }
        if {$mention eq ""} { set mention 0 }
        set passing passing[incr ::notify_passing]
        $::_client message messagestore store [list [dict create timestamp $ts chat_jid $chat \
            from_jid [regsub {\?join$} $chat {}]/$nick body $body server_id $sid origin_id $passing own_id "" raw_xml "" \
            server_status "" mentions_me $mention]]
        [[$::_client store] db] eval {UPDATE chat_message SET origin_id=$id WHERE origin_id=$passing}
    }
}
proc notify_ago {hours {n 0}} { expr {[clock microseconds] - $hours * 3600000000 + $n} }

test notify-told-a-senders-id-stands-for-one-message \
    {a bot numbers its posts from 1 every day and the server names none: each day's rings, once over sweeps and restarts} \
    {*}$notify_common -body {
        set out {}
        foreach {body ago} {monday 48 tuesday 24 today 0} {
            notify_apart alice@example.com [list $body [notify_ago $ago] "" 1]
            foreach _ {1 2} {
                notify_catchup_done alice@example.com
                lappend out [notify_bodies]
                notify_restart
            }
        }
        set out
    } -result {monday {} tuesday {} today {}}

test notify-told-a-senders-id-twice-in-an-hour \
    {two rows under one id are two messages however near, also where one was given its archive id since} \
    {*}$notify_common -body {
        set out {}
        notify_apart alice@example.com [list one [set at [notify_ago 1]] "" 1]
        notify_catchup_done alice@example.com
        lappend out [notify_bodies]
        notify_restart
        $::_client message messagestore adoptArchiveId alice@example.com s1 1 alice@example.com/x one
        notify_apart alice@example.com [list two [notify_ago 0] "" 1]
        foreach _ {1 2} {
            notify_catchup_done alice@example.com
            lappend out [notify_bodies]
            notify_restart
        }
        set out
    } -result {one two {}}

test notify-told-in-a-room-an-id-is-one-occupants \
    {another occupant who writes under an id told already is told of, his mention too; the one the host named is the first under it, not the later one a sweep meets before it} \
    {*}$notify_common -body {
        set room room@muc.example.com?join
        set out {}
        notify_apart $room [list ann [notify_ago 1] "" r1 1 ann]
        notify_catchup_done $room
        lappend out [notify_bodies]
        notify_restart
        notify_apart $room [list bob [notify_ago 0] "" r1 1 bob]
        notify_catchup_done $room
        lappend out [notify_bodies]
        notify_restart
        $::_client notify told -chat $room -ids r2
        notify_apart $room [list named [notify_ago 0] "" r2 1 ann] [list after [notify_ago 0 9] "" r2 1 bob]
        foreach _ {1 2} {
            notify_catchup_done $room
            lappend out [notify_bodies]
            notify_restart
        }
        set out
    } -result {ann bob after {}}

test notify-told-another-occupants-copy-of-an-id-with-no-row \
    {an id told in a room is no other occupant's, where no row says so either} \
    {*}$notify_common -body {
        notify_restart
        set of {{nick ts} { dict create jid room@muc.example.com ts $ts mention 1 id r1 server_id "" nick $nick }}
        $::_client notify ToldAdd [apply $of ann [set at [notify_ago 0]]]
        lmap nick {ann bob} { $::_client notify ToldBefore [apply $of $nick [expr {$at + 5}]] }
    } -result {1 0}

test notify-told-a-named-id-is-bound-to-what-meets-it \
    {an id the host named before the message came silences that one alone, days old or with an archive id, and the next under it rings} \
    {*}$notify_common -body {
        set out {}
        $::_client notify told -chat alice@example.com -ids {1 2}
        notify_restart
        notify_apart alice@example.com [list old [notify_ago 60] "" 1] [list named [notify_ago 0] s2 2]
        notify_catchup_done alice@example.com
        lappend out [notify_bodies]
        notify_restart
        notify_apart alice@example.com [list next [notify_ago 0 5] "" 1] [list next2 [notify_ago 0 6] s3 2]
        foreach _ {1 2} {
            notify_catchup_done alice@example.com
            lappend out [lsort [notify_bodies]]
            notify_restart
        }
        set out
    } -result {{} {next next2} {}}

test notify-told-a-named-id-that-never-came \
    {an id named a day ago whose message is not here silences no message of today} \
    {*}$notify_common -body {
        notify_restart
        $::_client notify told -chat alice@example.com -ids 1
        set key "alice@example.com\n1"
        set told [$::_client notify info vars Told]
        dict set $told $key [lreplace [dict get [set $told] $key] 0 0 [notify_ago 24]]
        notify_apart alice@example.com [list today [notify_ago 0] "" 1]
        notify_catchup_done alice@example.com
        notify_bodies
    } -result today

test notify-told-a-replay-of-a-lost-link \
    {the server hands a message over again with no stamp of its own: one row, told once, also after a restart} \
    {*}$notify_common -body {
        notify_incoming hello 1
        update
        set out [list [notify_bodies]]
        notify_restart
        notify_incoming hello 1
        update
        notify_catchup_done alice@example.com
        lappend out [notify_bodies]
    } -result {hello {}}

test notify-told-a-row-that-moves \
    {a row told live and moved to its true time days back is told still, and the next under its id is not} \
    {*}$notify_common -body {
        notify_apart alice@example.com [list one [set at [notify_ago 0]] "" 1]
        notify_catchup_done alice@example.com
        notify_restart
        $::_client message MoveRow alice@example.com $at [notify_ago 50]
        update
        set out [list [notify_bodies]]
        notify_restart
        notify_apart alice@example.com [list two [notify_ago 0] "" 1]
        foreach _ {1 2} {
            notify_catchup_done alice@example.com
            lappend out [notify_bodies]
            notify_restart
        }
        set out
    } -result {{} two {}}

test notify-told-a-row-deleted-since \
    {a message told and deleted by the user: another under its id an hour later rings, once} \
    {*}$notify_common -body {
        notify_apart alice@example.com [list one [set at [notify_ago 1]] "" 1]
        notify_catchup_done alice@example.com
        set out [list [notify_bodies]]
        notify_restart
        $::_client message messagestore deleteRows alice@example.com \
            [list [$::_client message messagestore idAt alice@example.com $at]]
        notify_apart alice@example.com [list two [notify_ago 0] "" 1]
        foreach _ {1 2} {
            notify_catchup_done alice@example.com
            lappend out [notify_bodies]
            notify_restart
        }
        set out
    } -result {one two {}}

test notify-told-a-notice-before-its-row \
    {a mention told of by a notice, with no row here: the row the join brings, stamped a little otherwise, is told of no more; the next under the id is} \
    {*}$notify_common -body {
        set room room@muc.example.com
        notify_restart
        $::_client notify ToldAdd [dict create jid $room ts [notify_ago 1] rowless 1 mention 1 id r1 server_id "" nick ann]
        notify_restart
        notify_apart $room?join [list told [notify_ago 1 700] "" r1 1 ann] [list next [notify_ago 0] "" r1 1 ann]
        notify_catchup_done $room?join
        notify_bodies
    } -result next

test notify-told-by-the-call-tier-under-a-senders-id \
    {what the call tier told under a sender's id is one message: the next day's rings, and so does a second beside it; a record without the time still knows its own} \
    {*}$notify_common -body {
        set chat alice@example.com
        set out {}
        foreach at [list [expr {[notify_ago 24] / 1000000}] ""] {
            notify_restart
            $::_client notify ToldLoad
            set key [::tacky::callinbox::told_key SALT $chat "" 1$at]
            set [$::_client notify info vars ToldSealed] [dict create $key 0]
            set [$::_client notify info vars SealedAt] [expr {$at eq "" ? {} : [dict create $key $at]}]
            set [$::_client notify info vars ToldSalt] SALT
            notify_apart $chat [list told$at [notify_ago 24 -9] "" 1$at] [list beside$at [notify_ago 23] "" 1$at] [list today$at [notify_ago 0] "" 1$at]
            notify_catchup_done $chat
            lappend out [lmap b [notify_bodies] { regsub -all {[0-9]} $b {} }]
        }
        set out
    } -result {{beside today} {beside today}}

test notify-told-is-one-commit-a-turn-and-bounded \
    {a sweep's alerts are written with one submit; the record keeps the newest, in the store too; more ids than a request takes are refused} \
    {*}$notify_common -body {
        set saved $::tacky_notify::ToldMax
        set ::tacky_notify::ToldMax 20
        try {
            notify_rows alice@example.com {*}[lmap i [lseq 1 8] { list m$i [notify_at $i] s$i o$i }]
            set db [$::_client store]
            set ::writes 0
            trace add execution $db enter [set tr {apply {{cmd op} { if {[lindex $cmd 1] in {submit commit} && [string match *notify_told* $cmd]} { incr ::writes } }}}]
            notify_catchup_done alice@example.com
            update
            trace remove execution $db enter $tr
            $::_client notify told -chat bob@example.com -ids [lmap i [lseq 1 30] { string cat p$i }]
            set kept [llength [[$::_client store] module_prefix [$::_client account_id] notify_told]]
        } finally { set ::tacky_notify::ToldMax $saved }
        notify_restart
        list $::writes [expr {$kept / 2 <= 20}] [$::_client notify told -chat bob@example.com -ids {p30 p1}] \
            [catch {$::_client notify told -chat bob@example.com -ids [lrepeat 1001 x]} err] $err
    } -result {1 1 1 1 {notify told: more than 1000 ids}}

test notify-told-a-kill-before-the-write-tells-it-again \
    {the host is told before the record is written: ended in between, the next run tells it again} \
    {*}$notify_common -body {
        notify_rows alice@example.com [list one [notify_at 1] s1 o1]
        set [$::_client notify info vars ToldRead] 0
        $::_client notify Notify [dict create jid alice@example.com ts [notify_at 1] mention 0 from alice@example.com/x body one server_id s1 id o1]
        # Nothing of this turn's write has run yet.
        foreach v {Told ToldNew} { set [$::_client notify info vars $v] {} }
        notify_restart
        notify_catchup_done alice@example.com
        notify_bodies
    } -result one

test notify-told-is-the-accounts-own \
    {two accounts with one chat: what the push for one showed is told by the other} \
    {*}$notify_common -body {
        set other other@test.example.com
        tacky notify told -acc $acc -chat alice@example.com -ids {s1 s2}
        list [llength [[$::_client store] module_prefix [$::_client account_id] notify_told]] \
            [llength [[$::_client store] module_prefix $other notify_told]]
    } -result {4 0}

test notify-a-secret-chats-words-with-its-module-gone \
    {a line of a secret chat known by its rows in the store alone, or by its address, is told as "Secret message" and no file; so is any chat's while the message module cannot say whether it is a secret one; a contact's line is told in its words} \
    -constraints mtprotoBuilt {*}$notify_common -body {
        set out {}
        foreach {chat enc} {bob@example.com/phone otr tg+e2e-7@gw.example.com mtproto alice@example.com ""} {
            $::_client message messagestore store [list [dict create timestamp [clock microseconds] chat_jid $chat \
                from_jid $chat from_resource "" body "the words" server_id "" own_id "" origin_id o-$chat raw_xml "" \
                server_status "" encryption $enc]]
            set msg [$::_client message messagestore lastMessage $chat]
            lappend out [$::_client privateChat $chat] [dict get [$::_client notify LiveAlert $chat $msg] body]
        }
        mock_rename ::tacky_message PrivateChat PrivateChat.real
        oo::define ::tacky_message method PrivateChat {args} { error "store is locked" }
        try {
            lappend out [dict get [$::_client notify LiveAlert $chat $msg] body]
        } finally {
            mock_rename ::tacky_message PrivateChat {}
            mock_rename ::tacky_message PrivateChat.real PrivateChat
        }
        set out
    } -result {{} {Secret message} mtproto {Secret message} {} {the words} {Secret message}}

# What <Notify> says of a line of $chat, spoilered with a hint or not, told
# live, by the sweep after a catch-up and as a correction's news: per line
# {body spoiler file_kind}.
proc notify_said_of {chat enc spoiler} {
    set ts [clock microseconds]
    $::_client message messagestore store [list [dict create timestamp $ts chat_jid $chat \
        from_jid $chat from_resource "" body "the words" server_id "" own_id "" origin_id o-$ts raw_xml "" \
        server_status "" encryption $enc spoiler $spoiler spoiler_hint "the hint" \
        attachments {{url https://up.example.com/a.jpg mime image/jpeg}}]]
    set said [dict create]
    mock_rename ::tacky_client emit emit.said
    oo::define ::tacky_client method emit {module event args} {
        if {$event eq "<Notify>"} {
            lappend ::notify_said [list [dict get $args -body] [dict get $args -spoiler] [dict getdef $args -file_kind ""]]
        }
    }
    set ::notify_said {}
    try {
        $::_client notify Notify [$::_client notify LiveAlert $chat [$::_client message messagestore lastMessage $chat]]
        $::_client notify OnUnreadAgain -jid $chat -timestamp $ts -at $ts -mention 0 -unread 0
        set ts [expr {$ts + 1}]
        $::_client message messagestore store [list [dict create timestamp $ts chat_jid $chat \
            from_jid $chat from_resource "" body "the words" server_id "" own_id "" origin_id o-$ts raw_xml "" \
            server_status "" encryption $enc spoiler $spoiler spoiler_hint "the hint" \
            attachments {{url https://up.example.com/a.jpg mime image/jpeg}}]]
        notify_catchup_done $chat
    } finally {
        mock_rename ::tacky_client emit {}
        mock_rename ::tacky_client emit.said emit
    }
    return $::notify_said
}

test notify-a-secret-chats-line-is-told-in-no-words-whoever-tells-it \
    {a line of a secret chat is "Secret message" with no file, and no spoiler's hint, told live, as a correction's news and by the sweep after a catch-up; a contact's spoiler is its hint in all three} \
    -constraints mtprotoBuilt {*}$notify_common -body {
        set out {}
        foreach {chat enc spoiler} {
            bob@example.com/phone otr 0        tg+e2e-7@gw.example.com mtproto 0
            bob@example.com/tablet otr 1       alice@example.com "" 1
        } { lappend out [lsort -unique [notify_said_of $chat $enc $spoiler]] [llength $::notify_said] }
        set out
    } -result {{{{Secret message} 0 {}}} 3 {{{Secret message} 0 {}}} 3 {{{Secret message} 0 {}}} 3 {{{the hint} 1 {}}} 3}

