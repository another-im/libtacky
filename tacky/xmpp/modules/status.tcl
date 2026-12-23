# tacky_status - one status per person, as every XMPP client can see it.
#
# tacky status set -acc $acc ?-emoji E? ?-text T? ?-expires US?
#     Our one status: an emoji, a text or both. It goes out as our XEP-0107
#     mood <undefined/> with <text>E T</text> (mood.tcl: the XEP's value for
#     a mood its list does not name, so no element of our own), which every
#     device of ours learns from the PEP notification and mirrors into its
#     presence <status/> (presencemod.tcl, follow_mood): Gajim,
#     Conversations, Monal, Movim and converse.js read only presence
#     statuses, and they see it on whichever of our devices they look at.
#     This device's presence goes back to following the mood if an explicit
#     status had stopped it. -emoji is one emoji (no letters, digits or
#     spaces but a keycap's, at most MaxEmoji characters); -expires as mood set's. Answers
#     "" once the server has it.
# tacky status clear -acc $acc
#     Take it back (an empty <mood/>); the presence status empties with it.
# tacky status get -acc $acc -jid $bareJid
#     -> {jid emoji text source expires}: the one status to show for a JID:
#        their mood (its text, else its value in words), else their
#        activity's (XEP-0108), both source "pep"; else, for a contact, the
#        presence <status/> of the first of their online devices that has
#        one, in the order of last use (an online device that is not idle,
#        then the idle ones from the most recently used, then by show:
#        chat, available, away, xa, dnd), source "presence"; for us our
#        explicit presence status; else all "" (no status: a front end says
#        Online or Last seen). A leading emoji token is split into `emoji`.
#
# tacky listen status <Changed> -acc $acc $command
#     -jid -emoji -text -source -expires: the one status of a JID moved
#     (from their mood, activity or presence); said once per change.
#
# Nothing here is sent or stored of its own: the mood, activity and
# presence modules keep what this reads.

