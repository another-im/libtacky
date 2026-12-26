if 0 {
    tacky_muc_services - our server's room service, and a hidden room made there:
    the room module's part `services`.

    FindService asks the server's items for the first text conference that is
    no gateway, once a session; callers meanwhile wait for the one answer. An
    answer that was an error is not kept.
    CreateRoom joins a new room hidden, configures it, and only then hands it
    to its caller. One it could not set up is left.

    The face:
      CreateRoom -jid R -nick N ?-config {var value ..}? -command C -onerror E
      FindService -command C      C gets the service's JID, "" for none
      ServiceForget               the stream went
}

tacky::type tacky_muc_services {
    option -client -readonly yes
    option -muc -readonly yes

    variable client
    variable muc

    # Our server's MUC service, found once per session (FindService): its
    # JID once ServiceFound, and the callers waiting on the probe.
    variable ServiceJid ""
    variable ServiceFound 0
    variable ServiceWaiters {}
    # A probe that met an error reply (offline, the account disabled, the
    # server refusing) finds nothing for its waiters but leaves no answer
    # behind: the next caller asks again.
    variable ServiceProbeError 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set muc $options(-muc)
    }

    method CreateRoom {args} {
        array set opts {-jid "" -nick "" -config {} -command "" -onerror ""}
        array set opts $args
        set room [jid norm $opts(-jid)]
        set done [list $opts(-command) $opts(-onerror)]
        $muc JoinHidden -jid $room -nick $opts(-nick) -history {maxstanzas 0} \
            -command [mymethod OnCreateJoined $room $opts(-config) $done]
    }

    method OnCreateJoined {room config done result} {
        if {[dict exists $result error]} {
            $self CreateFailed $room $done "cannot enter: [dict get $result error]" 0
            return
        }
        if {![dict get $result created]} {
            $self CreateFailed $room $done "room already exists" 1
            return
        }
        $muc get_config -jid $room \
            -command [mymethod OnCreateForm $room $config $done] \
            -onerror [mymethod OnCreateNoForm $room $done]
    }

    method OnCreateNoForm {room done msg} {
        $self CreateFailed $room $done "no configuration form: $msg" 1
    }

    method OnCreateForm {room config done form} {
        if {$form eq ""} {
            $self CreateFailed $room $done "no configuration form" 1
            return
        }
        # Fields the service does not offer are skipped, not errors.
        $client iq request -type set -to $room \
            -command [mymethod OnCreateConfigured $room $done] \
            -payload [j query -ns http://jabber.org/protocol/muc#owner {
                j #as-is [::tacky::forms::serialize [::tacky::forms::apply $form $config]]
            }]
    }

    method OnCreateConfigured {room done stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            $self CreateFailed $room $done \
                "configuration refused: [dict get [stanza_error $stanza] condition]" 1
            return
        }
        $muc FetchRoomInfo $room
        lassign $done command
        if {$command ne ""} { {*}$command $room }
    }

    # A room we could not set up is left, so it does not linger half made.
    method CreateFailed {room done reason inRoom} {
        jlog warn "muc: $room: $reason"
        if {$inRoom} { $muc leave -jid $room }
        lassign $done command onerror
        if {$onerror ne ""} { {*}$onerror $reason }
    }

    # The server's items, each asked for its identity; the first that is a
    # text conference service and no gateway wins. Callers during the probe
    # wait for it.
    method FindService {args} {
        array set opts {-command ""}
        array set opts $args
        if {$ServiceFound} {
            {*}$opts(-command) $ServiceJid
            return
        }
        lappend ServiceWaiters $opts(-command)
        if {[llength $ServiceWaiters] > 1} return
        set ServiceProbeError 0
        $client iq request -type get -to [jid domain [$client cget -jid]] \
            -payload [j query -ns http://jabber.org/protocol/disco#items] \
            -command [mymethod OnServiceItems]
    }

    # The stream went: asked again on the next.
    method ServiceForget {} {
        set ServiceFound 0
        set ServiceJid ""
    }

    method OnServiceItems {stanza} {
        set items {}
        if {[xsearch $stanza -get @type] eq "error"} {
            set ServiceProbeError 1
        } elseif {[xsearch $stanza -get @type] eq "result"} {
            xsearch $stanza query item -script it {
                set ij [xsearch $it -get @jid]
                if {$ij ne "" && [jid valid $ij]} { lappend items $ij }
            }
        }
        $self ProbeService $items
    }

    method ProbeService {items} {
        if {![llength $items]} {
            $self ServiceResolved ""
            return
        }
        set items [lassign $items first]
        ::tacky::disco::ask $client $first [mymethod OnServiceInfo $first $items]
    }

    method OnServiceInfo {probed rest stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            set ServiceProbeError 1
        }
        # A gateway that serves its network's groups as rooms (tackygram's
        # conference/text beside gateway/telegram) is no place for our own.
        set says [InfoSays $stanza]
        if {[dict get $says text] && ![dict get $says gateway]} {
            $self ServiceResolved [jid norm $probed]
        } else {
            $self ProbeService $rest
        }
    }

    method ServiceResolved {jid} {
        set ServiceJid $jid
        set ServiceFound [expr {$jid ne "" || !$ServiceProbeError}]
        set waiters $ServiceWaiters
        set ServiceWaiters {}
        foreach cmd $waiters { {*}$cmd $jid }
    }
}

namespace eval ::tacky_muc_services { namespace path [list ::tacky_muc {*}[namespace path]] }
