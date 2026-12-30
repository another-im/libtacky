# A room's history after an absence has no gaps (the report of 2026-12-09:
# discuss@conference.another.im on a PC back after eight hours, its history
# torn -- the phone's own messages and what was said around them missing --
# after a fresh bind followed by a resume every 20-60 s for eight minutes).
#
# Two ways the room's archive went unread:
#
#   * The account follows the room over MUC/Sub (ejabberd). The service
#     sends and archives a subscriber's events only while no device of the
#     account is an occupant, so our own archive holds a few rows of the
#     absence -- those said while the phone was not in the room. The
#     account's walk files them in the room's chat before the room is
#     joined again, and the room's walk, after the chat's newest stored
#     row, started above everything said while the phone was in.
#   * A stream that drops and resumes keeps the rooms joined: no <Joined>
#     asks a room's archive again, and the peek or walk the drop cut was
#     never asked again on that session.
#
# ejabberd only for the first (MUC/Sub); the second runs wherever rooms are
# archived. The PC is the `tacky` account of mucsb, dialling through a
# FlakyProxy (test_flaky_send.tcl's) whose `kill` cuts the link; the phone
# is a second libtacky client of mucsb beside it (test_muc_ghost.tcl's
# twin); mucsa owns the room and talks in it. The peek's margin and the
# walk's page are shortened so a few seconds and a hundred messages stand
# for the hours and the pages (tacky_message AnchorMarginUs,
# ForwardPageMax). GAPS_MATCH (LIBTACKY_RUN_ARGS="-e GAPS_MATCH=...") runs
# some of the cases.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
if {[info exists ::env(GAPS_MATCH)] && $::env(GAPS_MATCH) ne ""} {
    ::tcltest::configure -match $::env(GAPS_MATCH)
}

# A byte proxy between the PC and the server: `kill` cuts both sides, as a
# drop of the network; `conns` is how many connections it has accepted.
tacky::type GapsProxy {
    variable listenSock ""
    variable clientSock ""
    variable serverSock ""
    variable serverHost
    variable serverPort
    variable localPort 0
    variable conns 0

    constructor {shost sport} {
        set serverHost $shost
        set serverPort $sport
        set listenSock [socket -server [mymethod OnAccept] 0]
        set localPort [lindex [fconfigure $listenSock -sockname] 2]
    }

    method port {} { return $localPort }
    method conns {} { return $conns }

    method OnAccept {chan addr port} {
        if {$clientSock ne ""} { $self kill }
        incr conns
        set clientSock $chan
        set serverSock [socket $serverHost $serverPort]
        foreach s [list $clientSock $serverSock] {
            fconfigure $s -blocking 0 -buffering none -translation binary
        }
        fileevent $clientSock readable [mymethod Fwd clientSock serverSock]
        fileevent $serverSock readable [mymethod Fwd serverSock clientSock]
    }

    method Fwd {fromVar toVar} {
        set from [set $fromVar]
        set to [set $toVar]
        if {[catch {set data [read $from]}]} {
            $self kill
            return
        }
        if {$data ne ""} { catch {puts -nonewline $to $data; flush $to} }
        if {[eof $from]} { $self kill }
    }

    method kill {} {
        foreach sock {clientSock serverSock} {
            if {[set $sock] ne ""} {
                catch {fileevent [set $sock] readable {}}
                catch {close [set $sock]}
                set $sock ""
            }
        }
    }

    destructor {
        $self kill
        if {$listenSock ne ""} { catch {close $listenSock} }
    }
}

namespace eval ::test::catchup_gaps_int {

    variable HOST example.local
    variable TIMEOUT 30000
    variable OWNER mucsa@example.local
    variable ME mucsb@example.local
    variable ROOM ""
    variable CHAT ""
    variable PHONE ""
    variable proxy ""
    variable Seq 0
    variable Knobs {}
    variable Kills {}
    variable Started 0
    variable Resumes 0
    variable Tags {}

    proc settle {ms} {
        set v [namespace current]::_settled[incr [namespace current]::Seq]
        after $ms [list set $v 1]
        vwait $v
        unset $v
    }

