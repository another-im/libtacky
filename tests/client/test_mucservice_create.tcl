# tacky::xmpp::mucservice (tacky/xmpp/services/mucservice/): a room made by presence
# (XEP-0045 10.1; README.md, "Rooms made by presence"), over the memory
# backend with `creating 1`: the 201, the locked room to its creator and to
# everybody else, the submits that unlock and cancel it, its end; then the
# raw stanzas of four clients making a private group (Conversations, Dino,
# Gajim, Monal), and that a backend which makes no rooms is asked and
# answered as before, its owner's form beside the queue.
source [file join [file dirname [info script]] mucservice_rig.tcl]

set NEW group@muc.example.test
set ALICE alice@example.test/phone
set LAPTOP alice@example.test/laptop
set BOB bob@example.test/b
set OWNER owner@example.test/o
set MUCNS http://jabber.org/protocol/muc
set FORM "<query xmlns='$MUCNS#owner'/>"
set DI "<query xmlns='http://jabber.org/protocol/disco#info'/>"
set DT "<query xmlns='http://jabber.org/protocol/disco#items'/>"

proc mem {method args} { tacky::xmpp::mucservice::mem $method $::M {*}$args }

# The service of a backend that makes rooms by presence.
proc making {{info {}}} {
    up -context 1
    mem creating 1 $info
}

proc submit {type args} {
    set fields ""
    foreach {var v} $args { append fields "<field var='muc#roomconfig_$var'><value>$v</value></field>" }
    if {$fields ne ""} { set fields "<field var='FORM_TYPE'><value>$::MUCNS#roomconfig</value></field>$fields" }
    return "<query xmlns='$::MUCNS#owner'><x xmlns='jabber:x:data' type='$type'>$fields</x></query>"
}

proc joinXml {full nick {room ""}} {
    if {$room eq ""} { set room $::NEW }
    return "<presence from='$full' to='$room/$nick' id='j1'><x xmlns='$::MUCNS'/></presence>"
}
proc iqXml {type full payload {id q1} {room ""}} {
    if {$room eq ""} { set room $::NEW }
    return "<iq type='$type' id='$id' from='$full' to='$room'>$payload</iq>"
}

