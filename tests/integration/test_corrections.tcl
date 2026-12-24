# XEP-0308 Last Message Correction end to end through a real server, in a
# 1:1 chat and in a room: corra writes, corrects, corrects again; corrb's
# client patches the one row in place each time (no second row), keeps
# every earlier form as the row's revisions while preserve_history is on
# (the default), and a fresh store that walks the archive comes to the
# same one corrected row. A correction is honoured only from the
# message's author: corrb naming corra's message in a <replace/> of its
# own changes nothing of it.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::corrections_int {

    variable HOST example.local
    variable TIMEOUT 15000
    variable A corra@example.local
    variable B corrb@example.local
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
        set ROOM corr[clock milliseconds]@conference.example.local
    }

    proc cleanup {} {
        catch {tacky setting set -key preserve_history -value 1}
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

    # corra writes $body to $chat ($peerChat as corrb sees it) and corrects
    # it to each of $edits in turn, waiting each time for corrb's patch;
    # answers {corra's id corrb's id}.
    proc writeAndCorrect {chat peerChat body edits} {
        variable A
        variable B
        set heard [awaitEvent message <New> -acc $B -jid $peerChat {
            set sent [awaitEvent message <Confirmed> -acc $A -jid $chat {
                tacky message send -acc $A -chat $chat -body $body
            }]
        }]
        set aid [dict get $sent -id]
        set bid [dict get $heard -message id]
        foreach e $edits {
            awaitEvent message <Edited> -acc $B -jid $peerChat {
                tacky message edit -acc $A -chat $chat -id $aid -body $e
            }
        }
        list $aid $bid
    }

    set common {
        -constraints withServer
        -setup { ::test::corrections_int::setup }
        -cleanup { ::test::corrections_int::cleanup }
    }

    # Two corrections in a row: the second names the original (XEP-0308
    # §5, not the first correction), and corrb's one row ends as the last
    # text with the two earlier forms kept, oldest first.
    test corrections-int-a-chain-patches-one-row-and-keeps-its-forms \
        {two corrections of a 1:1 message leave the peer one row with the last text and the earlier forms as revisions} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [writeAndCorrect $B $A "draft one" {"draft two" "draft three"}] aid bid
            set mine [row $A $B "draft three"]
            set theirs [row $B $A "draft three"]
            list [llength [rowsOf $B $A "draft one" "draft two" "draft three"]] \
                [dict get $theirs edited] [dict getdef $theirs has_history 0] \
                [expr {[dict get $theirs id] eq $bid}] \
                [revs $B $A $bid] \
                [llength [rowsOf $A $B "draft one" "draft two" "draft three"]] \
                [dict get $mine edited]
        } -result {1 1 1 1 {{original {draft one}} {edit {draft two}} {edit {draft three}}} 1 1}

    # preserve_history off: the row is patched as before, and nothing of
    # what it said is kept, on either side of this installation.
    test corrections-int-without-preserve-history-nothing-is-kept \
        {with preserve_history 0 a correction patches the row and keeps no revisions} \
        {*}$common \
        -body {
            variable A
            variable B
            tacky setting set -key preserve_history -value 0
            lassign [writeAndCorrect $B $A "keep nothing" {"kept nothing"}] aid bid
            set theirs [row $B $A "kept nothing"]
            list [dict get $theirs edited] [dict getdef $theirs has_history 0] \
                [revs $B $A $bid] [revs $A $B $aid] \
                [llength [rowsOf $B $A "keep nothing"]]
        } -result {1 0 {} {} 0}

    # XEP-0308 §5: a correction from anyone but the author is not one.
    # corrb writes a <replace/> naming corra's message (by the id it went
    # out under); corra's row still says what corra wrote.
    test corrections-int-a-peer-cannot-correct-our-message \
        {a correction naming our message from the peer leaves our row as we wrote it} \
        {*}$common \
        -body {
            variable A
            variable B
            set heard [awaitEvent message <New> -acc $B -jid $A {
                set sent [awaitEvent message <Confirmed> -acc $A -jid $B {
                    tacky message send -acc $A -chat $B -body "as corra wrote it"
                }]
            }]
            set origin [dict get [row $A $B "as corra wrote it"] origin_id]
            if {$origin eq ""} { set origin [dict get [row $A $B "as corra wrote it"] own_id] }
            # Behind it a plain message, to know corrb's stanza has been
            # handled by the time it arrives.
            [tacky client $B] conn writeImmediate [j message -type chat -to $A -id forged-fix-1 {
                j body -body "corrb's version"
                j replace -ns urn:xmpp:message-correct:0 -id $origin
            }]
            [tacky client $B] conn writeImmediate [j message -type chat -to $A -id after-fix-1 {
                j body -body "after the forged fix"
            }]
            waitUntil {[llength [rowsOf $A $B "after the forged fix"]]}
            settle 500
            set mine [row $A $B "as corra wrote it"]
            list [dict get $mine edited] [::test::helpers::msgText $mine] \
                [llength [rowsOf $A $B "as corra wrote it"]]
        } -result {0 {as corra wrote it} 1}

    # A correction the server refuses (here: to an address with no account,
    # which bounces every message with an error naming its id) puts our row
    # back to what it said before it and says so (<EditRefused>), since
    # 1.2.9; until then the refused text stayed on the row as sent.
    # Not on Openfire (`notOpenfire`): 5.1.2 answers nothing for a local
    # address with no account, so no message bounces and nothing is refused
    # (the 1.2.9 release gate, alone too).
    test corrections-int-a-refused-correction-is-rolled-back \
        {a bounced correction leaves our row as it was before it and is told as EditRefused} \
        {*}$common -constraints {withServer notOpenfire} \
        -body {
            variable A
            variable HOST
            set nobody nobody[clock milliseconds]@$HOST
            [tacky client $A] omemo set_enabled -jid $nobody -value 0
            awaitEvent message <Status> -acc $A -jid $nobody -server_status failed {
                tacky message send -acc $A -chat $nobody -body "before the fix"
            }
            set id [dict get [row $A $nobody "before the fix"] id]
            set refused [awaitEvent message <EditRefused> -acc $A -jid $nobody {
                tacky message edit -acc $A -chat $nobody -id $id -body "the fix"
            }]
            set mine [row $A $nobody "before the fix"]
            list [expr {[dict get $refused -id] eq $id}] [expr {[dict get $refused -condition] ne ""}] \
                [dict get $mine edited] [llength [rowsOf $A $nobody "the fix"]] \
                [revs $A $nobody $id]
        } -result {1 1 0 0 {{original {before the fix}} {edit {the fix}} {edit {before the fix}}}}

    # The same in a room: corrb sees one row, corrected twice, the
    # earlier forms kept; the room's echo of each correction does not
    # make corra a second row either.
    test corrections-int-a-room-correction-patches-the-occupants-row \
        {two corrections in a room leave the other occupant one row with the last text and its forms} \
        {*}$common \
        -body {
            variable A
            variable B
            variable ROOM
            joinRoom $A corra 1
            joinRoom $B corrb
            set chat $ROOM?join
            lassign [writeAndCorrect $chat $chat "room one" {"room two" "room three"}] aid bid
            set theirs [row $B $chat "room three"]
            list [llength [rowsOf $B $chat "room one" "room two" "room three"]] \
                [dict get $theirs edited] [revs $B $chat $bid] \
                [llength [rowsOf $A $chat "room one" "room two" "room three"]]
        } -result {1 1 {{original {room one}} {edit {room two}} {edit {room three}}} 1}

    # docs/corrections.md, through a real server. corrb has read corra's
    # message; with the window at three seconds (edit_attention_minutes
    # 0.05), a small correction at once is quiet, and the same message
    # corrected again four seconds after it was sent is unread again on
    # corrb's side: still one row, marked `late`, counted in the chat's
    # unread, its mentions and its unread_again, named by own_read, the
    # read point where it was; mark_own_read naming it reads it. The
    # correction's time is the server's or the arrival's: after the
    # message's by the wait, and not later than now.
    test corrections-int-a-late-correction-makes-a-read-message-unread-again \
        {a correction after the window makes the peer's read row unread again beside the read point, a quick one does not, and mark_own_read reads it} \
        {*}$common \
        -body {
            variable A
            variable B
            # The schema types the key as whole minutes and `setting set`
            # holds a host to that; the reader takes a fraction, which this
            # case alone needs, so the key's type is set aside for its span.
            variable minutesSpec [dict get $::tacky::core::wire::settings edit_attention_minutes]
            dict unset ::tacky::core::wire::settings edit_attention_minutes
            tacky setting set -key edit_attention_minutes -value 0.05
            lassign [writeAndCorrect $B $A "the plan stands" {}] aid bid
            tacky message mark_own_read -acc $B -chat $A -id $bid
            set readTs [dict get [tacky message own_read -acc $B -chat $A] timestamp]
            awaitEvent message <Edited> -acc $B -jid $A {
                tacky message edit -acc $A -chat $B -id $aid -body "the plan stands."
            }
            set quick [row $B $A "the plan stands."]
            set quiet [list [dict getdef $quick unread_again -] \
                [dict get [tacky message own_read -acc $B -chat $A] unread]]
            settle 4000
            awaitEvent message <Edited> -acc $B -jid $A {
                tacky message edit -acc $A -chat $B -id $aid -body "the plan stands!"
            }
            set late [row $B $A "the plan stands!"]
            set own [tacky message own_read -acc $B -chat $A]
            set entry {}
            foreach e [tacky chatlist get -acc $B] {
                if {[dict get $e jid] eq $A} {
                    set entry [list [dict get $e unread] [dict get $e unread_mentions] [dict get $e unread_again]]
                }
            }
            set gap [expr {[dict get $late edited_ts] - [dict get $late timestamp]}]
            set now [expr {[clock microseconds] + 5000000}]
            awaitEvent message <Edited> -acc $B -jid $A {
                tacky message mark_own_read -acc $B -chat $A -id $bid
            }
            set after [tacky message own_read -acc $B -chat $A]
            list $quiet [llength [rowsOf $B $A "the plan stands" "the plan stands." "the plan stands!"]] \
                [dict getdef $late unread_again -] $entry [dict get $own unread] \
                [expr {[dict getdef $own unread_again_id ""] eq $bid}] \
                [expr {[dict get $own timestamp] == $readTs}] \
                [expr {$gap >= 3000000 && [dict get $late edited_ts] <= $now}] \
                [dict getdef [row $B $A "the plan stands!"] unread_again -] \
                [dict get $after unread] [dict exists $after unread_again_id] \
                [expr {[dict get $after timestamp] == $readTs}] \
                [dict getdef [row $A $B "the plan stands!"] unread_again -]
        } -cleanup {
            variable minutesSpec
            if {[info exists minutesSpec]} {
                dict set ::tacky::core::wire::settings edit_attention_minutes $minutesSpec
                unset minutesSpec
            }
            catch {tacky setting set -key edit_attention_minutes -value 60}
            ::test::corrections_int::cleanup
        } -result {{- 0} 1 late {1 0 1} 1 1 1 1 - 0 0 1 -}

    # A rewrite within the window (another number) is unread again as
    # `changed`; and a correction naming the first correction's id instead
    # of the message's (corra's client names the original, so that client
    # is played by hand) is followed to the message and applied in place:
    # still one row, the form kept, never a message of its own.
    test corrections-int-a-rewrite-is-unread-again-and-a-chained-id-reaches-the-message \
        {a correction changing a number marks the peer's read row `changed`; one naming a correction's id rewrites the same row} \
        {*}$common \
        -body {
            variable A
            variable B
            lassign [writeAndCorrect $B $A "we meet at 5" {}] aid bid
            tacky message mark_own_read -acc $B -chat $A -id $bid
            awaitEvent message <Edited> -acc $B -jid $A {
                tacky message edit -acc $A -chat $B -id $aid -body "we meet at 6"
            }
            set changed [dict getdef [row $B $A "we meet at 6"] unread_again -]
            # The first correction's own id, as corrb's store filed it for
            # this message (the chat's archive holds other cases' too).
            set mine [row $B $A "we meet at 6"]
            set ids [list [dict get $mine origin_id] [dict get $mine server_id]]
            set corrId ""
            foreach id $ids {
                if {$id eq ""} continue
                set corrId [lindex [[tacky client $B] message messagestore aliasesOf $A $id] 0]
                if {$corrId ne ""} break
            }
            awaitEvent message <Edited> -acc $B -jid $A {
                [tacky client $A] conn writeImmediate [j message -type chat -to $B -id chained-fix-1 {
                    j body -body "we meet at 7"
                    j replace -ns urn:xmpp:message-correct:0 -id $corrId
                }]
            }
            set theirs [row $B $A "we meet at 7"]
            list $changed [expr {$corrId ne ""}] \
                [llength [rowsOf $B $A "we meet at 5" "we meet at 6" "we meet at 7"]] \
                [dict get $theirs edited] [expr {[dict get $theirs id] eq $bid}] [revs $B $A $bid]
        } -result {changed 1 1 1 1 {{original {we meet at 5}} {edit {we meet at 6}} {edit {we meet at 7}}}}

    # A fresh store comes to the corrected message by the archive alone:
    # the original and its corrections are separate archived stanzas, and
    # the walk folds them into one row with the last text.
    test corrections-int-a-fresh-store-folds-the-archived-corrections \
        {a fresh store's catch-up shows a corrected 1:1 message once, as last corrected} \
        {*}$common \
        -body {
            variable A
            variable B
            variable HOST
            variable TIMEOUT
            writeAndCorrect $B $A "archived one" {"archived two"}
            server_tacky_destroy
            server_tacky
            account $B
            wait_events [list [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
            call message history -acc $B -chat $A -limit 50
            set theirs [row $B $A "archived two"]
            # The correction's time is the archive's stamp of the
            # correction, after the message's own; and a fresh store's
            # unread row is not unread again.
            list [llength [rowsOf $B $A "archived one" "archived two"]] [dict get $theirs edited] \
                [expr {[dict get $theirs edited_ts] > [dict get $theirs timestamp]}] \
                [dict getdef $theirs unread_again -]
        } -result {1 1 1 -}

    # And in a room: corrb's account is removed with its local data, added
    # again and joins again; the room's archive gives it the message
    # once, corrected. Not on MongooseIM (`notMongoose`): its rooms stamp
    # no XEP-0421 occupant ids, and in the archive a nick says nothing of
    # who held it then, so the archived correction is tied to no author
    # (XEP-0308 §5) and is a message of its own.
    test corrections-int-a-fresh-join-folds-the-room-archive \
        {joining a room again on a fresh store shows a corrected room message once, as last corrected} \
        {*}$common -constraints {withServer notMongoose} \
        -body {
            variable A
            variable B
            variable ROOM
            variable TIMEOUT
            joinRoom $A corra 1
            joinRoom $B corrb
            set chat $ROOM?join
            writeAndCorrect $chat $chat "room archived one" {"room archived two"}
            # corra stays in the room (an instant room goes when its last
            # occupant leaves, and its archive with it); corrb alone starts
            # over, its local data gone with the account.
            tacky account remove -acc $B
            account $B
            wait_events [list [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
            # The room may come back by itself (a bookmark's autojoin); a
            # join then is one already under way.
            catch {[tacky client $B] muc join -jid $ROOM -nick corrb -history {maxstanzas 0}}
            waitUntil {[llength [rowsOf $B $chat "room archived two"]]}
            settle 1000
            set theirs [row $B $chat "room archived two"]
            list [llength [rowsOf $B $chat "room archived one" "room archived two"]] \
                [dict get $theirs edited]
        } -result {1 1}

    # Issue #102: corrb is offline (a phone asleep) while corra writes in
    # the room and corrects it three times, as Monocles and Conversations
    # do (the message's id and origin-id the same, each correction naming
    # it) or naming it by an id with no origin-id beside it; corrb comes
    # back, joins again and catches up from the room's archive: one row
    # with the last words, edited, its forms kept, and no correction a
    # message of its own. Not on MongooseIM, as above.
    foreach how {origin id} {
        test corrections-int-catch-up-after-offline-folds-three-corrections-$how \
            "a room message corrected three times while the reader was offline (named by [expr {$how eq {origin} ? {its id and origin-id} : {its id alone}}]) is one corrected row after the catch-up" \
            {*}$common -constraints {withServer notMongoose} \
            -body {
                variable A
                variable B
                variable ROOM
                variable TIMEOUT
                variable how
                set withOrigin [expr {$how eq "origin"}]
                joinRoom $A corra 1
                joinRoom $B corrb
                set chat $ROOM?join
                # Something corrb has, so its catch-up walks on from it.
                writeAndCorrect $chat $chat "before the night" {}
                tacky account disable -acc $B
                waitUntil {![[tacky client $B] muc is_joined -jid $ROOM]}
                settle 1000
                set base i102-[clock milliseconds]
                set words {"утром >висит" "утром висит>" "утром висит." "утром висит, да"}
                set n 0
                foreach w $words {
                    set id $base-[incr n]
                    [tacky client $A] conn writeImmediate [j message -type groupchat -to $ROOM -id $id {
                        j body -body $w
                        if {$withOrigin} { j origin-id -ns urn:xmpp:sid:0 -id $id }
                        if {$n > 1} { j replace -ns urn:xmpp:message-correct:0 -id $base-1 }
                    }]
                    settle 300
                }
                waitUntil {[llength [rowsOf $A $chat "утром висит, да"]]}
                tacky account enable -acc $B
                wait_events [list [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
                catch {[tacky client $B] muc join -jid $ROOM -nick corrb -history {maxstanzas 0}}
                waitUntil {[llength [rowsOf $B $chat {*}$words]]}
                settle 2000
                set theirs [row $B $chat "утром висит, да"]
                list [llength [rowsOf $B $chat {*}$words]] [dict get $theirs edited] \
                    [revs $B $chat [dict get $theirs id]]
            } -result {1 1 {{original {утром >висит}} {edit {утром висит>}} {edit {утром висит.}} {edit {утром висит, да}}}}
    }
}

cleanupTests
