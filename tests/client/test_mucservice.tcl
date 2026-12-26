# tacky::xmpp::mucservice (tacky/xmpp/services/mucservice/): a component on fakepeer
# made a MUC service over the memory backend -- the join and its order
# (occupants, self 110, history, subject), every join error with its type
# and the id echoed, the nick the backend reserves (210), several sessions
# under one nick, leaving and ghosts, nick changes (303), groupchat
# reflection with the room's identity and the client's stripped, visitors
# and outsiders refused, subject changes, corrections and retractions
# checked by occupant id, private messages, invites, the self-ping, the
# occupants shown without a session and their eviction, the notifies, the
# loading state, user scope, and the stanzas not to a room left to the
# handlers there were before serve.
source [file join [file dirname [info script]] mucservice_rig.tcl]

set R1 $::ROOM
set ROMEO romeo@example.test/a
set JULIET juliet@example.test/b
set OWNER owner@example.test/o

# -- the join --------------------------------------------------------------------------

test mucservice-a-join-sends-occupants-then-self-then-history-then-subject {a join to an open room gets the presences of the occupants the backend shows, then its own presence with 110 echoing the join's id, then the history, then the subject (always, even empty), in that order} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:7 {nick Bob jid 7@remote.example affiliation member}
    enter $JULIET Juliet
    say $JULIET hello
    set out [to [enter $ROMEO Romeo] $ROMEO]
    list [brief $out] [attr [lindex $out 2] id] [codes [lindex $out 2]]
} -result {{{presence {} r1@muc.example.test/Bob romeo@example.test/a} {presence {} r1@muc.example.test/Juliet romeo@example.test/a} {presence {} r1@muc.example.test/Romeo romeo@example.test/a 110} {message groupchat r1@muc.example.test/Juliet romeo@example.test/a body} {message groupchat r1@muc.example.test romeo@example.test/a subject}} j1 110}

test mucservice-the-others-see-the-newcomer-arrive {the occupants already in get the newcomer's presence, with its occupant id, and no 110} {*}$common -body {
    up
    enter $JULIET Juliet
    set out [to [enter $ROMEO Romeo] $JULIET]
    list [brief $out] [expr {[oid [lindex $out 0]] ne ""}]
} -result {{{presence {} r1@muc.example.test/Romeo juliet@example.test/b}} 1}

test mucservice-occupant-ids-are-stable-and-differ-by-member {every presence of a member carries the same occupant id, the service's occupant_id says it, and two members' differ} {*}$common -body {
    up -occupant-key k1
    set a [lindex [enter $JULIET Juliet] end-1]
    set b [lindex [to [enter $ROMEO Romeo] $ROMEO] end-1]
    list [expr {[oid $a] eq [tacky::xmpp::mucservice occupant_id $::H $R1 juliet@example.test]}] \
        [expr {[oid $a] ne [oid $b]}] [string length [oid $a]]
} -result {1 1 32}

test mucservice-a-room-the-backend-does-not-have-is-item-not-found {a join to a room the backend does not have is a presence error item-not-found of type cancel, with <x muc/>, the join's id echoed and the error by the room} {*}$common -body {
    up
    set e [lindex [enter $ROMEO Romeo "" nosuch@muc.example.test] 0]
    list [attr $e type] [attr $e id] [condition $e] [llength [xsearch $e x -ns http://jabber.org/protocol/muc]] \
        [xsearch $e error -get @by]
} -result {error j1 {cancel item-not-found} 1 nosuch@muc.example.test}

test mucservice-every-join-error-has-its-xep-0045-type {banned is forbidden (auth), a members-only room's outsider registration-required (auth), a wrong password not-authorized (auth), a taken nick conflict (cancel), an empty nick jid-malformed (modify)} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 bad@example.test outcast
    set out {}
    lappend out [condition [lindex [enter bad@example.test/x Bad] 0]]
    enter $JULIET Juliet
    lappend out [condition [lindex [enter $ROMEO Juliet] 0]]
    xml "<presence from='$ROMEO' to='$R1' id='j9'><x xmlns='http://jabber.org/protocol/muc'/></presence>"
    lappend out [condition [lindex [gather] 0]]
    tacky::xmpp::mucservice::mem room $::M $R1 {membersonly 1}
    tacky::xmpp::mucservice notify $::H config_changed $R1
    gather
    lappend out [condition [lindex [enter $ROMEO Romeo] 0]]
    tacky::xmpp::mucservice::mem room $::M $R1 {membersonly 0 password s}
    lappend out [condition [lindex [enter $ROMEO Romeo] 0]]
    set out
} -result {{auth forbidden} {cancel conflict} {modify jid-malformed} {auth registration-required} {auth not-authorized}}

test mucservice-a-reserved-nick-is-given-with-210 {a member whose nick the backend reserves joins under it whatever nick it asked, its self-presence saying 110 and 210} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 romeo@example.test member -nick Montague
    set out [enter $ROMEO Romeo]
    set self [lindex $out end-1]
    list [attr $self from] [codes $self]
} -result {r1@muc.example.test/Montague {110 210}}

test mucservice-a-reserved-nick-that-is-no-resourcepart-refuses-the-join {a member whose reserved nick is not a valid nick (an unassigned code point) is refused not-acceptable whatever nick it asks, and never takes the nick it asked (another member's)} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 romeo@example.test member -nick [format "M%c" 0x378]
    set e [lindex [enter $ROMEO Juliet] 0]
    set ok [lindex [enter $JULIET Juliet] end-1]
    list [condition $e] [attr $e type] [codes $ok] [lmap o [tacky::xmpp::mucservice occupants $::H $R1] { dict get $o nick }]
} -result {{cancel not-acceptable} error 110 Juliet}

test mucservice-a-join-under-a-nick-an-occupant-shown-holds-is-a-conflict {the first join of a room under the nick of an occupant the backend shows without a session is a conflict, not a second occupant under that nick} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:7 {nick Bob jid 7@remote.example affiliation member}
    set e [lindex [enter $ROMEO bob] 0]
    list [condition $e] [lmap o [tacky::xmpp::mucservice occupants $::H $R1] { dict get $o nick }]
} -result {{cancel conflict} {}}

test mucservice-an-occupant-shown-under-an-invalid-nick-is-left-out {an occupant the backend shows (on the first join or by a notify) under a nick that is no resourcepart is not shown, and a rename to one is not taken} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:7 [list nick [format "B%c" 0x378] jid 7@remote.example]
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:8 {nick Ann jid 8@remote.example}
    set a [brief [enter $ROMEO Romeo]]
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 tg:9 [list nick [format "C%c" 0x1100]]
    tacky::xmpp::mucservice notify $::H nick_changed $R1 tg:8 [format "A%c" 0x378]
    list $a [gather] [lsort [lmap o [tacky::xmpp::mucservice occupants $::H $R1] { dict get $o nick }]]
} -result {{{presence {} r1@muc.example.test/Ann romeo@example.test/a} {presence {} r1@muc.example.test/Romeo romeo@example.test/a 110} {message groupchat r1@muc.example.test romeo@example.test/a subject}} {} {Ann Romeo}}

