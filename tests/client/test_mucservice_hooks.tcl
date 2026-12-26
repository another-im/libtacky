# tacky::xmpp::mucservice (tacky/xmpp/services/mucservice/): what a backend adds to
# the service and gets from it -- extra disco identities of a room, the
# requests the service does not own (a disco node, jabber:iq:register, any
# other namespace) left to the handlers there were before serve, the
# `reflected` notification after each groupchat with the final stanza, the
# sessions that got it and the mentions read from it (XEP-0513 0.1.1 and
# 0.1.0, XEP-0372), gone and redirect carrying the new address in the
# condition element, and occupants a backend shows without a session.
source [file join [file dirname [info script]] mucservice_rig.tcl]

set R1 $::ROOM
set ROMEO romeo@example.test/a
set JULIET juliet@example.test/b
set DI "<query xmlns='http://jabber.org/protocol/disco#info'/>"

proc q {node} { lindex [dict get $node children] 0 }

# up, with handlers of the host's registered before serve: disco#info,
# disco#items and jabber:iq:register, each answering with a marker.
proc upWithHost {args} {
    set ::events {}
    set ::hostSaw {}
    fakepeer create ::peer -domain $::D -component-secret $::SECRET
    set ::H [tacky::xmpp::component new -domain $::D -secret $::SECRET -host 127.0.0.1 \
        -port [peer port] -command onEvent -backoff {50}]
    foreach {type ns tag} {get http://jabber.org/protocol/disco#info info
            get http://jabber.org/protocol/disco#items items get jabber:iq:register register
            set jabber:iq:register register get urn:test:other other} {
        tacky::xmpp::component handle $::H iq $type $ns [list apply {{tag h r} {
            lappend ::hostSaw [list $tag [dict get $r attrs to]]
            tacky::xmpp::component reply $h $r [j query -ns urn:test:host -mark $tag]
        }} $tag]
    }
    set ::M [tacky::xmpp::mucservice::mem new]
    tacky::xmpp::mucservice::mem room $::M $::ROOM {name "Room One"}
    tacky::xmpp::mucservice serve $::H [tacky::xmpp::mucservice::mem backend $::M] {*}$args
    tacky::xmpp::component connect $::H
    peer wait ready 2000
    settle 50
    peer forget
}

test mucservice-hooks-a-room-carries-the-backends-extra-identities {ROOMINFO identities are listed beside the room's conference/text identity} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {identities {{category pubsub type service} {category x type y name Z}}}
    set r [lindex [iq get $ROMEO $R1 $DI] 0]
    xsearch [q $r] identity -gather {@category @type @name}
} -result {{conference text {Room One}} {pubsub service {}} {x y Z}}

test mucservice-hooks-what-the-service-does-not-own-reaches-the-hosts-handlers {a room's disco#info and disco#items with a node the service does not own, jabber:iq:register and any other namespace to the room reach the handlers registered before serve; the room's own disco#info stays the service's} {*}$common -body {
    upWithHost
    set a [lindex [iq get $ROMEO $R1 "<query xmlns='http://jabber.org/protocol/disco#info' node='urn:xmpp:spaces:0'/>"] 0]
    set b [lindex [iq get $ROMEO $R1 "<query xmlns='http://jabber.org/protocol/disco#items' node='urn:xmpp:spaces:0'/>"] 0]
    set c [lindex [iq get $ROMEO $R1 "<query xmlns='jabber:iq:register'/>"] 0]
    set d [lindex [iq set $ROMEO $R1 "<query xmlns='jabber:iq:register'><username>x</username></query>"] 0]
    set e [lindex [iq get $ROMEO $R1 "<query xmlns='urn:test:other'/>"] 0]
    set own [lindex [iq get $ROMEO $R1 $DI] 0]
    list [lmap n [list $a $b $c $d $e] { xsearch [q $n] -get @mark }] [lsort -unique [lmap s $::hostSaw { lindex $s 1 }]] \
        [xsearch [q $own] identity -get @category]
} -result {{info items register register other} r1@muc.example.test conference}

test mucservice-hooks-reflected-tells-the-backend-the-final-stanza-and-who-got-it {after a groupchat is reflected the backend's reflected gets the stanza as it went out (room's stanza-id, occupant id, nick, no `to`) and the full JIDs that got it live} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    say $ROMEO hello c1
    settle 50
    lassign [lindex [tacky::xmpp::mucservice::mem calls $::M reflected] 0] - room stanza live mentions
    list $room [attr $stanza from] [attr $stanza to] [sid $stanza] [expr {[oid $stanza] ne ""}] \
        [xsearch $stanza nick -get body] [lsort $live] $mentions
} -result {r1@muc.example.test r1@muc.example.test/Romeo {} 1 1 Romeo {juliet@example.test/b romeo@example.test/a} {}}

test mucservice-hooks-reflected-names-the-mentions-the-service-read {the mentions of a reflected message: an XEP-0513 0.1.1 occupant mention resolved to the member, #channel as everyone, a 0.1.0 role group with noping, and an XEP-0372 reference to room/nick that names the same member merged into one} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    set joid [tacky::xmpp::mucservice occupant_id $::H $R1 juliet@example.test]
    set extra "<markup xmlns='urn:xmpp:markup:0'><span start='0' end='6'><mention xmlns='urn:xmpp:mentions:0' type='urn:xmpp:mentions:0#occupant' target='$joid'/></span><span start='7' end='11'><mention xmlns='urn:xmpp:mentions:0' type='urn:xmpp:mentions:0#channel'/></span></markup><mention xmlns='urn:xmpp:mentions:0' mentions='urn:xmpp:mentions:0#moderators'><noping/></mention><reference xmlns='urn:xmpp:reference:0' type='mention' uri='xmpp:$R1/Juliet' begin='0' end='6'/>"
    say $ROMEO "Juliet all" c2 $extra
    settle 50
    set ms [lindex [lindex [tacky::xmpp::mucservice::mem calls $::M reflected] 0] end]
    lmap m $ms { list [dict get $m kind] [dict getdef $m mid ""] [expr {[dict getdef $m occupant_id ""] eq $joid}] \
        [dict getdef $m role ""] [dict getdef $m noping 0] }
} -result {{user juliet@example.test 1 {} 0} {everyone {} 0 {} 0} {role {} 0 moderator 1}}

