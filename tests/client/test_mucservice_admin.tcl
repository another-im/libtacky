# tacky::xmpp::mucservice (tacky/xmpp/services/mucservice/): what a room answers
# besides presence and groupchat -- disco of the service and of a room (the
# identity named by muc#roomconfig_roomname, the features, the roominfo
# form, empty items, x-roomuser-item, public rooms paged), muc#admin lists
# and changes with XEP-0045's hierarchy (307, 301, 321), muc#owner's form,
# configuration changes (104, 172), destroy with an alternate, XEP-0425
# moderation with the backend's tombstone, XEP-0463's list version, the
# room's vCard, and MAM paging (before, after, ids, flip-page, unknown ids,
# who may read).
source [file join [file dirname [info script]] mucservice_rig.tcl]

set R1 $::ROOM
set ROMEO romeo@example.test/a
set JULIET juliet@example.test/b
set OWNER owner@example.test/o

proc q {node} { lindex [dict get $node children] 0 }
proc features {node} { xsearch [q $node] feature -gather @var }
proc roominfo {node} {
    foreach x [xsearch [q $node] x -ns jabber:x:data] {
        set f [::tacky::forms::parse $x]
        set fields [dict create]
        foreach fld [dict get $f fields] { dict set fields [dict get $fld var] [dict get $fld value] }
        if {[dict get $fields FORM_TYPE] eq "http://jabber.org/protocol/muc#roominfo"} { return $fields }
    }
    return {}
}
set DI "<query xmlns='http://jabber.org/protocol/disco#info'/>"
set DT "<query xmlns='http://jabber.org/protocol/disco#items'/>"

# -- disco -----------------------------------------------------------------------------------

