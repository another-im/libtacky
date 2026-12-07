# Tests for a chat's groups as folders (https://ns.another.im/folders/0):
# a room's groups in its bookmark (bookmarks set_groups, get's groups, the
# chat list's room row, a workspace's groups rule) and a gateway told of
# the user's change of a contact's or a room's groups (roster TellFolders).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set folders_common [tacky_env -mock conn -own-pep 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set FNS https://ns.another.im/folders/0

proc f_bookmark {jid {ext ""}} {
    c bookmarks Put [dict create jid $jid name Room autojoin 0 nick me password "" extensions $ext]
}

proc f_groups {jid} {
    foreach item [c bookmarks get] {
        if {[dict get $item jid] eq $jid} { return [dict get $item groups] }
    }
    return missing
}

# The <conference/> of the last bookmark publish written.
proc f_published {} {
    foreach st [lreverse [c.conn get_written]] {
        set conf [xsearch $st pubsub publish item conference]
        if {[llength $conf]} { return [lindex $conf 0] }
    }
    return ""
}

proc f_ack {} {
    foreach iq [c.conn get_written] {
        if {[dict get $iq tag] ne "iq" || [xsearch $iq -get @to] ne ""} continue
        c.conn feed [j iq -type result -id [xsearch $iq -get @id]]
    }
    update idletasks
}

# The last stanza written to $to.
proc f_to {to} {
    foreach st [lreverse [c.conn get_written]] {
        if {[xsearch $st -get @to] eq $to} { return $st }
    }
    return ""
}

# The account registered with the transport $dom (its bare domain in the
# roster at subscription both).
proc f_registered {dom} {
    c roster StoreItem [j item -jid $dom -subscription both]
}

# Answer the disco#info asked of $dom with a gateway identity and $features.
proc f_disco {dom features} {
    set q [f_to $dom]
    c.conn feed [j iq -type result -id [xsearch $q -get @id] -from $dom {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category gateway -type telegram -name GW
            foreach f $features { j feature -var $f }
        }
    }]
    update idletasks
}

# The <folders/> iqs written, as {to jid {folder ..}} each.
proc f_told {} {
    set out {}
    foreach st [c.conn get_written] {
        foreach f [xsearch $st folders -ns $::FNS] {
            lappend out [list [xsearch $st -get @to] [xsearch $f -get @jid] [xsearch $f folder -gather body]]
        }
    }
    return $out
}

# -- the bookmark extension ---------------------------------------------------

test folders-set-groups-wire-shape \
    {set_groups republishes the room's bookmark with <folders/> naming each group sorted, blanks and repeats left out, and get says them as groups} \
    {*}$folders_common \
    -body {
        f_bookmark room@muc.example.com
        c.conn clear
        c bookmarks set_groups -jid room@muc.example.com?join -groups {Work {  } Friends Work}
        set conf [f_published]
        list [xsearch $conf extensions folders folder -ns $FNS -gather body] \
            [xsearch $conf -get @name] [f_groups room@muc.example.com]
    } -result {{Friends Work} Room {Friends Work}}

test folders-set-groups-empty-removes-keeps-other-extensions \
    {an empty list republishes the bookmark without <folders/>, keeping the pin} \
    {*}$folders_common \
    -body {
        f_bookmark room@muc.example.com
        c bookmarks pin -jid room@muc.example.com -pinned 1
        f_ack
        c bookmarks set_groups -jid room@muc.example.com -groups {Work}
        f_ack
        c.conn clear
        c bookmarks set_groups -jid room@muc.example.com -groups {}
        set conf [f_published]
        list [llength [xsearch $conf extensions folders -ns $FNS]] \
            [llength [xsearch $conf extensions pinned -ns urn:xmpp:bookmarks-pinning:0]] \
            [f_groups room@muc.example.com]
    } -result {0 1 {}}

test folders-set-groups-refuses-no-bookmark-and-same-sends-nothing \
    {set_groups refuses a room with no bookmark, and groups already as asked publish nothing} \
    {*}$folders_common \
    -body {
        c.conn clear
        set a [catch {c bookmarks set_groups -jid room@muc.example.com -groups {Work}} e]
        f_bookmark room@muc.example.com
        c bookmarks set_groups -jid room@muc.example.com -groups {Work Friends}
        f_ack
        c.conn clear
        c bookmarks set_groups -jid room@muc.example.com -groups {Friends Work}
        list $a $e [llength [c.conn get_written]]
    } -result {1 {bookmarks set_groups: no bookmark for room@muc.example.com} 0}

