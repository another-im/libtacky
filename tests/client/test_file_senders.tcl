# The auto-download gate's sender half in rooms, and the senders the user
# trusts for auto-download (tacky_file AdmitsSender, SenderTrusted,
# trust_sender; since 1.3.0-beta6). The user, 2026-11-22: "in MUCs, even
# from my contacts I don't receive images automatically, and that's a bug",
# and "we should have an option to whitelist a sender (basically we can
# virtually add them to contacts)".
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set ROOM room@muc.example.com
set NS_MUC_USER http://jabber.org/protocol/muc#user
set NS_OCC urn:xmpp:occupant-id:0
set NS_SENDERS https://ns.another.im/autofetch-senders/0
set UP https://upload.test.example.com/x.png

set senv [tacky_env -mock conn -account $acc -bound-jid $acc/res -capture-emit 1]

proc s_contact {jid {sub both}} {
    $::_client roster StoreItem [j item -jid $jid -subscription $sub]
}

proc s_policy {v} { tacky setting set -key attachment_autofetch -value $v }

# The join's disco#info answered with $features ("none": left unanswered).
proc s_join {features} {
    $::_client muc join -jid $::ROOM -nick me
    if {$features ne "none"} {
        set q ""
        foreach st [$::_client conn get_written] {
            if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $::ROOM
                    && [xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""} {
                set q $st
            }
        }
        $::_client conn feed [j iq -type result -from $::ROOM -id [xsearch $q -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category conference -type text -name Room
                foreach f $features { j feature -var $f }
            }
        }]
    }
    s_presence me 1 occ-me
}

# A room presence from $nick with the occupant id $occ and the real JID
# $real where not ""; ours when $self; gone when $type is unavailable.
proc s_presence {nick self occ {real ""} {type ""}} {
    set attrs [list -from $::ROOM/$nick]
    if {$type ne ""} { lappend attrs -type $type }
    $::_client conn feed [j presence {*}$attrs {
        if {$occ ne ""} { j occupant-id -ns $::NS_OCC -id $occ }
        j x -ns $::NS_MUC_USER {
            set role [expr {$type eq "unavailable" ? "none" : "participant"}]
            if {$real ne ""} {
                j item -role $role -affiliation member -jid $real
            } else {
                j item -role $role -affiliation member
            }
            if {$self} { j status -code 110 }
        }
    }]
}

proc s_allowed {from {occ ""}} { $::_client file AutofetchAllowed $from $occ }

proc s_events {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "file" && [lindex $e 1] eq "<TrustedSenders>"} {
            lappend out [dict get [lrange $e 2 end] -senders]
        }
    }
    return $out
}

set VOUCHES {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0}
set SHOWS {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 muc_nonanonymous}

# --- a room's occupant who is a contact -------------------------------------

test senders-room-contact-by-the-occupant-id-after-they-left \
    {a contact's file in a room comes by itself by the occupant id the room vouched for, after they left and under another nick too (archive catch-up); the nick alone does not, nor another id under the same nick} \
    {*}$senv -body {
        s_policy contacts
        s_contact friend@test.example.com
        s_join $::SHOWS
        s_presence fr 0 occ-f friend@test.example.com/phone
        set out [list here=[s_allowed $::ROOM/fr occ-f]]
        s_presence fr 0 occ-f friend@test.example.com/phone unavailable
        lappend out gone=[s_allowed $::ROOM/fr occ-f] \
            renamed=[s_allowed $::ROOM/other occ-f] \
            nickAlone=[s_allowed $::ROOM/fr]
        # Someone else now holds the nick: their id is theirs.
        s_presence fr 0 occ-s stranger@elsewhere.example/x
        lappend out newHolder=[s_allowed $::ROOM/fr occ-s] \
            oldId=[s_allowed $::ROOM/fr occ-f] \
            unknownId=[s_allowed $::ROOM/fr occ-zz]
    } -result {here=1 gone=1 renamed=1 nickAlone=0 newHolder=0 oldId=1 unknownId=0}

