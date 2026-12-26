# XEP-0261: the file inside the stream, a block at a time.

tacky::type tacky_jinglefile_inband {
    option -client -readonly yes
    # The file module.
    option -facade -readonly yes
    # Its sessions (sessions.tcl).
    option -sessions -readonly yes

    variable client
    variable facade
    variable sessions

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set facade $options(-facade)
        set sessions $options(-sessions)
    }

    destructor { cancel_instance_timers $selfns }

    # -- the face of a transport (switching.tcl) --------------------------------

    method here {} {
        return [expr {![catch {$client ibb info type}]}]
    }

    method takes {content} {
        set node [xsearch $content transport -ns $::tacky_jinglefile::NS_IBB -get node]
        expr {$node ne "" && [xsearch $node -get @sid] ne "" && [$self here]}
    }

    method take {jingle from content seal} {
        set node [xsearch $content transport -ns $::tacky_jinglefile::NS_IBB -get node]
        list ok [list ibb_sid [xsearch $node -get @sid] \
            ibb_block [ibb_answer_block [xsearch $node -get @block-size] $::tacky_jinglefile::IBB_BLOCK]]
    }

    method offer {sid how} {
        $sessions set $sid ibb_sid [$sessions NewSid]
        # A file we ask for: the peer opens the stream.
        if {[$sessions get $sid direction] eq "recv"} {
            $self IbbStartReceiving $sid
            if {![$sessions holds $sid]} return
        }
        if {$how eq "initiate"} {
            $sessions set $sid content_name file
            $facade ShipInitiate $sid [$self IbbTransportNode $sid]
        } else {
            $facade ShipReplace $sid [$self IbbTransportNode $sid]
        }
    }

    # The handler first, so the peer's <open/> that follows the accept is
    # expected; then the accept, echoing its transport. A file we hold
    # (asked for again) goes once the accept is acknowledged (answered).
    method answer {sid how} {
        if {[$sessions get $sid direction] eq "recv"} {
            $self IbbStartReceiving $sid
            if {![$sessions holds $sid]} return
        }
        if {$how eq "accept"} {
            $facade ShipAccept $sid [$self IbbTransportNode $sid]
        } else {
            $facade SendTransportVerdict $sid $how [$self IbbTransportNode $sid]
        }
    }

    # The sender opens the stream: we for an offer; for our request the
    # responder, whose <open/> the handler awaits.
    method accepted {sid jingle from} {
        $self TakeIbbBlockSize $sid $jingle
        $sessions set $sid state connecting
        if {[$sessions get $sid direction] eq "send"} { $self IbbStartSending $sid }
    }

    method answered {sid} {
        if {[$sessions get $sid direction] eq "send" && [$sessions get $sid state] eq "connecting"} {
            $self IbbStartSending $sid
        }
    }

    method drop {sid} {
        set s [$sessions get $sid]
        if {[dict get $s ibb_sid] eq "" || ![$self here]} return
        if {[dict get $s direction] eq "send" && [dict get $s state] ni {flushing done}} {
            catch {$client ibb close -sid [dict get $s ibb_sid]}
        }
        catch {$client ibb forget -sid [dict get $s ibb_sid]}
    }

    # -- the stream -----------------------------------------------------------

    method IbbStartReceiving {sid} {
        set s [$sessions get $sid]
        if {![$self here]} {
            $sessions Fail $sid "no IBB in this build" unsupported-transports 0
            return
        }
        # Only the session's peer may open the stream, and a sid another
        # session's stream already holds is refused rather than taken over.
        if {[catch {$client ibb handler -sid [dict get $s ibb_sid] \
                -peer [dict get $s peer] -command [mymethod OnIbbEvent $sid]} err]} {
            # Not ours to forget on the way out: it is the other session's.
            $sessions set $sid ibb_sid ""
            $sessions Fail $sid $err failed-transport 0
        }
    }

    # XEP-0261 §2: the responder may answer a smaller block-size than the
    # one offered, and the initiator then opens with that one. A larger one,
    # or none, leaves ours.
    method TakeIbbBlockSize {sid jingle} {
        set ibb [xsearch $jingle content transport -ns $::tacky_jinglefile::NS_IBB -get node]
        if {$ibb eq ""} return
        set bs [xsearch $ibb -get @block-size]
        if {[::tacky::xmpp::isint $bs] && $bs >= 1 && $bs < [$sessions get $sid ibb_block]} {
            $sessions set $sid ibb_block $bs
        }
    }

    method IbbTransportNode {sid} {
        set s [$sessions get $sid]
        return [j transport -ns $::tacky_jinglefile::NS_IBB -block-size [dict get $s ibb_block] -sid [dict get $s ibb_sid]]
    }

    method IbbStartSending {sid} {
        set s [$sessions get $sid]
        if {![$self here]} {
            $sessions Fail $sid "no IBB in this build" failed-transport 1
            return
        }
        if {[catch {$facade OpenWire $sid} err]} {
            $sessions Fail $sid "cannot read the file: $err" failed-application 1
            return
        }
        $client ibb open -to [dict get $s peer] -sid [dict get $s ibb_sid] \
            -block-size [dict get $s ibb_block] -command [mymethod OnIbbOpened $sid] \
            -events [mymethod OnIbbOutEvent $sid]
    }

    # The receiver closed the stream we send on: done when every byte went
    # (its word follows), a transport that died when not.
    method OnIbbOutEvent {sid event args} {
        if {![$sessions holds $sid] || $event ne "close"} return
        if {[$sessions get $sid state] ne "active"} return
        $facade OnTransportFailed $sid "IBB closed by the peer"
    }

    # ibb's -command answers `ok` or `err REASON`.
    method OnIbbOpened {sid result {reason ""}} {
        if {![$sessions holds $sid]} return
        if {$result ne "ok"} {
            $sessions Fail $sid "IBB open refused: $reason" failed-transport 1
            return
        }
        $sessions set $sid state active
        $sessions ArmStallTimer $sid
        $self IbbSendNext $sid
    }

    # One block in flight at a time: the IQ result is the ack.
    method IbbSendNext {sid} {
        set chunk [$facade feed $sid [$sessions getor $sid ibb_block 0]]
        if {![string length $chunk]} return
        set s [$sessions get $sid]
        if {[catch {$client ibb send -sid [dict get $s ibb_sid] -bytes $chunk \
                -command [mymethod OnIbbSent $sid [string length $chunk]]} err]} {
            $facade OnTransportFailed $sid "IBB: $err"
        }
    }

    method OnIbbSent {sid n result {reason ""}} {
        if {![$sessions holds $sid]} return
        if {$result ne "ok"} {
            $sessions Fail $sid "IBB block refused: $reason" connectivity-error 1
            return
        }
        if {![$facade gone $sid $n]} { $self IbbSendNext $sid }
    }

    method OnIbbEvent {sid event args} {
        if {![$sessions holds $sid]} return
        set s [$sessions get $sid]
        switch -- $event {
            open  {
                $client ibb accept -sid [dict get $s ibb_sid]
                $sessions set $sid state active
                $sessions ArmStallTimer $sid
            }
            data  { $facade OnBytes $sid [dict get $args -bytes] }
            close {
                if {[dict get $s state] ni {complete done verifying}} {
                    $facade OnTransportFailed $sid "IBB closed early"
                }
            }
            error { $facade OnTransportFailed $sid "IBB: [dict getdef $args -reason error]" }
        }
    }

    # Every byte went (bytes.tcl, flushing already): the stream is closed.
    method finish {sid} { catch {$client ibb close -sid [$sessions get $sid ibb_sid]} }
}
namespace eval ::tacky_jinglefile_inband { namespace path [list ::tacky_jinglefile {*}[namespace path]] }

# The block-size a responder answers an offered one with (XEP-0261 §2): the
# offer when XEP-0047 allows it, 65535 for a larger one (a responder may
# answer smaller), the default for none or nonsense.
proc ibb_answer_block {offered default} {
    if {![::tacky::xmpp::isint $offered] || $offered < 1} { return $default }
    return [expr {min($offered, 65535)}]
}
