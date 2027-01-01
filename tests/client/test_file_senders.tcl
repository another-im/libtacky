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

test senders-a-room-speaking-itself-is-trusted-by-its-occupant-id \
    {the occupant a room itself speaks through (a gateway's broadcast channel, the author of its posts; its real JID the room's own) is kept by its occupant id, never as the room's JID: its posts come by themselves, before and after the room left it; no member's do} \
    {*}$senv -body {
        s_policy contacts
        s_join $::SHOWS
        s_presence News 0 occ-news $::ROOM
        s_presence anon 0 occ-m member@elsewhere.example/x
        set out [list before=[s_allowed $::ROOM/News occ-news]]
        lappend out [$::_client file trust_sender -room $::ROOM -occupant_id occ-news -nick News]
        lappend out post=[s_allowed $::ROOM/News occ-news] renamed=[s_allowed $::ROOM/Nine occ-news] \
            refusal=[$::_client file AutofetchRefusal $::UP $::ROOM/News occ-news] \
            member=[s_allowed $::ROOM/anon occ-m] asNews=[s_allowed $::ROOM/News occ-m] \
            noId=[s_allowed $::ROOM/anon] room=[s_allowed $::ROOM] \
            byJid=[catch {$::_client file trust_sender -jid $::ROOM}]
        s_presence News 0 occ-news $::ROOM unavailable
        lappend out gone=[s_allowed $::ROOM/News occ-news]
        lappend out [$::_client file untrust_sender -room $::ROOM -occupant_id occ-news] \
            after=[s_allowed $::ROOM/News occ-news]
    } -result {before=0 {{jid {} room room@muc.example.com occupant_id occ-news nick News}} post=1 renamed=1 refusal= member=0 asNews=0 noId=0 room=0 byJid=1 gone=1 {} after=0}