    proc waitUntil {script {ms 30000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc pc {} { variable ME; tacky client $ME }
    proc owner {} { variable OWNER; tacky client $OWNER }

    # The phone: another session of mucsb outside tacky's account table,
    # with a store of its own, dialling the server straight.
    proc twin {resource} {
        variable HOST
        set c [tacky_client [namespace current]::phone[incr [namespace current]::Seq] \
            -username mucsb -password mucsbpass -host $HOST -resource $resource \
            -owner ::tacky -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $c connect
        waitUntil {[jid resource [$c cget -jid]] ne "" && [$c conn isReady]}
        return $c
    }

    # How many rows of the room's chat in $c's store read $body: all of
    # the store's, where a page stops at a hole.
    proc count {c body} {
        variable CHAT
        set n 0
        foreach row [$c message messagestore rows] {
            if {[dict get $row chat_jid] eq $CHAT && [dict get $row kind] eq "message"
                    && [dict get $row body] eq $body} { incr n }
        }
        return $n
    }

    # $c says $body in the room and the room has taken it.
    proc says {c body} {
        variable CHAT
        variable TIMEOUT
        $c message send -chat $CHAT -body $body
        waitUntil {[::test::catchup_gaps_int::count $c $body] == 1
            && [dict get [lindex [lmap r [$c message messagestore rows] {
                    if {[dict get $r body] ne $body} continue
                    set r
                }] 0] server_status] eq ""} $TIMEOUT
    }

    proc joined {c} {
        variable ROOM
        expr {![catch {$c muc is_joined -jid $ROOM} j] && $j}
    }

    proc join {c nick} {
        variable ROOM
        variable TIMEOUT
        $c muc join -jid $ROOM -nick $nick
        waitUntil {[::test::catchup_gaps_int::joined $c]} $TIMEOUT
    }

    proc leave {c} {
        variable ROOM
        variable TIMEOUT
        $c muc leave -jid $ROOM
        waitUntil {![::test::catchup_gaps_int::joined $c]} $TIMEOUT
    }

    # Whether $room says that it archives and not whose its ids are
    # (MongooseIM's): where its walk came to is kept there (roomwalks.tcl
    # RoomPlace), and is no walk left unfinished.
    proc unsaid {c room} { expr {[$c message stanzaids unsaid $room] eq "1"} }

    # The room's archive read through on $c: no sync of the room running
    # or in line, and no walk left unfinished.
    proc synced {c} {
        variable CHAT
        expr {![$c message Syncing $CHAT] && ![$c message RoomSyncing $CHAT]
            && ([$c message RoomFrontier $CHAT get] eq "" || [unsaid $c [regsub {\?join$} $CHAT {}]])}
    }

    proc holes {c} {
        variable CHAT
        llength [$c message messagestore hole list $CHAT]
    }

    # The peek looks $margin µs below the room's stored row, and a walk's
    # page holds $page results, until restoreKnobs.
    proc shorten {margin page} {
        variable Knobs
        set Knobs [list $::tacky_message::AnchorMarginUs $::tacky_message::ForwardPageMax]
        set ::tacky_message::AnchorMarginUs $margin
        set ::tacky_message::ForwardPageMax $page
    }

    proc restoreKnobs {} {
        variable Knobs
        if {![llength $Knobs]} return
        lassign $Knobs ::tacky_message::AnchorMarginUs ::tacky_message::ForwardPageMax
        set Knobs {}
    }

    # The link is cut at the room's $which-th sync starts of the PC from
    # now on (its peeks and walks: message <CatchupStarted> of the room's
    # chat), each cut a little into the sync.
    proc cutAt {which} {
        variable ME
        variable CHAT
        variable Kills
        variable Started
        variable Resumes
        variable Tags
        set Kills $which
        set Started 0
        set Resumes 0
        lappend Tags [tacky listen message <CatchupStarted> -acc $ME -jid $CHAT \
            [list apply {{argsL} {
                namespace eval ::test::catchup_gaps_int {
                    variable Started
                    variable Kills
                    variable proxy
                    incr Started
                    if {$Started in $Kills} { after 30 [list catch [list $proxy kill]] }
                }
            }}]]
    }

    proc setup {} {
        variable HOST
        variable ME
        variable OWNER
        variable ROOM
        variable CHAT
        variable proxy
        variable TIMEOUT
        server_tacky
        set proxy [GapsProxy [namespace current]::proxy [server_address] $::test::server::PORT]
        tacky account add -acc $OWNER -password mucsapass -domain $HOST -username mucsa
        tacky account add -acc $ME -password mucsbpass -domain $HOST -username mucsb \
            -port [$proxy port]
        [pc] conn configure -backoff {50 100 200 400}
        tacky account enable -acc $OWNER
        tacky account enable -acc $ME
        wait_events [list \
            [list message <CatchupDone> -acc $OWNER -jid ""] \
            [list message <CatchupDone> -acc $ME -jid ""]] $TIMEOUT
        set ROOM "gaps-[clock microseconds]@conference.example.local"
        set CHAT $ROOM?join
        set c [owner]
        $c muc join -jid $ROOM -nick owner
        wait_events [list [list muc <Joined> -acc $OWNER -jid $ROOM]] $TIMEOUT
        wait_call $c muc create_instant -jid $ROOM
    }

    proc cleanup {} {
        variable PHONE
        variable ME
        variable ROOM
        variable proxy
        variable Tags
        foreach t $Tags { catch {tacky unlisten $t} }
        set Tags {}
        restoreKnobs
        catch {wait_call [pc] mucsub unsubscribe -jid $ROOM}
        catch {wait_call [pc] bookmarks remove -jid $ROOM}
        catch {wait_call [owner] muc destroy_room -jid $ROOM}
        if {$PHONE ne ""} { catch {$PHONE destroy} }
        set PHONE ""
        server_tacky_destroy
        catch {$proxy destroy}
        set proxy ""
    }

    # The PC off the account and back on a fresh stream, its account's
    # archive read before anything else is done.
    proc pcOff {} {
        variable ME
        await [list conn <State> -acc $ME -state disconnected] {
            tacky account disable -acc $ME
        }
    }

    proc pcOn {} {
        variable ME
        await [list message <CatchupDone> -acc $ME -jid ""] {
            tacky account enable -acc $ME
        }
    }

    # Listen for the event $spec names, run $script, and wait for it.
    proc await {spec script} {
        variable TIMEOUT
        set v [namespace current]::_await[incr [namespace current]::Seq]
        set $v 0
        set tag [tacky listen {*}$spec [list apply {{v args} { set $v 1 }} $v]]
        try {
            uplevel 1 $script
            waitUntil {[set $v]} $TIMEOUT
        } finally {
            tacky unlisten $tag
            unset -nocomplain $v
        }
    }

    variable Run [clock microseconds]
    proc body {what} { variable Run; return "$what $Run" }

    test catchup-gaps-int-another-device-in-the-room-during-the-absence \
        {a PC following a room over MUC/Sub is away while the phone is in the room, out of it and in again: back, it holds everything the room said, the phone's own messages included, once each, with no hole left} \
        -constraints {withServer notProsody notMongoose notOpenfire} \
        -setup { ::test::catchup_gaps_int::setup } \
        -cleanup { ::test::catchup_gaps_int::cleanup } \
        -body {
            variable ROOM
            variable PHONE
            # A second between two messages stands for the hours: the peek
            # looks 200 ms below the room's stored row.
            shorten 200000 20
            set c [pc]
            wait_call $c mucsub subscribe -jid $ROOM -nick juliet
            join $c juliet
            set heard [body "heard in the room"]
            says [owner] $heard
            waitUntil {[::test::catchup_gaps_int::count [::test::catchup_gaps_int::pc] $heard] == 1}
            waitUntil {[::test::catchup_gaps_int::synced [::test::catchup_gaps_int::pc]]}
            pcOff
            settle 1200
            # The phone in the room: nothing of this reaches our archive.
            set PHONE [twin phone-[clock microseconds]]
            join $PHONE juliet
            set in1 {}
            for {set i 0} {$i < 30} {incr i} {
                lappend in1 [body "phone in, said $i"]
                says [owner] [lindex $in1 end]
            }
            set own1 [body "from the phone"]
            says $PHONE $own1
            # Nobody of ours in the room: this is the account's archive's.
            leave $PHONE
            settle 1200
            set out1 [body "nobody of ours in"]
            says [owner] $out1
            settle 1200
            # The phone in again.
            join $PHONE juliet
            set own2 [body "from the phone again"]
            says $PHONE $own2
            set in2 [body "phone in again"]
            says [owner] $in2
            $PHONE destroy
            set PHONE ""
            settle 1200
            set out2 [body "nobody of ours in again"]
            says [owner] $out2
            # Back: the account's archive first, then the room.
            pcOn
            waitUntil {[::test::catchup_gaps_int::count [::test::catchup_gaps_int::pc] $out2] == 1}
            join $c juliet
            waitUntil {[::test::catchup_gaps_int::synced [::test::catchup_gaps_int::pc]]} 60000
            set missing 0
            set doubled 0
            foreach b [concat [list $heard $own1 $out1 $own2 $in2 $out2] $in1] {
                set n [count $c $b]
                if {$n == 0} { incr missing }
                if {$n > 1} { incr doubled }
            }
            list $missing $doubled [holes $c]
        } -result {0 0 0}

    # The room bookmarked, as an app's rooms are: MongooseIM (to 6.13.0)
    # puts a resumed stream out of its rooms (the unavailable presence, 110,
    # behind <resumed/>: the old stream's process ends "resumed" and the room
    # takes that for the occupant leaving), and the bookmark joins it again,
    # with the room's catch-up taken up where the cut left it.
    test catchup-gaps-int-link-cut-during-the-rooms-catch-up \
        {a PC back in a room after 130 messages (a peek and seven pages of walk) on a link cut three times during the room's catch-up, each cut resumed: it holds every message once, with no hole and no walk left unfinished} \
        -constraints withServer \
        -setup { ::test::catchup_gaps_int::setup } \
        -cleanup { ::test::catchup_gaps_int::cleanup } \
        -body {
            variable ROOM
            variable proxy
            shorten 200000 20
            set c [pc]
            join $c juliet
            set heard [body "heard before the absence"]
            says [owner] $heard
            waitUntil {[::test::catchup_gaps_int::count [::test::catchup_gaps_int::pc] $heard] == 1}
            waitUntil {[::test::catchup_gaps_int::synced [::test::catchup_gaps_int::pc]]}
            pcOff
            settle 1200
            set said {}
            for {set i 0} {$i < 130} {incr i} {
                lappend said [body "while away $i"]
                says [owner] [lindex $said end]
            }
            pcOn
            # What the join's stream had to say is acked before the cuts
            # (the sign-in alone is past the server's byte window).
            waitUntil {[dict get [[::test::catchup_gaps_int::pc] conn status] unacked] == 0}
            set dials [$proxy conns]
            # The peek, the walk after the first resume's peek, and the
            # walk after the second's.
            cutAt {1 3 5}
            $c bookmarks item -jid $ROOM -autojoin 1 -nick juliet
            waitUntil {[$::test::catchup_gaps_int::proxy conns] >= $dials + 3
                && [[::test::catchup_gaps_int::pc] conn isReady]
                && [::test::catchup_gaps_int::joined [::test::catchup_gaps_int::pc]]
                && [::test::catchup_gaps_int::synced [::test::catchup_gaps_int::pc]]} 90000
            # Of a room that does not say whose its ids are (MongooseIM's) a
            # hole alone says that the walk is not through (synced).
            catch {waitUntil {[::test::catchup_gaps_int::holes [::test::catchup_gaps_int::pc]] == 0}}
            set missing 0
            set doubled 0
            foreach b [concat [list $heard] $said] {
                set n [count $c $b]
                if {$n == 0} { incr missing }
                if {$n > 1} { incr doubled }
            }
            list $missing $doubled [holes $c] [joined $c]
        } -result {0 0 0 1}
}
