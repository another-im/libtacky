# XEP-0461 Message Replies end to end through a real server, in a 1:1 chat
# and in a room. replyb answers replya's message (`message send
# -reply_to_id`): the stanza names the target and carries a quote of it as
# its XEP-0428 fallback; replya's row comes with the reply resolved to its
# own message (reply_to_id, the quote line, the author) and its text
# without the quote. The author shown is the target row's, not what the
# stanza's `to` claims; a reply naming a message the store does not hold
# keeps its text, unresolved; a fresh store resolves it from the archive.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::replies_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A replya@example.local
    variable B replyb@example.local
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
        set ROOM reply[clock milliseconds]@conference.example.local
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


    proc sendWait {from to chat peerChat body args} {
        set heard [awaitEvent message <New> -acc $to -jid $peerChat {
            set sent [awaitEvent message <Confirmed> -acc $from -jid $chat {
                tacky message send -acc $from -chat $chat -body $body {*}$args
            }]
        }]
        list [dict get $sent -id] [dict get $heard -message id]
    }

    proc rowById {acc chat id} {
        foreach m [rows $acc $chat] {
            if {[dict get $m id] eq $id} { return $m }
        }
        error "$acc has no row $id in $chat"
    }

    # A row's reply as {text reply_to_id-matches reply_body reply_author_jid}.
    proc replyOf {m targetId} {
        list [::test::helpers::msgText $m] \
            [expr {[dict getdef $m reply_to_id ""] eq $targetId}] \
            [dict getdef $m reply_body ""] [dict getdef $m reply_author_jid ""]
    }

    # replyb's reply to $origin, written by hand: a quote of $quoted as the
    # fallback, the `to` attribute $to.
    proc handReply {chat type to origin quoted text} {
        variable B
        set fb "> $quoted\n"
        set end [string length $fb]
        [tacky client $B] conn writeImmediate [j message -type $type -to $chat -id hand-[clock microseconds] {
            j body -body "$fb$text"
            j reply -ns urn:xmpp:reply:0 -to $to -id $origin
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 {
                j body -start 0 -end $end
            }
        }]
    }

    set common {
        -constraints withServer
        -setup { ::test::replies_int::setup }
        -cleanup { ::test::replies_int::cleanup }
    }

    test replies-int-a-1to1-reply-resolves-on-both-sides \
        {a reply in a 1:1 chat arrives resolved to the message it answers, its quote stripped} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [sendWait $A $B $B $A "the question"] aq bq
            lassign [sendWait $B $A $A $B "the answer" -reply_to_id $bq] ba aa
            list [replyOf [rowById $A $B $aa] $aq] [replyOf [rowById $B $A $ba] $bq]
        } -result [list [list {the answer} 1 {the question} $::test::replies_int::A] [list {the answer} 1 {the question} $::test::replies_int::A]]

    # The quote on the wire is the fallback; a reader that knows XEP-0461
    # drops it, so the row's text and the raw stanza disagree in just that.
    test replies-int-the-quote-travels-as-a-fallback \
        {the reply's stanza carries the quote as a XEP-0428 fallback the receiver strips} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [sendWait $A $B $B $A "quote me"] aq bq
            lassign [sendWait $B $A $A $B "quoted" -reply_to_id $bq] ba aa
            set raw [dict get [rowById $A $B $aa] raw_xml]
            list [regexp {<reply [^>]*xmlns=.urn:xmpp:reply:0.} $raw] \
                [regexp {<fallback [^>]*for=.urn:xmpp:reply:0.} $raw] \
                [regexp {<body>&gt; quote me} $raw] \
                [::test::helpers::msgText [rowById $A $B $aa]]
        } -result {1 1 1 quoted}

    # XEP-0461 §5 lets the sender name the author in `to`; a client may
    # get it wrong. replyb's hand-written reply names a stranger as the
    # author of replya's message: replya's row shows its own message as the
    # target, written by replya.
    test replies-int-the-author-is-the-targets-not-the-stanzas \
        {a reply whose to names someone else is shown under the target's real author} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [sendWait $A $B $B $A "mine, really"] aq bq
            set origin [dict get [rowById $A $B $aq] origin_id]
            if {$origin eq ""} { set origin [dict get [rowById $A $B $aq] own_id] }
            handReply $A chat someone@elsewhere.example $origin "mine, really" "claimed"
            waitUntil {[llength [rowsOf $A $B claimed]]}
            replyOf [row $A $B claimed] $aq
        } -result [list claimed 1 {mine, really} $::test::replies_int::A]

    # The target is not here (never was, or older than the store): the
    # reply keeps its own text, the quote still stripped, unresolved.
    test replies-int-a-reply-to-an-unknown-message-keeps-its-text \
        {a reply naming no stored message shows its own text, without the quote and with no target} \
        {*}$common \
        -body {
            variable A
            variable B
            handReply $A chat $A no-such-message "long gone" "about that"
            waitUntil {[llength [rowsOf $A $B "about that"]]}
            set m [row $A $B "about that"]
            list [::test::helpers::msgText $m] [dict getdef $m reply_to_id ""] \
                [dict getdef $m reply_body ""]
        } -result {{about that} {} {}}

    # In a room the reply names the room's stanza-id (XEP-0461 §3.1, the
    # room's archive's id) and the author as the occupant.
    test replies-int-a-room-reply-resolves-for-the-author \
        {a reply in a room arrives at the target's author resolved to their message} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A replya 1
            joinRoom $B replyb
            set chat $ROOM?join
            lassign [sendWait $A $B $chat $chat "room question"] aq bq
            lassign [sendWait $B $A $chat $chat "room answer" -reply_to_id $bq] ba aa
            set m [rowById $A $chat $aa]
            set raw [dict get $m raw_xml]
            set sid [dict get [rowById $B $chat $bq] server_id]
            set rid ""
            regexp {<reply [^>]*\sid=['"]([^'"]*)['"]} $raw -> rid
            list [lrange [replyOf $m $aq] 0 2] [expr {$sid ne "" && $rid eq $sid}]
        } -result {{{room answer} 1 {room question}} 1}

    # A fresh store comes to the reply by the archive and resolves it there:
    # the target is walked in the same catch-up.
    test replies-int-a-fresh-store-resolves-the-archived-reply \
        {after a fresh store's catch-up the reply points at the archived message it answers} \
        {*}$common \
        -body {
            variable A
            variable B
            variable TIMEOUT
            lassign [sendWait $A $B $B $A "archived question"] aq bq
            sendWait $B $A $A $B "archived answer" -reply_to_id $bq
            server_tacky_destroy
            server_tacky
            account $A
            wait_events [list [list message <CatchupDone> -acc $A -jid ""]] $TIMEOUT
            call message history -acc $A -chat $B -limit 50
            waitUntil {[llength [rowsOf $A $B "archived answer"]]}
            set q [row $A $B "archived question"]
            replyOf [row $A $B "archived answer"] [dict get $q id]
        } -result [list {archived answer} 1 {archived question} $::test::replies_int::A]
}

cleanupTests
