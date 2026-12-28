# Whose address a forward (XEP-0297) shows in a room: where the members do
# not see each other's JIDs, no person's JID goes in, by no path (files/
# forwarding.tcl Shown).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]

# We are in room@muc.example.com as `me`; what it says of itself besides
# being a room is FEATURES ({silent}: it has not answered).
proc fa_join {features {room room@muc.example.com}} {
    if {[$::_client conn cget -bound-jid] ne "$::acc/res"} {
        $::_client conn configure -bound-jid $::acc/res
        $::_client conn fire_ready 0
    }
    $::_client muc join -jid $room -nick me
    $::_client conn feed [j presence -from $room/me {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation member
            j status -code 110
        }
    }]
    foreach st [$::_client conn get_written] {
        if {$features eq "silent" || [dict get $st tag] ne "iq" || [xsearch $st -get @to] ne $room
                || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        $::_client conn feed [j iq -type result -from $room -id [xsearch $st -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                j feature -var http://jabber.org/protocol/muc
                foreach f $features { j feature -var $f }
            }
        }]
    }
    $::_client omemo set_enabled -jid $room -value 0
    foreach who {bob@example.com alice@example.com} { $::_client omemo set_enabled -jid $who -value 0 }
    $::_client conn clear
}

proc fa_name {jid name} {
    $::_client roster StoreItem [j item -jid $jid -name $name -subscription both]
}

# A row of CHAT by FROM, a new one each time; more fields in ARGS.
set fa_at 1000000
proc fa_row {chat from args} {
    incr ::fa_at 1000000
    $::_client message messagestore store [list [dict merge [dict create timestamp $::fa_at chat_jid $chat \
        from_jid $from body "hello there" server_id "" own_id "" raw_xml "" origin_id orig-$::fa_at] $args]]
}

# The last such row forwarded to TO: the stanza written.
proc fa_forward {chat to} {
    $::_client conn clear
    $::_client message forward -chat $chat -id [row_id_of $::_client $chat $::fa_at] -to $to
    set last ""
    foreach st [$::_client conn get_written] { if {[dict get $st tag] eq "message"} { set last $st } }
    return $last
}

