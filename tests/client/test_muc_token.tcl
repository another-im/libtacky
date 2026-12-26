# XEP-0488 MUC Token Invite (since 1.2.0, tacky/xmpp/rooms/muc.tcl and
# roominvite.tcl): links made, listed and revoked through the room, and a join
# by link presenting the token as the join's password.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set tok_env [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set ROOM room@muc.example.com
set NS urn:xmpp:muc-token-invite:0

proc last_iq {} {
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq"} { set last $st }
    }
    return $last
}

proc answer {iq type body} {
    c.conn feed [j iq -type $type -from [xsearch $iq -get @to] -id [xsearch $iq -get @id] $body]
}

# A plain XEP-0045 room's disco#info answer to the iq IQ (join_by_link asks
# it first, to tell a MUX room).
proc plain_room_info {iq} {
    answer $iq result {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text
            j feature -var http://jabber.org/protocol/muc
            j feature -var urn:xmpp:muc-token-invite:0
        }
    }
}

proc capture {} {
    set ::got NONE
    set ::err ""
    list -command [list apply {{r} { set ::got $r }}] \
        -onerror [list apply {{e} { set ::err $e }}]
}

test token-create-asks-for-a-single-use-token-and-answers-the-uri \
    {create_invite_link sends <request counter='1'/> to the room and answers xmpp:room?join;password=TOKEN} \
    {*}$tok_env -body {
        c muc create_invite_link -jid $ROOM {*}[capture]
        set iq [last_iq]
        answer $iq result { j token -ns $::NS -body " lyQZ1RzacYTlf3svGODYq1xVabNnMc2x " }
        list [xsearch $iq -get @type] [xsearch $iq -get @to] \
            [xsearch $iq request -ns $NS -get @counter] [xsearch $iq request -ns $NS -get @delay] $::got
    } -result {set room@muc.example.com 1 {} {xmpp:room@muc.example.com?join;password=lyQZ1RzacYTlf3svGODYq1xVabNnMc2x}}

test token-create-reusable-with-a-time-limit \
    {-reusable 1 sends no counter, -expires its delay} \
    {*}$tok_env -body {
        c muc create_invite_link -jid $ROOM -reusable 1 -expires 3600 {*}[capture]
        set iq [last_iq]
        list [xsearch $iq request -get @counter] [xsearch $iq request -get @delay]
    } -result {{} 3600}

test token-create-refuses-a-bad-expiry \
    {a non-positive -expires is refused before anything goes out} \
    {*}$tok_env -body {
        set n [llength [c.conn get_written]]
        list [catch {c muc create_invite_link -jid $ROOM -expires -5 {*}[capture]} m] $m \
            [expr {[llength [c.conn get_written]] - $n}]
    } -result {1 {muc create_invite_link: -expires is a number of seconds} 0}