test senders-a-room-trusted-to-speak-and-left-admits-no-member \
    {the room we trusted to speak for itself is left and known no more: a message of a member that still comes from it (an archive's) is no trusted sender's} \
    {*}$senv -body {
        s_policy contacts
        s_join $::SHOWS
        s_presence News 0 occ-news $::ROOM
        $::_client file trust_sender -room $::ROOM -occupant_id occ-news -nick News
        $::_client muc leave -jid $::ROOM
        s_presence me 1 occ-me "" unavailable
        list known=[$::_client file IsRoom $::ROOM] member=[s_allowed $::ROOM/anon occ-m]
    } -result {known=0 member=0}

test senders-a-channel-speaking-in-another-room-is-trusted-there \
    {an occupant whose real JID is another room we know (a channel's posts copied into its discussion group) is kept by the occupant id in the room it was met in} \
    {*}$senv -body {
        s_policy contacts
        $::_client muc join -jid channel@muc.example.com -nick me
        s_join $::SHOWS
        s_presence News 0 occ-news channel@muc.example.com
        list [$::_client file trust_sender -room $::ROOM -occupant_id occ-news -nick News] \
            here=[s_allowed $::ROOM/News occ-news] there=[s_allowed channel@muc.example.com/x occ-x]
    } -result {{{jid {} room room@muc.example.com occupant_id occ-news nick News}} here=1 there=0}

test senders-a-room-s-jid-on-the-list-can-be-taken-off \
    {a room's own JID on the list (1.5-rc9 and before kept a channel so) is taken off by that JID, and by the occupant the room speaks through} \
    {*}$senv -body {
        s_policy contacts
        s_join $::SHOWS
        s_presence News 0 occ-news $::ROOM
        set out {}
        foreach args [list [list -jid $::ROOM] [list -room $::ROOM -occupant_id occ-news]] {
            $::_client file SetSenders [list [dict create jid $::ROOM] [dict create jid a@example.org]] 5
            lappend out [lmap e [$::_client file untrust_sender {*}$args] { dict get $e jid }]
        }
        lappend out [catch {$::_client file untrust_sender -jid $::ROOM/News}]
    } -result {a@example.org a@example.org 1}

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

# --- the sync store's verified tier (since 1.4.0) ---------------------------
#
# Each sender one entry, sender/<jid> {} or sender/<room>/<occupant-id>
# {"nick":N}, on https://ns.another.im/sync/0#verified; the old node
# https://ns.another.im/autofetch-senders/0 read once to move a list.

package require tacky::draftsharness

set NODE_V https://ns.another.im/sync/0#verified
set NS_SYNC https://ns.another.im/sync/0

set ss_env [tacky_env -mock conn -own-pep 1 -account $acc -bound-jid $acc/res -capture-emit 1 -extra-setup {
    set ::ss_saved [list $::tacky_sync::PUBLISH_MS $::tacky_sync::MERGE_JITTER_MS \
        $::xmpp::client::pte_seal::RESEAL_JITTER_MS]
    set ::tacky_sync::PUBLISH_MS 0
    set ::tacky_sync::MERGE_JITTER_MS {0 0}
    set ::xmpp::client::pte_seal::RESEAL_JITTER_MS {0 0}
} -extra-cleanup {
    lassign $::ss_saved ::tacky_sync::PUBLISH_MS ::tacky_sync::MERGE_JITTER_MS \
        ::xmpp::client::pte_seal::RESEAL_JITTER_MS
    ::drafts_h::cleanup
    unset -nocomplain ::ss_saved
}]

proc ss_up {} { ::drafts_h::up $::_client $::acc laptop }
proc ss_settle {} {
    for {set i 0} {$i < 6} {incr i} {
        after 5
        update
        ::drafts_h::settle $::acc
    }
}
proc ss_tier {} { $::_client sync tier verified }
proc ss_get {key} {
    set e [[ss_tier] own_get $key]
    if {$e eq ""} { return "" }
    expr {[dict get $e del] ? "deleted" : [dict get $e value]}
}
proc ss_list {} { lmap e [$::_client file trusted_senders] { dict filter $e value ?* } }

# Another device of ours, 777 (verified by the tests that need it).
proc ss_other {} {
    set o [::drafts_h::other $::acc 777]
    ::drafts_h::publishKey $::acc $o
    return $o
}

# Device $o's bucket event on the verified node carrying {key value ts del}
# entries of space tacky (all in one bucket).
proc ss_remote {o entries} {
    set bid [::tacky_sync::BidOf tacky [lindex $entries 0 0]]
    set xml [::tacky::core::xml::write [j bucket -ns $::NS_SYNC -id $bid {
        foreach e $entries {
            lassign $e key value ts del
            if {$del} {
                j e -space tacky -k $key -ts $ts -dev 777 -del 1
            } else {
                j e -space tacky -k $key -ts $ts -dev 777 -body $value
            }
        }
    }]]
    set ts [expr {[tacky::clock microseconds] + 10}]
    ::drafts_h::event $::_client $::acc $::NODE_V $bid \
        [::drafts_h::pteFromOther $::_client $o $::NODE_V $bid $ts $xml]
    ss_settle
}

# The old node's list as device $o sealed it at $ts.
proc ss_old {o ts senders} {
    set xml [::tacky::core::xml::write [j senders -ns $::NS_SENDERS {
        foreach s $senders { j sender {*}$s }
    }]]
    ::drafts_srv put $::acc $::NS_SENDERS current \
        [::drafts_h::pteFromOther $::_client $o $::NS_SENDERS current $ts $xml]
}

# A device that has not moved yet, as after an upgrade from 1.3.10: the
# device's mark gone (and the account's, with $marker 0) and the old node
# declared again as at the module's construction; then a new session.
proc ss_unmove {{marker 1}} {
    $::_client setting set -key sync_moved:autofetch-senders -value 0
    if {!$marker} { [ss_tier] own_delete moved/autofetch-senders }
    $::_client file SendersLegacy
    $::_client conn clear
    $::_client conn fire_ready 0
    ss_settle
}

# Reads of the old node this client sent, publishes to it, and whether
# caps carry its +notify.
proc ss_old_reads {} {
    set n 0
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq $::NS_SENDERS} { incr n }
    }
    return $n
}
proc ss_old_publishes {} { llength [lsearch -all -index 1 -exact [::drafts_srv publishes] $::NS_SENDERS] }
proc ss_notify {} {
    $::_client conn feed [j iq -type get -from $::acc/phone -to $::acc/laptop -id d1 {
        j query -ns http://jabber.org/protocol/disco#info
    }]
    set f [xsearch [lindex [$::_client conn get_written] end] query feature -gather @var]
    expr {"$::NS_SENDERS+notify" in $f}
}