# {inner from, its nick, its id, who the outer body names, whether the
# stanza holds alice's address anywhere}
proc fa_told {st} {
    set in [xsearch $st forwarded -ns urn:xmpp:forward:0 message -get node]
    list [xsearch $in -get @from] [xsearch $in nick -ns http://jabber.org/protocol/nick -get body] \
        [regsub {^orig-\d+$} [xsearch $in -get @id] orig] [lindex [regexp -inline {Forwarded from ([^\n]*)} [xsearch $st body -get body]] 1] \
        [expr {[string first alice@example.com [::tacky::core::xml::write $st]] >= 0}]
}

proc fa_last {chat} { lindex [dict get [$::_client message messagestore get latest $chat] messages] end }

test forward-author-no-jid-where-members-do-not-see-each-others \
    {a contact's message into a semi-anonymous room, one that has not said what it is, and a private chat in one: no JID in the stanza, inside or in the words; the roster's name in a XEP-0172 nick, the original's id left out} \
    {*}$common -body {
        fa_join muc_semianonymous
        fa_join silent quiet@muc.example.com
        fa_name alice@example.com "Alice R"
        fa_row alice@example.com alice@example.com
        lmap to {room@muc.example.com?join quiet@muc.example.com?join room@muc.example.com/bob} {
            fa_told [fa_forward alice@example.com $to]
        }
    } -result [lrepeat 3 {{} {Alice R} {} {Alice R} 0}]

test forward-author-jid-where-members-see-each-others \
    {into a non-anonymous room and a one-to-one chat the author's JID and the original's id go as before} \
    {*}$common -body {
        fa_join muc_nonanonymous
        fa_name alice@example.com "Alice R"
        fa_row alice@example.com alice@example.com
        lmap to {room@muc.example.com?join bob@example.com} { fa_told [fa_forward alice@example.com $to] }
    } -result [lrepeat 2 {alice@example.com {} orig {Alice R} 1}]

test forward-author-a-name-that-tells-the-address-is-none \
    {no name, or one that is a JID, a phone number or the JID's localpart in any case: "someone", so that no reader takes the words for the forwarder's; a name with digits stays} \
    {*}$common -body {
        fa_join muc_semianonymous
        lmap name {{} alice@example.com "Al (alice@example.com)" {+372 5555 1234} alice Alice " ALICE" {Alice 2}} {
            fa_name alice@example.com $name
            fa_row alice@example.com alice@example.com
            lrange [fa_told [fa_forward alice@example.com room@muc.example.com?join]] 0 3
        }
    } -result [list {*}[lrepeat 7 {{} someone {} someone}] {{} {Alice 2} {} {Alice 2}}]

test forward-author-a-forward-received-and-a-room-s-occupant \
    {a forward received, sent on into a semi-anonymous room, loses its author's JID and ids too; an occupant's room/nick is no person's JID and stays, with the id and stanza-id the room gave} \
    {*}$common -body {
        fa_join muc_semianonymous
        fa_row bob@example.com bob@example.com forward \
            {name "Alice R" from alice@example.com date 5 peer "" id "" orig_id tg-4455667-12}
        set out [list [fa_told [fa_forward bob@example.com room@muc.example.com?join]]]
        fa_row other@muc.example.com?join other@muc.example.com/nick server_id sid9
        set st [fa_forward other@muc.example.com?join room@muc.example.com?join]
        lappend out [fa_told $st] [xsearch $st forwarded message stanza-id -get @id]
    } -result {{{} {Alice R} {} {Alice R} 0} {other@muc.example.com/nick {} orig nick 0} sid9}

test forward-author-a-gateway-s-contact \
    {a gateway's contact, whose JID and message id hold their number there: neither goes into a semi-anonymous room, nor the id with a message of ours from that chat; into the gateway's own non-anonymous room both go, for its network's own forward} \
    {*}$common -body {
        fa_join muc_semianonymous
        fa_join muc_nonanonymous -1005@tg.example.com
        fa_name 4455667@tg.example.com Tess
        set out {}
        foreach from [list 4455667@tg.example.com $::acc] id {tg-4455667-11 tg-4455667-12} {
            fa_row 4455667@tg.example.com $from origin_id $id
            set st [fa_forward 4455667@tg.example.com room@muc.example.com?join]
            lappend out [lrange [fa_told $st] 0 3] [string first 4455667 [::tacky::core::xml::write $st]]
        }
        fa_row 4455667@tg.example.com 4455667@tg.example.com origin_id tg-4455667-13
        lappend out [lrange [fa_told [fa_forward 4455667@tg.example.com -1005@tg.example.com?join]] 0 3]
    } -result {{{} Tess {} Tess} -1 {room@muc.example.com/me {} {} me} -1 {4455667@tg.example.com {} tg-4455667-13 Tess}}

test forward-author-the-row-and-its-retry \
    {our row says what the readers are told and still leads back to the original; a row an older version stored with the JID goes out again without it} \
    {*}$common -body {
        fa_join muc_semianonymous
        fa_name alice@example.com "Alice R"
        fa_row alice@example.com alice@example.com
        fa_forward alice@example.com room@muc.example.com?join
        set row [fa_last room@muc.example.com?join]
        set out [lmap k {forward_author forward_from forward_chat} { dict get $row $k }]
        fa_row room@muc.example.com?join room@muc.example.com/me own_id old-1 server_status pending \
            forward {name "" from alice@example.com date 5 peer "" id "" orig_id orig-1}
        $::_client conn clear
        $::_client message RetrySend [dict create chat_jid room@muc.example.com?join \
            body "hello there" own_id old-1 encryption ""]
        lappend out [fa_told [lindex [$::_client conn get_written] end]]
    } -result {{Alice R} {} alice@example.com {{} someone {} someone 0}}

test forward-author-hidden-is-still-a-forward-to-its-reader \
    {what goes into the room, read by libtacky: a forward by the name, with no address, its words alone} \
    {*}$common -body {
        fa_join muc_semianonymous
        fa_row alice@example.com alice@example.com
        set st [fa_forward alice@example.com room@muc.example.com?join]
        dict set st attrs from room@muc.example.com/eve
        set m [$::_client message ParseMessage $st -chat_jid room@muc.example.com?join -timestamp 5000000 -server_id s1]
        list [dict get $m body] [dict get [dict get $m forward] name] [dict get [dict get $m forward] from]
    } -result {{hello there} someone {}}

test forward-author-a-file \
    {a file's forward into a semi-anonymous room, and the same row uploaded again: no JID} \
    {*}$common -body {
        fa_join muc_semianonymous
        fa_name alice@example.com "Alice R"
        fa_row alice@example.com alice@example.com body https://dl.example/GET/pic.png \
            attachments [list {url https://dl.example/GET/pic.png path {} type image name pic.png size 4 mime image/png kind {} duration 0}]
        set out [list [fa_told [fa_forward alice@example.com room@muc.example.com?join]]]
        set header {name "" from alice@example.com date 2 peer "" id ""}
        fa_row room@muc.example.com?join room@muc.example.com/me own_id up-1 origin_id up-1 \
            server_status uploading forward $header
        $::_client conn clear
        $::_client message OnForwardUploaded room@muc.example.com?join up-1 $::fa_at \
            {url {} path {} type image name pic.png size 4 mime image/png kind {} duration 0} $header "" https://dl.example/GET/new.png
        lappend out [fa_told [lindex [$::_client conn get_written] end]]
    } -result {{{} {Alice R} {} {} 0} {{} someone {} {} 0}}