test mucservice-disco-the-room-is-conference-text-named-by-its-roomname {a room's disco#info: identity conference/text whose name is muc#roomconfig_roomname, the MUC features in a fixed order with the flags of its configuration, and the roominfo form} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {description "About it" features {urn:xmpp:reactions:0}}
    set r [lindex [iq get $ROMEO $R1 $DI] 0]
    set id [lindex [xsearch [q $r] identity] 0]
    set f [roominfo $r]
    list [xsearch $id -get @category] [xsearch $id -get @type] [xsearch $id -get @name] \
        [dict get $f muc#roomconfig_roomname] [dict get $f muc#roominfo_description] \
        [lrange [features $r] 0 1] [lrange [features $r] end-4 end]
} -result {conference text {Room One} {{Room One}} {{About it}} {http://jabber.org/protocol/muc http://jabber.org/protocol/muc#stable_id} {muc_public muc_open muc_unmoderated muc_semianonymous urn:xmpp:reactions:0}}

test mucservice-disco-the-flags-follow-the-configuration {a hidden, members-only, moderated, non-anonymous room says muc_hidden, muc_membersonly, muc_moderated and muc_nonanonymous, whois anyone} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {public 0 membersonly 1 moderated 1 anonymity non}
    set r [lindex [iq get $OWNER $R1 $DI] 0]
    list [lrange [features $r] end-3 end] [dict get [roominfo $r] muc#roomconfig_whois]
} -result {{muc_hidden muc_membersonly muc_moderated muc_nonanonymous} anyone}

test mucservice-disco-says-whether-a-password-is-needed-and-whether-the-room-lasts {a room with a password says muc_passwordprotected, not muc_unsecured; one the backend calls not persistent says muc_temporary, not muc_persistent; the password itself is in no answer} {*}$common -body {
    up
    set flags {muc_passwordprotected muc_unsecured muc_persistent muc_temporary}
    set a [lindex [iq get $ROMEO $R1 $DI] 0]
    tacky::xmpp::mucservice::mem room $::M $R1 {password s3same persistent 0}
    set b [lindex [iq get $ROMEO $R1 $DI] 0]
    list [lmap f [features $a] { expr {$f in $flags ? $f : [continue]} }] \
        [lmap f [features $b] { expr {$f in $flags ? $f : [continue]} }] [string match *s3same* $b]
} -result {{muc_persistent muc_unsecured} {muc_temporary muc_passwordprotected} 0}

test mucservice-disco-an-unknown-room-is-item-not-found-and-items-are-empty {disco#info of a room the backend does not have is item-not-found; a room's disco#items list no occupants} {*}$common -body {
    up
    enter $ROMEO Romeo
    set e [lindex [iq get $ROMEO nosuch@$::D $DI] 0]
    set it [lindex [iq get $JULIET $R1 $DT] 0]
    list [condition $e] [attr $it type] [llength [dict get [q $it] children]]
} -result {{cancel item-not-found} result 0}

test mucservice-disco-the-service-lists-its-public-rooms-paged {disco#items of the service lists the backend's public rooms sorted by JID, a hidden one left out, and pages them by RSM} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M a@$::D {name A}
    tacky::xmpp::mucservice::mem room $::M z@$::D {name Z public 0}
    set all [lindex [iq get $ROMEO $::D $DT] 0]
    set p [lindex [iq get $ROMEO $::D "<query xmlns='http://jabber.org/protocol/disco#items'><set xmlns='http://jabber.org/protocol/rsm'><max>1</max><after>a@$::D</after></set></query>"] 0]
    list [xsearch [q $all] item -gather @jid] [xsearch [q $p] item -gather @jid] \
        [xsearch [q $p] set -ns http://jabber.org/protocol/rsm count -get body]
} -result {{a@muc.example.test r1@muc.example.test} r1@muc.example.test 2}

test mucservice-disco-the-service-is-a-conference-service {disco#info of the service's own JID (the component's answer) carries conference/text and the muc feature} {*}$common -body {
    up -name Rooms
    set r [lindex [iq get $ROMEO $::D $DI] 0]
    list [xsearch [q $r] identity -get {@category @type @name}] [expr {"http://jabber.org/protocol/muc" in [features $r]}]
} -result {{conference text Rooms} 1}

test mucservice-disco-x-roomuser-item-names-the-reserved-nick {disco#info node x-roomuser-item answers the asker's reserved nick as the identity's name} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 romeo@example.test member -nick Montague
    set r [lindex [iq get $ROMEO $R1 "<query xmlns='http://jabber.org/protocol/disco#info' node='x-roomuser-item'/>"] 0]
    xsearch [q $r] identity -get @name
} -result Montague

test mucservice-disco-while-loading-is-wait {a room's disco#info while the rooms load is service-unavailable of type wait} {*}$common -body {
    up
    tacky::xmpp::mucservice state $::H loading
    condition [lindex [iq get $ROMEO $R1 $DI] 0]
} -result {wait service-unavailable}

# -- muc#admin ---------------------------------------------------------------------------------

set ADM "http://jabber.org/protocol/muc#admin"

test mucservice-admin-lists-are-the-admins-and-roles-the-moderators {the member list goes to an owner (with nicks), not to a participant (forbidden); the participant list by role to a moderator} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test member -nick Jules
    enter $OWNER Boss
    enter $ROMEO Romeo
    set m [lindex [iq get $OWNER $R1 "<query xmlns='$ADM'><item affiliation='member'/></query>"] 0]
    set e [lindex [iq get $ROMEO $R1 "<query xmlns='$ADM'><item affiliation='member'/></query>"] 0]
    set p [lindex [iq get $OWNER $R1 "<query xmlns='$ADM'><item role='participant'/></query>"] 0]
    list [xsearch [q $m] item -gather {@jid @nick}] [condition $e] [xsearch [q $p] item -gather @nick]
} -result {{{juliet@example.test Jules}} {auth forbidden} Romeo}

test mucservice-admin-a-moderator-kicks-with-307 {a moderator's role none for an occupant kicks it: every session gets its unavailable with 307 naming the actor and the reason, and the backend was told} {*}$common -body {
    up
    enter $OWNER Boss
    enter $ROMEO Romeo
    set out [iq set $OWNER $R1 "<query xmlns='$ADM'><item nick='Romeo' role='none'><reason>bye</reason></item></query>"]
    set kicked [lindex [to $out $ROMEO] 0]
    list [lsort [lmap n $out { list [dict get $n tag] [attr $n type] [codes $n] }]] \
        [xsearch [item $kicked] actor -get @nick] [xsearch [item $kicked] reason -get body] \
        [lrange [lindex [tacky::xmpp::mucservice::mem calls $::M set_role] 0] 4 5]
} -result {{{iq result {}} {presence unavailable 307} {presence unavailable {110 307}}} Boss bye {none bye}}

test mucservice-admin-one-set-changes-so-many-at-most {a muc#admin set of more than ADMIN_ITEMS_MAX items changes nothing (policy-violation), an owner's too; one of as many as that is taken} {*}$common -body {
    up
    enter $OWNER Boss
    set max $::tacky::xmpp::mucservice::ADMIN_ITEMS_MAX
    set out {}
    foreach n [list [expr {$max + 1}] $max] {
        set items ""
        for {set i 0} {$i < $n} {incr i} { append items "<item affiliation='member' jid='u$i@example.test'/>" }
        lappend out [condition [lindex [iq set $OWNER $R1 "<query xmlns='$ADM'>$items</query>"] 0]] \
            [llength [tacky::xmpp::mucservice::mem calls $::M set_affiliation]]
    }
    list [lindex $out 0] [lindex $out 1] [expr {[lindex $out 3] == $max}]
} -result {{modify policy-violation} 0 1}

test mucservice-admin-the-hierarchy-is-checked-before-the-backend {a participant cannot kick (forbidden); a moderator who is no admin cannot kick an admin (not-allowed); an admin cannot ban the owner (not-allowed); none of them reaches the backend} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test admin
    tacky::xmpp::mucservice::mem member $::M $R1 mod@example.test member
    enter $OWNER Boss
    enter $JULIET Jules
    enter $ROMEO Romeo
    enter mod@example.test/m Mod
    # mod is made a moderator by the owner
    iq set $OWNER $R1 "<query xmlns='$ADM'><item nick='Mod' role='moderator'/></query>"
    set n [llength [tacky::xmpp::mucservice::mem calls $::M set_role]]
    set a [lindex [iq set $ROMEO $R1 "<query xmlns='$ADM'><item nick='Mod' role='none'/></query>"] 0]
    set b [lindex [iq set mod@example.test/m $R1 "<query xmlns='$ADM'><item nick='Jules' role='none'/></query>"] 0]
    set c [lindex [iq set $JULIET $R1 "<query xmlns='$ADM'><item jid='owner@example.test' affiliation='outcast'/></query>"] 0]
    list [condition $a] [condition $b] [condition $c] \
        [expr {[llength [tacky::xmpp::mucservice::mem calls $::M set_role]] - $n}] \
        [llength [tacky::xmpp::mucservice::mem calls $::M set_affiliation]]
} -result {{auth forbidden} {cancel not-allowed} {cancel not-allowed} 0 0}

test mucservice-admin-a-ban-is-301-and-the-banned-cannot-return {an owner's outcast for a joined member sends 301 to every session and takes it out; its next join is forbidden} {*}$common -body {
    up
    enter $OWNER Boss
    enter $ROMEO Romeo
    set out [iq set $OWNER $R1 "<query xmlns='$ADM'><item jid='romeo@example.test' affiliation='outcast'/></query>"]
    set back [lindex [enter $ROMEO Romeo] 0]
    list [lsort [lmap n $out { codes $n }]] [xsearch [item [lindex [to $out $ROMEO] 0]] -get @affiliation] [condition $back]
} -result {{{} {110 301} 301} outcast {auth forbidden}}

test mucservice-admin-the-last-owner-keeps-ownership-and-nobody-bans-themselves {an owner who is the room's only owner cannot give ownership up (conflict, XEP-0045 10.6), with a second owner it can; an owner or an admin banning their own JID is conflict too; none of the refused reaches the backend} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test admin
    enter $OWNER Boss
    enter $JULIET Jules
    set out {}
    lappend out [condition [lindex [iq set $OWNER $R1 "<query xmlns='$ADM'><item jid='owner@example.test' affiliation='admin'/></query>"] 0]]
    lappend out [condition [lindex [iq set $OWNER $R1 "<query xmlns='$ADM'><item jid='owner@example.test' affiliation='outcast'/></query>"] 0]]
    lappend out [condition [lindex [iq set $JULIET $R1 "<query xmlns='$ADM'><item jid='juliet@example.test' affiliation='outcast'/></query>"] 0]]
    lappend out [condition [lindex [iq set $OWNER $R1 "<query xmlns='$ADM'><item jid='owner@example.test' affiliation='member'/><item jid='juliet@example.test' affiliation='member'/></query>"] 0]]
    lappend out [llength [tacky::xmpp::mucservice::mem calls $::M set_affiliation]]
    iq set $OWNER $R1 "<query xmlns='$ADM'><item jid='juliet@example.test' affiliation='owner'/></query>"
    set r [lsearch -inline -index 1 [lmap n [iq set $OWNER $R1 "<query xmlns='$ADM'><item jid='owner@example.test' affiliation='admin'/></query>"] { list $n [dict get $n tag] }] iq]
    set r [lindex $r 0]
    lappend out [attr $r type] [llength [tacky::xmpp::mucservice::mem calls $::M set_affiliation]]
} -result {{cancel conflict} {cancel conflict} {cancel conflict} {cancel conflict} 0 result 2}

test mucservice-admin-a-room-made-members-only-removes-the-non-members-with-322 {a configuration making an open room members-only takes every occupant without an affiliation out with 322 (XEP-0045 10.2): its own unavailable with 110 and 322, the others' with 322; members, admins and owners stay; so does the backend's word config_changed} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test member
    enter $OWNER Boss
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set out [iq set $OWNER $R1 "<query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'><value>http://jabber.org/protocol/muc#roomconfig</value></field><field var='muc#roomconfig_membersonly'><value>1</value></field></x></query>"]
    set gone [lsort [lmap n $out { expr {[attr $n type] eq "unavailable" ? [list [attr $n to] [codes $n]] : [continue]} }]]
    set left [lsort [lmap o [tacky::xmpp::mucservice occupants $::H $R1] { dict get $o nick }]]
    # the backend's own change: an occupant without affiliation joined meanwhile is taken out too
    tacky::xmpp::mucservice::mem room $::M $R1 {membersonly 0}
    tacky::xmpp::mucservice notify $::H config_changed $R1
    gather
    enter $ROMEO Romeo
    tacky::xmpp::mucservice::mem room $::M $R1 {membersonly 1}
    tacky::xmpp::mucservice notify $::H config_changed $R1
    set n [lsort [lmap n [gather] { expr {[attr $n type] eq "unavailable" ? [codes $n] : [continue]} }]]
    list $gone $left $n
} -result {{{juliet@example.test/b 322} {owner@example.test/o 322} {romeo@example.test/a {110 322}}} {Boss Juliet} {{110 322} 322 322}}

test mucservice-admin-leaving-a-members-only-room-by-affiliation-is-321 {in a members-only room an admin's affiliation none for a joined member removes it with 321} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {membersonly 1}
    tacky::xmpp::mucservice::mem member $::M $R1 romeo@example.test member
    enter $OWNER Boss
    enter $ROMEO Romeo
    set out [iq set $OWNER $R1 "<query xmlns='$ADM'><item jid='romeo@example.test' affiliation='none'/></query>"]
    lsort [lmap n $out { codes $n }]
} -result {{} {110 321} 321}

test mucservice-admin-a-new-member-is-shown-with-its-affiliation {an owner granting membership to a joined occupant sends its presence again with affiliation member} {*}$common -body {
    up
    enter $OWNER Boss
    enter $ROMEO Romeo
    set out [iq set $OWNER $R1 "<query xmlns='$ADM'><item jid='romeo@example.test' affiliation='member'/></query>"]
    lsort [lmap n $out { expr {[dict get $n tag] eq "presence" ? [xsearch [item $n] -get @affiliation] : [continue]} }]
} -result {member member}

# -- muc#owner -----------------------------------------------------------------------------------

set OWN "http://jabber.org/protocol/muc#owner"

test mucservice-owner-the-form-is-the-owners {muc#owner get gives the owner the configuration form (FORM_TYPE muc#roomconfig, the room's name) and anyone else forbidden} {*}$common -body {
    up
    enter $OWNER Boss
    set r [lindex [iq get $OWNER $R1 "<query xmlns='$OWN'/>"] 0]
    set e [lindex [iq get $ROMEO $R1 "<query xmlns='$OWN'/>"] 0]
    set f [::tacky::forms::parse [xsearch [q $r] x -get node]]
    set vals [dict create]
    foreach fld [dict get $f fields] { dict set vals [dict get $fld var] [dict get $fld value] }
    list [dict get $vals FORM_TYPE] [dict get $vals muc#roomconfig_roomname] [condition $e]
} -result {http://jabber.org/protocol/muc#roomconfig {{Room One}} {auth forbidden}}

test mucservice-owner-172-and-173-follow-what-the-room-became {a submitted whois the backend does not take changes no anonymity, so the status message is 104 alone, not 173} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {anonymity non lockwhois 1}
    enter $OWNER Boss
    set out [iq set $OWNER $R1 "<query xmlns='$OWN'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'><value>http://jabber.org/protocol/muc#roomconfig</value></field><field var='muc#roomconfig_whois'><value>moderators</value></field></x></query>"]
    lmap n $out { expr {[dict get $n tag] eq "message" ? [codes $n] : [continue]} }
} -result 104

test mucservice-owner-a-configuration-change-is-104-and-172 {a submitted form goes to the backend; every session gets the status message 104, with 172 when the room became non-anonymous, and the next disco says the new name} {*}$common -body {
    up
    enter $OWNER Boss
    enter $ROMEO Romeo
    set out [iq set $OWNER $R1 "<query xmlns='$OWN'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'><value>http://jabber.org/protocol/muc#roomconfig</value></field><field var='muc#roomconfig_roomname'><value>Renamed</value></field><field var='muc#roomconfig_whois'><value>anyone</value></field></x></query>"]
    set d [lindex [iq get $ROMEO $R1 $DI] 0]
    list [lsort [lmap n $out { expr {[dict get $n tag] eq "message" ? [codes $n] : [continue]} }]] \
        [xsearch [q $d] identity -get @name]
} -result {{{104 172} {104 172}} Renamed}

test mucservice-owner-destroy-sends-destroy-with-the-alternate {an owner's <destroy jid/> gives every session one unavailable carrying <destroy> with the alternate room and the reason, and the room is gone from the backend} {*}$common -body {
    up
    enter $OWNER Boss
    enter $ROMEO Romeo
    set out [iq set $OWNER $R1 "<query xmlns='$OWN'><destroy jid='new@$::D'><reason>moved</reason></destroy></query>"]
    set p [lindex [to $out $ROMEO] 0]
    set d [lindex [xsearch $p x -ns http://jabber.org/protocol/muc#user destroy] 0]
    list [lsort [lmap n $out { attr $n type }]] [xsearch $d -get @jid] [xsearch $d reason -get body] \
        [condition [lindex [iq get $ROMEO $R1 $DI] 0]] [tacky::xmpp::mucservice status $::H]
} -result {{result unavailable unavailable} new@muc.example.test moved {cancel item-not-found} {rooms 0 sessions 0 occupants 0 calls 0}}

test mucservice-config-changed-notify-is-104 {notify config_changed sends every session the status message 104 (and the codes given)} {*}$common -body {
    up
    enter $ROMEO Romeo
    tacky::xmpp::mucservice notify $::H config_changed $R1 -codes {104 173}
    set m [lindex [gather] 0]
    list [attr $m from] [attr $m type] [codes $m]
} -result {r1@muc.example.test groupchat {104 173}}

test mucservice-affiliation-changed-notify-bans-and-reshows {notify affiliation_changed outcast takes a joined member out with 301 to every session; member sends its presence again with the new affiliation} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test member
    tacky::xmpp::mucservice notify $::H affiliation_changed $R1 juliet@example.test member
    set m [gather]
    tacky::xmpp::mucservice notify $::H affiliation_changed $R1 romeo@example.test outcast -actor Boss
    set b [gather]
    list [lsort [lmap n $m { xsearch [item $n] -get @affiliation }]] [lsort [lmap n $b { codes $n }]] \
        [xsearch [item [lindex [to $b $JULIET] 0]] actor -get @nick]
} -result {{member member} {{110 301} 301} Boss}

test mucservice-destroyed-notify-ends-the-room {notify destroyed sends every session one unavailable carrying <destroy> with the alternate and the reason, and the service forgets the room} {*}$common -body {
    up
    enter $ROMEO Romeo
    tacky::xmpp::mucservice notify $::H destroyed $R1 -alternate other@$::D -reason gone
    set p [lindex [gather] 0]
    list [attr $p type] [xsearch $p x destroy -get @jid] [xsearch $p x destroy reason -get body] \
        [dict get [tacky::xmpp::mucservice status $::H] rooms]
} -result {unavailable other@muc.example.test gone 0}

test mucservice-subject-changed-notify-is-the-subject-message {notify subject_changed sends every session the subject from room/<nick>} {*}$common -body {
    up
    enter $ROMEO Romeo
    tacky::xmpp::mucservice notify $::H subject_changed $R1 "From outside" -nick Ann
    set m [lindex [gather] 0]
    list [attr $m from] [xsearch $m subject -get body]
} -result {r1@muc.example.test/Ann {From outside}}

# -- XEP-0425 -----------------------------------------------------------------------------------

test mucservice-moderation-is-a-moderators-and-tombstones-the-message {a moderator's XEP-0425 moderate of a message (by stanza-id) is the backend's tombstone and the room's retraction to every session, moderated by the moderator's occupant JID with its occupant id and the reason; a participant's is forbidden} {*}$common -body {
    up
    enter $OWNER Boss
    enter $ROMEO Romeo
    set id [sid [lindex [say $ROMEO spam s1] 0]]
    set e [lindex [iq set $ROMEO $R1 "<moderate xmlns='urn:xmpp:message-moderate:1' id='$id'><retract xmlns='urn:xmpp:message-retract:1'/></moderate>"] 0]
    set out [iq set $OWNER $R1 "<moderate xmlns='urn:xmpp:message-moderate:1' id='$id'><retract xmlns='urn:xmpp:message-retract:1'/><reason>spam</reason></moderate>"]
    set m [lindex [to $out $ROMEO] 0]
    set r [lindex [xsearch $m retract -ns urn:xmpp:message-retract:1] 0]
    list [condition $e] [lsort [lmap n $out { dict get $n tag }]] [xsearch $r -get @id] \
        [xsearch $r moderated -get @by] [expr {[xsearch $r moderated occupant-id -get @id] eq [tacky::xmpp::mucservice occupant_id $::H $R1 owner@example.test]}] \
        [xsearch $r reason -get body] [dict get [lindex [tacky::xmpp::mucservice::mem archive $::M $R1] 0] kind]
} -result [list {auth forbidden} {iq message message} 1 r1@muc.example.test/Boss 1 spam tombstone]

test mucservice-moderation-tells-the-backend-the-author {with -context 1 the backend's moderate hears the message's author (from the recent messages, else its own author answer), and refuses in its words a moderator's moderation of a member who outranks it} {*}$common -body {
    up -context 1
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test member
    enter $OWNER Boss
    enter $JULIET Juliet
    iq set $OWNER $R1 "<query xmlns='http://jabber.org/protocol/muc#admin'><item nick='Juliet' role='moderator'/></query>"
    set so [sid [lindex [say $OWNER mine o1] 0]]
    set sj [sid [lindex [say $JULIET hers j1] 0]]
    set e [lindex [iq set $JULIET $R1 "<moderate xmlns='urn:xmpp:message-moderate:1' id='$so'><retract xmlns='urn:xmpp:message-retract:1'/></moderate>"] 0]
    tacky::xmpp::mucservice::RSet [list $::H $R1] recent {}
    set ok [iq set $OWNER $R1 "<moderate xmlns='urn:xmpp:message-moderate:1' id='$sj'><retract xmlns='urn:xmpp:message-retract:1'/></moderate>"]
    list [condition $e] [xsearch $e error text -get body] [attr [lindex $ok 0] type] \
        [lmap c [tacky::xmpp::mucservice::mem calls $::M moderate] { dict get [lindex $c end] author }]
} -result {{auth forbidden} {That member outranks you.} result {owner@example.test juliet@example.test}}

test mucservice-a-retraction-from-outside-is-the-rooms {notify retracted with -moderator sends the room's XEP-0425 retraction; with -mid the author's own XEP-0424 retraction from its occupant JID} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:9 {nick Ann jid 9@remote.example}
    enter $ROMEO Romeo
    tacky::xmpp::mucservice notify $::H retracted $R1 5
    set a [lindex [gather] 0]
    tacky::xmpp::mucservice notify $::H retracted $R1 6 -mid tg:9
    set b [lindex [gather] 0]
    list [attr $a from] [xsearch $a retract moderated -get @by] [attr $b from] [xsearch $b retract -get @id] \
        [llength [xsearch $b retract moderated]]
} -result {r1@muc.example.test r1@muc.example.test r1@muc.example.test/Ann 6 0}

# -- XEP-0463 -------------------------------------------------------------------------------------

test mucservice-mav-sends-the-lists-when-the-version-is-another {an admin's join with <mav since='old'/> gets the lists (owner, admin, member) with their version first and the version again in its self-presence's <mav until/>; asking with that version gets no lists} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test member
    tacky::xmpp::mucservice::mem member $::M $R1 romeo@example.test admin
    set out [enter $ROMEO Romeo "<mav xmlns='urn:xmpp:muc:affiliations:1' since='old'/>"]
    set lists [lindex $out 0]
    set v [xsearch $lists x mav -get @until]
    set self [lindex $out end-1]
    xml "<presence from='$ROMEO' to='$R1/Romeo' type='unavailable'/>"
    gather
    set again [enter $ROMEO Romeo "<mav xmlns='urn:xmpp:muc:affiliations:1' since='$v'/>"]
    list [dict get $lists tag] [xsearch $lists x item -gather {@jid @affiliation}] \
        [expr {[xsearch $self x mav -get @until] eq $v}] [lsort -unique [lmap n $again { dict get $n tag }]]
} -result {message {{juliet@example.test member} {owner@example.test owner} {romeo@example.test admin}} 1 {message presence}}

test mucservice-mav-lists-go-only-to-who-may-read-them {a join with <mav/> by someone with no affiliation, by a member, or by an admin the backend says sees no JIDs gets no lists and no <mav until/> in its self-presence: the lists are real JIDs} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test member
    tacky::xmpp::mucservice::mem member $::M $R1 ann@example.test admin -sees-jids 0
    set mav "<mav xmlns='urn:xmpp:muc:affiliations:1' since='old'/>"
    lmap {full nick} [list $ROMEO Romeo $JULIET Juliet ann@example.test/c Ann] {
        set out [to [enter $full $nick $mav] $full]
        list [codes [lindex $out end-1]] [llength [lmap n $out { expr {[llength [xsearch $n x mav]] ? 1 : [continue]} }]]
    }
} -result {{110 0} {110 0} {110 0}}