test mucservice-a-non-anonymous-room-says-100-and-shows-real-jids {in a non-anonymous room the self-presence carries 100 and every occupant's item its real JID; in a semi-anonymous one a participant sees no JID} {*}$common -body {
    up
    enter $JULIET Juliet
    set semi [lindex [enter $ROMEO Romeo] 0]
    tacky::xmpp::mucservice::mem room $::M $R1 {anonymity non}
    xml "<presence from='$ROMEO' to='$R1/Romeo' type='unavailable'/>"
    gather
    tacky::xmpp::mucservice notify $::H config_changed $R1
    gather
    set out [enter $ROMEO Romeo]
    list [xsearch [item $semi] -get @jid] [xsearch [item [lindex $out 0]] -get @jid] [codes [lindex $out end-1]]
} -result {{} juliet@example.test/b {110 100}}

test mucservice-real-jids-follow-the-backends-sees-jids-not-the-role {a moderator the backend says sees no JIDs (sees_jids 0) gets the others' presence and the role list without real JIDs; a participant it says sees them (sees_jids 1) gets them; a moderator it says nothing of sees them (XEP-0045's rule)} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test admin -sees-jids 0
    tacky::xmpp::mucservice::mem member $::M $R1 ann@example.test member -sees-jids 1
    enter $JULIET Juliet
    enter ann@example.test/c Ann
    set out [enter $ROMEO Romeo]
    set toJ [lindex [to $out $JULIET] 0]
    set toA [lindex [to $out ann@example.test/c] 0]
    set lj [lindex [iq get $JULIET $R1 "<query xmlns='http://jabber.org/protocol/muc#admin'><item role='participant'/></query>"] 0]
    set lo [lindex [enter $OWNER Boss] 0]
    list [xsearch [item $toJ] -get @jid] [xsearch [item $toA] -get @jid] \
        [attr $lj type] [xsearch $lj query item -gather {@nick @jid}] [xsearch [item $lo] -get @jid]
} -result {{} romeo@example.test/a result {{Ann {}} {Romeo {}}} juliet@example.test/b}

test mucservice-two-sessions-share-one-nick-and-both-get-groupchat {a second session of a member joins under the same nick (the others see no new occupant), and a groupchat message reaches both sessions} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set second [enter romeo@example.test/phone Romeo]
    set out [say $JULIET hi]
    list [llength [to $second $JULIET]] [lsort [lmap n $out { attr $n to }]]
} -result {0 {juliet@example.test/b romeo@example.test/a romeo@example.test/phone}}

test mucservice-a-second-session-asking-another-nick-gets-the-occupant's {a second session of an occupant that asks another nick is seated under the occupant's (110 and 210 from room/Romeo), the others hear of no new nick, a groupchat from it goes out from room/Romeo, and once both sessions left the occupant's nick and the one asked are free for others} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set second [enter romeo@example.test/phone Mercutio]
    set self [lindex [lmap n [to $second romeo@example.test/phone] { if {110 ni [codes $n]} continue; set n }] 0]
    set heard [to $second $JULIET]
    set said [say romeo@example.test/phone hi m2]
    set from [lsort -unique [lmap n [to $said $JULIET] { attr $n from }]]
    xml "<presence type='unavailable' from='$ROMEO' to='$::ROOM/Romeo'/>"
    xml "<presence type='unavailable' from='romeo@example.test/phone' to='$::ROOM/Romeo'/>"
    gather
    set other [enter benvolio@example.test/x Mercutio]
    set bself [lindex [lmap n [to $other benvolio@example.test/x] { if {110 ni [codes $n]} continue; set n }] 0]
    set third [enter tybalt@example.test/x Romeo]
    set tself [lindex [lmap n [to $third tybalt@example.test/x] { if {110 ni [codes $n]} continue; set n }] 0]
    list [attr $self from] [lsort [codes $self]] [llength $heard] $from [attr $bself from] [attr $tself from]
} -result {r1@muc.example.test/Romeo {110 210} 0 r1@muc.example.test/Romeo r1@muc.example.test/Mercutio r1@muc.example.test/Romeo}

test mucservice-a-join-again-is-a-full-resync {a join from a session already in the room gets the occupants, its own presence and the subject again, and the others hear nothing} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set out [enter $ROMEO Romeo "<history maxstanzas='0'/>" "" j2]
    list [brief $out] [attr [lindex $out 1] id]
} -result {{{presence {} r1@muc.example.test/Juliet romeo@example.test/a} {presence {} r1@muc.example.test/Romeo romeo@example.test/a 110} {message groupchat r1@muc.example.test romeo@example.test/a subject}} j2}

test mucservice-history-honours-maxstanzas-and-the-default {no <history/> gives the default number of messages, maxstanzas fewer, maxchars 0 none; each carries a delay from the room and its stanza-id} {*}$common -body {
    up -history-default 2
    enter $JULIET Juliet
    foreach i {1 2 3} { say $JULIET m$i m$i }
    set d [to [enter $ROMEO Romeo] $ROMEO]
    set dm [lmap n $d { expr {[llength [xsearch $n body]] ? [xsearch $n body -get body] : [continue]} }]
    set h [lindex $d 2]
    xml "<presence from='$ROMEO' to='$R1/Romeo' type='unavailable'/>"
    gather
    set one [enter $ROMEO Romeo "<history maxstanzas='1'/>"]
    xml "<presence from='$ROMEO' to='$R1/Romeo' type='unavailable'/>"
    gather
    set none [enter $ROMEO Romeo "<history maxchars='0'/>"]
    list $dm [xsearch $h delay -ns urn:xmpp:delay -get @from] [sid $h] \
        [llength [lmap n $one { expr {[llength [xsearch $n body]] ? 1 : [continue]} }]] \
        [llength [lmap n $none { expr {[llength [xsearch $n body]] ? 1 : [continue]} }]]
} -result {{m2 m3} r1@muc.example.test 2 1 0}

