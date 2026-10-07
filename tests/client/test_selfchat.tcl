# Saved messages: the chat with one's own bare JID (STORAGE.md 6.2).
#
# Nothing here is a new protocol. A message to one's own bare JID is delivered
# to every resource of the account and, to the resources that did not send
# it, once more as a XEP-0280 sent carbon; MAM archives it once; OMEMO
# encrypts it to one's own other devices. What this file pins down is that
# the modules already treat that chat right -- one row per note, no unread,
# no presence subscription asked for, the row flagged `self` for the front
# ends -- and the two things the contract adds: an upload in that chat goes
# to the personal storage service, and a note from an account with no other
# device is still sealed: the omemo module's session with oneself gives the
# sending device a key of its own, so nothing goes in clear, and a send that
# cannot be sealed fails with a reason and is retried by `message retry`
# (the user's rule, 2026-09-25).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@example.com
set self_env [tacky_env -mock conn -account $acc]

proc self_ready {} {
    $::_client conn configure -bound-jid user@example.com/laptop
    $::_client conn fire_ready 0
    update
}

proc self_rows {{chat user@example.com}} {
    return [dict get [$::_client message messagestore get latest $chat] messages]
}

proc self_last_written_message {} {
    set found ""
    foreach st [$::_client conn get_written] {
        if {[dict exists $st tag] && [dict get $st tag] eq "message"} { set found $st }
    }
    return $found
}

# A note another of our devices wrote, as the server hands it to this one:
# delivered to the bare JID, so straight to every resource.
proc self_note_from_phone {id body} {
    return [j message -type chat -id $id -from user@example.com/phone -to user@example.com {
        j body -body $body
        j origin-id -ns urn:xmpp:sid:0 -id $id
        j stanza-id -ns urn:xmpp:sid:0 -id srv-$id -by user@example.com
    }]
}

# The same note again as the sent carbon the sending device's server copy
# fans out to our other resources.
proc self_carbon_of {inner} {
    return [j message -from user@example.com -to user@example.com/laptop {
        j sent -ns urn:xmpp:carbons:2 {
            j forwarded -ns urn:xmpp:forward:0 {
                j #as-is $inner
            }
        }
    }]
}

# Seed the file module's discovery with both slot services without a server:
# the disco#items answer and one disco#info per item, as test_file does.
proc self_seed_services {} {
    $::_client file DiscoverService [list apply {{s} {}}]
    $::_client file OnDiscoItems [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#items {
            j item -jid media.example.com
            j item -jid storage.example.com
        }
    }]
    $::_client file OnDiscoInfo media.example.com {storage.example.com} [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info {
            j feature -var urn:xmpp:http:upload:0
        }
    }]
    $::_client file OnDiscoInfo storage.example.com {} [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info {
            j feature -var urn:xmpp:http:upload:0
            j feature -var urn:libtacky:storage:0
        }
    }]
}

test selfchat-send-goes-to-own-bare-jid {a note is a chat message to the account's bare JID, one pending row} \
    {*}$self_env -body {
        self_ready
        $::_client omemo set_enabled -jid user@example.com -value 0
        $::_client conn clear
        $::_client message send -chat user@example.com -body "remember the milk"
        update
        set st [self_last_written_message]
        set rows [self_rows]
        list [xsearch $st -get @to] [xsearch $st -get @type] [xsearch $st body -get body] \
            [llength $rows] [dict get [lindex $rows 0] is_outgoing] \
            [dict get [lindex $rows 0] server_status]
    } -result {user@example.com chat {remember the milk} 1 1 pending}

test selfchat-own-echo-confirms-the-row {the server's delivery of our own note back to us confirms the pending row rather than adding one} \
    {*}$self_env -body {
        self_ready
        $::_client omemo set_enabled -jid user@example.com -value 0
        $::_client conn clear
        $::_client message send -chat user@example.com -body "echo me"
        update
        set id [xsearch [self_last_written_message] -get @id]
        $::_client conn feed [j message -type chat -id $id -from user@example.com/laptop -to user@example.com {
            j body -body "echo me"
            j stanza-id -ns urn:xmpp:sid:0 -id srv-echo -by user@example.com
        }]
        update
        set rows [self_rows]
        list [llength $rows] [dict get [lindex $rows 0] server_status] \
            [dict get [lindex $rows 0] server_id]
    } -result {1 {} srv-echo}