test senders-a-change-here-is-an-entry-of-the-verified-tier \
    {trusting a JID writes sender/<jid> {}, an anonymous occupant sender/<room>/<occupant-id> with the nick, a newer nick the new value, untrusting a tombstone; the bucket goes to the verified node, nothing to the open one or the old node} \
    {*}$ss_env -body {
        set o [ss_other]
        ss_up
        s_join $::VOUCHES
        s_presence anon 0 occ-a
        $::_client file trust_sender -jid a@example.org
        $::_client file trust_sender -room $::ROOM -occupant_id occ-a -nick anon
        set first [ss_get sender/room@muc.example.com/occ-a]
        $::_client file trust_sender -room $::ROOM -occupant_id occ-a -nick anon2
        $::_client file untrust_sender -jid a@example.org
        ss_settle
        set bid [::tacky_sync::BidOf tacky sender/a@example.org]
        list [ss_get sender/a@example.org] $first [ss_get sender/room@muc.example.com/occ-a] \
            [[$::_client sync tier open] own_list sender/ -deleted 1] \
            [expr {[::drafts_srv item $::acc $::NODE_V $bid] ne ""}] [ss_old_publishes]
    } -result {deleted {{"nick":"anon"}} {{"nick":"anon2"}} {} 1 0}

test senders-another-device-s-entry-is-taken-and-told \
    {a sender another verified device of ours trusted comes from the store into the list here and is told as file <TrustedSenders>; its tombstone removes it; nothing is put back for it} \
    {*}$ss_env -body {
        set o [ss_other]
        ss_up
        ::drafts_h::verify $::_client $::acc $o
        ss_settle
        set ::_emitted {}
        set ts [expr {[tacky::clock microseconds] + 10}]
        ss_remote $o [list [list sender/b@example.org "{}" $ts 0]]
        ss_remote $o [list [list sender/r@muc.example.org/occ-r {{"nick":"rr"}} $ts 0]]
        set out [list [ss_list] [llength [s_events]]]
        ss_remote $o [list [list sender/b@example.org "" [expr {$ts + 5}] 1]]
        lappend out [ss_list] [lindex [s_events] end] [dict get [[ss_tier] own_get sender/b@example.org] dev]
    } -result {{{jid b@example.org} {room r@muc.example.org occupant_id occ-r nick rr}} 2 {{room r@muc.example.org occupant_id occ-r nick rr}} {{jid {} room r@muc.example.org occupant_id occ-r nick rr}} 777}

test senders-store-entries-are-checked-as-the-old-list-was \
    {an entry whose key names no valid bare JID, a full JID, a JID not in normal form, a room without an occupant id or an id past 128 characters is left out; a nick past 128 characters is cut} \
    {*}$ss_env -body {
        set o [ss_other]
        ss_up
        ::drafts_h::verify $::_client $::acc $o
        ss_settle
        set ts [expr {[tacky::clock microseconds] + 10}]
        set long [string repeat n 200]
        foreach k [list sender/ sender/@@ sender/Up@example.org sender/r@muc.example.org/ \
                sender/r@muc.example.org/[string repeat x 129] sender/ok@example.org] {
            ss_remote $o [list [list $k "{}" $ts 0]]
        }
        ss_remote $o [list [list sender/r@muc.example.org/occ-l "{\"nick\":\"$long\"}" $ts 0]]
        lmap e [ss_list] { if {[dict exists $e nick]} { string length [dict get $e nick] } else { set e } }
    } -result {{jid ok@example.org} 128}

test senders-an-unverified-device-s-entry-is-not-taken \
    {a sender in a bucket signed by an own device the user has not verified (blind trust alone) does not come into the list} \
    {*}$ss_env -body {
        set o [ss_other]
        ss_up
        set ::_emitted {}
        ss_remote $o [list [list sender/evil@example.org "{}" [expr {[tacky::clock microseconds] + 10}] 0]]
        list [ss_list] [s_events] [ss_get sender/evil@example.org]
    } -result {{} {} {}}