test mucservice-a-presence-without-x-muc-from-outside-is-kicked {an available presence to room/nick without <x muc/> from someone not in the room is answered unavailable with 110 307 333 and makes no occupant} {*}$common -body {
    up
    xml "<presence from='$ROMEO' to='$R1/Romeo'/>"
    set out [gather]
    list [brief $out] [tacky::xmpp::mucservice occupants $::H $R1]
} -result {{{presence unavailable r1@muc.example.test/Romeo romeo@example.test/a {110 307 333}}} {}}

test mucservice-a-room-whose-localpart-has-a-backslash-is-that-room {a join to a room whose localpart holds a backslash (RFC 7622 allows it) or a brace is answered for that room, the backend asked of it and not of another} {*}$common -body {
    up
    set R2 {a\x41@muc.example.test}
    set R3 "b\{@muc.example.test"
    tacky::xmpp::mucservice::mem room $::M $R2 {name Two}
    tacky::xmpp::mucservice::mem room $::M $R3 {name Three}
    set a [lindex [to [enter $ROMEO Romeo "" $R2] $ROMEO] end-1]
    set b [lindex [to [enter $ROMEO Romeo "" $R3] $ROMEO] end-1]
    list [attr $a from] [codes $a] [attr $b from] [codes $b] \
        [lsort -unique [lmap c [tacky::xmpp::mucservice::mem calls $::M admit] { lindex $c 1 }]]
} -result [list {a\x41@muc.example.test/Romeo} 110 "b\{@muc.example.test/Romeo" 110 [lsort [list {a\x41@muc.example.test} "b\{@muc.example.test"]]]

test mucservice-a-join-while-loading-is-service-unavailable-wait {while the host says the rooms are loading a join is service-unavailable of type wait (never item-not-found), and joins work again once it is ready} {*}$common -body {
    up
    tacky::xmpp::mucservice state $::H loading -text "warming up"
    set e [lindex [enter $ROMEO Romeo] 0]
    tacky::xmpp::mucservice state $::H ready
    set ok [lindex [enter $ROMEO Romeo] end-1]
    list [condition $e] [xsearch $e error text -get body] [codes $ok]
} -result {{wait service-unavailable} {warming up} 110}

test mucservice-loading-for-one-viewer-holds-only-that-viewer {state loading -viewer holds that viewer's joins alone} {*}$common -body {
    up
    tacky::xmpp::mucservice state $::H loading -viewer romeo@example.test
    set r [condition [lindex [enter $ROMEO Romeo] 0]]
    set j [codes [lindex [enter $JULIET Juliet] end-1]]
    list $r $j
} -result {{wait service-unavailable} 110}

# -- leaving, ghosts, nicks -------------------------------------------------------------------

test mucservice-leaving-says-110-to-the-leaver-and-unavailable-to-the-others {an unavailable presence from a session: its own unavailable with 110, the others' unavailable for that occupant, the backend told it left} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    xml "<presence from='$ROMEO' to='$R1/Romeo' type='unavailable'/>"
    set out [gather]
    list [brief $out] [llength [tacky::xmpp::mucservice::mem calls $::M left]]
} -result {{{presence unavailable r1@muc.example.test/Romeo romeo@example.test/a 110} {presence unavailable r1@muc.example.test/Romeo juliet@example.test/b}} 1}

test mucservice-a-bounced-stanza-removes-the-ghost-with-333 {an error bounced from a joined session (the user went away) takes it out of the room, the others hearing its unavailable with 333; a jid-malformed bounce leaves it in} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    xml "<message type='error' from='$ROMEO' to='$R1/Juliet' id='x'><error type='cancel'><jid-malformed xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></message>"
    set kept [gather]
    xml "<message type='error' from='$ROMEO' to='$R1/Juliet' id='x'><error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></message>"
    set out [gather]
    list [llength $kept] [brief $out] [llength [tacky::xmpp::mucservice occupants $::H $R1]]
} -result {0 {{presence unavailable r1@muc.example.test/Romeo juliet@example.test/b 333}} 1}

test mucservice-only-a-routing-error-makes-a-ghost {an error a joined session's own client answers (feature-not-implemented, not-acceptable, forbidden, or no condition) leaves it in the room; remote-server-not-found, recipient-unavailable or gone takes it out (XEP-0045 18.1)} {*}$common -body {
    up
    enter $JULIET Juliet
    set out {}
    foreach cond {feature-not-implemented not-acceptable forbidden "" remote-server-not-found recipient-unavailable gone} {
        enter $ROMEO Romeo
        set e [expr {$cond eq "" ? "" : "<$cond xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/>"}]
        xml "<message type='error' from='$ROMEO' to='$R1/Juliet' id='x'><error type='cancel'>$e</error></message>"
        gather
        lappend out [llength [tacky::xmpp::mucservice sessions $::H $R1]]
        xml "<presence type='error' from='$ROMEO' to='$R1/Romeo'><error type='cancel'>$e</error></presence>"
        gather
        lappend out [llength [tacky::xmpp::mucservice sessions $::H $R1]]
    }
    set out
} -result {2 2 2 2 2 2 2 2 1 1 1 1 1 1}

test mucservice-a-nick-change-is-303-then-the-new-presence {a joined session asking for another nick: everyone gets unavailable 303 naming the new nick, then the presence under it (110 on its own, the id echoed there)} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    xml "<presence from='$ROMEO' to='$R1/Rom' id='n1'/>"
    set out [gather]
    set mine [to $out $ROMEO]
    list [brief $mine] [xsearch [item [lindex $mine 0]] -get @nick] [attr [lindex $mine 1] id] \
        [llength [to $out $JULIET]]
} -result {{{presence unavailable r1@muc.example.test/Romeo romeo@example.test/a {110 303}} {presence {} r1@muc.example.test/Rom romeo@example.test/a 110}} Rom n1 2}

