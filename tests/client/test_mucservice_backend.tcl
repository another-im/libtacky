# tacky::xmpp::mucservice (tacky/xmpp/services/mucservice/): round 4, what a gateway
# serving per-account rooms needed -- eviction counting every occupant
# without a session, the backend's own nick and room-own messages on notify
# message, status texts on removals, extra elements in muc#admin answers, the
# backend as the judge (-judge backend), author with the viewer and defer,
# joins held while loading, configure after serve, the host's own disco
# items of the domain, MAM full-text search, pending posts, forget and
# sessions, and the room vCard's extra fields.
source [file join [file dirname [info script]] mucservice_rig.tcl]

set R1 $::ROOM
set ROMEO romeo@example.test/a
set JULIET juliet@example.test/b
set ADM http://jabber.org/protocol/muc#admin

proc q {node} { lindex [dict get $node children] 0 }
proc bodies {nodes} {
    set out {}
    foreach n $nodes { if {[llength [xsearch $n body]]} { lappend out [xsearch $n body -get body] } }
    return $out
}

test mucservice-eviction-counts-every-occupant-without-a-session {with -max-occupants 2 a room showing a moderator and two participants without sessions is over the cap: the least recently active participant leaves, the moderator and a protected member stay} {*}$common -body {
    up -max-occupants 2
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:1 {nick Mod role moderator}
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:2 {nick P2 protected 1}
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:3 {nick P3}
    enter $ROMEO Romeo
    lsort [lmap o [tacky::xmpp::mucservice occupants $::H $R1] { dict get $o nick }]
} -result {Mod P2 Romeo}

test mucservice-notify-message-keeps-the-backends-nick-and-may-come-from-the-room {notify message keeps a backend's own XEP-0172 nick (a post's signature) instead of adding the author's; with no MID it is the room's own message from the bare room JID with no occupant id} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:9 {nick News}
    enter $ROMEO Romeo
    tacky::xmpp::mucservice notify $::H message $R1 tg:9 [j message { j body -body post; j nick -ns http://jabber.org/protocol/nick -body Alice }] -id 5
    set a [lindex [gather] 0]
    tacky::xmpp::mucservice notify $::H message $R1 "" [j message -id s1 { j body -body "theme changed" }] -id 6
    set b [lindex [gather] 0]
    list [attr $a from] [xsearch $a nick -gather body] [attr $b from] [attr $b id] [sid $b] [llength [xsearch $b occupant-id]]
} -result {r1@muc.example.test/News Alice r1@muc.example.test s1 6 0}

test mucservice-a-removal-carries-the-backends-status-text {a ban's unavailable carries the status text the backend gave: from set_affiliation's answer {status T}, from notify affiliation_changed -status, and from notify occupant_changed "" -codes 301 -status with -affiliation outcast} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 owner@example.test owner
    tacky::xmpp::mucservice::mem room $::M $R1 {ban_status "Banned until 2030-01-01 00:00 UTC"}
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:5 {nick Eve}
    enter owner@example.test/o Boss
    enter $ROMEO Romeo
    enter $JULIET Juliet
    set a [to [iq set owner@example.test/o $R1 "<query xmlns='$ADM'><item jid='romeo@example.test' affiliation='outcast'/></query>"] owner@example.test/o]
    tacky::xmpp::mucservice notify $::H affiliation_changed $R1 juliet@example.test outcast -status "Until Monday"
    set b [to [gather] owner@example.test/o]
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 tg:5 "" -codes 301 -affiliation outcast -status "For a week"
    set c [lindex [gather] 0]
    list [lmap n $a { expr {[dict get $n tag] eq "presence" ? [xsearch $n status -get body] : [continue]} }] \
        [xsearch [lindex $b 0] status -get body] [xsearch $c status -get body] [xsearch [item $c] -get @affiliation] [codes $c]
} -result {{{Banned until 2030-01-01 00:00 UTC}} {Until Monday} {For a week} outcast 301}

