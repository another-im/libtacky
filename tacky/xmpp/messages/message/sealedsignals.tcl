if 0 {
    tacky_message_sealedsignals - receipts (XEP-0184) and chat markers
    (XEP-0333) to a contact, sealed where they can be: the message module's
    part `sealedsignals`.

    A receipt or a marker has no body, and in a chat on OMEMO 2 it goes in
    the envelope as a message does, when our server and the contact's both
    say that they do not count such a payload as a message. While that is
    not known yet, or the chat's keys are not there, it is held, in memory,
    SignalHoldMs at most (tacky_message). Then
      the servers never said    it goes in the clear, as to any contact;
      the keys never came       it is dropped: the clear form would tell
                                the server what the envelope hides.
    In a chat set to OpenPGP it is never in the clear, whatever the servers
    say. A signal is not in the line of the chat's messages.

    The face:
      send CHAT CONTENT WRITE  CONTENT sealed is handed to
                               `$message {*}WRITE ENC`, ENC "" for the clear
                               form
      flushOf JID              keys came, or a switch turned: the held ones
                               of that chat are tried
      flush ?PEER?             the same, for every chat or PEER's
      up                       a new stream: the servers are asked anew
      form CHAT CONTENT        how it would go: {sealed ENC}, clear,
                               {wait disco|keys} or drop
      sealable CHAT            whether they go sealed there, as far as known

    Asked of the module, all of it for `form`: sealing openpgpChosen,
    sealing mode (what the chat is), sealing as, sealing sealerOf (who seals).

    Nothing of it is in the store.
}