test mucservice-a-nick-change-echoes-a-numeric-id-and-takes-a-numeric-nick {an id and a nick that read as numbers are echoed and taken as written: 007 is not 7, 0x10 not 16} {*}$common -body {
    up
    enter $ROMEO Romeo
    xml "<presence from='$ROMEO' to='$R1/0x10' id='007'/>"
    set mine [to [gather] $ROMEO]
    list [xsearch [item [lindex $mine 0]] -get @nick] [attr [lindex $mine 1] from] [attr [lindex $mine 1] id]
} -result {0x10 r1@muc.example.test/0x10 007}

test mucservice-a-nick-change-the-backend-refuses-is-not-acceptable {a backend that fixes nicks refuses the change: a presence error not-acceptable to that session, with the id, nothing to the others} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {locknicks 1}
    enter $JULIET Juliet
    enter $ROMEO Romeo
    xml "<presence from='$ROMEO' to='$R1/Rom' id='n2'/>"
    set out [gather]
    list [brief $out] [condition [lindex $out 0]] [attr [lindex $out 0] id]
} -result {{{presence error r1@muc.example.test/Rom romeo@example.test/a}} {cancel not-acceptable} n2}

test mucservice-a-nick-change-to-a-taken-nick-is-conflict {a nick another occupant holds (folded: case does not tell them apart) is conflict} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    xml "<presence from='$ROMEO' to='$R1/JULIET' id='n3'/>"
    condition [lindex [gather] 0]
} -result {cancel conflict}

# -- groupchat ----------------------------------------------------------------------------

test mucservice-groupchat-is-reflected-with-the-rooms-identity {a groupchat message goes to every session from room/nick, the client's id kept, the room's stanza-id (the archive id) and the sender's occupant id and nick added} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set out [say $ROMEO "hello all" c1]
    set m [lindex [to $out $JULIET] 0]
    list [llength $out] [attr $m from] [attr $m id] [sid $m] [xsearch $m stanza-id -ns urn:xmpp:sid:0 -get @by] \
        [expr {[oid $m] eq [tacky::xmpp::mucservice occupant_id $::H $R1 romeo@example.test]}] \
        [xsearch $m nick -ns http://jabber.org/protocol/nick -get body]
} -result {2 r1@muc.example.test/Romeo c1 1 r1@muc.example.test 1 Romeo}

test mucservice-what-a-client-writes-of-the-rooms-identity-is-stripped {a client's own occupant-id, stanza-id by the room, muc#user element, hats and nick are dropped before reflection; a stanza-id by someone else stays} {*}$common -body {
    up
    enter $ROMEO Romeo
    set extra "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='forged'/><stanza-id xmlns='urn:xmpp:sid:0' by='$R1' id='999'/><stanza-id xmlns='urn:xmpp:sid:0' by='other@x' id='o1'/><x xmlns='http://jabber.org/protocol/muc#user'><item affiliation='owner'/></x><hats xmlns='urn:xmpp:hats:0'><hat uri='x' title='Boss'/></hats><nick xmlns='http://jabber.org/protocol/nick'>Owner</nick>"
    set m [lindex [say $ROMEO hi c2 $extra] 0]
    list [llength [xsearch $m occupant-id -gather @id]] [xsearch $m stanza-id -gather @by] \
        [llength [xsearch $m x -ns http://jabber.org/protocol/muc#user]] [llength [xsearch $m hats]] \
        [xsearch $m nick -gather body] [expr {"forged" ni [xsearch $m occupant-id -gather @id]}]
} -result {1 {other@x r1@muc.example.test} 0 0 Romeo 1}

test mucservice-a-visitor-may-not-speak-but-may-react {in a moderated room a visitor's message is bounced forbidden from the room, its reaction and its chat state are reflected} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {moderated 1}
    enter $ROMEO Romeo
    set e [lindex [say $ROMEO hi v1] 0]
    xml "<message type='groupchat' from='$ROMEO' to='$R1' id='v2'><reactions xmlns='urn:xmpp:reactions:0' id='1'><reaction>👍</reaction></reactions></message>"
    set r [lindex [gather] 0]
    xml "<message type='groupchat' from='$ROMEO' to='$R1' id='v3'><composing xmlns='http://jabber.org/protocol/chatstates'/></message>"
    set c [lindex [gather] 0]
    list [attr $e type] [condition $e] [attr $e id] [attr $r type] [attr $r from] [attr $c from]
} -result {error {auth forbidden} v1 groupchat r1@muc.example.test/Romeo r1@muc.example.test/Romeo}

test mucservice-a-visitor's-reaction-carries-nothing-else {in a moderated room a visitor's reaction, marker or chat state is reflected with that element, its ids and hints only: an OMEMO payload, an out-of-band URL or a file beside it is not reflected (XEP-0045 7.4); a participant's goes as it came} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {moderated 1}
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test member
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set smuggle "<encrypted xmlns='urn:xmpp:omemo:2'><payload>AAAA</payload></encrypted><x xmlns='jabber:x:oob'><url>https://evil.example/x</url></x><file-sharing xmlns='urn:xmpp:sfs:0'/><origin-id xmlns='urn:xmpp:sid:0' id='o1'/><store xmlns='urn:xmpp:hints'/>"
    set out {}
    foreach {id el} [list v2 "<reactions xmlns='urn:xmpp:reactions:0' id='1'><reaction>👍</reaction></reactions>" \
            v3 "<composing xmlns='http://jabber.org/protocol/chatstates'/>" \
            v4 "<displayed xmlns='urn:xmpp:chat-markers:0' id='1'/>"] {
        xml "<message type='groupchat' from='$ROMEO' to='$R1' id='$id'>$el$smuggle</message>"
        set m [lindex [to [gather] $JULIET] 0]
        lappend out [lsort [lmap c [dict get $m children] { dict get $c tag }]]
    }
    xml "<message type='groupchat' from='$JULIET' to='$R1' id='p1'><composing xmlns='http://jabber.org/protocol/chatstates'/>$smuggle</message>"
    set m [lindex [to [gather] $ROMEO] 0]
    lappend out [llength [dict get $m children]]
} -result {{occupant-id origin-id reactions stanza-id store} {composing occupant-id origin-id store} {displayed occupant-id origin-id store} 7}

test mucservice-an-outsider-may-not-post-a-member-without-a-session-may {a groupchat from someone neither joined nor a member is not-acceptable; a member with no session posts (MUC/Sub's rule) and the occupants get it} {*}$common -body {
    up
    enter $JULIET Juliet
    set e [lindex [say $ROMEO hi o1] 0]
    tacky::xmpp::mucservice::mem member $::M $R1 romeo@example.test member -nick Romeo
    set ok [say $ROMEO hi o2]
    list [condition $e] [brief $ok]
} -result {{modify not-acceptable} {{message groupchat r1@muc.example.test/Romeo juliet@example.test/b body}}}

test mucservice-a-refused-post-bounces-with-the-backends-condition {the backend refusing a message (its post) bounces it to the sender with that condition, and nobody gets it} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    tacky::xmpp::mucservice::mem refuse $::M post policy-violation "too fast"
    set out [say $ROMEO hi p1]
    list [brief $out] [condition [lindex $out 0]] [xsearch [lindex $out 0] error text -get body]
} -result {{{message error r1@muc.example.test romeo@example.test/a}} {modify policy-violation} {too fast}}

test mucservice-the-subject-is-a-moderators-unless-the-room-lets-everyone {a participant's subject change is forbidden while changesubject is off; a moderator's is reflected to everyone and is the subject the next join gets} {*}$common -body {
    up
    enter $JULIET Juliet
    enter owner@example.test/o Boss
    xml "<message type='groupchat' from='$JULIET' to='$R1' id='s1'><subject>mine</subject></message>"
    set e [lindex [gather] 0]
    xml "<message type='groupchat' from='owner@example.test/o' to='$R1' id='s2'><subject>News</subject></message>"
    set out [gather]
    set j [enter $ROMEO Romeo]
    list [condition $e] [llength $out] [attr [lindex $j end] from] [xsearch [lindex $j end] subject -get body]
} -result {{auth forbidden} 2 r1@muc.example.test/Boss News}

test mucservice-a-correction-of-anothers-message-is-forbidden {an XEP-0308 correction is reflected for the author's own message (by its id) and forbidden for another's; an unknown id is item-not-found} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    say $JULIET original jm1
    say $ROMEO mine rm1
    set own [say $ROMEO fixed rm2 "<replace xmlns='urn:xmpp:message-correct:0' id='rm1'/>"]
    set other [say $ROMEO hacked rm3 "<replace xmlns='urn:xmpp:message-correct:0' id='jm1'/>"]
    set none [say $ROMEO what rm4 "<replace xmlns='urn:xmpp:message-correct:0' id='nope'/>"]
    list [llength $own] [condition [lindex $other 0]] [condition [lindex $none 0]]
} -result {2 {auth forbidden} {cancel item-not-found}}

test mucservice-a-retraction-is-checked-by-occupant-id-even-after-a-restart {an XEP-0424 retraction of one's own message (by the room's stanza-id) is reflected, another's forbidden, and the author is found in the archive when the service has forgotten it} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set sj [sid [lindex [say $JULIET original jm1] 0]]
    set sr [sid [lindex [say $ROMEO mine rm1] 0]]
    # forget the recent authors: the backend's author answers
    tacky::xmpp::mucservice::RSet [list $::H $R1] recent {}
    xml "<message type='groupchat' from='$ROMEO' to='$R1' id='x1'><retract xmlns='urn:xmpp:message-retract:1' id='$sr'/></message>"
    set own [gather]
    xml "<message type='groupchat' from='$ROMEO' to='$R1' id='x2'><retract xmlns='urn:xmpp:message-retract:1' id='$sj'/></message>"
    set other [gather]
    list [llength $own] [condition [lindex $other 0]] [llength [tacky::xmpp::mucservice::mem calls $::M author]]
} -result {2 {auth forbidden} 2}