test selfchat-other-device-note-once {a note from another of our devices, delivered directly and again as a sent carbon, is one row} \
    {*}$self_env -body {
        self_ready
        set inner [self_note_from_phone n2 "from the phone"]
        $::_client conn feed $inner
        $::_client conn feed [self_carbon_of $inner]
        update
        set rows [self_rows]
        list [llength $rows] [dict get [lindex $rows 0] content body] \
            [dict get [lindex $rows 0] is_outgoing] [dict get [lindex $rows 0] chat_jid]
    } -result {1 {from the phone} 1 user@example.com}

test selfchat-entry-is-self-and-free {the chat list entry carries self 1, is a free entry, and counts no unread} \
    {*}$self_env -body {
        self_ready
        $::_client conn feed [self_note_from_phone n3 "a note"]
        $::_client conn feed [j message -type chat -id a1 -from alice@example.com/phone {
            j body -body "hi from alice"
        }]
        update
        set mine [$::_client chatlist EntryFor user@example.com]
        set alice [$::_client chatlist EntryFor alice@example.com]
        list [dict get $mine self] [dict get $mine source] [dict get $mine kind] \
            [dict get $mine unread] [dict get $alice self] [dict get $alice unread]
    } -result {1 free chat 0 0 1}

test selfchat-no-subscription-asked {sending to oneself writes no presence subscription} \
    {*}$self_env -body {
        self_ready
        $::_client omemo set_enabled -jid user@example.com -value 0
        $::_client conn clear
        $::_client message send -chat user@example.com -body "just me"
        update
        set subs 0
        foreach st [$::_client conn get_written] {
            if {[dict exists $st tag] && [dict get $st tag] eq "presence"
                    && [xsearch $st -get @type] eq "subscribe"} { incr subs }
        }
        set subs
    } -result 0

test selfchat-upload-slot-asks-personal-storage {an upload in the chat with oneself asks storage.<domain> for its slot; any other chat asks media.<domain>} \
    {*}$self_env -body {
        self_ready
        $::_client omemo set_enabled -jid user@example.com -value 0
        $::_client omemo set_enabled -jid alice@example.com -value 0
        self_seed_services
        $::_client conn clear
        $::_client message upload_slot -chat user@example.com -name note.png -size 10 \
            -command [list apply {{s} {}}]
        $::_client message upload_slot -chat alice@example.com -name pic.png -size 10 \
            -command [list apply {{s} {}}]
        set tos {}
        foreach st [$::_client conn get_written] {
            if {[xsearch $st request -ns urn:xmpp:http:upload:0 -get node] ne ""} {
                lappend tos [xsearch $st -get @to]
            }
        }
        set tos
    } -result {storage.example.com media.example.com}

test selfchat-single-device-is-sealed {a note to oneself from an account with no other device is OMEMO-encrypted: one key, for this device, and no clear body} \
    {*}$self_env -constraints {[::xmpp::client::omemo::extension_present]} -body {
        self_ready
        # A fresh identity is made once our own lists have answered
        # (omemo.tcl AwaitOwnListsForNewDevice): no node for either here.
        foreach p $::xmpp::client::omemo::PROFILES {
            $::_client omemo OnOwnListForNewDevice user@example.com $p {} 1
        }
        set mine [$::_client omemo device_id]
        foreach p $::xmpp::client::omemo::PROFILES {
            $::_client omemo ApplyDevicelist user@example.com $p [list $mine]
        }
        set mode [$::_client message OutgoingEncMode user@example.com chat]
        $::_client conn clear
        $::_client message send -chat user@example.com -body "sealed note"
        update
        set st [self_last_written_message]
        set rows [self_rows]
        set enc [xsearch $st encrypted]
        # Legacy keys sit under <header/>, :2 ones under <header><keys/>.
        set rids [concat [xsearch $st encrypted header key -gather @rid] \
            [xsearch $st encrypted header keys key -gather @rid]]
        list $mode [expr {$enc ne ""}] [expr {$rids eq [list $mine]}] \
            [expr {[xsearch $st body -get body] eq "sealed note"}] \
            [dict get [lindex $rows 0] encryption] [dict get [lindex $rows 0] server_status]
    } -result {omemo 1 1 0 omemo pending}