test folders-from-another-device-read-as-groups \
    {another device's (or a gateway's) bookmark with <folders/> reads as the room's groups, blank folders left out, and set_notification keeps the element} \
    {*}$folders_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j message -from user@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id -1001@tg.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -autojoin false -name "Club" {
                            j extensions {
                                j folders -ns $::FNS {
                                    j folder -body Reading
                                    j folder -body " "
                                    j folder -body Friends
                                }
                            }
                        }
                    }
                }
            }
        }]
        set before [f_groups -1001@tg.example.com]
        c.conn clear
        c bookmarks set_notification -jid -1001@tg.example.com -value never
        set conf [f_published]
        set held [lindex [xsearch $conf extensions folders -ns $FNS] 0]
        list $before [llength [xsearch $held folder]]
    } -result {{Friends Reading} 3}

test folders-room-row-carries-groups \
    {the chat list's row of a room carries its bookmark's groups, as a contact's carries its roster groups} \
    {*}$folders_common \
    -body {
        f_bookmark room@muc.example.com [j extensions -ns urn:xmpp:bookmarks:1 {
            j folders -ns $::FNS { j folder -body Work }
        }]
        f_bookmark plain@muc.example.com
        set out {}
        foreach e [c chatlist get] {
            if {[dict get $e jid] in {room@muc.example.com?join plain@muc.example.com?join}} {
                lappend out [dict get $e jid] [dict getdef $e groups {}]
            }
        }
        set out
    } -result {plain@muc.example.com?join {} room@muc.example.com?join Work}

# -- telling the gateway --------------------------------------------------------

test folders-roster-groups-told-to-the-gateway \
    {a changed roster item -groups of a registered gateway's contact asks the gateway's disco#info and, its feature there, sends the whole sorted list in <folders jid/>} \
    {*}$folders_common \
    -body {
        f_registered tg.example.com
        c roster StoreItem [j item -jid 42@tg.example.com -subscription both { j group -body Old }]
        c.conn clear
        c roster item -jid 42@tg.example.com -groups {Work Friends}
        set ask [f_to tg.example.com]
        set out [list [llength [xsearch $ask query -ns http://jabber.org/protocol/disco#info]]]
        f_disco tg.example.com [list $FNS]
        lappend out [f_told] [xsearch [f_to tg.example.com] -get @type]
    } -result {1 {{tg.example.com 42@tg.example.com {Friends Work}}} set}

test folders-roster-tell-needs-a-change-the-feature-and-registration \
    {nothing is told for a name-only change, groups as stored, a gateway without the feature, a domain the account is not registered with, or a contact on the account's own server} \
    {*}$folders_common \
    -body {
        f_registered tg.example.com
        f_registered plain.example.net
        c roster StoreItem [j item -jid 42@tg.example.com -subscription both { j group -body Work }]
        c.conn clear
        c roster item -jid 42@tg.example.com -name Zed
        c roster item -jid 42@tg.example.com -groups {Work}
        set quiet [llength [f_to tg.example.com]]
        c roster item -jid 7@plain.example.net -groups {Work}
        f_disco plain.example.net {urn:xmpp:blocking}
        c roster item -jid 1@evil.example -groups {Work}
        c roster item -jid bob@test.example.com -groups {Work}
        list $quiet [f_told] [llength [f_to evil.example]]
    } -result {0 {} 0}

test folders-room-groups-told-to-the-gateway \
    {set_groups of a registered gateway's room tells the gateway the room's list, an empty one too} \
    {*}$folders_common \
    -body {
        f_registered tg.example.com
        f_bookmark -1001@tg.example.com [j extensions -ns urn:xmpp:bookmarks:1 {
            j folders -ns $::FNS { j folder -body Work }
        }]
        c.conn clear
        c bookmarks set_groups -jid -1001@tg.example.com -groups {Reading}
        f_ack
        f_disco tg.example.com [list $FNS]
        c bookmarks set_groups -jid -1001@tg.example.com -groups {}
        f_ack
        f_told
    } -result {{tg.example.com -1001@tg.example.com Reading} {tg.example.com -1001@tg.example.com {}}}

test folders-gateway-refusal-is-logged \
    {a gateway's refusal of the groups is logged with its text and changes nothing here} \
    {*}$folders_common \
    -body {
        set ::f_log {}
        jlog configure -logproc {apply {{r} { lappend ::f_log [dict get $r -text] }}} -defaultlevel debug
        f_registered tg.example.com
        c roster StoreItem [j item -jid 42@tg.example.com -subscription both]
        c roster item -jid 42@tg.example.com -groups {Work}
        f_disco tg.example.com [list $FNS]
        set iq [f_to tg.example.com]
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from tg.example.com {
            j error -type cancel {
                j bad-request -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "a folder can't be empty"
            }
        }]
        update idletasks
        llength [lsearch -all -glob $::f_log "*tg.example.com refused the groups of 42@tg.example.com: a folder can't be empty*"]
    } -cleanup {
        jlog configure -logproc {} -defaultlevel warning
    } -result 1

cleanupTests