test mucservice-a-client-id-names-only-its-senders-messages {a member that sends a message under another's client id or the room's archive id of another's message takes neither: the author still corrects its own message by its id, the other may not retract the archive id, and with the cache forgotten the backend (told who asks) says the same} {*}$common -body {
    up -context 1
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set sj [sid [lindex [say $JULIET original a1] 0]]
    say $ROMEO copy a1
    say $ROMEO copy2 $sj
    set own [say $JULIET fixed a2 "<replace xmlns='urn:xmpp:message-correct:0' id='a1'/>"]
    set rx "<retract xmlns='urn:xmpp:message-retract:1' id='$sj'/>"
    xml "<message type='groupchat' from='$ROMEO' to='$R1' id='x1'>$rx</message>"
    set other [gather]
    tacky::xmpp::mucservice::RSet [list $::H $R1] recent {}
    set own2 [say $JULIET fixed2 a3 "<replace xmlns='urn:xmpp:message-correct:0' id='a1'/>"]
    xml "<message type='groupchat' from='$ROMEO' to='$R1' id='x2'>$rx</message>"
    set other2 [gather]
    list [llength $own] [condition [lindex $other 0]] [llength $own2] [condition [lindex $other2 0]]
} -result {2 {auth forbidden} 2 {auth forbidden}}

test mucservice-a-body-beside-a-retract-needs-the-right-to-speak {a visitor's groupchat with a body and a <retract/> of its own message is a message, refused as a visitor's; a participant's is reflected as a message without the <retract/>; a retraction whose body is XEP-0424's fallback is reflected with the room's own fallback words} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {moderated 1}
    tacky::xmpp::mucservice::mem member $::M $R1 juliet@example.test member
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set sr [sid [lindex [say $JULIET mine m1] 0]]
    set rx "<retract xmlns='urn:xmpp:message-retract:1' id='$sr'/>"
    set vis [say $ROMEO "SPAM" m2 $rx]
    set msg [lindex [to [say $JULIET "SPAM" m3 $rx] $ROMEO] 0]
    set fb "<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:message-retract:1'/>"
    set ret [lindex [to [say $JULIET "SPAM" m4 "$rx$fb"] $ROMEO] 0]
    list [brief $vis] [condition [lindex $vis 0]] [xsearch $msg body -get body] [llength [xsearch $msg retract]] \
        [xsearch $ret retract -get @id] [xsearch $ret body -gather body] \
        [lmap a [tacky::xmpp::mucservice::mem archive $::M $R1] { dict get $a kind }]
} -result [list {{message error r1@muc.example.test romeo@example.test/a}} {auth forbidden} SPAM 0 1 {{This message was retracted.}} {message message retract}]