test senders-two-devices-trusting-at-once-both-stay \
    {a sender trusted here and another trusted on another device at the same moment both stay, here and in the store: per sender, not the newer whole list} \
    {*}$ss_env -body {
        set o [ss_other]
        ss_up
        ::drafts_h::verify $::_client $::acc $o
        ss_settle
        set ts [tacky::clock microseconds]
        $::_client file trust_sender -jid mine@example.org
        ss_remote $o [list [list sender/theirs@example.org "{}" $ts 0]]
        list [lsort [lmap e [ss_list] { dict get $e jid }]] \
            [lsort [dict keys [[ss_tier] own_list sender/]]]
    } -result {{mine@example.org theirs@example.org} {sender/mine@example.org sender/theirs@example.org}}

test senders-a-full-store-keeps-the-decision-here \
    {a sender the store refuses (TACKY SYNC FULL) is trusted here all the same} \
    {*}$ss_env -body {
        ss_up
        set T [ss_tier]
        set bid [::tacky_sync::BidOf tacky sender/full@example.org]
        set i 0
        foreach size {16000 1000 100 10 1} {
            while {1} {
                while {[::tacky_sync::BidOf tacky pad$i] ne $bid} { incr i }
                if {[catch {$T own_set pad$i [string repeat p $size]}]} break
                incr i
            }
        }
        $::_client file trust_sender -jid full@example.org
        list [ss_list] [ss_get sender/full@example.org] [$::_client file SenderTrusted full@example.org]
    } -result {{{jid full@example.org}} {} 1}

test senders-the-old-list-is-moved-once-at-its-stamp \
    {a device that held a list reads the old node once under its signer rule: the newer list there replaces its own as in 1.3.10, each sender lands in the store at that list's stamp, the device and the account are marked moved; a second session reads nothing of it} \
    {*}$ss_env -body {
        set o [ss_other]
        ss_up
        ::drafts_h::verify $::_client $::acc $o
        ss_settle
        $::_client setting set -key autofetch_senders -value {{jid keep@example.org}}
        $::_client setting set -key autofetch_senders_ts -value 50
        ss_old $o 100 [list {-jid old@example.org} {-room r@muc.example.org -occupant-id occ-o -nick on}]
        ss_unmove
        set out [list [ss_old_reads] [ss_list] \
            [dict get [[ss_tier] own_get sender/old@example.org] ts] \
            [ss_get sender/r@muc.example.org/occ-o] [ss_get sender/keep@example.org] \
            [$::_client setting get -key sync_moved:autofetch-senders] \
            [$::_client sync was_moved verified autofetch-senders]]
        $::_client conn clear
        $::_client conn fire_ready 0
        ss_settle
        lappend out [ss_old_reads]
    } -result {1 {{jid old@example.org} {room r@muc.example.org occupant_id occ-o nick on}} 100 {{"nick":"on"}} {} 1 1 0}

# Reads of the old node, the device's mark, the store's moved marker, the
# withdrawn sender's entry and whether the old node is still there.
proc ss_moved {} {
    list [ss_old_reads] [$::_client setting get -key sync_moved:autofetch-senders] \
        [$::_client sync was_moved verified autofetch-senders] [ss_get sender/gone@example.org] \
        [::drafts_srv has $::acc $::NS_SENDERS]
}

test senders-a-failed-read-of-the-old-node-moves-nothing \
    {a read of the old node that fails (refused, or failed with the stream mid-read) moves nothing: the stale list here stays out of the store, the device is not marked, no moved/autofetch-senders, the node not deleted; the next session reads it again and its newer list, which withdrew a sender, wins} \
    {*}$ss_env -body {
        set o [ss_other]
        ss_up
        ::drafts_h::verify $::_client $::acc $o
        ss_settle
        $::_client setting set -key autofetch_senders -value {{jid keep@example.org} {jid gone@example.org}}
        $::_client setting set -key autofetch_senders_ts -value 50
        $::_client setting set -key sync_old_deleted:autofetch-senders -value ""
        ss_old $o 100 [list {-jid keep@example.org}]
        ::drafts_srv refuse_read $NS_SENDERS internal-server-error
        ss_unmove 0
        set out [list {*}[ss_moved]]
        ::drafts_srv accept $NS_SENDERS
        ::drafts_srv mute $NS_SENDERS
        $::_client conn clear
        $::_client conn fire_ready 0
        ss_settle
        $::_client iq failAll "the stream is gone"
        ss_settle
        lappend out {*}[ss_moved]
        ::drafts_srv unmute $NS_SENDERS
        $::_client conn clear
        $::_client conn fire_ready 0
        ss_settle
        lappend out {*}[ss_moved] [ss_list]
    } -result {1 0 0 {} 1 1 0 0 {} 1 1 1 1 {} 0 {{jid keep@example.org}}}