test mucservice-a-muc-admin-list-carries-the-backends-extra-children {an affiliations answer {items LIST extra NODES} gives the muc#admin result its items and the backend's nodes beside them (a list that says it is partial); XEP-0463 reads the items alike} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 owner@example.test owner
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test member
    tacky::xmpp::mucservice::mem room $::M $R1 [list list_extra [list [j x -ns https://ns.another.im/room/1 -total 2000 -listed 1]]]
    set mav [lindex [enter owner@example.test/o Boss "<mav xmlns='urn:xmpp:muc:affiliations:1' since='x'/>"] 0]
    set r [lindex [iq get owner@example.test/o $R1 "<query xmlns='$ADM'><item affiliation='member'/></query>"] 0]
    list [xsearch [q $r] item -gather @jid] [xsearch [q $r] x -ns https://ns.another.im/room/1 -get {@total @listed}] \
        [xsearch $mav x item -gather @jid]
} -result {juliet@example.test {2000 1} {juliet@example.test owner@example.test}}

test mucservice-judge-backend-lets-the-backend-refuse-in-its-words {with -judge backend a visitor's message, a participant's member list and a participant's kick go to the backend, whose refusal (or yes) is the answer; with the default the service refuses first} {*}$common -body {
    up -judge backend
    tacky::xmpp::mucservice::mem room $::M $R1 {moderated 1}
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test member
    enter $ROMEO Romeo
    enter $JULIET Juliet
    tacky::xmpp::mucservice::mem refuse $::M post forbidden "CHAT_WRITE_FORBIDDEN: you may not write"
    set a [lindex [say $ROMEO hi v1] 0]
    tacky::xmpp::mucservice::mem refuse $::M post
    set b [say $ROMEO hi v2]
    set l [lindex [iq get $JULIET $R1 "<query xmlns='$ADM'><item affiliation='member'/></query>"] 0]
    tacky::xmpp::mucservice::mem refuse $::M set_role forbidden "needs the right ban_users"
    set kick [lindex [iq set $JULIET $R1 "<query xmlns='$ADM'><item nick='Romeo' role='none'/></query>"] 0]
    list [xsearch $a error text -get body] [llength $b] [attr $l type] [xsearch $kick error text -get body]
} -result {{CHAT_WRITE_FORBIDDEN: you may not write} 2 result {needs the right ban_users}}

test mucservice-judge-backend-role-lists-are-for-the-room {with -judge backend a role list asked from outside the room (no session, no affiliation) is forbidden; an occupant's carries the nicks and no real JID in a semi-anonymous room} {*}$common -body {
    up -judge backend
    enter $ROMEO Romeo
    enter $JULIET Juliet
    set q "<query xmlns='$ADM'><item role='participant'/></query>"
    set e [lindex [iq get stranger@evil.test/x $R1 $q] 0]
    set l [lindex [iq get $JULIET $R1 $q] 0]
    list [condition $e] [attr $l type] [xsearch [q $l] item -gather {@nick @jid}]
} -result {{auth forbidden} result {{Romeo {}} {Juliet juliet@example.test/b}}}

test mucservice-a-role-change-names-its-occupant-by-jid {a muc#admin role item with a jid and no nick names the occupant of that JID, as affiliation items do: a moderator's role none by JID kicks it} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 owner@example.test owner
    enter owner@example.test/o Boss
    enter $ROMEO Romeo
    set out [iq set owner@example.test/o $R1 "<query xmlns='$ADM'><item jid='romeo@example.test' role='none'/></query>"]
    lsort [lmap n $out { codes $n }]
} -result {{} {110 307} 307}

test mucservice-author-names-the-asker-and-may-defer-to-post {with -context 1 author gets {from FULLJID}; an author answer {defer 1} for an id it cannot place lets the correction through to post instead of item-not-found} {*}$common -body {
    up -context 1
    enter $ROMEO Romeo
    set e [lindex [say $ROMEO fixed c1 "<replace xmlns='urn:xmpp:message-correct:0' id='old-xid'/>"] 0]
    tacky::xmpp::mucservice::mem room $::M $R1 {author_defer 1}
    set ok [say $ROMEO fixed c2 "<replace xmlns='urn:xmpp:message-correct:0' id='old-xid'/>"]
    list [condition $e] [brief $ok] [lindex [lindex [tacky::xmpp::mucservice::mem calls $::M author] 0] end]
} -result {{cancel item-not-found} {{message groupchat r1@muc.example.test/Romeo romeo@example.test/a body}} {from romeo@example.test/a}}

test mucservice-a-join-while-loading-waits-under-hold-joins {state loading -viewer V -hold-joins MS keeps V's join until state ready, which lets it in with no error; one past MS is refused service-unavailable wait; disco is refused wait meanwhile} {*}$common -body {
    up
    tacky::xmpp::mucservice state $::H loading -viewer romeo@example.test -hold-joins 2000
    xml "<presence from='$ROMEO' to='$R1/Romeo' id='j1'><x xmlns='http://jabber.org/protocol/muc'/></presence>"
    set held [gather]
    set d [condition [lindex [iq get $ROMEO $R1 "<query xmlns='http://jabber.org/protocol/disco#info'/>"] 0]]
    tacky::xmpp::mucservice state $::H ready -viewer romeo@example.test
    set in [to [gather] $ROMEO]
    tacky::xmpp::mucservice state $::H loading -viewer juliet@example.test -hold-joins 200
    xml "<presence from='$JULIET' to='$R1/Juliet' id='j2'><x xmlns='http://jabber.org/protocol/muc'/></presence>"
    set late [lindex [gather 600] 0]
    list [llength $held] $d [codes [lindex $in end-1]] [attr [lindex $in end-1] id] [condition $late] [attr $late id]
} -result {0 {wait service-unavailable} 110 j1 {wait service-unavailable} j2}

test mucservice-configure-changes-the-options-after-serve {configure changes serve's options on a served handle (a lower -max-occupants evicts at once, -history-max applies to the next join), refuses -scope and -occupant-key, and with no option says them} {*}$common -body {
    up
    foreach i {1 2 3} { tacky::xmpp::mucservice::mem remote $::M $R1 tg:$i [list nick U$i] }
    enter $ROMEO Romeo
    tacky::xmpp::mucservice configure $::H -max-occupants 1 -history-max 7
    set ev [gather]
    list [llength [lmap n $ev { expr {[attr $n type] eq "unavailable" ? 1 : [continue]} }]] \
        [dict get [tacky::xmpp::mucservice configure $::H] -history-max] \
        [catch {tacky::xmpp::mucservice configure $::H -scope user}] [catch {tacky::xmpp::mucservice configure $::H -max-occupants x}]
} -result {2 7 1 1}

test mucservice-the-domains-disco-items-keep-the-hosts-own {disco#items of the service lists the items the host registered for the domain (a node of its own) before the public rooms; a later RSM page has the rooms alone} {*}$common -body {
    up
    tacky::xmpp::component disco $::H items [list apply {{h from node} { list [dict create jid $::D node contacts name "Contacts"] }}]
    set DT "<query xmlns='http://jabber.org/protocol/disco#items'/>"
    set r [lindex [iq get $ROMEO $::D $DT] 0]
    set p [lindex [iq get $ROMEO $::D "<query xmlns='http://jabber.org/protocol/disco#items'><set xmlns='http://jabber.org/protocol/rsm'><max>5</max><after>a@$::D</after></set></query>"] 0]
    list [xsearch [q $r] item -gather {@jid @node}] [xsearch [q $p] item -gather @jid]
} -result {{{muc.example.test contacts} {r1@muc.example.test {}}} r1@muc.example.test}

test mucservice-mam-full-text-search-goes-to-the-backend {a room whose features name urn:xmpp:fulltext:0 offers the XEP-0431 field in its MAM form; a query with it (or withtext) is the backend's search, QUERY text} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {features urn:xmpp:fulltext:0}
    enter $ROMEO Romeo
    foreach b {apple banana apricot} { say $ROMEO $b }
    set form [lindex [iq get $ROMEO $R1 "<query xmlns='urn:xmpp:mam:2'/>"] 0]
    set out [iq set $ROMEO $R1 "<query xmlns='urn:xmpp:mam:2'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'><value>urn:xmpp:mam:2</value></field><field var='{urn:xmpp:fulltext:0}fulltext'><value>AP</value></field></x></query>"]
    set ids [lmap n $out { expr {[dict get $n tag] eq "message" ? [xsearch $n result -get @id] : [continue]} }]
    list [expr {"{urn:xmpp:fulltext:0}fulltext" in [xsearch [q $form] x field -gather @var]}] $ids \
        [dict get [lindex [lindex [tacky::xmpp::mucservice::mem calls $::M history] end] 3] text]
} -result {1 {1 3} AP}

test mucservice-an-invite-the-backend-delivered-is-not-relayed {an invite answer {delivered 1} (the backend reached the invitee itself) keeps the service from relaying it, as {relay 0} does} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {allowinvites 1 invite_delivered 1}
    enter $ROMEO Romeo
    xml "<message from='$ROMEO' to='$R1' id='i1'><x xmlns='http://jabber.org/protocol/muc#user'><invite to='9@$::D'/></x></message>"
    list [llength [gather]] [llength [tacky::xmpp::mucservice::mem calls $::M invite]]
} -result {0 1}

test mucservice-a-pending-post-is-reflected-or-bounced-when-the-backend-answers {a post answered {pending TOKEN} is not reflected and holds nothing: the next message of the room passes; notify posted TOKEN -id reflects it with that archive id, -condition bounces it to the sender} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    tacky::xmpp::mucservice::mem room $::M $R1 {post_pending 1}
    set held [say $ROMEO "big file" f1]
    say $ROMEO "second" f2
    set k [list $::H $R1]
    lassign [dict keys [tacky::xmpp::mucservice::RGet $k pending]] p1 p2
    tacky::xmpp::mucservice notify $::H posted $R1 $p1 -id 77
    set ok [gather]
    tacky::xmpp::mucservice notify $::H posted $R1 $p2 -condition not-acceptable -text "too big"
    set no [gather]
    list [llength $held] [brief $ok] [sid [lindex $ok 0]] [attr [lindex $ok 0] id] [brief $no] [xsearch [lindex $no 0] error text -get body]
} -result {0 {{message groupchat r1@muc.example.test/Romeo juliet@example.test/b body} {message groupchat r1@muc.example.test/Romeo romeo@example.test/a body}} 77 f1 {{message error r1@muc.example.test romeo@example.test/a}} {too big}}

test mucservice-sessions-and-forget {sessions lists a room's session JIDs (of one member with -mid); forget -viewer drops a viewer's sessions with nothing sent to them, the other occupants seeing it leave} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    enter romeo@example.test/p Romeo
    set all [lsort [tacky::xmpp::mucservice sessions $::H $R1]]
    set mine [lsort [tacky::xmpp::mucservice sessions $::H $R1 -mid romeo@example.test]]
    tacky::xmpp::mucservice forget $::H -viewer romeo@example.test
    set out [gather]
    list [llength $all] $mine [brief $out] [tacky::xmpp::mucservice sessions $::H $R1]
} -result {3 {romeo@example.test/a romeo@example.test/p} {{presence unavailable r1@muc.example.test/Romeo juliet@example.test/b}} juliet@example.test/b}

test mucservice-forget-in-user-scope-is-silent {in user scope forget -viewer drops that viewer's rooms with nothing sent at all} {*}$common -body {
    up -scope user
    enter $ROMEO Romeo
    tacky::xmpp::mucservice forget $::H -viewer romeo@example.test
    list [llength [gather]] [tacky::xmpp::mucservice sessions $::H $R1 -viewer romeo@example.test]
} -result {0 {}}

test mucservice-the-rooms-vcard-has-the-backends-fields {the room's vCard carries ROOMINFO url as URL and the backend's own vcard nodes} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 [list url https://t.me/news vcard [list [j NICKNAME -body news]]]
    set v [lindex [iq get $ROMEO $R1 "<vCard xmlns='vcard-temp'/>"] 0]
    list [xsearch [q $v] URL -get body] [xsearch [q $v] NICKNAME -get body] [xsearch [q $v] FN -get body]
} -result {https://t.me/news news {Room One}}

test mucservice-a-refusals-application-condition-is-passed-on {the application element of a backend's refusal stands in the <error/> after the condition and the text: of a join, a groupchat, an iq and a gone room, of a late answer (notify posted -app), and of a synchronous backend's `component fail -app`; what is no node is left out and the refusal goes out all the same} {*}$common -body {
    up
    set app [j not-encrypted -ns urn:example:app -mode x]
    set last {{nodes} {
        foreach n $nodes {
            if {[attr $n type] ne "error"} continue
            set e [lindex [xsearch $n error] 0]
            return [list [lmap c [dict get $e children] { dict get $c tag }] [xsearch $e not-encrypted -ns urn:example:app -get @mode]]
        }
    }}
    set out {}
    tacky::xmpp::mucservice::mem refuse $::M admit forbidden "No" "" $app
    lappend out [apply $last [enter $ROMEO Romeo]]
    tacky::xmpp::mucservice::mem refuse $::M admit
    enter $ROMEO Romeo
    tacky::xmpp::mucservice::mem refuse $::M post policy-violation "Encrypt" "" $app
    lappend out [apply $last [say $ROMEO hi]]
    tacky::xmpp::mucservice::mem refuse $::M post policy-violation "Encrypt" "" "no node"
    lappend out [apply $last [say $ROMEO hi]]
    tacky::xmpp::mucservice::mem refuse $::M post
    tacky::xmpp::mucservice::mem refuse $::M room gone "" xmpp:new@muc.example.test $app
    lappend out [apply $last [iq get $ROMEO $R1 "<vCard xmlns='vcard-temp'/>"]]
    tacky::xmpp::mucservice::mem refuse $::M room forbidden "" "" $app
    lappend out [apply $last [iq get $ROMEO $R1 "<vCard xmlns='vcard-temp'/>"]]
    tacky::xmpp::mucservice::mem refuse $::M room
    tacky::xmpp::mucservice::mem room $::M $R1 {post_pending 1}
    tacky::xmpp::mucservice::mem delay $::M post 1
    say $ROMEO later m9
    set token [lindex [dict keys [::tacky::xmpp::mucservice::RGet [::tacky::xmpp::mucservice::K $::H $R1 romeo@example.test] pending]] 0]
    tacky::xmpp::mucservice notify $::H posted $R1 $token -condition not-acceptable -app $app
    lappend out [apply $last [gather]]
    tacky::xmpp::mucservice unserve $::H
    tacky::xmpp::mucservice serve $::H [tacky::xmpp::mucservice sync [list apply {{app args} {
        tacky::xmpp::component fail not-allowed -text "No" -app $app
    }} $app]]
    lappend out [apply $last [enter $ROMEO Romeo]]
} -result {{{forbidden text not-encrypted} x} {{policy-violation text not-encrypted} x} {{policy-violation text} {}} {{gone not-encrypted} x} {{forbidden not-encrypted} x} {{not-acceptable not-encrypted} x} {{not-allowed text not-encrypted} x}}

test mucservice-owner-the-judging-backend-says-who-may-set-what {under -judge backend a moderator the backend lets name the room gets a form of that one setting and its submit reaches configure; a submit of another setting and a <destroy/> are forbidden and the backend hears neither; an owner given an empty list gets no form; where the backend names no settings, and with the service judging, a moderator gets forbidden and an owner the whole form} {*}$common -body {
    set NS http://jabber.org/protocol/muc#owner
    set submit {{var v} { string cat "<query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'><field var='$var'><value>$v</value></field></x></query>" }}
    set vars {{nodes} {
        set v [xsearch [lindex $nodes 0] query x -ns jabber:x:data field -gather @var]
        if {[llength $v] > 3} { return all }
        if {[llength $v]} { return $v }
        lindex [condition [lindex $nodes 0]] 1
    }}
    set out {}
    foreach judge {backend service} {
        if {$::H ne ""} cleanup
        up -judge $judge
        tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test admin
        lappend out [apply $vars [iq get $JULIET $R1 "<query xmlns='$NS'/>"]] [apply $vars [iq get owner@example.test/o $R1 "<query xmlns='$NS'/>"]]
        tacky::xmpp::mucservice::mem room $::M $R1 {configurable muc#roomconfig_roomname}
        lappend out [apply $vars [iq get $JULIET $R1 "<query xmlns='$NS'/>"]]
        foreach p [list [apply $submit muc#roomconfig_roomname Den] [apply $submit muc#roomconfig_membersonly 1] "<query xmlns='$NS'><destroy/></query>"] {
            set r [lindex [iq set $JULIET $R1 $p] 0]
            lappend out [attr $r type][lindex [condition $r] 1]
        }
        lappend out [llength [tacky::xmpp::mucservice::mem calls $::M configure]] [llength [tacky::xmpp::mucservice::mem calls $::M destroy]]
        tacky::xmpp::mucservice::mem room $::M $R1 {configurable {}}
        lappend out [apply $vars [iq get owner@example.test/o $R1 "<query xmlns='$NS'/>"]]
    }
    set out
} -result {forbidden all {FORM_TYPE muc#roomconfig_roomname} result errorforbidden errorforbidden 1 0 forbidden forbidden all forbidden errorforbidden errorforbidden errorforbidden 0 0 all}

cleanupTests