test mucservice-a-client-claims-no-moderation-and-no-subject-beside-a-body {a self-retraction carrying <moderated by=room/owner/> is reflected without it, as is a top-level one; a participant's body with a <subject/> is a message reflected without the subject, and the room's subject stays} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set sj [sid [lindex [say $JULIET mine j1] 0]]
    set mod "<moderated xmlns='urn:xmpp:message-moderate:1' by='$R1/Boss'/>"
    xml "<message type='groupchat' from='$JULIET' to='$R1' id='x1'><retract xmlns='urn:xmpp:message-retract:1' id='$sj'>$mod</retract>$mod</message>"
    set r [lindex [to [gather] $ROMEO] 0]
    set m [lindex [to [say $JULIET hello j2 "<subject>Hijacked</subject>"] $ROMEO] 0]
    set j [enter ann@example.test/c Ann]
    list [xsearch $r retract -get @id] [llength [xsearch $r retract moderated]] [llength [xsearch $r moderated]] \
        [xsearch $m body -get body] [llength [xsearch $m subject]] [xsearch [lindex $j end] subject -get body]
} -result {1 0 0 hello 0 {}}

# -- private messages and invites -------------------------------------------------------------

test mucservice-private-messages-follow-allowpm {a private message to room/nick is not-acceptable while the room allows none; with allowpm anyone it reaches the occupant's sessions from room/<sender's nick>} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    xml "<message type='chat' from='$ROMEO' to='$R1/Juliet' id='p1'><body>psst</body></message>"
    set e [lindex [gather] 0]
    tacky::xmpp::mucservice::mem room $::M $R1 {allowpm anyone}
    tacky::xmpp::mucservice notify $::H config_changed $R1
    gather
    xml "<message type='chat' from='$ROMEO' to='$R1/Juliet' id='p2'><body>psst</body></message>"
    set out [gather]
    list [condition $e] [brief $out] [llength [xsearch [lindex $out 0] x -ns http://jabber.org/protocol/muc#user]]
} -result {{modify not-acceptable} {{message chat r1@muc.example.test/Romeo juliet@example.test/b body}} 1}

test mucservice-a-decline-goes-only-to-the-inviter-of-who-declines {a decline is relayed from the room only from someone the room invited, to the one who invited them, and once; a stranger's decline, one to anyone else and a second one are dropped} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {allowinvites 1}
    enter $ROMEO Romeo
    set dec {{from to} {
        xml "<message from='$from' to='$::ROOM'><x xmlns='http://jabber.org/protocol/muc#user'><decline to='$to'><reason>no</reason></decline></x></message>"
        lmap n [gather] { list [attr $n from] [attr $n to] [xsearch $n x decline -get @from] }
    }}
    set a [apply $dec stranger@evil.test/x victim@example.test]
    xml "<message from='$ROMEO' to='$R1' id='i1'><x xmlns='http://jabber.org/protocol/muc#user'><invite to='juliet@example.test'/></x></message>"
    gather
    set b [apply $dec $JULIET victim@example.test]
    set c [apply $dec $JULIET romeo@example.test]
    set d [apply $dec $JULIET romeo@example.test]
    list $a $b $c $d
} -result {{} {} {{r1@muc.example.test romeo@example.test juliet@example.test}} {}}

test mucservice-one-message-carries-at-most-five-invites {a message with six <invite/>s is policy-violation and nobody is invited; one with two invites both} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {allowinvites 1}
    enter $ROMEO Romeo
    set six [join [lmap i {1 2 3 4 5 6} { string cat "<invite to='u$i@example.test'/>" }] ""]
    xml "<message from='$ROMEO' to='$R1' id='i1'><x xmlns='http://jabber.org/protocol/muc#user'>$six</x></message>"
    set a [gather]
    xml "<message from='$ROMEO' to='$R1' id='i2'><x xmlns='http://jabber.org/protocol/muc#user'><invite to='u1@example.test'/><invite to='u2@example.test'/></x></message>"
    set b [gather]
    list [brief $a] [condition [lindex $a 0]] [lmap n $b { attr $n to }] [llength [tacky::xmpp::mucservice::mem calls $::M invite]]
} -result {{{message error r1@muc.example.test romeo@example.test/a}} {modify policy-violation} {u1@example.test u2@example.test} 2}