test senders-the-old-list-of-an-unverified-device-is-not-read \
    {the old node's list signed by an own device not verified here is left out, as in 1.3.10: the list here is moved as it is} \
    {*}$ss_env -body {
        set o [ss_other]
        ss_up
        $::_client setting set -key autofetch_senders -value {{jid keep@example.org}}
        $::_client setting set -key autofetch_senders_ts -value 50
        ss_old $o 100 [list {-jid evil@example.org}]
        ss_unmove
        list [ss_old_reads] [ss_list] [dict get [[ss_tier] own_get sender/keep@example.org] ts]
    } -result {1 {{jid keep@example.org}} 50}

test senders-a-newer-store-entry-wins-over-the-old-list \
    {at the move a sender the store untrusted after the old list's stamp stays untrusted, and one the store trusted later comes in; the older list does not bring the first back} \
    {*}$ss_env -body {
        set o [ss_other]
        ss_up
        ::drafts_h::verify $::_client $::acc $o
        ss_settle
        set base [expr {[tacky::clock microseconds] - 1000000000}]
        [ss_tier] put tacky sender/old@example.org "" [expr {$base + 200}] 777 1
        [ss_tier] put tacky sender/later@example.org "{}" [expr {$base + 300}] 777
        ss_old $o [expr {$base + 100}] [list {-jid old@example.org} {-jid also@example.org}]
        ss_unmove 0
        list [ss_old_reads] [lsort [lmap e [ss_list] { dict get $e jid }]] \
            [ss_get sender/old@example.org] \
            [expr {[dict get [[ss_tier] own_get sender/also@example.org] ts] - $base}]
    } -result {1 {also@example.org later@example.org} deleted 100}

test senders-a-fresh-device-on-a-moved-account-reads-no-old-node \
    {a device with no list of its own whose store already holds the account's moved/autofetch-senders does not read the old node, and is marked moved} \
    {*}$ss_env -body {
        set o [ss_other]
        ss_up
        ::drafts_h::verify $::_client $::acc $o
        ss_settle
        ss_old $o 100 [list {-jid stale@example.org}]
        ss_unmove
        list [ss_old_reads] [ss_list] [$::_client setting get -key sync_moved:autofetch-senders]
    } -result {0 {} 1}

test senders-the-old-node-is-never-written-nor-notified \
    {after the move a change goes to the store alone: nothing is published to the old node and caps carry no +notify for it} \
    {*}$ss_env -body {
        ss_other
        ss_up
        $::_client file trust_sender -jid a@example.org
        $::_client file untrust_sender -jid a@example.org
        $::_client file trust_sender -jid b@example.org
        ss_settle
        list [ss_old_publishes] [ss_notify] [ss_get sender/b@example.org] \
            [$::_client setting get -key sync_moved:autofetch-senders]
    } -result {0 0 {{}} 1}

test senders-without-an-identity-the-list-stays-in-the-local-store \
    {a device without an OMEMO identity puts its list into its local store, reads no old node, publishes nothing and is not marked moved until it has one} \
    {*}$ss_env -body {
        $::_client setting set -key autofetch_senders -value {{jid keep@example.org}}
        $::_client setting set -key autofetch_senders_ts -value 50
        $::_client file SendersLegacy
        $::_client conn fire_ready 0
        update
        list [ss_old_reads] [dict get [[ss_tier] own_get sender/keep@example.org] ts] \
            [$::_client setting get -key sync_moved:autofetch-senders] [[ss_tier] ready]
    } -result {0 50 {} 1}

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

# -- a replay of an older item (sync-0.md section 4, issue 87) -------------------
#
# The client trusts a sender on day 0 and takes it back on day 1 (a
# tombstone), all through its own calls on the verified tier, the clock
# frozen; the item it published on day 0, as the server kept it, comes
# again as an event of the account's own node. 777 only opens the node.

