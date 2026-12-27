if 0 {
    tacky_message_roompace - how fast a room takes our messages: the message
    module's part `roompace`.

    A room may take one message at a time: ejabberd (min_message_interval, a
    message shaper) keeps one of ours back until its time and answers each
    further one meanwhile with an error of type wait, resource-constraint.
    Prosody's mod_muc_limits answers so, policy-violation, what is past its
    rate (the whole room's: a lone one too), and keeps nothing. A refused one
    was not taken. It waits again (message RoomSaysWait) and goes after a
    pause, doubled at each refusal, PauseFirstMs to PauseMostMs, until the
    room shows one.

    From then on, until nothing was sent or refused there for KeptMs, what we
    send to that room goes one by one: the next once the room has shown the
    last, or EchoMs after it. As the room shows one when it is ready for
    another, that costs no refusal on ejabberd. The order is that of the
    held rows (message HeldBefore, FlushHeld) and of the changes (changes.tcl
    pump).

    A room that refused so for GiveUpMs and took nothing of ours meanwhile
    fails what it refuses next. In memory: a room not known here is written
    to as any, and says so again.

    The face:
      holds CHAT           whether what is written to it now has to wait
      over CHAT            whether it has said so for too long
      refused CHAT ID      it said so of ID, which waits again or has failed
      wrote CHAT ID        ID goes out to it
      shown CHAT ID KNOWN  it shows ID as ours; KNOWN: a line this process sent
      down, resumed        the stream went, came back
}

tacky::type tacky_message_roompace {
    option -client -readonly yes
    option -message -readonly yes

    variable message

    typevariable PauseFirstMs 1000
    typevariable PauseMostMs 60000
    typevariable EchoMs 15000
    typevariable KeptMs 120000
    typevariable GiveUpMs 600000

    # chat -> {next, before which nothing goes, ms; out, the id gone last and
    # not shown yet; pause, the next one's; since, the first refusal after
    # which it took nothing; last, when anything went or was refused; timer}.
    # Only rooms that refused a message of ours are here.
    variable Rooms {}

    constructor {args} {
        $self configurelist $args
        set message $options(-message)
    }
    destructor { $self down }

    method known {chatJid} {
        if {![dict exists $Rooms $chatJid]} { return 0 }
        if {[tacky::clock milliseconds] - [dict get $Rooms $chatJid last] <= $KeptMs} { return 1 }
        tacky::clock after cancel [dict get $Rooms $chatJid timer]
        dict unset Rooms $chatJid
        return 0
    }

    method holds {chatJid} {
        expr {[$self known $chatJid] && [$message IsLive]
            && [tacky::clock milliseconds] < [dict get $Rooms $chatJid next]}
    }

    method over {chatJid} {
        if {![$self known $chatJid]} { return 0 }
        set since [dict get $Rooms $chatJid since]
        expr {$since ne "" && [tacky::clock milliseconds] - $since >= $GiveUpMs}
    }

    method refused {chatJid id} {
        set now [tacky::clock milliseconds]
        set over [$self over $chatJid]
        if {![$self known $chatJid]} {
            dict set Rooms $chatJid [dict create next 0 out "" pause $PauseFirstMs since "" last $now timer ""]
        }
        dict with Rooms $chatJid {
            if {$since eq ""} { set since $now }
            set last $now
            # Of several refused at once the first counts.
            if {$out eq $id || $now >= $next} {
                set out ""
                set next [expr {$now + ($over ? $PauseFirstMs : $pause)}]
                set pause [expr {min(2 * $pause, $PauseMostMs)}]
            }
        }
        $self Arm $chatJid
    }

    method wrote {chatJid id} {
        if {![$self known $chatJid] || ![$message IsLive]} return
        set now [tacky::clock milliseconds]
        dict set Rooms $chatJid out $id
        dict set Rooms $chatJid last $now
        dict set Rooms $chatJid next [expr {$now + $EchoMs}]
        $self Arm $chatJid
    }

    method shown {chatJid id known} {
        if {![$self known $chatJid]} return
        set out [dict get $Rooms $chatJid out]
        if {$out ne $id && ($out ne "" || !$known)} return
        dict set Rooms $chatJid [dict merge [dict get $Rooms $chatJid] \
            [dict create out "" next 0 pause $PauseFirstMs since ""]]
        $self Arm $chatJid
    }

    method down {} {
        dict for {chatJid r} $Rooms {
            tacky::clock after cancel [dict get $r timer]
            dict set Rooms $chatJid [dict merge $r [dict create out "" next 0 timer ""]]
        }
    }
    method resumed {} { foreach chatJid [dict keys $Rooms] { $self Arm $chatJid } }

    # What waits goes at `next`, never inside the event that said so.
    method Arm {chatJid} {
        tacky::clock after cancel [dict get $Rooms $chatJid timer]
        set ms [expr {max([dict get $Rooms $chatJid next] - [tacky::clock milliseconds], 0)}]
        dict set Rooms $chatJid timer [tacky::clock after $ms [mymethod Go $chatJid]]
    }

    method Go {chatJid} {
        if {![dict exists $Rooms $chatJid]} return
        dict set Rooms $chatJid timer ""
        dict set Rooms $chatJid out ""
        if {![$message IsLive]} return
        $message followups paced $chatJid
        $message FlushHeld $chatJid
    }
}