test mucservice-a-mediated-invite-is-relayed-from-the-room {an occupant's <invite to/> (allowinvites on) goes to the invitee from the room's bare JID naming the inviter; with allowinvites off a participant's is forbidden} {*}$common -body {
    up
    enter $ROMEO Romeo
    xml "<message from='$ROMEO' to='$R1' id='i1'><x xmlns='http://jabber.org/protocol/muc#user'><invite to='juliet@example.test'><reason>come</reason></invite></x></message>"
    set e [lindex [gather] 0]
    tacky::xmpp::mucservice::mem room $::M $R1 {allowinvites 1}
    tacky::xmpp::mucservice notify $::H config_changed $R1
    gather
    xml "<message from='$ROMEO' to='$R1' id='i2'><x xmlns='http://jabber.org/protocol/muc#user'><invite to='juliet@example.test'><reason>come</reason></invite></x></message>"
    set m [lindex [gather] 0]
    list [condition $e] [attr $m from] [attr $m to] \
        [xsearch $m x -ns http://jabber.org/protocol/muc#user invite -get @from] \
        [xsearch $m x -ns http://jabber.org/protocol/muc#user invite reason -get body]
} -result {{auth forbidden} r1@muc.example.test juliet@example.test romeo@example.test come}

test mucservice-a-relayed-invite-keeps-continue {a mediated invite's <continue thread/> (XEP-0045 7.9) reaches the invitee, with and without a thread; an invite without one carries none} {*}$common -body {
    up
    enter $ROMEO Romeo
    tacky::xmpp::mucservice::mem room $::M $R1 {allowinvites 1}
    tacky::xmpp::mucservice notify $::H config_changed $R1
    gather
    lmap c {{<continue thread='t1'/>} <continue/> {}} {
        xml "<message from='$ROMEO' to='$R1' id='i1'><x xmlns='http://jabber.org/protocol/muc#user'><invite to='juliet@example.test'>$c</invite></x></message>"
        set n [xsearch [lindex [gather] 0] x -ns http://jabber.org/protocol/muc#user invite continue]
        lmap e $n { attr $e thread }
    }
} -result {t1 {{}} {}}

# -- the self-ping --------------------------------------------------------------------------

test mucservice-self-ping-is-answered-by-the-room {XEP-0410: a ping to one's own occupant JID is a result, to another occupant feature-not-implemented, from someone not joined not-acceptable, all at once without asking the backend} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set calls [llength [tacky::xmpp::mucservice::mem calls $::M]]
    set own [lindex [iq get $ROMEO $R1/Romeo "<ping xmlns='urn:xmpp:ping'/>"] 0]
    set other [lindex [iq get $ROMEO $R1/Juliet "<ping xmlns='urn:xmpp:ping'/>"] 0]
    set out [lindex [iq get romeo@example.test/c $R1/Romeo "<ping xmlns='urn:xmpp:ping'/>"] 0]
    list [attr $own type] [condition $other] [condition $out] \
        [expr {[llength [tacky::xmpp::mucservice::mem calls $::M]] - $calls}]
} -result {result {cancel feature-not-implemented} {modify not-acceptable} 0}

# -- occupants shown without a session ---------------------------------------------------------

test mucservice-occupants-past-the-cap-are-evicted-least-recent-first {with -max-occupants 2 a third occupant the backend shows pushes out the least recently active (unavailable, no status); a message from the evicted brings it back under its nick and id} {*}$common -body {
    up -max-occupants 2
    foreach i {1 2} { tacky::xmpp::mucservice::mem remote $::M $R1 tg:$i [list nick U$i jid $i@remote.example] }
    enter $ROMEO Romeo
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:3 {nick U3 jid 3@remote.example}
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 tg:3 {nick U3 jid 3@remote.example}
    set ev [gather]
    tacky::xmpp::mucservice notify $::H message $R1 tg:1 [j message { j body -body back }] -id 77
    set back [gather]
    list [brief $ev] [brief $back] [lsort [lmap o [tacky::xmpp::mucservice occupants $::H $R1] { dict get $o nick }]]
} -result {{{presence {} r1@muc.example.test/U3 romeo@example.test/a} {presence unavailable r1@muc.example.test/U1 romeo@example.test/a}} {{presence {} r1@muc.example.test/U1 romeo@example.test/a} {presence unavailable r1@muc.example.test/U2 romeo@example.test/a} {message groupchat r1@muc.example.test/U1 romeo@example.test/a body}} {Romeo U1 U3}}

test mucservice-a-message-from-outside-carries-the-rooms-identity {notify message relays a remote member's stanza from room/<its nick> with its occupant id, the archive id as stanza-id, its nick, and nothing of the room's identity the stanza brought} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:9 {nick Ann jid 9@remote.example}
    enter $ROMEO Romeo
    tacky::xmpp::mucservice notify $::H message $R1 tg:9 [j message -id e1 {
        j body -body hey
        j occupant-id -ns urn:xmpp:occupant-id:0 -id forged
    }] -id 41
    set m [lindex [gather] 0]
    list [attr $m from] [attr $m id] [sid $m] [expr {[oid $m] eq [tacky::xmpp::mucservice occupant_id $::H $R1 tg:9]}] \
        [llength [xsearch $m occupant-id -gather @id]]
} -result {r1@muc.example.test/Ann e1 41 1 1}

test mucservice-an-occupant-gone-with-307-is-kicked {notify occupant_changed with no info and -codes 307 sends every session the occupant's unavailable with 307, the actor and the reason; for a member with sessions those sessions are out of the room (110 on theirs)} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 romeo@example.test "" -codes 307 -actor Boss -reason spam
    set out [gather]
    set mine [lindex [to $out $ROMEO] 0]
    list [brief $out] [xsearch [item $mine] actor -get @nick] [xsearch [item $mine] reason -get body] \
        [lmap o [tacky::xmpp::mucservice occupants $::H $R1] { dict get $o nick }]
} -result {{{presence unavailable r1@muc.example.test/Romeo juliet@example.test/b 307} {presence unavailable r1@muc.example.test/Romeo romeo@example.test/a {110 307}}} Boss spam Juliet}

test mucservice-a-remote-rename-is-a-nick-change {notify nick_changed renames an occupant: 303 under the old nick, then the presence under the new} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:9 {nick Ann jid 9@remote.example}
    enter $ROMEO Romeo
    tacky::xmpp::mucservice notify $::H nick_changed $R1 tg:9 Anna
    brief [gather]
} -result {{presence unavailable r1@muc.example.test/Ann romeo@example.test/a 303} {presence {} r1@muc.example.test/Anna romeo@example.test/a}}

# -- ordering with a slow backend ----------------------------------------------------------------

test mucservice-a-slow-backend-keeps-the-joins-order {with the backend answering its history late, a message sent during the join reaches the joiner only after the subject that ends the join} {*}$common -body {
    up
    enter $JULIET Juliet
    tacky::xmpp::mucservice::mem delay $::M history 200
    xml "<presence from='$ROMEO' to='$R1/Romeo' id='j1'><x xmlns='http://jabber.org/protocol/muc'/></presence>"
    settle 50
    xml "<message type='groupchat' from='$JULIET' to='$R1' id='late'><body>during</body></message>"
    set out [to [gather 500] $ROMEO]
    brief $out
} -result {{presence {} r1@muc.example.test/Juliet romeo@example.test/a} {presence {} r1@muc.example.test/Romeo romeo@example.test/a 110} {message groupchat r1@muc.example.test romeo@example.test/a subject} {message groupchat r1@muc.example.test/Juliet romeo@example.test/a body}}

test mucservice-a-backend-that-never-answers-times-out-as-wait {a backend call unanswered within -backend-timeout answers the join remote-server-timeout of type wait, and the room takes the next join} {*}$common -body {
    up -backend-timeout 150
    tacky::xmpp::mucservice::mem delay $::M admit 10000
    set e [lindex [enter $ROMEO Romeo] 0]
    tacky::xmpp::mucservice::mem delay $::M admit 0
    set ok [lindex [enter $JULIET Juliet] end-1]
    list [condition $e] [codes $ok]
} -result {{wait remote-server-timeout} 110}

# -- user scope ------------------------------------------------------------------------------------

test mucservice-user-scope-keeps-each-viewers-room-apart {with -scope user two users in one room JID are each alone with what the backend shows them: neither sees the other's presence or message, and notifies need a viewer} {*}$common -body {
    up -scope user
    enter $JULIET Juliet
    set r [enter $ROMEO Romeo]
    set m [say $ROMEO hi]
    set c [catch {tacky::xmpp::mucservice notify $::H config_changed $R1} err]
    tacky::xmpp::mucservice notify $::H config_changed $R1 -viewer romeo@example.test
    set n [gather]
    list [llength [to $r $JULIET]] [brief $m] $c [brief $n]
} -result {0 {{message groupchat r1@muc.example.test/Romeo romeo@example.test/a body}} 1 {{message groupchat r1@muc.example.test romeo@example.test/a 104}}}

# -- what is not to a room -----------------------------------------------------------------------

test mucservice-stanzas-not-to-a-room-reach-the-handlers-there-were {the message, presence and iq handlers the host had before serve still get what is not to a room (-match says what is), and unserve puts them back} {*}$common -body {
    set ::seen {}
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    set ::H [tacky::xmpp::component new -domain $::D -secret $::SECRET -host 127.0.0.1 \
        -port [peer port] -command onEvent -backoff {50}]
    tacky::xmpp::component handle $::H message [list apply {{h n} { lappend ::seen [list message [dict get $n attrs to]] }}]
    tacky::xmpp::component handle $::H iq get vcard-temp [list apply {{h r} {
        lappend ::seen [list vcard [dict get $r attrs to]]
        tacky::xmpp::component reply $h $r
    }}]
    set ::M [tacky::xmpp::mucservice::mem new]
    tacky::xmpp::mucservice::mem room $::M $R1
    tacky::xmpp::mucservice serve $::H [tacky::xmpp::mucservice::mem backend $::M] \
        -match [list apply {{j} { string match r* $j }}]
    tacky::xmpp::component connect $::H
    peer wait ready 2000
    settle 50
    peer forget
    xml "<message from='$ROMEO' to='user1@$::D'><body>x</body></message>"
    iq get $ROMEO user1@$::D "<vCard xmlns='vcard-temp'/>"
    set room [enter $ROMEO Romeo]
    tacky::xmpp::mucservice unserve $::H
    xml "<message type='groupchat' from='$ROMEO' to='$R1'><body>x</body></message>"
    settle 100
    list $::seen [codes [lindex $room end-1]]
} -result {{{message user1@muc.example.test} {vcard user1@muc.example.test} {message r1@muc.example.test}} 110}

test mucservice-serve-checks-its-arguments {serve refuses an unknown option, a bad scope, a negative bound and a second serve on one handle} {*}$common -body {
    up
    tacky::xmpp::mucservice unserve $::H
    set out {}
    foreach a {{-nosuch 1} {-scope global} {-max-occupants -1}} {
        lappend out [catch {tacky::xmpp::mucservice serve $::H b {*}$a}]
    }
    tacky::xmpp::mucservice serve $::H b
    lappend out [catch {tacky::xmpp::mucservice serve $::H b} e] [string match "* already serves rooms" $e]
} -result {1 1 1 1 1}

# ---- emoji nicks (VS16, ZWJ) ------------------------------------------------

# The service's NickOk runs the same PRECIS test (jid why) on a joining
# client's nick: "Anna \u2764\uFE0F" (VS16, what phone keyboards add) and a ZWJ
# emoji, which resourceprep servers and 1.2 clients take, are refused here.
foreach {ncase nnick} [list heart-vs16 "Anna \u2764\uFE0F" zwj-technologist "Dev \U0001F469\u200D\U0001F4BB" \
        control-plain-emoji "Anna \U0001F600"] {
    test mucservice-takes-an-emoji-nick-$ncase "($ncase) a join under an emoji nick with VS16 or ZWJ gets its self-presence (110), not an error" \
        {*}$common -body [string map [list @NICK@ [list $nnick]] {
            up
            set out [enter $ROMEO @NICK@]
            set e [lindex $out 0]
            list [attr $e type] [expr {[attr $e type] eq "error" ? [condition $e] : ""}]
        }] -result {{} {}}
}

# The same check drops an occupant the backend shows (a gateway's member
# whose name has VS16): never in the room's occupants nor presences.
test mucservice-shows-a-backend-occupant-with-an-emoji-nick \
    {an occupant the backend shows as "Anna \u2764\uFE0F" is presented to a joining client like "Bob" is} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:7 {nick Bob jid 7@remote.example affiliation member}
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:8 [list nick "Anna \u2764\uFE0F" jid 8@remote.example affiliation member]
    set out [to [enter $ROMEO Romeo] $ROMEO]
    lsort [lmap o [tacky::xmpp::mucservice occupants $::H $R1] { dict get $o nick }]
} -result [lsort [list Bob Romeo "Anna \u2764\uFE0F"]]