tacky::type tacky_status {
    # An emoji token is at most this many characters (a family or a flag
    # with its joiners and selectors is under it).
    typevariable MaxEmoji 16
    # The order of shows between devices equally recent.
    typevariable ShowRank {chat 0 available 1 away 2 xa 3 dnd 4}

    variable client
    # bare JID -> the last {emoji text source expires} said for it.
    variable Said -array {}

    option -client -readonly yes

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client bus subscribe $self mood:<Changed> [mymethod OnPep]
        $client bus subscribe $self activity:<Changed> [mymethod OnPep]
        $client bus subscribe $self presence:<Changed> [mymethod OnPresence]
        $client bus subscribe $self presence:<Own> [mymethod OnOwn]
    }

    destructor {
        catch {$client bus unsubscribe $self}
    }

    # -- setting ------------------------------------------------------------

    method set {args} {
        set emoji [string trim [dict getdef $args -emoji ""]]
        set text [string trim [dict getdef $args -text ""]]
        if {$emoji ne "" && ![IsEmoji $emoji]} {
            error "status set: -emoji must be one emoji, got \"$emoji\""
        }
        set line [string trim "$emoji $text"]
        if {$line eq ""} {
            error "status set: give -emoji, -text or both (`status clear` takes a status back)"
        }
        set mood [list -text $line]
        if {[dict exists $args -expires]} { lappend mood -expires [dict get $args -expires] }
        if {[dict exists $args -command]} { lappend mood -command [dict get $args -command] }
        # A refusal of the mood under it names this method (tacky_onerror).
        lappend mood -onerror [tacky_onerror $client status set \
            [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $client mood set {*}$mood
        $self Follow
    }

    method clear {args} {
        set mood {}
        if {[dict exists $args -command]} { lappend mood -command [dict get $args -command] }
        # A refusal of the mood under it names this method (tacky_onerror).
        lappend mood -onerror [tacky_onerror $client status clear \
            [dict getdef $args -command ""] [dict getdef $args -onerror ""]]
        $client mood clear {*}$mood
        $self Follow
    }

    # This device's presence status follows the mood again, so what was set
    # here goes out in its <status/> as it does from our other devices.
    method Follow {} {
        if {[catch {$client presence own} own]} return
        if {![dict get $own follow_mood]} {
            $client presence set -follow_mood 1
        }
    }

    # -- reading ------------------------------------------------------------

    tackymethod get {args} {
        $self Compute [jid norm [jid bare [dict get $args -jid]]]
    }

    # The line a list row shows: the emoji and the text as published, ""
    # for none (chatlist.tcl).
    method line {jid} {
        set st [$self Compute [jid norm [jid bare $jid]]]
        string trim "[dict get $st emoji] [dict get $st text]"
    }

    # The bare JIDs `line` may say anything of but "": those with a mood
    # or an activity kept, with a device online, and our own.
    method Holders {} {
        list {*}[$client mood Holders] {*}[$client activity Holders] \
            {*}[$client presence OnlineJids] [$client bare]
    }

    method Compute {jid} {
        set line ""
        set source ""
        set expires 0
        if {![catch {$client mood get -jid $jid} m] && [dict get $m mood] ne ""} {
            if {[dict get $m text] ne ""} {
                set line [dict get $m text]
            } elseif {[dict get $m mood] ne "undefined"} {
                set line [string map {_ " "} [dict get $m mood]]
            }
            if {$line ne ""} {
                set source pep
                set expires [dict get $m expires]
            }
        }
        if {$line eq "" && ![catch {$client activity get -jid $jid} a]
                && [dict get $a activity] ne ""} {
            set line [dict get $a text]
            if {$line eq ""} {
                set word [dict get $a specific]
                if {$word in {"" other}} { set word [dict get $a activity] }
                set line [string map {_ " "} $word]
            }
            set source pep
            set expires [dict get $a expires]
        }
        if {$line eq ""} {
            set expires 0
            if {$jid eq [$client bare]} {
                if {![catch {$client presence own} own] && ![dict get $own follow_mood]} {
                    set line [string trim [dict get $own explicit_status]]
                }
            } else {
                set line [$self DeviceStatus $jid]
            }
            if {$line ne ""} { set source presence }
        }
        lassign [SplitEmoji $line] emoji text
        dict create jid $jid emoji $emoji text $text source $source expires $expires
    }

    # The <status/> of the first online device of $jid that has one, by
    # last use.
    method DeviceStatus {jid} {
        if {[catch {$client presence resources -jid $jid} all]} { return "" }
        set rows {}
        dict for {res r} $all {
            set show [dict get $r show]
            if {![dict exists $ShowRank $show]} continue
            set idle [dict get $r idle_since]
            lappend rows [list [expr {$idle > 0}] [expr {-$idle}] \
                [dict get $ShowRank $show] $res [CleanLine [dict get $r status]]]
        }
        foreach r [lsort -index 0 -integer [lsort -index 1 -integer \
                [lsort -index 2 -integer [lsort -index 3 $rows]]]] {
            if {[lindex $r 4] ne ""} { return [lindex $r 4] }
        }
        return ""
    }

    # A peer's presence <status/> as one line (the final audit of
    # 2026-10-27, L10): controls and the invisible format characters that
    # could reverse or hide text taken out, as vcardmap::Clean does for a
    # profile, and cut at MaxText characters, mood text's cap.
    typevariable MaxText 1024
    proc CleanLine {s} {
        set s [regsub -all {[\x00-\x1f\x7f-\x9f]+} $s " "]
        set s [regsub -all {[\u00ad\u061c\u180e\u200b-\u200f\u202a-\u202e\u2060-\u2064\u2066-\u206f\ufeff\ufff9-\ufffb]+} $s ""]
        string range [string trim $s] 0 [expr {$MaxText - 1}]
    }

    # A leading emoji token apart from the text: {emoji text}.
    proc SplitEmoji {line} {
        set line [string trim $line]
        if {[regexp {^(\S+)(?:\s+(.*))?$} $line -> head rest] && [IsEmoji $head]} {
            return [list $head [string trim $rest]]
        }
        list "" $line
    }

    # One emoji token: no letters, digits or spaces, short, and with at
    # least one pictographic character (U+2190 and up outside the
    # punctuation and CJK blocks, or a symbol of the older ranges) or a
    # keycap (a digit, # or *, U+FE0F maybe, U+20E3), whose digit is part
    # of the emoji, not a word.
    proc IsEmoji {s} {
        if {$s eq "" || [string length $s] > $MaxEmoji} { return 0 }
        set rest [regsub -all {[0-9#*]\uFE0F?\u20E3} $s ""]
        if {[regexp {[[:alnum:][:space:]]} $rest]} { return 0 }
        if {$rest ne $s} { return 1 }
        foreach ch [split $s ""] {
            set cp [scan $ch %c]
            if {$cp >= 0x1F000 || ($cp >= 0x2190 && $cp <= 0x2BFF)
                    || $cp in {0xA9 0xAE 0x203C 0x2049 0x2122 0x2139 0x3030 0x303D 0x3297 0x3299}} {
                return 1
            }
        }
        return 0
    }

    # -- announcing ---------------------------------------------------------

    method OnPep {args} {
        set jid [dict getdef $args -jid ""]
        if {$jid ne ""} { $self Announce [jid norm [jid bare $jid]] }
    }

    method OnPresence {args} {
        if {[dict getdef $args -action ""] eq "clear"} {
            # Every device went with the session: the statuses read from
            # presence are gone.
            foreach jid [array names Said] {
                if {[dict get $Said($jid) source] eq "presence"} { $self Announce $jid }
            }
            return
        }
        set jid [dict getdef $args -jid ""]
        if {$jid ne ""} { $self Announce [jid norm [jid bare $jid]] }
    }

    method OnOwn {args} {
        $self Announce [$client bare]
    }

    method Announce {jid} {
        set st [$self Compute $jid]
        set now [dict remove $st jid]
        if {[info exists Said($jid)]} {
            if {$Said($jid) eq $now} return
        } elseif {[dict get $now source] eq ""} {
            return
        }
        if {[dict get $now source] eq ""} {
            unset Said($jid)
        } else {
            set Said($jid) $now
        }
        $client emit status <Changed> -jid $jid -emoji [dict get $now emoji] \
            -text [dict get $now text] -source [dict get $now source] \
            -expires [dict get $now expires]
    }
}
