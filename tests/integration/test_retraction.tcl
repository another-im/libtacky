# XEP-0424 Message Retraction and XEP-0425 Message Moderation end to end
# through a real server. retra writes and retracts, in a 1:1 chat and in a
# room it owns; retrb's row turns into a tombstone (`retracted`, no
# content), what it said kept as its revisions (preserve_history, the
# default). A retraction is honoured only from the author, and in a room a
# moderation only from the room itself, on a moderator's request: retra,
# the room's owner, moderates retrb's line, with a reason both sides see;
# retrb, a participant, cannot moderate retra's.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::retraction_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A retra@example.local
    variable B retrb@example.local
    variable ROOM ""
    variable Seq 0

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 15000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $deadline} { error "never true within $ms ms: $script" }
            settle 100
        }
    }

    proc awaitEvent {args} {
        variable TIMEOUT
        set script [lindex $args end]
        set spec [lrange $args 0 end-1]
        set var [namespace current]::_ev[incr [namespace current]::Seq]
        set $var ""
        set tag [tacky listen {*}$spec [list apply {{var argsL} { set $var $argsL }} $var]]
        try {
            uplevel 1 $script
            wait_var $var $TIMEOUT
        } on error {msg} {
            error "no [lrange $spec 0 1] within $TIMEOUT ms ($spec): $msg"
        } finally {
            tacky unlisten $tag
        }
        return [set $var]
    }

    # A request with -command, waited for: its result, or an error.
    proc call {args} {
        variable TIMEOUT
        set v [namespace current]::_call[incr [namespace current]::Seq]
        set $v ""
        tacky {*}$args \
            -command [list apply {{v r} { set $v [list ok $r] }} $v] \
            -onerror [list apply {{v e} { set $v [list error $e] }} $v]
        wait_var $v $TIMEOUT
        lassign [set $v] how what
        if {$how eq "error"} { error $what }
        return $what
    }

    proc rows {acc chat} {
        dict get [[tacky client $acc] message messagestore get latest $chat 200] messages
    }

    # Every row of $acc's $chat whose shown text is one of $bodies.
    proc rowsOf {acc chat args} {
        lmap m [rows $acc $chat] {
            if {[::test::helpers::msgText $m] ni $args} continue
            set m
        }
    }

    proc row {acc chat body} {
        set found [rowsOf $acc $chat $body]
        if {![llength $found]} { error "$acc has no row \"$body\" in $chat" }
        lindex $found end
    }

    proc revs {acc chat id} {
        lmap r [tacky message revisions -acc $acc -chat $chat -id $id] {
            list [dict get $r kind] [dict get $r body]
        }
    }

    proc account {acc} {
        variable HOST
        set user [lindex [split $acc @] 0]
        tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        tacky account enable -acc $acc
    }

    proc setup {} {
        variable A
        variable B
        variable ROOM
        variable TIMEOUT
        server_tacky
        account $A
        account $B
        wait_events [list \
            [list message <CatchupDone> -acc $A -jid ""] \
            [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
        foreach {acc peer} [list $A $B $B $A] {
            [tacky client $acc] omemo set_enabled -jid $peer -value 0
        }
        # A room of its own for every case, so no case reads another's
        # archive.
        set ROOM retr[clock milliseconds]@conference.example.local
    }

    proc cleanup {} {
        server_tacky_destroy
    }

    # $acc joins ROOM as $nick; the first joiner creates it (an instant
    # room: the empty owner form unlocks it for the second).
    proc joinRoom {acc nick {create 0}} {
        variable ROOM
        variable TIMEOUT
        awaitEvent muc <Joined> -acc $acc -jid $ROOM {
            [tacky client $acc] muc join -jid $ROOM -nick $nick
        }
        if {$create} {
            set done [namespace current]::_unlock[incr [namespace current]::Seq]
            set $done 0
            [tacky client $acc] muc create_instant -jid $ROOM \
                -command [list apply {{dv args} { set $dv 1 }} $done]
            wait_var $done $TIMEOUT
        }
        [tacky client $acc] omemo set_enabled -jid $ROOM?join -value 0
    }


    proc sendWait {from to chat peerChat body} {
        set heard [awaitEvent message <New> -acc $to -jid $peerChat {
            set sent [awaitEvent message <Confirmed> -acc $from -jid $chat {
                tacky message send -acc $from -chat $chat -body $body
            }]
        }]
        list [dict get $sent -id] [dict get $heard -message id]
    }

    # The row with id $id in $acc's $chat.
    proc rowById {acc chat id} {
        foreach m [rows $acc $chat] {
            if {[dict get $m id] eq $id} { return $m }
        }
        error "$acc has no row $id in $chat"
    }

    # What a tombstone looks like from the outside: retracted, and no
    # content left to show.
    proc tomb {m} {
        list [dict get $m retracted] [dict exists $m content]
    }

    set common {
        -constraints withServer
        -setup { ::test::retraction_int::setup }
        -cleanup { ::test::retraction_int::cleanup }
    }

    test retraction-int-a-1to1-retraction-leaves-a-tombstone-and-its-history \
        {a retracted 1:1 message is a tombstone on both sides, its text kept as a revision} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [sendWait $A $B $B $A "take it back"] aid bid
            set ev [awaitEvent message <Retracted> -acc $B -jid $A {
                tacky message retract -acc $A -chat $B -id $aid
            }]
            set kinds [lmap r [tacky message revisions -acc $B -chat $A -id $bid] {
                list [dict get $r kind] [dict get $r body]
            }]
            list [expr {[dict get $ev -id] eq $bid}] [dict get $ev -moderated_by] \
                [tomb [rowById $B $A $bid]] [tomb [rowById $A $B $aid]] $kinds
        } -result {1 {} {1 0} {1 0} {{original {take it back}} {retract {}}}}

    # Whether a message of $acc to $peer would go out under OMEMO 2 (a
    # usable device on $peer's :2 list), asking for its lists again while
    # not. Any device is not enough: the case before retired $peer's last
    # device, so its :2 list on the server is empty until its new device
    # lists itself, and a read in between, with no +notify between two
    # accounts that share no subscription, stays empty while its 0.3 list,
    # read a moment later, already names the new device.
    proc knowsDevice {acc peer} {
        set c [tacky client $acc]
        if {[omemo_knows $acc $peer] && "v2" in [dict get [$c omemo chat_state -jid $peer] profiles]} { return 1 }
        $c omemo prepare_chat -jid $peer
        return 0
    }

    # interop#9 S14: in a chat on OMEMO 2 the retraction's <retract/>,
    # fallback body and <fallback/> ride inside the envelope; beside it
    # only the server's elements and the bare <retract/> the server's
    # archive goes by, and no body.
    test retraction-int-under-omemo-2-rides-inside-the-envelope \
        {on OMEMO 2 a retraction goes as a :2 envelope with no body in the clear and still leaves a tombstone on both sides} \
        {*}$common \
        -body {
            variable A
            variable B
            variable TIMEOUT
            foreach {acc peer} [list $A $B $B $A] {
                [tacky client $acc] omemo set_enabled -jid $peer -value 1
                tacky omemo set_mode -acc $acc -jid $peer -mode modern
            }
            # Each knows a :2 device of the other first: a fresh device's
            # list may not be out when the setup ends, and a send to a
            # peer with no known :2 device fails at once.
            waitUntil {[knowsDevice $A $B] && [knowsDevice $B $A]} [expr {3 * $TIMEOUT}]
            set body "sealed and gone [clock microseconds]"
            tacky message send -acc $A -chat $B -body $body
            waitUntil {[llength [rowsOf $B $A $body]] && [llength [rowsOf $A $B $body]]} [expr {3 * $TIMEOUT}]
            set aid [dict get [row $A $B $body] id]
            set bid [dict get [row $B $A $body] id]
            set c [tacky client $A]
            $c conn console_backlog 400
            set ev [awaitEvent message <Retracted> -acc $B -jid $A {
                tacky message retract -acc $A -chat $B -id $aid
            }]
            set wire ""
            foreach e [$c conn console 1] {
                set xml [dict get $e xml]
                if {[string match out* [dict get $e dir]] && [string match *<retract* $xml]} { set wire $xml }
            }
            list [expr {[dict get $ev -id] eq $bid}] \
                [string match "*<encrypted xmlns='urn:xmpp:omemo:2'*" $wire] \
                [string match *<body* $wire] [string match *<fallback* $wire] \
                [dict get [rowById $B $A $bid] encryption] \
                [tomb [rowById $B $A $bid]] [tomb [rowById $A $B $aid]] \
                [llength [rowsOf $B $A "This message was retracted."]]
        } -result {1 1 0 0 omemo {1 0} {1 0} 0}

    # XEP-0424 §6: only the author retracts. retrb sends a <retract/>
    # naming retra's message (by the id it went out under); retra's row is
    # untouched, and the stanza's fallback body shows nowhere.
    test retraction-int-a-peer-cannot-retract-our-message \
        {a retraction from the peer naming our message leaves it as it was} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [sendWait $A $B $B $A "still here"] aid bid
            set mine [rowById $A $B $aid]
            set origin [dict get $mine origin_id]
            if {$origin eq ""} { set origin [dict get $mine own_id] }
            [tacky client $B] conn writeImmediate [j message -type chat -to $A -id forged-retract-1 {
                j retract -ns urn:xmpp:message-retract:1 -id $origin
                j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
                j body -body "This person attempted to retract a previous message, but it's unsupported by your client."
                j store -ns urn:xmpp:hints
            }]
            sendWait $B $A $A $B "after the forged retract"
            settle 300
            set mine [rowById $A $B $aid]
            # Nor is the refused retraction's fallback body a message of
            # retrb's (it was until 2026-11-07).
            list [tomb $mine] [::test::helpers::msgText $mine] \
                [llength [lmap m [rows $A $B] {
                    if {![string match "*attempted to retract*" [::test::helpers::msgText $m]]} continue
                    set m
                }]]
        } -result {{0 1} {still here} 0}

    # A sender whose <message id> differs from its <origin-id/> (slixmpp's
    # shape; the interop runs of 2026-11-07): XEP-0424 5.2 has a 1:1
    # retraction name the id attribute, and a correction and a reaction may
    # too. retrb writes such a message by hand and then corrects, reacts to
    # and retracts it by its id attribute; each lands on retra's row.
    test retraction-int-patches-naming-the-id-attribute \
        {a correction, a reaction and a retraction naming a 1:1 message's id attribute, not its origin-id, land on it} \
        {*}$common \
        -body {
            variable A
            variable B
            set n [incr [namespace current]::Seq]
            set mid slix-$n-[clock milliseconds]
            set new [awaitEvent message <New> -acc $A -jid $B {
                [tacky client $B] conn writeImmediate [j message -type chat -to $A -id $mid {
                    j origin-id -ns urn:xmpp:sid:0 -id $mid-o
                    j body -body "said once"
                    j store -ns urn:xmpp:hints
                }]
            }]
            set rid [dict get $new -message id]
            awaitEvent message <Edited> -acc $A -jid $B {
                [tacky client $B] conn writeImmediate [j message -type chat -to $A -id $mid-c {
                    j replace -ns urn:xmpp:message-correct:0 -id $mid
                    j body -body "said twice"
                    j store -ns urn:xmpp:hints
                }]
            }
            awaitEvent message <Reactions> -acc $A -jid $B {
                [tacky client $B] conn writeImmediate [j message -type chat -to $A -id $mid-x {
                    j reactions -ns urn:xmpp:reactions:0 -id $mid { j reaction -body 👍 }
                    j store -ns urn:xmpp:hints
                }]
            }
            set mid1 [rowById $A $B $rid]
            set ev [awaitEvent message <Retracted> -acc $A -jid $B {
                [tacky client $B] conn writeImmediate [j message -type chat -to $A -id $mid-r {
                    j retract -ns urn:xmpp:message-retract:1 -id $mid
                    j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:message-retract:1
                    j body -body "retracted"
                    j store -ns urn:xmpp:hints
                }]
            }]
            list [::test::helpers::msgText $mid1] [dict keys [dict getdef $mid1 reactions {}]] \
                [expr {[dict get $ev -id] eq $rid}] [tomb [rowById $A $B $rid]]
        } -result {{said twice} 👍 1 {1 0}}

    # In a room the author's retraction names the room's stanza-id; the
    # other occupant's row turns into a tombstone, with its history.
    test retraction-int-a-room-retraction-by-its-author \
        {an author's retraction in a room makes the other occupant's row a tombstone} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A retra 1
            joinRoom $B retrb
            set chat $ROOM?join
            lassign [sendWait $A $B $chat $chat "room take back"] aid bid
            set ev [awaitEvent message <Retracted> -acc $B -jid $chat {
                tacky message retract -acc $A -chat $chat -id $aid
            }]
            list [expr {[dict get $ev -id] eq $bid}] [tomb [rowById $B $chat $bid]] \
                [dict getdef [rowById $B $chat $bid] has_history 0]
        } -result {1 {1 0} 1}

    # XEP-0425: the owner (a moderator) retracts retrb's line, with a
    # reason; the room tells every occupant, retrb included, who did it
    # and why, and both rows are tombstones. Not on Prosody: the rig's MUC
    # loads no mod_muc_moderation, so its rooms advertise neither
    # urn:xmpp:message-moderate:1 nor :0 ("The room does not support
    # moderation"), nor on Openfire 5.1.2 (`notOpenfire`) or MongooseIM
    # (`notMongoose`), which have no XEP-0425 either.
    test retraction-int-a-moderator-retracts-anothers-line-with-a-reason \
        {the room's moderation of an occupant's message reaches both, naming the moderator and the reason} \
        {*}$common -constraints {withServer notProsody notPlainOpenfire notMongoose} \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A retra 1
            joinRoom $B retrb
            set chat $ROOM?join
            lassign [sendWait $B $A $chat $chat "moderate me"] bid aid
            set seen [expect_events [list [list message <Retracted> -acc $B -jid $chat]]]
            set ev [awaitEvent message <Retracted> -acc $A -jid $chat {
                tacky message moderate -acc $A -chat $chat -id $aid -reason "off topic"
            }]
            wait_expected $seen $TIMEOUT
            # Since 1.2.6 the moderator and the reason are the rows' too.
            # (A moderation made while an occupant is away does not reach
            # it on ejabberd 26.09: its room archive drops the moderated
            # message and files neither the broadcast nor a tombstone, so
            # the archive path is the unit tests'.)
            set by [dict get $ev -moderated_by]
            list [expr {[dict get $ev -id] eq $aid}] [dict get $ev -reason] \
                [expr {$by ne ""}] \
                [tomb [rowById $A $chat $aid]] [tomb [rowById $B $chat $bid]] \
                [lmap {acc id} [list $A $aid $B $bid] {
                    set m [rowById $acc $chat $id]
                    list [expr {[dict getdef $m moderated_by ""] eq $by}] \
                        [dict getdef $m retract_reason ""]
                }]
        } -result {1 {off topic} 1 {1 0} {1 0} {{1 {off topic}} {1 {off topic}}}}

    # A participant is no moderator: the room refuses retrb's request,
    # `moderate` fails, and retra's line stands on both sides. (On the
    # Prosody rig it fails sooner, the room offering no moderation at all;
    # the line stands either way.)
    test retraction-int-a-participant-cannot-moderate \
        {a participant's moderation request is refused and the line stays} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A retra 1
            joinRoom $B retrb
            set chat $ROOM?join
            lassign [sendWait $A $B $chat $chat "not yours to remove"] aid bid
            set refused [catch {call message moderate -acc $B -chat $chat -id $bid -reason "mine now"}]
            settle 500
            list $refused [tomb [rowById $A $chat $aid]] [tomb [rowById $B $chat $bid]]
        } -result {1 {0 1} {0 1}}

    # A fresh store walking the archive never shows the retracted text
    # again: Prosody's archive keeps the message and the retraction, and
    # the walk makes a tombstone of it; ejabberd's 26.09 drops the
    # retracted message from the archive itself, and the held retraction
    # then finds nothing to apply to. Either way no row shows the text, nor
    # the retraction's fallback body as a message.
    test retraction-int-a-fresh-store-never-shows-the-retracted-text \
        {after a fresh store's catch-up a retracted 1:1 message's text is nowhere, nor the fallback} \
        {*}$common \
        -body {
            variable A
            variable B
            variable TIMEOUT
            lassign [sendWait $A $B $B $A "archived then retracted"] aid bid
            awaitEvent message <Retracted> -acc $B -jid $A {
                tacky message retract -acc $A -chat $B -id $aid
            }
            sendWait $A $B $B $A "after the retraction"
            server_tacky_destroy
            server_tacky
            account $B
            wait_events [list [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
            call message history -acc $B -chat $A -limit 50
            waitUntil {[llength [rowsOf $B $A "after the retraction"]]}
            list [llength [rowsOf $B $A "archived then retracted"]] \
                [llength [lmap m [rows $B $A] {
                    if {![string match "*attempted to retract*" [::test::helpers::msgText $m]]} continue
                    set m
                }]]
        } -result {0 0}
}

cleanupTests