test token-a-refusal-reaches-the-onerror \
    {the room's forbidden, even written as a result carrying <error/> as the specification's examples do, is a refusal in words} \
    {*}$tok_env -body {
        c muc create_invite_link -jid $ROOM {*}[capture]
        answer [last_iq] result {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        list $::got $::err
    } -result {NONE {The room does not let us manage invite links}}

test token-a-room-without-the-feature-is-not-asked \
    {in a room whose disco#info answered without urn:xmpp:muc-token-invite:0 nothing is sent} \
    {*}$tok_env -body {
        c muc join -jid $ROOM -nick me
        set q [last_iq]
        answer $q result {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text
                j feature -var http://jabber.org/protocol/muc
            }
        }
        set n [llength [c.conn get_written]]
        list [catch {c muc create_invite_link -jid $ROOM {*}[capture]} m] $m \
            [expr {[llength [c.conn get_written]] - $n}]
    } -result {1 {The room does not hand out invite links (XEP-0488)} 0}

test token-list-reads-the-rooms-tokens \
    {invite_links lists each token with its URI and what is left of its limits} \
    {*}$tok_env -body {
        c muc invite_links -jid $ROOM {*}[capture]
        set iq [last_iq]
        answer $iq result {
            j tokens -ns $::NS {
                j token -ns $::NS -counter 3 -body lyQZ
                j token -ns $::NS -delay 183 -creator louise@example.org -body HIFa
            }
        }
        list [xsearch $iq -get @type] [llength [xsearch $iq tokens -ns $NS]] $::got
    } -result {get 1 {{token lyQZ uri {xmpp:room@muc.example.com?join;password=lyQZ} uses_left 3} {token HIFa uri {xmpp:room@muc.example.com?join;password=HIFa} expires_in 183 creator louise@example.org}}}

test token-revoke-takes-a-token-or-its-uri \
    {revoke_invite_link sends <revoke>TOKEN</revoke>, the token read out of a URI too, and answers ""} \
    {*}$tok_env -body {
        c muc revoke_invite_link -jid $ROOM -token {xmpp:room@muc.example.com?join;password=abc} {*}[capture]
        set iq [last_iq]
        answer $iq result {}
        list [xsearch $iq revoke -ns $NS -get body] $::got
    } -result {abc {}}

test token-revoke-of-an-unknown-token \
    {item-not-found is "No such invite link"} \
    {*}$tok_env -body {
        c muc revoke_invite_link -jid $ROOM -token nope {*}[capture]
        answer [last_iq] error {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set ::err
    } -result {No such invite link}

test token-join-by-link-presents-the-token-as-the-password \
    {join_by_link joins the room the URI names, the token as <password/>, and answers the room's JID once in} \
    {*}$tok_env -body {
        c muc join_by_link -uri {xmpp:Room@MUC.example.com?join;password=s3cr%2Bt} -nick alice {*}[capture]
        set q [last_iq]
        plain_room_info $q
        set p ""
        foreach st [c.conn get_written] { if {[dict get $st tag] eq "presence"} { set p $st } }
        c.conn feed [j presence -from room@muc.example.com/alice {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        list [xsearch $q -get @to] [xsearch $q query -get ns] \
            [xsearch $p -get @to] [xsearch $p x -ns http://jabber.org/protocol/muc password -get body] $::got
    } -result {room@muc.example.com http://jabber.org/protocol/disco#info room@muc.example.com/alice s3cr+t room@muc.example.com}

test token-join-by-link-a-room-that-gives-no-disco-info \
    {a room refusing the disco#info asked first is joined with the token as the password} \
    {*}$tok_env -body {
        c muc join_by_link -uri {xmpp:room@muc.example.com?join;password=t0k} -nick alice {*}[capture]
        answer [last_iq] error {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set p ""
        foreach st [c.conn get_written] { if {[dict get $st tag] eq "presence"} { set p $st } }
        list [xsearch $p -get @to] [xsearch $p x -ns http://jabber.org/protocol/muc password -get body]
    } -result {room@muc.example.com/alice t0k}

test token-join-by-link-with-an-expired-token \
    {the room's not-authorized with <expired-token/> fails the join as an expired link} \
    {*}$tok_env -body {
        c muc join_by_link -uri {xmpp:room@muc.example.com?join;password=old} -nick alice {*}[capture]
        plain_room_info [last_iq]
        c.conn feed [j presence -type error -from room@muc.example.com/alice {
            j error -type auth {
                j not-authorized -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j expired-token -ns $::NS
            }
        }]
        list $::got $::err
    } -result {NONE {The invite link has expired}}

test token-join-by-link-takes-a-room-name-an-invitation-takes \
    {a room with a middle dot in its name, as its server allows, is joined by its link; one with an invisible character, or an occupant of a room, is not} \
    {*}$tok_env -body {
        c muc join_by_link -uri {xmpp:a%C2%B7b@muc.example.com?join;password=t0k} -nick alice {*}[capture]
        set out [list [expr {[xsearch [last_iq] -get @to] eq "a\u00b7b@muc.example.com"}]]
        foreach r {a%E2%80%8E@muc.example.com room@muc.example.com/nick} {
            lappend out [catch {c muc join_by_link -uri "xmpp:$r?join;password=t0k" -nick alice {*}[capture]} m] $m
        }
        set out
    } -result {1 1 {muc join_by_link: the link names no room} 1 {muc join_by_link: the link names no room}}

test token-join-by-link-refuses-what-is-no-link \
    {a URI without a password is not an invite link} \
    {*}$tok_env -body {
        list [catch {c muc join_by_link -uri xmpp:room@muc.example.com?join {*}[capture]} m] $m
    } -result {1 {muc join_by_link: not an invite link (xmpp:room?join;password=TOKEN)}}