set ::ssr_who stranger@elsewhere.example

proc ssr_days {n} { expr {$n * 86400 * 1000} }

proc ssr_again {bid item} {
    ::drafts_h::event $::_client $::acc $::NODE_V $bid $item
    ss_settle
}

# Another sender whose entry falls into bucket BID.
proc ssr_sender_in {bid} {
    for {set i 0} {1} {incr i} {
        if {[::tacky_sync::BidOf tacky sender/n$i@elsewhere.example] eq $bid} { return n$i@elsewhere.example }
    }
}

# 1 when the verified node's bucket holds a live entry KEY, as $o opens it.
proc ssr_on_node {o key} {
    set bid [::tacky_sync::BidOf tacky $key]
    set item [::drafts_srv item $::acc $::NODE_V $bid]
    if {$item eq ""} { return 0 }
    set xml [::xmpp::client::pte_seal::open [list $::NODE_V $bid] [::drafts_h::stamp $item] \
        [::drafts_h::inner $item] [dict get $o dev] [dict get $o priv]]
    foreach e [xsearch [::tacky::core::xml::parse $xml] e] {
        if {[xsearch $e -get @k] eq $key} { return [expr {[xsearch $e -get @del] ne "1"}] }
    }
    return 0
}

# {o bid day-0-item allowed-on-day-0 allowed-on-day-1}.
proc ssr_start {} {
    set o [ss_other]
    ss_up
    ::drafts_h::verify $::_client $::acc $o
    ss_settle
    s_policy contacts
    tacky::clock freeze
    $::_client file trust_sender -jid $::ssr_who
    ss_settle
    set bid [::tacky_sync::BidOf tacky sender/$::ssr_who]
    set kept [::drafts_srv item $::acc $::NODE_V $bid]
    set day0 [s_allowed $::ssr_who/x]
    tacky::clock advance [ssr_days 1]
    $::_client file untrust_sender -jid $::ssr_who
    ss_settle
    list $o $bid $kept $day0 [s_allowed $::ssr_who/x]
}

test senders-a-replay-while-the-tombstone-is-held-changes-nothing {the user trusts a sender and takes it back a day later; the server sends the first day's item again: the sender stays untrusted} \
    {*}$ss_env -body {
        try {
            lassign [ssr_start] o bid kept day0 day1
            ssr_again $bid $kept
            list $day0 $day1 [s_allowed $::ssr_who/x]
        } finally {
            tacky::clock thaw -drop
        }
    } -result {1 0 0}

test senders-a-replay-after-the-tombstone-was-forgotten-brings-nothing-back {100 days on, the take-back's tombstone was dropped from its bucket (another sender's trust published it); the server sends the first day's item again: the sender stays untrusted and this device puts no entry of theirs on the node} \
    {*}$ss_env -body {
        try {
            lassign [ssr_start] o bid kept day0 day1
            tacky::clock advance [ssr_days 100]
            ss_settle
            $::_client file trust_sender -jid [ssr_sender_in $bid]
            ss_settle
            set forgotten [expr {[ss_get sender/$::ssr_who] eq ""}]
            ssr_again $bid $kept
            list $day0 $day1 $forgotten [s_allowed $::ssr_who/x] [ssr_on_node $o sender/$::ssr_who] \
                [ss_get sender/$::ssr_who]
        } finally {
            tacky::clock thaw -drop
        }
    } -result {1 0 1 0 0 {}}

test senders-a-far-stamp-kept-heals-and-a-real-old-list-wins \
    {a list kept stamped in the year 10000 (a store a far sync entry shifted on 1.4.0-rc4): the stamp is lowered (to 1, saved), so the old node's real list replaces it at the move} \
    {*}$ss_env -body {
        set o [ss_other]
        ss_up
        ::drafts_h::verify $::_client $::acc $o
        ss_settle
        $::_client setting set -key autofetch_senders -value {{jid keep@example.org}}
        $::_client setting set -key autofetch_senders_ts -value 253402300800000000
        ss_old $o 100 [list {-jid old@example.org}]
        ss_unmove
        list [$::_client setting get -key autofetch_senders_ts] [ss_list]
    } -result {100 {{jid old@example.org}}}

cleanupTests