test mucservice-hooks-gone-and-redirect-carry-the-address-in-the-condition {a room the backend says is gone (text the new address) answers a join with <gone>URI</gone> and no <text/>, and disco#info the same; a redirect with a URI and a separate text carries both} {*}$common -body {
    up
    set uri "xmpp:new@$::D?join"
    tacky::xmpp::mucservice::mem refuse $::M room gone $uri
    set p [lindex [enter $ROMEO Romeo] 0]
    set i [lindex [iq get $ROMEO $R1 $DI] 0]
    tacky::xmpp::mucservice::mem refuse $::M room redirect "It moved." $uri
    set r [lindex [enter $ROMEO Romeo] 0]
    set ns urn:ietf:params:xml:ns:xmpp-stanzas
    list [xsearch $p error gone -ns $ns -get body] [llength [xsearch $p error text]] \
        [xsearch $i error gone -ns $ns -get body] [llength [xsearch $i error text]] [xsearch $i error -get @type] \
        [xsearch $r error redirect -ns $ns -get body] [xsearch $r error text -get body]
} -result [list "xmpp:new@muc.example.test?join" 0 "xmpp:new@muc.example.test?join" 0 cancel "xmpp:new@muc.example.test?join" "It moved."]

test mucservice-hooks-a-member-without-a-session-can-be-shown-and-taken-away {notify occupant_changed for a member with no session (active in another channel) shows its presence to every session with its occupant id and no 110; with no info it leaves with an unavailable} {*}$common -body {
    up
    enter $ROMEO Romeo
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 juliet@example.test {nick Juliet affiliation member}
    set a [gather]
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 juliet@example.test ""
    set b [gather]
    list [brief $a] [expr {[oid [lindex $a 0]] eq [tacky::xmpp::mucservice occupant_id $::H $R1 juliet@example.test]}] \
        [xsearch [item [lindex $a 0]] -get @affiliation] [brief $b]
} -result {{{presence {} r1@muc.example.test/Juliet romeo@example.test/a}} 1 member {{presence unavailable r1@muc.example.test/Juliet romeo@example.test/a}}}

test mucservice-hooks-self-elements-go-to-the-members-own-sessions-alone {a member dict's `self` (MUX's <permissions/>) is in the member's presence to its own session, with 110, and not in the presence the other occupant gets; a later occupant_changed with a new `self` replaces it} {*}$common -body {
    up
    enter $ROMEO Romeo
    enter $JULIET Juliet
    peer forget
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 romeo@example.test \
        [dict create nick Romeo affiliation owner self [list [j permissions -ns urn:test:perm -version v1]]]
    set a [gather]
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 romeo@example.test \
        [dict create nick Romeo affiliation owner self [list [j permissions -ns urn:test:perm -version v2]]]
    set b [gather]
    set out {}
    foreach set [list $a $b] {
        foreach p $set {
            lappend out [xsearch $p -get @to] [xsearch $p permissions -ns urn:test:perm -get @version]
        }
    }
    set out
} -result {romeo@example.test/a v1 juliet@example.test/b {} romeo@example.test/a v2 juliet@example.test/b {}}

# The item of the first presence from OCC in NODES: its attributes without the
# jid, and its children, {tag ns attrs} each.
proc itemOf {nodes nick} {
    foreach n $nodes {
        if {[dict get $n tag] ne "presence" || [attr $n from] ne "$::R1/$nick"} continue
        set i [item $n]
        return [list [attr $i affiliation] [attr $i role] [lmap c [dict get $i children] {
            list [dict get $c tag] [dict get $c ns] [dict get $c attrs]
        }]]
    }
}

test mucservice-hooks-the-backends-nodes-are-in-the-occupants-item {a member dict's `item` is inside the muc#user <item/> of the occupant's presence to every session, the joiner's and the others', and of its unavailable; occupant_changed gives other nodes, keeps them without the key and takes them away with {}} {*}$common -body {
    up
    set guest [j guest -ns urn:test:mux]
    tacky::xmpp::mucservice::mem member $::M $R1 romeo@example.test none -nick Romeo -item [list $guest]
    enter $JULIET Juliet
    set got [enter $ROMEO Romeo]
    set out [list [itemOf [to $got $JULIET] Romeo] [itemOf [to $got $ROMEO] Romeo] [itemOf $got Juliet]]
    foreach info [list [list item [list [j vip -ns urn:test:mux -level 2]]] {hats {}} {item {}}] {
        tacky::xmpp::mucservice notify $::H occupant_changed $R1 romeo@example.test $info
        lappend out [lindex [itemOf [to [gather] $JULIET] Romeo] 2]
    }
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 romeo@example.test [list item [list $guest]]
    gather
    xml "<presence type='unavailable' from='$ROMEO' to='$R1/Romeo'/>"
    lappend out [itemOf [to [gather] $JULIET] Romeo]
} -result {{none participant {{guest urn:test:mux {}}}} {none participant {{guest urn:test:mux {}}}} {none participant {}} {{vip urn:test:mux {level 2}}} {{vip urn:test:mux {level 2}}} {} {none none {{guest urn:test:mux {}}}}}