test senders-room-semi-anonymous-shows-us-the-owner-a-contact \
    {in a semi-anonymous room whose owner we are, the real JID the room gives us admits a mutual contact's file over the wire, by the occupant id and by the nick (one with a space); a stranger there is refused until trusted, and then kept by their JID (interop#88 bug 13: ejabberd, Prosody)} \
    {*}$senv -body {
        s_policy contacts
        s_contact friend@test.example.com
        s_join {http://jabber.org/protocol/muc urn:xmpp:occupant-id:0 muc_semianonymous}
        # Our own presence as the room's owner: the room shows us real JIDs.
        $::_client conn feed [j presence -from $::ROOM/me {
            j occupant-id -ns $::NS_OCC -id occ-me
            j x -ns $::NS_MUC_USER {
                j item -role moderator -affiliation owner -jid $::acc/res
                j status -code 110
            }
        }]
        $::_client conn feed [j presence -from "$::ROOM/Friend Kiwi" {
            j occupant-id -ns $::NS_OCC -id occ-f
            j x -ns $::NS_MUC_USER {
                j item -role participant -affiliation none -jid {friend@test.example.com/monocles chat.x1}
            }
        }]
        s_presence st 0 occ-s stranger@elsewhere.example/x
        set admitted {apply {{from {occ ""}} {
            tacky file sender_admitted -acc $::acc -from $from \
                {*}[if {$occ ne ""} {list -occupant_id $occ}]
        }}}
        set out [list byId=[{*}$admitted "$::ROOM/Friend Kiwi" occ-f] \
            byNick=[{*}$admitted "$::ROOM/Friend Kiwi"] \
            stranger=[{*}$admitted $::ROOM/st occ-s]]
        lappend out [tacky file trust_sender -acc $::acc -room $::ROOM -occupant_id occ-s -nick st] \
            trusted=[{*}$admitted $::ROOM/st occ-s]
    } -result {byId=1 byNick=1 stranger=0 {{jid stranger@elsewhere.example room {} occupant_id {} nick {}}} trusted=1}

test senders-room-contact-half-subscription-is-no-contact \
    {an occupant the room shows to be a contact at subscription to or from is refused, as in a one-to-one chat} \
    {*}$senv -body {
        s_policy contacts
        s_contact half@test.example.com to
        s_join $::SHOWS
        s_presence h 0 occ-h half@test.example.com/a
        s_allowed $::ROOM/h occ-h
    } -result 0

test senders-room-without-ids-judges-the-occupant-here \
    {in a room that vouches for no occupant ids the occupant now under the nick is judged by the JID the room shows; an id the message names is not taken from the occupant's own presence} \
    {*}$senv -body {
        s_policy contacts
        s_contact friend@test.example.com
        s_join {http://jabber.org/protocol/muc muc_nonanonymous}
        s_presence fr 0 occ-f friend@test.example.com/phone
        s_presence st 0 occ-s
        list friend=[s_allowed $::ROOM/fr] stranger=[s_allowed $::ROOM/st] \
            spoofedId=[s_allowed $::ROOM/st occ-zz]
    } -result {friend=1 stranger=0 spoofedId=0}

test senders-room-anonymous-occupant-is-no-contact \
    {an occupant whose JID the room hides is no contact, whoever the nick names} \
    {*}$senv -body {
        s_policy contacts
        s_contact friend@test.example.com
        s_join $::VOUCHES
        s_presence friend@test.example.com 0 occ-a
        list [s_allowed $::ROOM/friend@test.example.com occ-a] \
            [s_allowed $::ROOM/friend@test.example.com]
    } -result {0 0}

test senders-room-contact-under-never-and-the-refusal \
    {a contact in a room passes AutofetchRefusal on our own server; under never it is refused} \
    {*}$senv -body {
        s_policy contacts
        s_contact friend@test.example.com
        s_join $::SHOWS
        s_presence fr 0 occ-f friend@test.example.com/phone
        set out [list [$::_client file AutofetchRefusal $::UP $::ROOM/fr occ-f]]
        s_policy never
        lappend out [$::_client file AutofetchRefusal $::UP $::ROOM/fr occ-f]
    } -result {{} autofetch-blocked}

# --- trusted senders ---------------------------------------------------------

test senders-trusted-stranger-is-a-contact-for-auto-download \
    {a stranger trusted for auto-download is admitted as a contact, under never not; untrusted again, refused} \
    {*}$senv -body {
        s_policy contacts
        set out [list before=[s_allowed stranger@elsewhere.example/x]]
        set list [$::_client file trust_sender -jid Stranger@elsewhere.example/phone]
        lappend out $list trusted=[s_allowed stranger@elsewhere.example/x] \
            refusal=[$::_client file AutofetchRefusal $::UP stranger@elsewhere.example]
        s_policy never
        lappend out never=[s_allowed stranger@elsewhere.example/x]
        s_policy contacts
        lappend out [$::_client file untrust_sender -jid stranger@elsewhere.example] \
            after=[s_allowed stranger@elsewhere.example/x]
    } -result {before=0 {{jid stranger@elsewhere.example room {} occupant_id {} nick {}}} trusted=1 refusal= never=0 {} after=0}

test senders-trusting-an-occupant-the-room-shows-keeps-their-jid \
    {trusting an occupant by room and occupant id keeps their real JID where the room shows it, which then counts in a one-to-one chat too; untrusting by the occupant id removes it} \
    {*}$senv -body {
        s_policy contacts
        s_join $::SHOWS
        s_presence st 0 occ-s stranger@elsewhere.example/x
        set out [list [$::_client file trust_sender -room $::ROOM -occupant_id occ-s -nick st]]
        lappend out room=[s_allowed $::ROOM/st occ-s] direct=[s_allowed stranger@elsewhere.example]
        lappend out [$::_client file untrust_sender -room $::ROOM -occupant_id occ-s]
        lappend out room=[s_allowed $::ROOM/st occ-s]
    } -result {{{jid stranger@elsewhere.example room {} occupant_id {} nick {}}} room=1 direct=1 {} room=0}

test senders-trusting-an-anonymous-occupant-keeps-the-occupant-id \
    {an occupant whose JID the room hides is trusted by the id the room vouches for: in that room, under any nick, for a message carrying that id alone} \
    {*}$senv -body {
        s_policy contacts
        s_join $::VOUCHES
        s_presence anon 0 occ-a
        set out [list [$::_client file trust_sender -room $::ROOM -occupant_id occ-a -nick anon]]
        lappend out id=[s_allowed $::ROOM/anon occ-a] renamed=[s_allowed $::ROOM/new occ-a] \
            noId=[s_allowed $::ROOM/anon] otherId=[s_allowed $::ROOM/anon occ-b] \
            otherRoom=[s_allowed other@muc.example.com/anon occ-a]
        # The same occupant trusted again under a newer nick: one entry.
        lappend out [$::_client file trust_sender -room $::ROOM -occupant_id occ-a -nick anon2]
    } -result {{{jid {} room room@muc.example.com occupant_id occ-a nick anon}} id=1 renamed=1 noId=0 otherId=0 otherRoom=0 {{jid {} room room@muc.example.com occupant_id occ-a nick anon2}}}

test senders-trust-refused-where-nothing-tells-people-apart \
    {an occupant of a room that vouches for no ids and hides their JID cannot be trusted; nor a room, a room's nick by JID, or nobody} \
    {*}$senv -body {
        s_join {http://jabber.org/protocol/muc}
        s_presence anon 0 ""
        set out {}
        foreach args [list [list -room $::ROOM -occupant_id occ-a] [list -jid $::ROOM] \
                [list -jid $::ROOM/anon] {} [list -room $::ROOM] [list -jid "not a jid@@"]] {
            lappend out [catch {$::_client file trust_sender {*}$args}]
        }
        lappend out [$::_client file trusted_senders]
    } -result {1 1 1 1 1 1 {}}

test senders-change-is-stamped-told-and-kept \
    {a change stamps the list past the clock and the stamp it had, tells file <TrustedSenders>, and one that changes nothing tells nothing} \
    {*}$senv -body {
        $::_client setting set -key autofetch_senders_ts -value [expr {[clock microseconds] + 60000000}]
        set before [$::_client file sendersTs]
        $::_client file trust_sender -jid a@example.org
        $::_client file trust_sender -jid a@example.org
        $::_client file untrust_sender -jid b@example.org
        list [expr {[$::_client file sendersTs] > $before}] [s_events] \
            [$::_client setting get -key autofetch_senders]
    } -result {1 {{{jid a@example.org room {} occupant_id {} nick {}}}} {{jid a@example.org}}}

test senders-the-wire-verbs {trust_sender, trusted_senders, untrust_sender and sender_admitted answer over the wire} \
    {*}$senv -body {
        s_policy contacts
        set out [list [tacky file sender_admitted -acc $::acc -from carol@example.org]]
        tacky file trust_sender -acc $::acc -jid carol@example.org
        lappend out [tacky file trusted_senders -acc $::acc] \
            [tacky file sender_admitted -acc $::acc -from carol@example.org/x]
        tacky file untrust_sender -acc $::acc -jid carol@example.org
        lappend out [tacky file trusted_senders -acc $::acc]
    } -result {0 {{jid carol@example.org room {} occupant_id {} nick {}}} 1 {}}

# --- the synced list (https://ns.another.im/autofetch-senders/0) -------------

test senders-item-round-trips {the item names each entry, and another device's newer list replaces this one whole} \
    {*}$senv -body {
        s_join $::VOUCHES
        s_presence anon 0 occ-a
        $::_client file trust_sender -jid a@example.org
        $::_client file trust_sender -room $::ROOM -occupant_id occ-a -nick anon
        lassign [$::_client file SendersItem] ts xml
        $::_client file untrust_sender -jid a@example.org
        $::_client file ApplySendersItem [expr {[$::_client file sendersTs] + 1}] $xml from
        list $xml [$::_client file trusted_senders]
    } -result [list "<senders xmlns='https://ns.another.im/autofetch-senders/0'><sender jid='a@example.org'/><sender nick='anon' occupant-id='occ-a' room='room@muc.example.com'/></senders>" {{jid a@example.org room {} occupant_id {} nick {}} {jid {} room room@muc.example.com occupant_id occ-a nick anon}}]

test senders-item-from-another-device-is-checked \
    {an older list is ignored; entries naming no person, a full JID, a room without an id, an overlong id or a repeat are left out; XML that is no list is an error} \
    {*}$senv -body {
        $::_client file trust_sender -jid keep@example.org
        set ts [$::_client file sendersTs]
        set long [string repeat x 129]
        $::_client file ApplySendersItem [expr {$ts - 1}] \
            "<senders xmlns='$::NS_SENDERS'><sender jid='old@example.org'/></senders>" from
        set out [list [$::_client file trusted_senders]]
        $::_client file ApplySendersItem [expr {$ts + 1}] \
            "<senders xmlns='$::NS_SENDERS'><sender jid='new@example.org'/><sender/><sender jid='full@example.org/r'/><sender room='r@muc.example.org'/><sender room='r@muc.example.org' occupant-id='$long'/><sender jid='NEW@example.org'/></senders>" from
        lappend out [$::_client file trusted_senders] \
            [catch {$::_client file ApplySendersItem [expr {$ts + 2}] "<chats xmlns='$::NS_SENDERS'/>" from}]
    } -result {{{jid keep@example.org room {} occupant_id {} nick {}}} {{jid new@example.org room {} occupant_id {} nick {}}} 1}

cleanupTests