cleanupTests

# Only resourceprep's mapping to nothing is let through: a nick with an
# unassigned code point, or of selectors alone, is still refused.
foreach {ncase nnick} [list unassigned "Anna ͸" selectors-alone "️‍"] {
    test mucservice-still-refuses-a-nick-$ncase "($ncase) a join under a nick PRECIS refuses after the mapping is refused jid-malformed" \
        {*}$common -body [string map [list @NICK@ [list $nnick]] {
            up
            set out [enter $ROMEO @NICK@]
            set e [lindex $out 0]
            list [attr $e type] [condition $e]
        }] -result {error {modify jid-malformed}}
}

test mucservice-texts-that-read-as-numbers-stay-as-written {a nick 007, a password 0x10, a subject 1e3, a body " 5 " and ids of digits reach the room, its history and its next guest as they were written; the password 16 opens nothing} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {password 0x10 changesubject 1}
    set wrong [condition [lindex [enter $ROMEO 010 "<password>16</password>"] 0]]
    enter $JULIET 007 "<password>0x10</password>"
    set said [say $JULIET " 5 " 1_000]
    xml "<message type='groupchat' from='$JULIET' to='$R1' id='010'><subject>1e3</subject></message>"
    set subject [gather]
    set in [enter $ROMEO 010 "<password>0x10</password>" "" 00]
    list $wrong [attr [lindex $said 0] from] [attr [lindex $said 0] id] [xsearch [lindex $said 0] body -get body] \
        [attr [lindex $subject 0] id] [xsearch [lindex $subject 0] subject -get body] \
        [lmap n [lrange [to $in $ROMEO] 0 2] { list [attr $n from] [attr $n id] [xsearch $n body -get body] }] \
        [xsearch [lindex $in end] subject -get body]
} -result {{auth not-authorized} r1@muc.example.test/007 1_000 { 5 } 010 1e3 {{r1@muc.example.test/007 {} {}} {r1@muc.example.test/010 00 {}} {r1@muc.example.test/007 1_000 { 5 }}} 1e3}