tacky::type tacky_message_sealedsignals {
    option -client -readonly yes
    option -message -readonly yes

    variable client
    variable message

    # domain -> 1 or 0: whether its disco#info names SEALED_SIGNALS_FEATURE
    # (or its old name in OLD_HINTS), "" while asked; this stream's (OnReady
    # starts it over). form.
    variable Servers {}
    typevariable SEALED_SIGNALS_FEATURE https://ns.another.im/hints/0#sealed-signals
    typevariable MaxSealedSignalsSeen 1024
    # Signals held for a seal (send): {chatJid content write
    # deadline-ms} each, and the timer that gives up on them.
    variable Held {}
    variable Timer ""
    # >0 while flush runs: a signal it holds again leaves the
    # timer to the flush's end.
    variable Flushing 0

    constructor {args} {
        $self configurelist $args
        set client $options(-client)
        set message $options(-message)
    }

    destructor {
        if {$Timer ne ""} { tacky::clock after cancel $Timer }
    }

    # A fresh stream: a server's word on sealed signals is asked again.
    method up {} { set Servers {} }

    # How $content, a receipt or a marker, goes to $chatJid now:
    # {sealed ENC}, ENC the element; clear; {wait disco} or {wait keys}; drop.
    #
    # Sealed takes a one-to-one chat where every device reads OMEMO 2, and
    # both servers naming SEALED_SIGNALS_FEATURE: one that does not would
    # push for a receipt and count it as unread. A room, a room's private
    # chat, a device on 0.3 alone, a server not naming it: clear. What is not
    # known yet is waited for only in a chat known to be on OMEMO 2, else the
    # first receipt after every sign-in would go in the clear.
    #
    # A chat set to OpenPGP needs no word of a server (it pushes for a body
    # or for OMEMO's element, and here is neither), and is never clear.
    method form {chatJid content} {
        if {[$message sealing openpgpChosen $chatJid]} {
            if {![catch {$message sealing as openpgp encrypt_bodiless $chatJid $content} enc opts]} {
                return [list sealed $enc]
            }
            if {[lindex [dict getdef $opts -errorcode {}] 0] eq "TACKY_OMEMO_NOT_READY"} { return {wait keys} }
            jlog debug "message: a signal to $chatJid not sent: $enc"
            return drop
        }
        if {[IsMucChatJid $chatJid]} { return clear }
        set mode [$message sealing mode $chatJid chat]
        if {![Encrypts $mode]} { return clear }
        set ours [$self ServerTakes [jid domain [$client cget -jid]]]
        set theirs [$self ServerTakes [jid domain $chatJid]]
        if {$ours eq "0" || $theirs eq "0"} { return clear }
        if {[catch {$client [$message sealing sealerOf $chatJid] onV2 [jid bare $chatJid]} v2]} { set v2 0 }
        if {$ours eq "" || $theirs eq ""} { return [expr {$v2 ? {wait disco} : "clear"}] }
        if {[catch {$message sealing as $mode encrypt_bodiless [jid bare $chatJid] $content} enc opts]} {
            if {$v2 && [lindex [dict getdef $opts -errorcode {}] 0] eq "TACKY_OMEMO_NOT_READY"} {
                return {wait keys}
            }
            jlog debug "message: a signal to $chatJid in the clear: $enc"
            return clear
        }
        if {$enc eq ""} { return clear }
        return [list sealed $enc]
    }

    # Whether $chatJid is a chat on OMEMO 2 whose signals go sealed, both servers
    # having said that they take them and no device being on 0.3: form's
    # rules, nothing encrypted. 0 while any of it is not known.
    method sealable {chatJid} {
        if {[IsMucChatJid $chatJid] || [$message sealing openpgpChosen $chatJid]
                || [$message sealing mode $chatJid chat] ne "omemo"} { return 0 }
        if {[$self ServerTakes [jid domain [$client cget -jid]]] ne "1"
                || [$self ServerTakes [jid domain $chatJid]] ne "1"} { return 0 }
        if {[catch {$client omemo EnvelopeAlone $chatJid} alone]} { return 0 }
        return $alone
    }

    # A signal goes as form says, or is held until it can say: tried
    # again when keys or a server's answer come (flush), given up
    # on at $deadline, ms. Of more than MaxHeldSignals the oldest is given up
    # on first. WRITE is the module's method that writes it, given ENC, or
    # "" for the clear form.
    method send {chatJid content write {deadline ""}} {
        if {$deadline eq ""} { set deadline [expr {[tacky::clock milliseconds] + $::tacky_message::SignalHoldMs}] }
        set v [$self form $chatJid $content]
        switch -- [lindex $v 0] {
            sealed { $message {*}$write [lindex $v 1]; return }
            clear  { $message {*}$write ""; return }
            drop   return
        }
        set why [lindex $v 1]
        if {[tacky::clock milliseconds] >= $deadline} {
            $self GiveUp $chatJid $write $why
            return
        }
        lappend Held [list $chatJid $content $write $deadline $why]
        if {[llength $Held] > $::tacky_message::MaxHeldSignals} {
            lassign [lindex $Held 0] c - w - y
            set Held [lreplace $Held[set Held {}] 0 0]
            $self GiveUp $c $w $y
        }
        jlog debug "message: a signal to $chatJid held for the [expr {$why eq "keys" ? "keys" : "servers' answers"}]"
        # A flush arms the timer once when it is through (flush).
        if {!$Flushing} { $self ArmTimer }
    }

    method GiveUp {chatJid write why} {
        if {$why eq "disco"} {
            jlog debug "message: a signal to $chatJid in the clear: the servers did not say whether they take sealed ones"
            $message {*}$write ""
            return
        }
        # A warning, so a host at its default level sees why the peer got no
        # tick: no event says it, the hold is the library's.
        jlog warn "message: a receipt or marker to $chatJid not sent: the chat's keys did not come within ${::tacky_message::SignalHoldMs}ms, and it is never sent in the clear"
    }

    # The held signals tried again, those of $only's chat (a bare JID, as
    # SignalPeer has it) when given: news of one contact's keys says nothing
    # of another's, and each try is an encryption. The rest keep their places,
    # and one held again its own, so a chat's signals leave in their order.
    method flush {{only ""}} {
        set held $Held
        set Held {}
        incr Flushing
        try {
            foreach h $held {
                lassign $h chatJid content write deadline
                if {$only ne "" && [SignalPeer $chatJid] ne $only} {
                    lappend Held $h
                    continue
                }
                $self send $chatJid $content $write $deadline
            }
        } finally {
            incr Flushing -1
            # In the finally: a send that throws mid-flush leaves the
            # signals kept above held, and they need the timer as much.
            $self ArmTimer
        }
    }

    # The held signals of the chat of $jid (omemo's -jid, any form) tried
    # again; every one when $jid is our own account (our own devices' keys
    # go into every envelope) or not a JID.
    method flushOf {jid} {
        if {![llength $Held]} return
        set peer [SignalPeer $jid]
        if {$peer eq "" || $peer eq [SignalPeer [$client cget -jid]]} {
            $self flush
        } else {
            $self flush $peer
        }
    }

    # The hold's timer: due at the earliest deadline, while any is held.
    method ArmTimer {} {
        if {$Timer ne ""} { tacky::clock after cancel $Timer }
        set Timer ""
        if {![llength $Held]} return
        set due [tcl::mathfunc::min {*}[lmap h $Held { lindex $h 3 }]]
        set wait [expr {max(0, $due - [tacky::clock milliseconds])}]
        set Timer [tacky::clock after $wait [mymethod TimerFired]]
    }
    method TimerFired {} {
        set Timer ""
        $self flush
    }

    # 1 or 0, whether $domain named SEALED_SIGNALS_FEATURE on this stream; ""
    # while it is asked, which the first question does.
    method ServerTakes {domain} {
        set domain [jid norm $domain]
        if {$domain eq ""} { return 0 }
        if {![dict exists $Servers $domain]} {
            while {[dict size $Servers] >= $MaxSealedSignalsSeen} {
                DropOldestKey Servers
            }
            dict set Servers $domain ""
            if {[catch {$client disco ask $domain \
                    -command [mymethod OnServerInfo $domain]} err]} {
                jlog debug "message: disco#info of $domain for sealed signals not asked: $err"
                dict unset Servers $domain
                return 0
            }
        }
        return [dict getdef $Servers $domain ""]
    }
    method OnServerInfo {domain stanza} {
        set ok 0
        if {[xsearch $stanza -get @type] eq "result"} {
            foreach f [xsearch $stanza query feature] {
                if {[xsearch $f -get @var] in [list $SEALED_SIGNALS_FEATURE \
                        [dict get $::tacky_message::OLD_HINTS sealed-signals]]} { set ok 1 }
            }
        }
        dict set Servers $domain $ok
        if {[llength $Held]} { $self flush }
    }
}
# The module's own procs by their bare names, as its methods call them.
namespace eval ::tacky_message_sealedsignals { namespace path [list ::tacky_message {*}[namespace path]] }

# The bare JID, normalised, of a chat or of an event's -jid, for telling whether the
# event is about the chat; "" for none or no JID.
proc SignalPeer {jid} {
    if {$jid eq "" || [catch {jid norm [jid bare $jid]} bare]} { return "" }
    return $bare
}