# -- XEP-0486 ---------------------------------------------------------------------------------------

test mucservice-the-rooms-vcard-is-its-avatar-and-an-owner-sets-it {vcard-temp of the room has its name and photo; an owner's set stores a new photo and sends 104, and the disco roominfo carries the avatar hash; a participant's set is forbidden} {*}$common -body {
    up
    enter $OWNER Boss
    enter $ROMEO Romeo
    set png [binary encode base64 "PNGDATA"]
    set e [lindex [iq set $ROMEO $R1 "<vCard xmlns='vcard-temp'><PHOTO><TYPE>image/png</TYPE><BINVAL>$png</BINVAL></PHOTO></vCard>"] 0]
    set out [iq set $OWNER $R1 "<vCard xmlns='vcard-temp'><PHOTO><TYPE>image/png</TYPE><BINVAL>$png</BINVAL></PHOTO></vCard>"]
    set v [lindex [iq get $ROMEO $R1 "<vCard xmlns='vcard-temp'/>"] 0]
    set d [lindex [iq get $ROMEO $R1 $DI] 0]
    list [condition $e] [lsort [lmap n $out { codes $n }]] [xsearch [q $v] FN -get body] [xsearch [q $v] PHOTO BINVAL -get body] \
        [dict get [roominfo $d] muc#roominfo_avatarhash]
} -result [list {auth forbidden} {{} 104 104} {Room One} [binary encode base64 PNGDATA] [binary encode hex [::tacky::crypto::digest sha-1 PNGDATA]]]

# -- MAM ---------------------------------------------------------------------------------------------

proc mam {from {form ""} {rsm ""} {extra ""}} {
    set x [expr {$form eq "" ? "" : "<x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE' type='hidden'><value>urn:xmpp:mam:2</value></field>$form</x>"}]
    set s [expr {$rsm eq "" ? "" : "<set xmlns='http://jabber.org/protocol/rsm'>$rsm</set>"}]
    set out [iq set $from $::ROOM "<query xmlns='urn:xmpp:mam:2' queryid='qq'>$x$s$extra</query>"]
    set results [lmap n $out { expr {[dict get $n tag] eq "message" ? [xsearch $n result -get @id] : [continue]} }]
    set fin [lindex $out end]
    list $results [xsearch [q $fin] -get @complete] [xsearch [q $fin] set first -get body] [xsearch [q $fin] set last -get body] [condition $fin]
}

test mucservice-mam-pages-with-rsm {MAM over the archive: a page of max from the start, the next after its last, the last page with an empty before, each fin saying first, last and whether it is complete} {*}$common -body {
    up
    enter $ROMEO Romeo
    foreach i {1 2 3 4 5} { say $ROMEO m$i m$i }
    list [mam $ROMEO "" "<max>2</max>"] [mam $ROMEO "" "<max>2</max><after>2</after>"] [mam $ROMEO "" "<max>2</max><before/>"]
} -result {{{1 2} {} 1 2 {}} {{3 4} {} 3 4 {}} {{4 5} {} 4 5 {}}}

test mucservice-mam-the-extended-fields-and-flip-page {after-id and before-id bound the query, ids picks messages, flip-page sends a page newest first with first and last unchanged} {*}$common -body {
    up
    enter $ROMEO Romeo
    foreach i {1 2 3 4 5} { say $ROMEO m$i m$i }
    list [mam $ROMEO "<field var='after-id'><value>1</value></field><field var='before-id'><value>5</value></field>"] \
        [mam $ROMEO "<field var='ids'><value>2</value><value>4</value></field>"] \
        [mam $ROMEO "" "<max>2</max>" "<flip-page/>"]
} -result {{{2 3 4} true 2 4 {}} {{2 4} true 2 4 {}} {{2 1} {} 1 2 {}}}

test mucservice-mam-an-unknown-id-is-item-not-found {an RSM after or an after-id the archive does not have is item-not-found, never a bound} {*}$common -body {
    up
    enter $ROMEO Romeo
    say $ROMEO m1
    list [lindex [mam $ROMEO "" "<after>99</after>"] end] [lindex [mam $ROMEO "<field var='after-id'><value>x</value></field>"] end]
} -result {{cancel item-not-found} {cancel item-not-found}}

test mucservice-mam-a-results-stanza-is-the-rooms {each MAM result is from the room to the querier with the queryid, a delay, and the message as the room sent it (from room/nick, its stanza-id the archive id, the occupant id)} {*}$common -body {
    up
    enter $ROMEO Romeo
    say $ROMEO hello c9
    set out [iq set $JULIET $R1 "<query xmlns='urn:xmpp:mam:2' queryid='qq'/>"]
    set m [lindex $out 0]
    set inner [xsearch $m result forwarded message -get node]
    list [attr $m from] [attr $m to] [xsearch $m result -get @queryid] [llength [xsearch $m result forwarded delay]] \
        [attr $inner from] [attr $inner id] [sid $inner] [expr {[oid $inner] eq [tacky::xmpp::mucservice occupant_id $::H $R1 romeo@example.test]}]
} -result {r1@muc.example.test juliet@example.test/b qq 1 r1@muc.example.test/Romeo c9 1 1}

test mucservice-mam-of-a-members-only-room-is-for-members {in a members-only room an outsider's MAM query is forbidden and a member's answered; an outcast is forbidden anywhere} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 bad@example.test outcast
    set o [lindex [mam bad@example.test/x] end]
    tacky::xmpp::mucservice::mem room $::M $R1 {membersonly 1}
    set a [lindex [mam $ROMEO] end]
    set b [lindex [mam $OWNER] end]
    list $o $a $b
} -result {{auth forbidden} {auth forbidden} {}}