# What stanza N is, short: {self CODES}, presence, unavailable, destroy,
# subject, message, {status CODES}, form, result or {error CONDITION}.
proc what1 {n} {
    if {[attr $n type] eq "error"} { return [list error [lindex [condition $n] 1]] }
    set x [lindex [xsearch $n x -ns $::MUCNS#user] 0]
    switch -- [dict get $n tag] {
        iq {
            if {[llength [xsearch $n query x -ns jabber:x:data]]} { return form }
            return [attr $n type]
        }
        presence {
            if {$x ne "" && [llength [xsearch $x destroy]]} { return destroy }
            if {[attr $n type] ne ""} { return [attr $n type] }
            if {110 in [codes $n]} { return [list self [codes $n]] }
            return presence
        }
    }
    if {[llength [xsearch $n subject]]} { return subject }
    if {[llength [codes $n]]} { return [list status [codes $n]] }
    return message
}
proc what {nodes} { lmap n $nodes { what1 $n } }

# The variables a form in NODES offers.
proc offered {nodes} {
    foreach n $nodes {
        set v [xsearch $n query x -ns jabber:x:data field -gather @var]
        if {[llength $v]} { return $v }
    }
}

proc roomFlags {full} {
    set r [lindex [iq get $full $::NEW $::DI] 0]
    if {[attr $r type] eq "error"} { return [condition $r] }
    lmap f [xsearch $r query feature -gather @var] {
        expr {$f in {muc_membersonly muc_nonanonymous muc_open muc_semianonymous muc_public muc_hidden} ? $f : [continue]}
    }
}

# -- the locked room -----------------------------------------------------------------------

test mucservice-create-the-join-that-makes-a-room-is-201 {a join of an address nobody uses makes a room where the backend does that: its creator is the owner under its nick, 201 beside 110, then the subject; the creator's second session and a join again of the first get no 201} {*}$common -body {
    making
    set a [enter $ALICE Alice "" $NEW]
    set i [item [lindex $a 0]]
    list [what $a] [attr $i affiliation] [attr $i role] [attr [lindex $a 0] from] [attr [lindex $a 0] id] \
        [what [to [enter $LAPTOP Alice "" $NEW] $LAPTOP]] [what [to [enter $ALICE Alice "" $NEW] $ALICE]] [mem errors]
} -result {{{self {110 201}} subject} owner moderator group@muc.example.test/Alice j1 {{self 110} subject} {{self 110} subject} {}}

test mucservice-create-201-stands-beside-100 {a room the backend makes non-anonymous: 110, 201 and 100 in one presence, and no 172 after the submit, for nothing changed} {*}$common -body {
    making {anonymity non}
    list [what [enter $ALICE Alice "" $NEW]] [what [iq set $ALICE $NEW [submit submit]]]
} -result {{{self {110 201 100}} subject} {result {status 104}}}

test mucservice-create-a-locked-room-is-nobody-elses {to everybody but its creator a locked room answers as an address nobody uses, stanza for stanza: disco, the join, a groupchat, an invitation, a moderation, muc#admin, muc#owner, the vCard and the archive; of the backend only `room` hears of it} {*}$common -body {
    making
    mem creating 0
    set ask {{room} {
        set out {}
        foreach p [list $::DI $::DT "<query xmlns='$::MUCNS#admin'><item affiliation='member'/></query>" \
                $::FORM "<vCard xmlns='vcard-temp'/>"] {
            lappend out [iq get $::BOB $room $p]
        }
        foreach p [list "<query xmlns='$::MUCNS#admin'><item affiliation='outcast' jid='alice@example.test'/></query>" \
                [submit submit roomname Mine] [submit submit] [submit cancel] "<vCard xmlns='vcard-temp'/>" \
                "<moderate xmlns='urn:xmpp:message-moderate:1' id='1'><retract xmlns='urn:xmpp:message-retract:1'/></moderate>" \
                "<query xmlns='urn:xmpp:mam:2'/>"] {
            lappend out [iq set $::BOB $room $p]
        }
        lappend out [enter $::BOB Bob "" $room] [say $::BOB hello m1 "" $room]
        xml "<message from='$::BOB' to='$room'><x xmlns='$::MUCNS#user'><invite to='eve@example.test'/></x></message>"
        lappend out [gather]
        string map [list $room ROOM] $out
    }}
    set free [apply $ask nobody@muc.example.test]
    mem creating 1
    enter $ALICE Alice "" $NEW
    mem creating 0
    set before [llength [mem calls]]
    set there [apply $ask $NEW]
    set heard [lsort -unique [lmap c [lrange [mem calls] $before end] { lindex $c 0 }]]
    set diff {}
    foreach a $free b $there { if {$a ne $b} { lappend diff [what $a] [what $b] } }
    list [llength $there] [lsort -unique [concat {*}[lmap n $there { what $n }]]] $diff $heard [mem errors] \
        [llength [tacky::xmpp::mucservice sessions $::H $NEW]]
} -result {15 {{error item-not-found}} {} room {} 1}

test mucservice-create-the-creator-is-to-finish-first {in a locked room its creator's groupchat, chat state, private message, invitation, moderation, muc#admin change and vCard are not-acceptable with the reason, from a second device outside the room too; the backend's post, invite, moderate and set_affiliation hear nothing and the archive is empty; it sees its disco, its lists and an empty archive} {*}$common -body {
    making
    enter $ALICE Alice "" $NEW
    set out {}
    lappend out [set first [say $ALICE hello m1 "" $NEW]] [say $LAPTOP hello m1 "" $NEW]
    xml "<message type='groupchat' from='$ALICE' to='$NEW'><composing xmlns='http://jabber.org/protocol/chatstates'/></message>"
    lappend out [gather]
    xml "<message type='chat' from='$ALICE' to='$NEW/Alice'><body>me</body></message>"
    lappend out [gather]
    xml "<message from='$ALICE' to='$NEW'><x xmlns='$MUCNS#user'><invite to='bob@example.test'/></x></message>"
    lappend out [gather]
    foreach p [list "<query xmlns='$MUCNS#admin'><item affiliation='member' jid='bob@example.test'/></query>" \
            "<vCard xmlns='vcard-temp'/>" "<moderate xmlns='urn:xmpp:message-moderate:1' id='1'/>"] {
        lappend out [iq set $ALICE $NEW $p]
    }
    set calls [lmap c [mem calls] { expr {[lindex $c 0] in {post invite moderate set_affiliation set_avatar} ? $c : [continue]} }]
    list [lsort -unique [lmap n $out { what $n }]] [llength $out] [xsearch [lindex $first 0] error text -get body] \
        [attr [lindex $first 0] id] $calls [mem archive $NEW] [roomFlags $ALICE] \
        [xsearch [lindex [iq get $ALICE $NEW "<query xmlns='$MUCNS#admin'><item affiliation='owner'/></query>"] 0] query item -gather @jid] \
        [llength [iq set $ALICE $NEW "<query xmlns='urn:xmpp:mam:2'/>"]]
} -result {{{{error not-acceptable}}} 8 {Finish making the room first.} m1 {} {} {muc_hidden muc_open muc_semianonymous} alice@example.test 1}

test mucservice-create-a-locked-room-is-not-listed {the service's disco#items name a room made by presence only once it is unlocked and public} {*}$common -body {
    making {public 1}
    enter $ALICE Alice "" $NEW
    set r [list [xsearch [lindex [iq get $BOB $::D $DT] 0] query item -gather @jid]]
    iq set $ALICE $NEW [submit submit]
    lappend r [xsearch [lindex [iq get $BOB $::D $DT] 0] query item -gather @jid]
} -result {r1@muc.example.test {group@muc.example.test r1@muc.example.test}}

# -- the submits ---------------------------------------------------------------------------

test mucservice-create-an-empty-submit-is-an-instant-room {the empty submit reaches configure with no values, is answered, then 104 to the creator's session; others may join, a message goes through; a second empty submit asks the backend nothing and tells nobody} {*}$common -body {
    making
    enter $ALICE Alice "" $NEW
    set a [iq set $ALICE $NEW [submit submit]]
    set b [iq set $ALICE $NEW [submit submit]]
    list [what $a] [what $b] [mem calls configure] [what [to [enter $BOB Bob "" $NEW] $BOB]] \
        [what [say $BOB hi m2 "" $NEW]] [llength [mem archive $NEW]] [mem errors]
} -result {{result {status 104}} result {{configure group@muc.example.test alice@example.test {}}} {presence {self 110} subject} {message message} 1 {}}

test mucservice-create-a-submit-with-fields-is-104-and-172 {a submit with fields reaches configure with them; the creator's two sessions get 104, and 172 for a room that became non-anonymous; the room is members-only then, its creator in it, a stranger's join registration-required} {*}$common -body {
    making
    enter $ALICE Alice "" $NEW
    enter $LAPTOP Alice "" $NEW
    set a [iq set $ALICE $NEW [submit submit roomname Friends membersonly 1 whois anyone]]
    list [what [to $a $ALICE]] [what [to $a $LAPTOP]] [dict get [lindex [mem calls configure] 0 3] muc#roomconfig_roomname] \
        [roomFlags $ALICE] [what [enter $BOB Bob "" $NEW]] [llength [tacky::xmpp::mucservice sessions $::H $NEW]]
} -result {{result {status {104 172}}} {{status {104 172}}} Friends {muc_hidden muc_membersonly muc_nonanonymous} {{error registration-required}} 2}

test mucservice-create-a-refused-submit-leaves-it-locked {a submit the backend refuses is answered with its refusal and no 104: the room is still its creator's alone, and the next submit unlocks it} {*}$common -body {
    making
    enter $ALICE Alice "" $NEW
    set a [iq set $ALICE $NEW [submit submit membersonly perhaps]]
    list [what $a] [what [enter $BOB Bob "" $NEW]] [what [say $ALICE x m1 "" $NEW]] [what [iq set $ALICE $NEW [submit submit]]]
} -result {{{error not-acceptable}} {{error item-not-found}} {{error not-acceptable}} {result {status 104}}}

test mucservice-create-unlocked-though-the-info-is-not-given-again {a backend that took the submit and refuses the room's info after it: the service does not hold the room for locked} -body {
    making
    enter $ALICE Alice "" $NEW
    rename ::tacky::xmpp::mucservice::mem::M_room ::tacky::xmpp::mucservice::mem::KeptRoom
    proc ::tacky::xmpp::mucservice::mem::M_room {m room viewer {ctx {}}} {
        if {[dict get $ctx purpose] eq "refresh"} { Fail remote-server-timeout }
        ::tacky::xmpp::mucservice::mem::KeptRoom $m $room $viewer $ctx
    }
    list [what [iq set $ALICE $NEW [submit submit]]] [what [say $ALICE x m1 "" $NEW]]
} -cleanup {
    rename ::tacky::xmpp::mucservice::mem::M_room ""
    rename ::tacky::xmpp::mucservice::mem::KeptRoom ::tacky::xmpp::mucservice::mem::M_room
    cleanup
} -result {{result {status 104}} message}

test mucservice-create-the-backend-may-unlock-it-without-a-form {a room the backend unlocked by itself, with no notify: the next message of its creator goes through, and another's join} {*}$common -body {
    making
    enter $ALICE Alice "" $NEW
    set a [say $ALICE x m1 "" $NEW]
    mem room $NEW {locked 0}
    list [what $a] [what [say $ALICE x m2 "" $NEW]] [what [to [enter $BOB Bob "" $NEW] $BOB]] [mem errors]
} -result {{{error not-acceptable}} message {presence {self 110} message subject} {}}

test mucservice-create-a-cancelled-submit-destroys {a cancelled form of a locked room reaches destroy, is answered, and the creator's session gets <destroy/>; the address is free: the next join makes a room again. In a room not locked a cancelled form asks the backend nothing} {*}$common -body {
    making
    enter $ALICE Alice "" $NEW
    set a [iq set $ALICE $NEW [submit cancel]]
    set b [enter $BOB Bob "" $NEW]
    iq set $BOB $NEW [submit submit]
    list [what $a] [mem calls destroy] [what $b] [what [iq set $BOB $NEW [submit cancel]]] [llength [mem calls destroy]]
} -result {{result destroy} {{destroy group@muc.example.test alice@example.test {} {}}} {{self {110 201}} subject} result 1}

# -- its end -------------------------------------------------------------------------------

test mucservice-create-a-locked-room-ends-with-its-last-session {the creator's first of two sessions leaving keeps the locked room, the last one (gone without a word: a bounced stanza) ends it, and the next join is a new room; an unlocked one stays when everybody left} {*}$common -body {
    making
    enter $ALICE Alice "" $NEW
    enter $LAPTOP Alice "" $NEW
    xml "<presence type='unavailable' from='$ALICE' to='$NEW/Alice'/>"
    gather
    set r [list [roomFlags $LAPTOP]]
    xml "<message type='error' from='$LAPTOP' to='$NEW'><error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></message>"
    gather
    lappend r [roomFlags $LAPTOP] [what [enter $BOB Bob "" $NEW]]
    iq set $BOB $NEW [submit submit]
    xml "<presence type='unavailable' from='$BOB' to='$NEW/Bob'/>"
    gather
    lappend r [roomFlags $BOB] [mem errors]
} -result {{muc_hidden muc_open muc_semianonymous} {cancel item-not-found} {{self {110 201}} subject} {muc_hidden muc_open muc_semianonymous} {}}

test mucservice-create-the-backend-ends-it-by-notify {notify destroyed (the backend's time limit) sends the creator <destroy/> with the reason} {*}$common -body {
    making
    enter $ALICE Alice "" $NEW
    tacky::xmpp::mucservice notify $::H destroyed $NEW -reason "Too late"
    set a [gather]
    list [what $a] [xsearch [lindex $a 0] x destroy reason -get body] [tacky::xmpp::mucservice occupants $::H $NEW]
} -result {destroy {Too late} {}}

# -- the four clients, as they send it -----------------------------------------------------

set GROUP {persistentroom 1 membersonly 1 publicroom 0 whois anyone changesubject 0 allowinvites 0}

test mucservice-create-as-conversations {disco#info (item-not-found), the join and at once the owner's form, before the 201 was read: the form comes after the 201 and the subject, whichever answer the backend takes its time for; then the submit, a member, a mediated invitation, the invited's join and message} -body {
    set out {}
    foreach slow {admit room occupants ""} {
        if {$::H ne ""} cleanup
        making
        lappend out [roomFlags $ALICE]
        if {$slow ne ""} { mem delay $slow 150 }
        xml [joinXml $ALICE Alice][iqXml get $ALICE $FORM f1]
        set a [gather 700]
        lappend out [what $a] [expr {[llength [offered $a]] > 10}]
    }
    lappend out [what [iq set $ALICE $NEW [submit submit {*}$GROUP]]]
    lappend out [what [iq set $ALICE $NEW "<query xmlns='$MUCNS#admin'><item affiliation='member' jid='bob@example.test'/></query>"]]
    xml "<message from='$ALICE' to='$NEW'><x xmlns='$MUCNS#user'><invite to='bob@example.test'/></x></message>"
    lappend out [attr [lindex [gather] 0] to] [what [to [enter $BOB Bob "" $NEW] $BOB]] [what [say $BOB hi m2 "" $NEW]] [mem errors]
} -cleanup cleanup -result [concat [lrepeat 4 {cancel item-not-found} {{self {110 201}} subject form} 1] {{result {status {104 172}}} result bob@example.test {presence {self {110 100}} subject} {message message} {}}]

test mucservice-create-as-dino {the join, the owner's form, the submit, the join again: a full burst with 110 and 100 and no second 201} {*}$common -body {
    making
    set out [list [what [enter $ALICE Alice "" $NEW]] [what [iq get $ALICE $NEW $FORM]]]
    lappend out [what [iq set $ALICE $NEW [submit submit {*}$GROUP]]] [what [enter $ALICE Alice "" $NEW]]
} -result {{{self {110 201}} subject} form {result {status {104 172}}} {{self {110 100}} subject}}

test mucservice-create-as-gajim {disco#info is item-not-found, the join, on 201 the form, the submit, disco#info: members-only and non-anonymous} {*}$common -body {
    making
    set out [list [roomFlags $ALICE] [what [enter $ALICE Alice "" $NEW]] [what [iq get $ALICE $NEW $FORM]]]
    lappend out [what [iq set $ALICE $NEW [submit submit membersonly 1 whois anyone publicroom 0 changesubject 1 allowpm anyone]]] [roomFlags $ALICE]
} -result {{cancel item-not-found} {{self {110 201}} subject} form {result {status {104 172}}} {muc_hidden muc_membersonly muc_nonanonymous}}

test mucservice-create-as-monal {the join, 201 in the presence that has 110; the form has the three fields without which it gives the group up; the submit, the join again} {*}$common -body {
    making
    set out [list [what [enter $ALICE Alice "" $NEW]]]
    set vars [offered [iq get $ALICE $NEW $FORM]]
    lappend out [lmap v {persistentroom membersonly whois} { expr {"muc#roomconfig_$v" in $vars} }]
    lappend out [what [iq set $ALICE $NEW [submit submit {*}$GROUP]]] [what [enter $ALICE Alice "" $NEW]]
} -result {{{self {110 201}} subject} {1 1 1} {result {status {104 172}}} {{self {110 100}} subject}}

# -- a backend that makes no rooms -----------------------------------------------------------

test mucservice-create-no-form-of-another-backend-waits {a backend that makes no rooms, its owner's join slow and another behind it: the owner's form, asked after the join, is answered beside the queue before any presence, as ever, and the backend is asked for the room once a request} -body {
    set out {}
    foreach args {{} {-context 1} {-context 1 -judge backend}} {
        if {$::H ne ""} cleanup
        up {*}$args
        mem delay admit 400
        set t [clock milliseconds]
        xml [joinXml $OWNER Boss $::ROOM][joinXml owner@example.test/2 Boss $::ROOM][iqXml get $OWNER $FORM f1 $::ROOM]
        set a [list [got]]
        set quick [expr {[clock milliseconds] - $t < 350}]
        lappend a {*}[gather 900]
        lappend out [what [to $a $OWNER]] $quick [llength [mem calls room]]
    }
    set out
} -cleanup cleanup -result [lrepeat 3 {form {self 110} subject} 1 3]

test mucservice-create-an-unknown-room-of-another-backend {a backend that makes no rooms: the join of an unknown address and the owner's form for it are item-not-found; an empty and a cancelled submit in a room are answered and nothing more} {*}$common -body {
    up -context 1
    set out [list [what [enter $ALICE Alice "" $NEW]] [what [iq get $ALICE $NEW $FORM]]]
    enter $OWNER Boss
    lappend out [what [iq set $OWNER $::ROOM [submit submit]]] [what [iq set $OWNER $::ROOM [submit cancel]]] [mem calls configure] [mem calls destroy]
} -result {{{error item-not-found}} {{error item-not-found}} result result {} {}}

cleanupTests