test selfchat-unsealable-send-fails-never-clear {a chat switched on whose peer has no OMEMO device cannot be sealed: the row fails with fail_reason encrypt and nothing goes out in clear} \
    {*}$self_env -constraints {[::xmpp::client::omemo::extension_present]} -body {
        self_ready
        # A fresh identity is made once our own lists have answered
        # (omemo.tcl AwaitOwnListsForNewDevice): no node for either here.
        foreach p $::xmpp::client::omemo::PROFILES {
            $::_client omemo OnOwnListForNewDevice user@example.com $p {} 1
        }
        set mine [$::_client omemo device_id]
        foreach p $::xmpp::client::omemo::PROFILES {
            $::_client omemo ApplyDevicelist user@example.com $p [list $mine]
            $::_client omemo ApplyDevicelist alice@example.com $p {}
        }
        # Switched on by the user: a peer without OMEMO is otherwise in the
        # clear by default (omemo IsEnabled), and the user's choice is what
        # must never be downgraded.
        $::_client omemo set_enabled -jid alice@example.com -value 1
        $::_client conn clear
        set statuses {}
        $::_client bus subscribe ::selftest message:<Status> [list apply {{args} {
            lappend ::selftest_statuses [dict get $args -server_status]:[dict get $args -fail_reason]
        }}]
        set ::selftest_statuses {}
        $::_client message send -chat alice@example.com -body "secret"
        update
        set rows [dict get [$::_client message messagestore get latest alice@example.com] messages]
        set row [lindex $rows 0]
        set written [llength [lsearch -all -inline -index 1 [lmap st [$::_client conn get_written] {
            list x [expr {[dict exists $st tag] && [dict get $st tag] eq "message"}]
        }] 1]]
        # The clients' retry button: the row goes pending, is tried again, and
        # -- the peer still having no device -- fails the same way, still in
        # no clear.
        $::_client message retry -chat alice@example.com -id [dict get $row timestamp]
        update
        set row2 [lindex [dict get [$::_client message messagestore get latest alice@example.com] messages] 0]
        set written2 [llength [lsearch -all -inline -index 1 [lmap st [$::_client conn get_written] {
            list x [expr {[dict exists $st tag] && [dict get $st tag] eq "message"}]
        }] 1]]
        $::_client bus unsubscribe ::selftest
        list [dict get $row server_status] [dict get $row fail_reason] [dict get $row encryption] \
            written $written retried [dict get $row2 server_status] [dict get $row2 fail_reason] \
            written $written2 statuses $::selftest_statuses
    } -result {failed encrypt omemo written 0 retried failed encrypt written 0 statuses {pending: failed:encrypt}}

test selfchat-retry-resends-a-failed-plain-row {retry on a row the archive said never landed writes the same message again} \
    {*}$self_env -body {
        self_ready
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn clear
        $::_client message send -chat bob@example.com -body "again"
        update
        set first [self_last_written_message]
        set row [lindex [dict get [$::_client message messagestore get latest bob@example.com] messages] 0]
        $::_client message MarkOutgoingFailed bob@example.com [dict get $row own_id] delivery
        set failed [dict get [lindex [dict get [$::_client message messagestore get latest bob@example.com] messages] 0] server_status]
        $::_client conn clear
        $::_client message retry -chat bob@example.com -id [dict get $row timestamp]
        update
        set second [self_last_written_message]
        set row2 [lindex [dict get [$::_client message messagestore get latest bob@example.com] messages] 0]
        list $failed [expr {$second ne "" && [xsearch $second -get @id] eq [xsearch $first -get @id]}] \
            [xsearch $second body -get body] [dict get $row2 server_status] [dict get $row2 fail_reason]
    } -result {failed 1 again pending {}}