test mucservice-one-the-backend-admits-is-in-a-members-only-room {who the backend says is admitted (a guest: affiliation none) joins a members-only room, reads its archive in the room and out of it, and stays when the room is made members-only; without an affiliation it is still 321 when that is taken from it, and one not admitted is refused} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {membersonly 1}
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test none -nick Guest -admitted 1
    set out [list [lindex [mam $JULIET] end]]
    set self [lindex [enter $JULIET Guest] end-1]
    lappend out [codes $self] [xsearch $self x item -get @affiliation] [lindex [mam $JULIET] end]
    lappend out [condition [lindex [enter $ROMEO Romeo] 0]] [lindex [mam $ROMEO] end]
    tacky::xmpp::mucservice::mem room $::M $R1 {membersonly 0}
    tacky::xmpp::mucservice notify $::H config_changed $R1
    enter $ROMEO Romeo
    tacky::xmpp::mucservice::mem room $::M $R1 {membersonly 1}
    tacky::xmpp::mucservice notify $::H config_changed $R1
    gather
    lappend out [lmap o [tacky::xmpp::mucservice occupants $::H $R1] { dict get $o nick }]
    tacky::xmpp::mucservice notify $::H affiliation_changed $R1 juliet@example.test none
    gather
    lappend out [lmap o [tacky::xmpp::mucservice occupants $::H $R1] { dict get $o nick }]
} -result {{} 110 none {} {auth registration-required} {auth forbidden} Guest {}}

test mucservice-mam-at-an-occupant-is-no-archive {a MAM query to room/nick is item-not-found} {*}$common -body {
    up
    condition [lindex [iq set $ROMEO $R1/x "<query xmlns='urn:xmpp:mam:2'/>"] 0]
} -result {cancel item-not-found}

cleanupTests