test mucservice-hooks-the-backends-item-nodes-replace-nothing-of-the-services {of a member dict's `item`, a node in no namespace, in XEP-0045's or a stream's, one that is no element or cannot be written, and a value that is no list are left out; the presence goes out with the others, its <actor/> and <reason/> the service's} {*}$common -body {
    up
    enter $JULIET Juliet
    set bad [list [j reason -body forged] [j actor -ns http://jabber.org/protocol/muc#user -nick Mallory] \
        [j item -ns http://jabber.org/protocol/muc -affiliation owner] [j x -ns jabber:client] nonsense {tag "a b" ns urn:test:x} \
        [j ok -ns urn:test:mux]]
    tacky::xmpp::mucservice::mem member $::M $R1 romeo@example.test none -nick Romeo -item $bad
    set got [enter $ROMEO Romeo]
    set out [list [itemOf [to $got $JULIET] Romeo]]
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 romeo@example.test "" -codes 307 -actor Juliet -reason bye
    lappend out [itemOf [to [gather] $JULIET] Romeo]
    tacky::xmpp::mucservice::mem member $::M $R1 romeo@example.test none -nick Romeo -item "\{"
    lappend out [itemOf [to [enter $ROMEO Romeo] $JULIET] Romeo]
} -result {{none participant {{ok urn:test:mux {}}}} {none none {{actor http://jabber.org/protocol/muc#user {nick Juliet}} {reason http://jabber.org/protocol/muc#user {}} {ok urn:test:mux {}}}} {none participant {}}}

test mucservice-hooks-the-item-follows-an-affiliation {affiliation_changed takes the item's nodes from the member asked for: a guest made a member loses its mark} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 romeo@example.test none -nick Romeo -item [list [j guest -ns urn:test:mux]]
    enter $JULIET Juliet
    enter $ROMEO Romeo
    tacky::xmpp::mucservice::mem member $::M $R1 romeo@example.test member -nick Romeo
    tacky::xmpp::mucservice notify $::H affiliation_changed $R1 romeo@example.test member
    itemOf [to [gather] $JULIET] Romeo
} -result {member participant {}}

test mucservice-hooks-an-occupants-avatar-hash-is-in-its-presence {a member dict's avatar_hash is XEP-0153's <photo/> in the occupant's presence to a joiner (empty for "", no vcard-temp:x:update without the key); occupant_changed with a new hash sends the presence again to every session with it, and the unavailable has none} {*}$common -body {
    up
    set sha 0123456789abcdef0123456789abcdef01234567
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:1 [list nick Alice avatar_hash $sha]
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:2 {nick Bob avatar_hash ""}
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:3 {nick Carol}
    set photo {apply {{p} {
        set x [xsearch $p x -ns vcard-temp:x:update]
        if {![llength $x]} { return none }
        list [llength [xsearch [lindex $x 0] photo]] [xsearch [lindex $x 0] photo -get body]
    }}}
    set out {}
    foreach p [enter $ROMEO Romeo] {
        if {[dict get $p tag] eq "presence"} { lappend out [jid resource [attr $p from]] [{*}$photo $p] }
    }
    enter $JULIET Juliet
    peer forget
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 tg:3 {nick Carol avatar_hash fedcba9876543210fedcba9876543210fedcba98}
    foreach p [gather] { lappend out [attr $p to] [{*}$photo $p] }
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 tg:1 ""
    foreach p [gather] { lappend out [attr $p type] [{*}$photo $p] }
    set out
} -result {Alice {1 0123456789abcdef0123456789abcdef01234567} Bob {1 {}} Carol none Romeo none romeo@example.test/a {1 fedcba9876543210fedcba9876543210fedcba98} juliet@example.test/b {1 fedcba9876543210fedcba9876543210fedcba98} unavailable none unavailable none}

# -- round 3 -------------------------------------------------------------------------------

proc bodies {nodes} {
    set out {}
    foreach n $nodes { if {[llength [xsearch $n body]]} { lappend out [xsearch $n body -get body] } }
    return $out
}

# -- the sender's real address (ROOMINFO sender_jids) -----------------------------

set NURSE nurse@example.test/n

# r1 with Romeo, Juliet (sees_jids 1), the nurse (0) and tybalt (says nothing,
# a moderator of a non-anonymous room), INFO merged into the room's.
proc namedRoom {info args} {
    up {*}$args
    tacky::xmpp::mucservice::mem room $::M $::R1 [dict merge {anonymity non} $info]
    tacky::xmpp::mucservice::mem member $::M $::R1 romeo@example.test member -nick Romeo -sees-jids 1
    tacky::xmpp::mucservice::mem member $::M $::R1 juliet@example.test member -nick Juliet -sees-jids 1
    tacky::xmpp::mucservice::mem member $::M $::R1 nurse@example.test member -nick Nurse -sees-jids 0
    tacky::xmpp::mucservice::mem member $::M $::R1 tybalt@example.test admin -nick Tybalt
    foreach {full nick} [list $::ROMEO Romeo $::JULIET Juliet $::NURSE Nurse tybalt@example.test/t Tybalt] { enter $full $nick }
}

# Who of the room's four got a groupchat among NODES, and the real JIDs named
# anywhere in each one's copies.
proc namedTo {nodes} {
    lmap u {romeo juliet nurse tybalt} {
        set copies {}
        foreach n $nodes {
            if {[dict get $n tag] ne "message" || ![string match $u@* [attr $n to]]} continue
            lappend copies [regexp -all -inline {jid='?"?([^'" ]+)} [::tacky::core::xml::write $n]]
        }
        list $u {*}[lmap c $copies { lmap {- j} $c { set j } }]
    }
}

test mucservice-sender-jids-are-off-unless-the-room-asks {without ROOMINFO sender_jids no copy of a groupchat names its sender's real JID, in a non-anonymous room with receivers that see JIDs too} {*}$common -body {
    namedRoom {}
    namedTo [say $ROMEO hello c1]
} -result {{romeo {}} {juliet {}} {nurse {}} {tybalt {}}}

test mucservice-sender-jids-go-to-those-that-see-jids-alone {with sender_jids 1 the copy to a receiver whose member dict says sees_jids 1 has <item jid/> with the bare JID, the last child of muc#user and nothing else in it; the one that says 0 and the one that says nothing (a moderator, the room non-anonymous) get none; the right taken away by occupant_changed counts at once} {*}$common -body {
    namedRoom {sender_jids 1}
    set got [say $ROMEO hello c1]
    set out [list [namedTo $got] [dict get [item [lindex [to $got $JULIET] 0]] attrs]]
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 juliet@example.test {sees_jids 0}
    gather
    lappend out [namedTo [say $ROMEO again c2]]
} -result {{{romeo romeo@example.test} {juliet romeo@example.test} {nurse {}} {tybalt {}}} {jid romeo@example.test} {{romeo romeo@example.test} {juliet {}} {nurse {}} {tybalt {}}}}

test mucservice-sender-jids-cover-every-message-that-has-an-author {a correction, a reaction and a member's message from outside name the author, by the member dict's jid, with the backend's item nodes; the room's own message and a remote member without a JID name nobody} {*}$common -body {
    namedRoom {sender_jids 1}
    say $ROMEO hello c1
    set out {}
    lappend out [lindex [namedTo [say $ROMEO hallo c2 "<replace xmlns='urn:xmpp:message-correct:0' id='c1'/>"]] 1]
    xml "<message type='groupchat' from='$ROMEO' to='$R1' id='c3'><reactions xmlns='urn:xmpp:reactions:0' id='1'><reaction>x</reaction></reactions></message>"
    lappend out [lindex [namedTo [gather]] 1]
    tacky::xmpp::mucservice::mem remote $::M $R1 far@example.test [list nick Far jid far@example.test/desk item [list [j guest -ns urn:test:mux]]]
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:42 {nick Tg}
    foreach mid {far@example.test tg:42 ""} {
        tacky::xmpp::mucservice notify $::H message $R1 $mid [j message -id o1 { j body -body hi }]
        set got [gather]
        set m [lindex [lmap n [to $got $JULIET] { if {[dict get $n tag] ne "message"} continue; set n }] 0]
        lappend out [lindex [namedTo $got] 1] [xsearch $m x -ns http://jabber.org/protocol/muc#user item guest -gather ns]
    }
    set out
} -result {{juliet romeo@example.test} {juliet romeo@example.test} {juliet far@example.test} urn:test:mux {juliet {}} {} {juliet {}} {}}

test mucservice-sender-jids-of-a-member-without-a-session {a member that posts without being in the room is named by the address it posted from, bare} {*}$common -body {
    namedRoom {sender_jids 1}
    tacky::xmpp::mucservice::mem member $::M $R1 paris@example.test member -nick Paris
    lindex [namedTo [say paris@example.test/p hello c1]] 1
} -result {juliet paris@example.test}

test mucservice-sender-jids-are-not-in-what-the-backend-gets {post, -audience and reflected get the stanza with no real JID in it, so an archive or a copy to another room has none either} {*}$common -body {
    set ::audienceSaw {}
    namedRoom {sender_jids 1} -audience [tacky::xmpp::mucservice sync [list apply {{room stanza sessions} {
        lappend ::audienceSaw $stanza
        return $sessions
    }}]]
    set got [namedTo [say $ROMEO hello c1]]
    settle 50
    set seen [list {*}[lmap c [tacky::xmpp::mucservice::mem calls $::M post] { lindex $c 4 }] \
        {*}[lmap c [tacky::xmpp::mucservice::mem calls $::M reflected] { lindex $c 2 }] {*}$::audienceSaw \
        {*}[lmap r [tacky::xmpp::mucservice::mem archive $::M $R1] { dict get $r stanza }]]
    list [lindex $got 1] [llength $seen] \
        [lmap n $seen { list [xsearch $n body -get body] [regexp {romeo@example|muc#user} $n] }]
} -result {{juliet romeo@example.test} 4 {{hello 0} {hello 0} {hello 0} {hello 0}}}

test mucservice-sender-jids-a-senders-own-claim-is-stripped {what a sender writes of muc#user is taken out, in the message and in one it forwards from another room, whether the room asks for sender JIDs or not} {*}$common -body {
    set out {}
    foreach on {0 1} {
        namedRoom [list sender_jids $on]
        set x "<x xmlns='http://jabber.org/protocol/muc#user'><item jid='victim@example.test'/></x>"
        set fwd "<forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client' from='other@muc.example.test/V' type='groupchat'><body>old</body>$x</message></forwarded>"
        set got [say $ROMEO hello c1 $x$fwd]
        lappend out [namedTo $got] [xsearch [lindex [to $got $JULIET] 0] forwarded message body -get body]
        if {!$on} cleanup
    }
    set out
} -result {{{romeo {}} {juliet {}} {nurse {}} {tybalt {}}} old {{romeo romeo@example.test} {juliet romeo@example.test} {nurse {}} {tybalt {}}} old}

test mucservice-sender-jids-left-in-an-archive-reach-only-those-that-see-jids {a history whose stanzas name their senders (the backend's own doing) loses that for a receiver with sees_jids 0, on a join and in MAM, in the room or not; one with sees_jids 1 gets it} {*}$common -body {
    set ::hist {}
    up
    foreach {who sees} {juliet 1 nurse 0 tybalt 0} {
        tacky::xmpp::mucservice::mem member $::M $R1 $who@example.test member -nick $who -sees-jids $sees
    }
    set stored [j message -type groupchat -from $R1/Romeo -id c1 {
        j body -body hello
        j x -ns http://jabber.org/protocol/muc#user { j item -jid romeo@example.test }
    }]
    rename ::tacky::xmpp::mucservice::mem::M_history ::keptHistory
    proc ::tacky::xmpp::mucservice::mem::M_history {args} [list return [dict create complete 1 count 1 \
        messages [list [dict create id 1 stamp 1700000000 stanza $stored]]]]
    try {
        set out {}
        foreach who {juliet nurse} { lappend out [regexp -all romeo@example.test [enter $who@example.test/x $who]] }
        foreach who {juliet nurse tybalt} {
            lappend out [regexp -all romeo@example.test [iq set $who@example.test/x $R1 "<query xmlns='urn:xmpp:mam:2'/>"]]
        }
    } finally {
        rename ::tacky::xmpp::mucservice::mem::M_history {}
        rename ::keptHistory ::tacky::xmpp::mucservice::mem::M_history
    }
    set out
} -result {1 0 1 0 0}

test mucservice-history-seconds-or-since-alone-give-up-to-the-most {with no default history, <history seconds/> and <history since/> without maxstanzas replay the messages in that time, up to -history-max} {*}$common -body {
    up -history-default 0 -history-max 2
    enter $JULIET Juliet
    foreach i {1 2 3} { say $JULIET m$i m$i }
    set a [bodies [to [enter $ROMEO Romeo "<history seconds='3600'/>"] $ROMEO]]
    xml "<presence from='$ROMEO' to='$R1/Romeo' type='unavailable'/>"
    gather
    set b [bodies [to [enter $ROMEO Romeo "<history since='2000-01-01T00:00:00Z'/>"] $ROMEO]]
    xml "<presence from='$ROMEO' to='$R1/Romeo' type='unavailable'/>"
    gather
    set c [bodies [to [enter $ROMEO Romeo] $ROMEO]]
    list $a $b $c
} -result {{m2 m3} {m2 m3} {}}

test mucservice-destroy-presence-says-110-to-the-receivers-own-occupant {the unavailable with <destroy/> each session gets, from a notify destroyed or an owner's destroy, is its own occupant's and carries 110} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 owner@example.test owner
    enter $ROMEO Romeo
    tacky::xmpp::mucservice notify $::H destroyed $R1 -reason gone
    set a [lindex [gather] 0]
    tacky::xmpp::mucservice::mem room $::M $R1 {name "Room One"}
    enter owner@example.test/o Boss
    enter $ROMEO Romeo
    set out [iq set owner@example.test/o $R1 "<query xmlns='http://jabber.org/protocol/muc#owner'><destroy/></query>"]
    list [attr $a from] [codes $a] [lsort [lmap n $out { expr {[dict get $n tag] eq "presence" ? [list [attr $n from] [codes $n]] : [continue]} }]]
} -result {r1@muc.example.test/Romeo 110 {{r1@muc.example.test/Boss 110} {r1@muc.example.test/Romeo 110}}}

test mucservice-context-tells-the-backend-why-and-who {with -context 1 the backend's room gets {purpose P from FULLJID} (disco refused for an unlisted room while the join is let in) and post its sender's full JID; without it the calls are as before} {*}$common -body {
    up -context 1
    tacky::xmpp::mucservice::mem room $::M $R1 {undiscoverable 1}
    set d [lindex [iq get $ROMEO $R1 $DI] 0]
    set j [codes [lindex [to [enter $ROMEO Romeo] $ROMEO] end-1]]
    say $ROMEO hi c1
    set rooms [lmap c [tacky::xmpp::mucservice::mem calls $::M room] { dict get [lindex $c 3] purpose }]
    set post [lindex [lindex [tacky::xmpp::mucservice::mem calls $::M post] 0] end]
    cleanup
    up
    enter $ROMEO Romeo
    set plain [llength [lindex [tacky::xmpp::mucservice::mem calls $::M room] 0]]
    list [condition $d] $j $rooms $post $plain
} -result {{cancel item-not-found} 110 {disco join} {from romeo@example.test/a} 3}

test mucservice-a-mention-of-a-nick-no-occupant-holds-goes-to-the-backend {an XEP-0372 reference to room/nick that no occupant holds is passed on as {kind user nick N}, for a backend whose nicks are room-wide to resolve} {*}$common -body {
    up
    enter $ROMEO Romeo
    say $ROMEO "Ann?" c3 "<reference xmlns='urn:xmpp:reference:0' type='mention' uri='xmpp:$R1/Ann%20B' begin='0' end='3'/>"
    settle 50
    lindex [lindex [tacky::xmpp::mucservice::mem calls $::M reflected] 0] end
} -result {{kind user nick {Ann B}}}

test mucservice-joined-tells-the-backend-after-the-burst {after a join's burst (occupants, self, history, subject) the backend's joined gets the room, the session's full JID and its mid; a resync tells it again} {*}$common -body {
    up
    set n0 [llength [tacky::xmpp::mucservice::mem calls $::M joined]]
    enter $ROMEO Romeo
    enter $ROMEO Romeo "" "" j2
    list $n0 [tacky::xmpp::mucservice::mem calls $::M joined]
} -result {0 {{joined r1@muc.example.test romeo@example.test/a romeo@example.test} {joined r1@muc.example.test romeo@example.test/a romeo@example.test}}}

test mucservice-a-member-with-no-session-moderates-when-the-backend-says-so {an XEP-0425 moderate from a member with no session is the backend's to decide: the owner's is answered and the room's retraction reaches the sessions, an outsider's is the backend's forbidden} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem member $::M $R1 owner@example.test owner
    enter $ROMEO Romeo
    set id [sid [lindex [say $ROMEO spam s1] 0]]
    set mod "<moderate xmlns='urn:xmpp:message-moderate:1' id='$id'><retract xmlns='urn:xmpp:message-retract:1'/></moderate>"
    set no [lindex [iq set stranger@example.test/x $R1 $mod] 0]
    set ok [iq set owner@example.test/elsewhere $R1 $mod]
    list [condition $no] [lsort [lmap n $ok { list [dict get $n tag] [attr $n type] }]] \
        [xsearch [lindex [to $ok $ROMEO] 0] retract moderated -get @by]
} -result {{auth forbidden} {{iq result} {message groupchat}} r1@muc.example.test}

test mucservice-a-room-may-list-its-occupants-in-disco-items {with ROOMINFO items occupants a room's disco#items lists room/nick of every occupant to an asker with a session there, and nothing to anyone else; by default nothing} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem remote $::M $R1 tg:1 {nick Bob}
    enter $ROMEO Romeo
    set DT "<query xmlns='http://jabber.org/protocol/disco#items'/>"
    set none [lindex [iq get $ROMEO $R1 $DT] 0]
    tacky::xmpp::mucservice::mem room $::M $R1 {items occupants}
    set in [lindex [iq get $ROMEO $R1 $DT] 0]
    set out [lindex [iq get $JULIET $R1 $DT] 0]
    list [llength [xsearch [q $none] item]] [lsort [xsearch [q $in] item -gather @jid]] [llength [xsearch [q $out] item]]
} -result {0 {r1@muc.example.test/Bob r1@muc.example.test/Romeo} 0}

proc coroutines {} { llength [info commands ::tacky::xmpp::mucservice::co*] }

test mucservice-reset-drops-every-session-quietly {reset (the host's stream went) forgets every room with nothing sent, tells the backend left for each session and ends a join waiting on the backend; a join afterwards works} {*}$common -body {
    up
    enter $JULIET Juliet
    enter $ROMEO Romeo
    tacky::xmpp::mucservice::mem delay $::M admit 5000
    xml "<presence from='bob@example.test/c' to='$R1/Bob' id='jb'><x xmlns='http://jabber.org/protocol/muc'/></presence>"
    settle 100
    set n [tacky::xmpp::mucservice reset $::H]
    set sent [gather]
    tacky::xmpp::mucservice::mem delay $::M admit 0
    set after [codes [lindex [to [enter $ROMEO Romeo] $ROMEO] end-1]]
    list $n [llength $sent] [lsort [lmap c [tacky::xmpp::mucservice::mem calls $::M left] { lindex $c 2 }]] \
        $after [dict get [tacky::xmpp::mucservice status $::H] calls] [coroutines]
} -result {2 0 {juliet@example.test/b romeo@example.test/a} 110 0 0}

test mucservice-unserve-and-serve-again-leave-nothing-behind {unserve with a backend call out ends its task (nothing sent, no coroutine or call left), and serve on the same handle works again} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem delay $::M admit 5000
    xml "<presence from='$ROMEO' to='$R1/Romeo' id='j1'><x xmlns='http://jabber.org/protocol/muc'/></presence>"
    settle 100
    set busy [coroutines]
    tacky::xmpp::mucservice unserve $::H
    set sent [gather]
    set left [list [coroutines] [array size ::tacky::xmpp::mucservice::Wait]]
    tacky::xmpp::mucservice::mem delay $::M admit 0
    tacky::xmpp::mucservice serve $::H [tacky::xmpp::mucservice::mem backend $::M]
    list $busy [llength $sent] $left [codes [lindex [enter $ROMEO Romeo] end-1]]
} -result {1 0 {0 0} 110}

test mucservice-the-backend-may-deliver-an-invite-itself-or-redirect-it {a mediated invite the backend answers {relay 0} is not relayed by the service; one answered {to JID} is relayed to that JID instead of the one named} {*}$common -body {
    up
    tacky::xmpp::mucservice::mem room $::M $R1 {allowinvites 1 invite_relay 0}
    enter $ROMEO Romeo
    set inv "<message from='$ROMEO' to='$R1' id='i1'><x xmlns='http://jabber.org/protocol/muc#user'><invite to='juliet@example.test'/></x></message>"
    xml $inv
    set a [gather]
    tacky::xmpp::mucservice::mem room $::M $R1 {invite_relay 1 invite_to juliet@other.example}
    xml $inv
    set b [gather]
    list [llength $a] [lmap n $b { attr $n to }] [llength [tacky::xmpp::mucservice::mem calls $::M invite]]
} -result {0 juliet@other.example 2}

test mucservice-an-error-to-the-room-reaches-the-backend-after-the-ghost {an error message or presence bounced to the room takes the session out as a ghost and then reaches the backend's bounced with the stanza as it came} {*}$common -body {
    up
    enter $ROMEO Romeo
    xml "<message type='error' from='$ROMEO' to='$R1' id='x'><error type='cancel'><service-unavailable xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></message>"
    gather
    xml "<presence type='error' from='nobody@example.test/z' to='$R1/Nobody'><error type='cancel'><item-not-found xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></presence>"
    gather
    set calls [tacky::xmpp::mucservice::mem calls $::M bounced]
    list [llength [tacky::xmpp::mucservice occupants $::H $R1]] [llength [tacky::xmpp::mucservice::mem calls $::M left]] \
        [lmap c $calls { list [lindex $c 1] [dict get [lindex $c 2] tag] [dict get [::tacky::xmpp::stanza_error [lindex $c 2]] condition] }]
} -result {0 1 {{r1@muc.example.test message service-unavailable} {r1@muc.example.test presence item-not-found}}}

# -- the audience -------------------------------------------------------------------------

set PHONE romeo@example.test/p
set CORRECT "<replace xmlns='urn:xmpp:message-correct:0' id='m1'/>"

# -audience: each call kept in ::asked, answered with the result dict ::answer.
proc audience {room stanza sessions cb} {
    lappend ::asked [list $room $stanza $sessions]
    {*}$cb $::answer
}

# up with -audience naming WHO (full JIDs); Juliet, Romeo and Romeo's phone
# are in the room, Romeo an admin. ARGS go to serve.
proc upAudience {who args} {
    up -audience audience {*}$args
    tacky::xmpp::mucservice::mem member $::M $::ROOM romeo@example.test admin -nick Romeo
    enter $::JULIET Juliet
    enter $::ROMEO Romeo
    enter $::PHONE Romeo
    set ::asked {}
    set ::answer [dict create ok 1 value $who]
}

# Who got the groupchats of NODES, by resource, and how often CMD was asked.
proc heard {nodes} {
    list [lsort [lmap n $nodes { if {[attr $n type] ne "groupchat"} continue; jid resource [attr $n to] }]] [llength $::asked]
}

proc raw {full inner} {
    xml "<message type='groupchat' from='$full' to='$::ROOM' id='m2'>$inner</message>"
    gather
}

test mucservice-audience-a-post-goes-to-those-named-and-its-sender {a session's message goes to the sessions -audience names and to the session that sent it, not to the sender's other one; CMD is asked once, with the room, the stanza as it goes out (its thread, the room's stanza-id, no `to`) and every session; the backend's reflected names who got it} {*}$common -body {
    upAudience [list $JULIET]
    set out [say $ROMEO hello m1 "<thread>t1</thread>"]
    settle 50
    lassign [lindex $::asked 0] room st sessions
    set live [lindex [lindex [tacky::xmpp::mucservice::mem calls $::M reflected] 0] 3]
    list [heard $out] $room [xsearch $st thread -get body] [sid $st] [attr $st to] $sessions $live
} -result {{{a b} 1} r1@muc.example.test t1 1 {} {juliet@example.test/b romeo@example.test/a romeo@example.test/p} {juliet@example.test/b romeo@example.test/a}}

test mucservice-audience-an-empty-answer-leaves-the-sender {an empty list is an answer: only the session that sent the post gets it, and nobody a message from outside} {*}$common -body {
    upAudience {}
    set a [heard [say $ROMEO hello]]
    tacky::xmpp::mucservice notify $::H message $R1 romeo@example.test [j message -id x { j body -body hi }] -id 50
    list $a [heard [gather]]
} -result {{a 1} {{} 2}}

test mucservice-audience-covers-every-kind-a-session-sends {a correction, a reaction, a marker, a chat state, a subject and a retraction each go to those named and the sender alone} {*}$common -body {
    upAudience [list $JULIET]
    say $ROMEO hello m1
    set out {}
    foreach inner [list "<body>hallo</body>$CORRECT" \
        "<reactions xmlns='urn:xmpp:reactions:0' id='1'><reaction>+</reaction></reactions>" \
        "<displayed xmlns='urn:xmpp:chat-markers:0' id='1'/>" \
        "<composing xmlns='http://jabber.org/protocol/chatstates'/>" \
        "<subject>News</subject>" \
        "<retract xmlns='urn:xmpp:message-retract:1' id='m1'/>"] {
        set ::asked {}
        lappend out [heard [raw $ROMEO $inner]]
    }
    set out
} -result {{{a b} 1} {{a b} 1} {{a b} 1} {{a b} 1} {{a b} 1} {{a b} 1}}

test mucservice-audience-covers-a-late-posted-answer {a pending post reflected by notify posted goes to those named and its sender} {*}$common -body {
    upAudience [list $JULIET]
    tacky::xmpp::mucservice::mem room $::M $R1 {post_pending 1}
    say $ROMEO "big file" f1
    set token [lindex [dict keys [tacky::xmpp::mucservice::RGet [list $::H [list $R1]] pending]] 0]
    tacky::xmpp::mucservice notify $::H posted $R1 $token -id 77
    heard [gather]
} -result {{a b} 1}

test mucservice-audience-covers-the-message-notify {a member's message from outside goes to those named alone} {*}$common -body {
    upAudience [list $JULIET $PHONE]
    tacky::xmpp::mucservice notify $::H message $R1 tg:1 [j message -id x { j body -body hi }] -id 50 -nick Alice
    heard [gather]
} -result {{b p} 1}

test mucservice-audience-covers-the-rooms-own-message {the room's own message (MID "") goes to those named alone} {*}$common -body {
    upAudience [list $JULIET]
    tacky::xmpp::mucservice notify $::H message $R1 "" [j message -id x { j body -body notice }] -id 50
    heard [gather]
} -result {b 1}

test mucservice-audience-covers-the-subject-notify {notify subject_changed goes to those named alone} {*}$common -body {
    upAudience [list $JULIET]
    tacky::xmpp::mucservice notify $::H subject_changed $R1 News -nick Romeo
    heard [gather]
} -result {b 1}

test mucservice-audience-covers-the-retracted-notify {notify retracted, the room's moderation and the author's own, goes to those named alone} {*}$common -body {
    upAudience [list $JULIET]
    tacky::xmpp::mucservice notify $::H retracted $R1 50
    set a [heard [gather]]
    tacky::xmpp::mucservice notify $::H retracted $R1 51 -mid romeo@example.test
    list $a [heard [gather]]
} -result {{b 1} {b 2}}

test mucservice-audience-covers-a-moderation {the retraction after a session's moderate goes to those named alone; the moderator has its iq's result} {*}$common -body {
    upAudience [list $PHONE]
    say $JULIET hello m1
    set ::asked {}
    set out [iq set $ROMEO $R1 "<moderate xmlns='urn:xmpp:message-moderate:1' id='1'><retract xmlns='urn:xmpp:message-retract:1'/></moderate>"]
    list [heard $out] [lmap n $out { if {[dict get $n tag] ne "iq"} continue; attr $n type }]
} -result {{p 1} result}

test mucservice-audience-a-jid-outside-the-room-is-ignored {a full JID that is no session of the room gets nothing, and the rest of the answer holds} {*}$common -body {
    upAudience [list stranger@example.test/x $JULIET juliet@example.test/gone]
    heard [say $ROMEO hello]
} -result {{a b} 1}

test mucservice-audience-a-failed-answer-is-everyone {an error of CMD's, a refusal, an answer that is no result dict, one whose ok is no boolean, a value that is no list, a word, and bare JIDs: the message goes to every session, once each, and the failure is logged} {*}$common -body {
    upAudience {}
    set out {}
    foreach ::answer [list {ok 0 condition internal-server-error} nonsense {ok banana value {}} \
        [dict create ok 1 value "\{"] {ok 1 value yes} {ok 1 value juliet@example.test}] {
        lappend out [lindex [heard [say $ROMEO hello]] 0]
    }
    tacky::xmpp::mucservice configure $::H -audience no_such_command
    lappend out [lindex [heard [say $ROMEO hello]] 0]
    tacky::xmpp::mucservice configure $::H -audience "\{"
    lappend out [lindex [heard [say $ROMEO hello]] 0]
    list [lsort -unique $out] [llength $out]
} -result {{{a b p}} 8}

test mucservice-audience-no-answer-in-time-is-everyone {a CMD that never answers holds the message for -backend-timeout, then it goes to every session, and the room goes on} {*}$common -body {
    upAudience {} -backend-timeout 100
    tacky::xmpp::mucservice configure $::H -audience {apply {{args} {}}}
    set a [lindex [heard [say $ROMEO hello]] 0]
    tacky::xmpp::mucservice configure $::H -audience ""
    list $a [lindex [heard [say $ROMEO again]] 0]
} -result {{a b p} {a b p}}

test mucservice-audience-may-answer-later-and-through-sync {an answer given later is taken, against the sessions there are then; `sync` makes a CMD of a synchronous command, whose error is everyone} {*}$common -body {
    upAudience {}
    tacky::xmpp::mucservice configure $::H -audience [list apply {{who room st sessions cb} {
        after 50 [list {*}$cb [dict create ok 1 value [list $who]]]
    }} $JULIET]
    set a [lindex [heard [say $ROMEO hello]] 0]
    tacky::xmpp::mucservice configure $::H -audience [tacky::xmpp::mucservice sync \
        [list apply {{who room st sessions} { list $who }} $PHONE]]
    list $a [lindex [heard [say $ROMEO hello]] 0]
} -result {{a b} {a p}}

test mucservice-audience-is-not-asked-when-it-could-change-nothing {no call for a room whose one session is the sender's, nor for a join's history and subject or a config change's status message, which every session gets} {*}$common -body {
    up -audience audience
    set ::asked {}
    set ::answer {ok 1 value {}}
    enter $ROMEO Romeo
    set a [heard [say $ROMEO hello]]
    set join [heard [enter $JULIET Juliet]]
    tacky::xmpp::mucservice notify $::H config_changed $R1
    list $a $join [heard [gather]]
} -result {{a 0} {{b b} 0} {{a b} 0}}

test mucservice-history-hears-who-asks {with -context 1 and -audience the backend's history gets {purpose join|mam from FULLJID}, so that a host may give each session the archive it gives it live; with -context 1 alone (a backend of before 1.5) or neither it gets no argument more} {*}$common -body {
    up -context 1 -audience [list tacky::xmpp::mucservice sync {apply {{room stanza sessions} { return $sessions }}}]
    enter $ROMEO Romeo
    iq set $JULIET $R1 "<query xmlns='urn:xmpp:mam:2'/>"
    set with [lmap c [tacky::xmpp::mucservice::mem calls $::M history] { lindex $c 4 }]
    set out [list $with]
    foreach opts {{-context 1} {}} {
        cleanup
        up {*}$opts
        enter $ROMEO Romeo
        iq set $JULIET $R1 "<query xmlns='urn:xmpp:mam:2'/>"
        lappend out [lmap c [tacky::xmpp::mucservice::mem calls $::M history] { llength $c }]
    }
    set out
} -result {{{purpose join from romeo@example.test/a} {purpose mam from juliet@example.test/b}} {4 4} {4 4}}

# -- a session let in alone ------------------------------------------------------------

# The memory backend, whose admit says `alone` for the sessions in ::alone
# (dict FULLJID -> value; the key left out for one that is not there).
proc aloneBackend {inner method args} {
    if {$method ne "admit"} { tailcall {*}$inner $method {*}$args }
    set full [lindex $args 1]
    set cb [lindex $args end]
    {*}$inner admit {*}[lrange $args 0 end-1] [list apply {{full cb res} {
        if {[dict get $res ok] && [dict exists $::alone $full]} { dict set res value alone [dict get $::alone $full] }
        {*}$cb $res
    }} $full $cb]
}

# up with the sessions ALONE (a dict) let in so, juliet in the room before.
proc upAlone {alone args} {
    set ::alone $alone
    up {*}$args
    tacky::xmpp::mucservice unserve $::H
    tacky::xmpp::mucservice serve $::H [list aloneBackend [tacky::xmpp::mucservice::mem backend $::M]] {*}$args
    enter $::JULIET Juliet
}
set PHONE romeo@example.test/p

# {type nick codes} of each presence in NODES to FULL.
proc seen {nodes full} {
    lmap n [to $nodes $full] {
        if {[dict get $n tag] ne "presence"} continue
        list [attr $n type] [string range [attr $n from] [string length $::R1/] end] [codes $n]
    }
}

test mucservice-alone-a-join-shows-the-session-itself-and-the-subject {a session whose admit says `alone 1` gets, at its join, its own presence with 110 and the subject, and no other occupant's; the others see it come, and what is written goes both ways} {*}$common -body {
    upAlone [dict create $ROMEO 1]
    set j [enter $ROMEO Romeo]
    set a [say $JULIET hello c1]
    set b [say $ROMEO hi c2]
    list [brief [to $j $ROMEO]] [seen $j $JULIET] [lmap l [list $a $b] { lsort [lmap n $l { list [attr $n from] [attr $n to] } ] }] \
        [expr {[oid [lindex [to $a $ROMEO] 0]] eq [tacky::xmpp::mucservice occupant_id $::H $R1 juliet@example.test]}]
} -result {{{presence {} r1@muc.example.test/Romeo romeo@example.test/a 110} {message groupchat r1@muc.example.test romeo@example.test/a subject}} {{{} Romeo {}}} {{{r1@muc.example.test/Juliet juliet@example.test/b} {r1@muc.example.test/Juliet romeo@example.test/a}} {{r1@muc.example.test/Romeo juliet@example.test/b} {r1@muc.example.test/Romeo romeo@example.test/a}}} 1}

test mucservice-alone-nobody-elses-comings-and-goings-are-told-it {of the others a session let in alone hears nothing: a join, a show, a nick change, a leave, a kick, an occupant shown by the backend for its message and evicted again; a session let in as ever hears them all} {*}$common -body {
    upAlone [dict create $ROMEO 1] -max-occupants 1
    enter $ROMEO Romeo
    set other nurse@example.test/n
    set all [enter $other Nurse]
    xml "<presence from='$other' to='$R1/Nurse'><show>away</show></presence>"
    lappend all {*}[gather]
    xml "<presence from='$other' to='$R1/Nanny'/>"
    lappend all {*}[gather]
    xml "<presence from='$other' to='$R1/Nanny' type='unavailable'/>"
    lappend all {*}[gather]
    enter $other Nurse
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 nurse@example.test "" -codes 307
    lappend all {*}[gather]
    foreach m {far1 far2} {
        tacky::xmpp::mucservice::mem member $::M $R1 $m@example.test member -nick $m
        tacky::xmpp::mucservice notify $::H message $R1 $m@example.test [j message -id $m { j body -body $m }]
        lappend all {*}[gather]
    }
    list [seen $all $ROMEO] [seen $all $JULIET] [lmap n [to $all $ROMEO] { xsearch $n body -get body }]
} -result {{} {{{} Nurse {}} {{} Nurse {}} {unavailable Nurse 303} {{} Nanny {}} {unavailable Nanny {}} {unavailable Nurse 307} {{} far1 {}} {{} far2 {}} {unavailable far1 {}}} {far1 far2}}

test mucservice-alone-is-the-sessions-and-its-own-occupant-reaches-it {two sessions of one member, one let in alone: the other is shown everybody; a show and a nick change by the other and a kick of the member reach both, each with 110} {*}$common -body {
    upAlone [dict create $ROMEO 1]
    enter $ROMEO Romeo
    set j [enter $PHONE Romeo]
    xml "<presence from='$PHONE' to='$R1/Romeo'><show>away</show></presence>"
    set show [gather]
    xml "<presence from='$PHONE' to='$R1/Montague'/>"
    set nick [gather]
    tacky::xmpp::mucservice notify $::H occupant_changed $R1 romeo@example.test "" -codes 307
    set kick [gather]
    list [seen $j $PHONE] [seen $j $ROMEO] [seen $show $ROMEO] [seen $nick $ROMEO] [seen $kick $ROMEO] \
        [expr {[seen $nick $ROMEO] eq [seen $nick $PHONE] && [seen $kick $ROMEO] eq [seen $kick $PHONE]}] \
        [tacky::xmpp::mucservice sessions $::H $R1]
} -result {{{{} Juliet {}} {{} Romeo 110}} {} {{{} Romeo 110}} {{unavailable Romeo {110 303}} {{} Montague 110}} {{unavailable Montague {110 307}}} 1 juliet@example.test/b}

test mucservice-alone-a-resync-takes-the-new-answer-both-ways {a join again from a joined session is answered as admit says then: without the key it is sent the occupants it was not shown and hears of them from then on, with it itself alone and no more of the others; a leave and a new join likewise} {*}$common -body {
    upAlone [dict create $ROMEO 1]
    set out [list [seen [enter $ROMEO Romeo] $ROMEO]]
    set changed [list apply {{} {
        xml "<presence from='$::JULIET' to='$::R1/Juliet'><show>away</show></presence>"
        seen [gather] $::ROMEO
    }}]
    set ::alone {}
    lappend out [seen [enter $ROMEO Romeo] $ROMEO] [{*}$changed]
    set ::alone [dict create $ROMEO 1]
    lappend out [seen [enter $ROMEO Romeo] $ROMEO] [{*}$changed]
    xml "<presence from='$ROMEO' to='$R1/Romeo' type='unavailable'/>"
    lappend out [seen [gather] $ROMEO]
    set ::alone {}
    lappend out [seen [enter $ROMEO Romeo] $ROMEO]
} -result {{{{} Romeo 110}} {{{} Juliet {}} {{} Romeo 110}} {{{} Juliet {}}} {{{} Romeo 110}} {} {{unavailable Romeo 110}} {{{} Juliet {}} {{} Romeo 110}}}

test mucservice-alone-a-false-or-senseless-value-is-none {`alone` that is no true boolean is as left out, to the byte} {*}$common -body {
    set out {}
    foreach v {- 0 no "" banana {1 2}} {
        upAlone [if {$v eq "-"} {list} else {dict create $ROMEO $v}] -occupant-key [string repeat k 32]
        lappend out [enter $ROMEO Romeo]
        cleanup
    }
    list [llength [lsort -unique $out]] [seen [lindex $out 0] $ROMEO]
} -result {1 {{{} Juliet {}} {{} Romeo 110}}}

cleanupTests