# The account's archive as a server keeps it, for the history tests below:
# a list of {id stamp from to body}. A note to oneself is in it twice, once
# as sent and once as received, under two archive ids and one stanza id, as
# Prosody files it; `with` matches the other party, which for a note is
# ourselves. The account-wide walk a connect makes (no `with`) finds nothing:
# every entry is older than its window.
proc self_archive_serve {archive} {
    foreach st [$::_client conn get_written] {
        if {[xsearch $st query -ns urn:xmpp:mam:2] eq ""} continue
        set iqId [xsearch $st -get @id]
        if {[dict exists $::self_answered $iqId]} continue
        dict set ::self_answered $iqId 1
        set qid [xsearch $st query -ns urn:xmpp:mam:2 -get @queryid]
        set with ""
        xsearch $st query x field -script f {
            if {[xsearch $f -get @var] eq "with"} { set with [xsearch $f value -get body] }
        }
        set max [xsearch $st query set max -get body]
        set hasBefore [expr {[xsearch $st query set before] ne ""}]
        set before [xsearch $st query set before -get body]
        set hits {}
        foreach e $archive {
            lassign $e id stamp from to
            set peer [expr {[jid bare $from] eq "user@example.com" ? [jid bare $to] : [jid bare $from]}]
            if {$with ne "" && $peer eq $with} { lappend hits $e }
        }
        if {$before ne ""} {
            set hits [lrange $hits 0 [lsearch -index 0 $hits $before]-1]
        }
        set complete [expr {$max eq "" || [llength $hits] <= $max}]
        if {!$complete} {
            set hits [expr {$hasBefore ? [lrange $hits end-[expr {$max - 1}] end]
                                       : [lrange $hits 0 [expr {$max - 1}]]}]
        }
        foreach e $hits {
            lassign $e id stamp from to body
            set oid o-[regsub {[ab]$} $id ""]
            $::_client mam onResultMessage [j message -from user@example.com -to user@example.com/laptop {
                j result -ns urn:xmpp:mam:2 -id $id -queryid $qid {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp $stamp
                        j message -type chat -from $from -to $to -id $oid {
                            j body -body $body
                            j origin-id -ns urn:xmpp:sid:0 -id $oid
                        }
                    }
                }
            }]
        }
        $::_client iq feed [j iq -type result -id $iqId -from user@example.com {
            j fin -ns urn:xmpp:mam:2 -complete [expr {$complete ? "true" : "false"}] {
                j set -ns http://jabber.org/protocol/rsm {
                    if {[llength $hits]} {
                        j first -body [lindex $hits 0 0]
                        j last -body [lindex $hits end 0]
                    }
                }
            }
        }]
    }
}

# One `message history` page of the chat with oneself, the archive answering
# whatever it asks; the timeline alone, as anotherim-js asks for it.
proc self_history {archive args} {
    set ::self_page __none
    $::_client message history -chat user@example.com -thread "" {*}$args \
        -command [list apply {{r} { set ::self_page $r }}]
    for {set k 0} {$k < 10 && $::self_page eq "__none"} {incr k} {
        self_archive_serve $archive
        update
    }
    return $::self_page
}

# The user (2026-10-01): "self-contact MAM is stuck on one message and
# nothing more". The chat with oneself is on the list whether or not this
# device holds any of it, so it is opened with nothing stored -- notes older
# than a first connect's walk, or a cleared chat -- and that first page was
# asked with no RSM <before/>: the archive's oldest page, and nothing older
# behind it.
test selfchat-history-pages-back-every-archived-note {a chat with oneself opened with nothing stored starts at the archive's newest note and pages back to its first, every note once and in order} \
    {*}$self_env -body {
        set ::self_answered {}
        # Two months back, older than a first connect's 30 days.
        set base [expr {[clock seconds] - 60 * 86400}]
        set archive {}
        for {set i 1} {$i <= 30} {incr i} {
            set stamp [clock format [expr {$base + $i * 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            foreach half {a b} {
                lappend archive [list n$i$half $stamp user@example.com/phone user@example.com "note $i"]
            }
            lappend archive [list c$i $stamp alice@example.com/x user@example.com "alice $i"]
        }
        self_ready
        for {set k 0} {$k < 10} {incr k} { self_archive_serve $archive; update }
        set before [llength [self_rows]]

        set got {}
        set page [self_history $archive -limit 10]
        set pages 0
        while {[llength $page] && [incr pages] < 20} {
            set got [concat [lmap m $page { dict get $m content body }] $got]
            set oldest [tcl::mathfunc::min {*}[lmap m $page { dict get $m timestamp }]]
            set page [self_history $archive -limit 10 -before $oldest]
        }
        set want [lmap i [lsearch -all [lrepeat 30 x] x] { string cat "note " [expr {$i + 1}] }]
        list $before [llength $got] [expr {$got eq $want}] \
            [dict get [$::_client message messagestore lastMessage user@example.com] content body]
    } -result {0 30 1 {note 30}}
