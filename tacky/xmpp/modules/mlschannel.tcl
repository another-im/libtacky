# tacky_mls_channel - MLS in a MUX text channel with the service as
# Delivery Service (https://ns.another.im/mls/1, docs/protocol/mls-1.md;
# the MUX design §9 and its MLS addendum), since 1.3.0-rc1. The mls
# module's `-ds service` profile: tacky_mls makes one of these and hands it
# every channel's business (status, members, join, leave, what goes out to
# a channel and what comes from one).
#
# Where mls/0 (mls.tcl) runs a group beside an ordinary XEP-0045 room and
# orders commits by "whoever speaks next", here the channel's service
# orders them: a commit is an IQ answered with one verdict per epoch, the
# service keeps the group's public state (GroupInfo and ratchet tree) and
# serves it, fans every handshake and application message out as a
# bodyless groupchat from the channel's bare JID, in its own order, into
# the channel's archive, and is the group's one external sender, for
# Remove proposals only. An MLS channel has no XEP-0045 face: no presence
# join, no MUC/Sub; its chat is still ${channel}?join, filed the way a MIX
# channel's is (message.tcl MlsChannel).
#
# A device joins by an external commit from the GroupInfo the service
# serves (§7); before that it checks the whole tree (§8): every leaf's
# credential bound to its OMEMO identity (tacky_mls Classify), the
# GroupInfo's signer a vouched leaf, the group's external_senders exactly
# the service's published one. A leaf that does not check is unvouched:
# nothing is sent to a group holding one (the channel shows compromised),
# and the service is asked to remove it (<remove reason='unvouched'/>).
# Every commit applied is checked again the same way, its committer
# included. A device leaves by a SelfRemove proposal.
#
# Order. Live messages and the archive's are applied in the archive's
# order: the module walks the channel's archive forward from the last
# message it applied (`after`, kept), a page at a time, and a live message
# that comes while a walk runs waits for it. A commit or proposal this
# device cannot apply because it is past its epoch means the device missed
# something: it walks; one it cannot apply because the group moved on
# without it (a stale epoch, or its own leaf removed) makes it join again.
#
# State per channel (module store key `channels`): group (base64 group
# id), sender (base64 external sender), max, history, hfm (history from
# members), state, joined (the epoch it joined at), after (the archive id
# it applied up to), removed (1 once the group put it out).
#
# Called by tacky_mls (mls.tcl):
#   $ds IsChannel J          1 for a channel known to be MLS
#   $ds Handles J            1 for a channel this module answers for
#   $ds OnMessage STANZA     the message chain: 1 when it was a channel's
#   $ds Decrypt NODE TS      an archived <mls xmlns=mls/1/> (message.tcl)
#   $ds Outgoing STANZA      a groupchat to a channel: sealed, or "" (held)
#   $ds Status J / Members J / Join J / Leave J / Info J
#   $ds LeafPinned JID DEV   an OMEMO key fetch for a leaf ended

tacky::type tacky_mls_channel {
    option -client -readonly yes
    option -mls -readonly yes

    typevariable NS https://ns.another.im/mls/1
    typevariable NS_INFO http://jabber.org/protocol/disco#info
    typevariable NS_MAM urn:xmpp:mam:2
    typevariable NS_MUX https://ns.another.im/mux/0
    typevariable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    typevariable NS_EVENT http://jabber.org/protocol/pubsub#event
    typevariable NODE_MESSAGES urn:xmpp:mucsub:nodes:messages
    # A voice channel's frame keys (mls-1 §12): <frame-key/> in an
    # application message of the voice channel's own group.
    typevariable NS_VOICE https://ns.another.im/mux/voice/0
    # How long a voice call waits for its channel's group to be ready.
    typevariable READY_WAIT_MS 20000
    # How often a join refused for its epoch (conflict) is tried again.
    typevariable JOIN_TRIES 5
    # The service's rate (mls-1 §10a): a retry after a conflict waits this
    # long at least, one refused for its rate BACKOFF_MS doubled each time.
    typevariable RETRY_MS 2000
    typevariable BACKOFF_MS 5000
    # The service's rates (mls-1 §10a), kept here so that no burst of ours
    # is refused: per service (a channel's domain),
    # handshakes (a commit, a proposal, a <remove/>) at most one per
    # RATE_GAP_MS and RATE_PER_MIN in RATE_WINDOW_MS, group-info reads
    # RATE_INFO_PER_MIN in it; a refusal for the rate (resource-constraint,
    # or any error of type wait) backs the queue off from RATE_BACKOFF_MS,
    # doubled each time up to RATE_BACKOFF_MAX_MS, jitter on top, and the
    # IQ goes again, up to RATE_TRIES times before its asker hears the
    # refusal.
    typevariable RATE_GAP_MS 2000
    typevariable RATE_PER_MIN 30
    typevariable RATE_INFO_PER_MIN 6
    typevariable RATE_WINDOW_MS 60000
    typevariable RATE_BACKOFF_MS 5000
    typevariable RATE_BACKOFF_MAX_MS 300000
    typevariable RATE_TRIES 6
    # An archive page.
    typevariable PAGE 50
    # A commit of ours the service did not answer in time is dropped.
    typevariable COMMIT_WAIT_MS 30000
    # The commit-needed hint (§5.4): every member may answer; each waits a
    # moment so that one, not all, commits: a random wait under
    # HINT_JITTER_MS, longer in a bigger group (one more HINT_JITTER_MS per
    # HINT_PER_LEAVES leaves), at most HINT_JITTER_MAX_MS (the A7 review's
    # M2); a hint that comes while the archive is walked waits for the walk.
    typevariable HINT_JITTER_MS 3000
    typevariable HINT_JITTER_MAX_MS 15000
    typevariable HINT_PER_LEAVES 20
    # Stanza ids applied, against a copy of one applied twice (live, then
    # the archive's), per channel.
    typevariable APPLIED_KEEP 512
    # A channel's leaves whose keys are being fetched are waited for this
    # long before the ones still unknown count as unvouched.
    typevariable PIN_WAIT_MS 10000
    # How long a message from a leaf not judged yet waits (A7 b).
    typevariable HOLD_MS 30000
    # A participant list that could not be read is asked again after this
    # long, doubled each time it fails again, up to MEMBERS_GAP_MAX_MS.
    typevariable MEMBERS_GAP_MS 5000
    typevariable MEMBERS_GAP_MAX_MS 600000
    # The participant list is read page by page (RSM; the service caps a
    # page at 250 rows): the page asked for, and how
    # many pages at most (a list longer than that is read as far as this).
    typevariable MEMBERS_PAGE 250
    typevariable MEMBERS_PAGES_MAX 400
    # How long a self-update of the group may wait (PCS, §5.3: daily),
    # and how often it is looked at while connected.
    typevariable DAY_MS 86400000
    typevariable TICK_MS 3600000

    variable client
    variable mls
    # channel -> its state (see the header)
    variable Channels {}
    # channel -> {stanza ...} sends waiting for the group or for trust
    variable Held {}
    # channel -> the walk running ({} when none), with the live messages
    # that came meanwhile
    variable Walks {}
    # channel -> {sid 1 ...}: archive ids applied this run
    variable Applied {}
    # channel -> what is in flight: join (a join running), commit (our
    # commit at the service)
    variable Busy {}
    # channel -> {leaf 1 ...} reported unvouched at the current epoch
    variable Reported {}
    # Messages this device sealed: sha256 hex -> {inside ID}
    variable Sent {}
    # channel -> after-id of a timer (commit-needed)
    variable Hints {}
    # The hourly look at the daily self-updates (Tick).
    variable TickId ""
    # N -> after-id of a one-off timer (Later), cancelled with the module.
    variable Timers {}
    variable TimerN 0
    # Messages opened: ciphertext sha256 hex -> {content JID DEV}, so the
    # same message seen again (live, then the archive's copy; a page read
    # twice) is the same row, never one that does not open (its keys are
    # spent).
    variable OpenedMsgs {}
    # channel -> {jids {JID 1 ...} since MS at MS asking 0|1 fails N timer
    # ID}: the channel's participant list (bare JIDs; an MLS channel is
    # non-anonymous, mls-1 §8), the membership a leaf's JID is checked
    # against; jids is set only once every page of a read is here (since:
    # when that read began, at: when it ended), and until then a JID not
    # seen is unknown, never unvouched (J2-N1).
    variable Members {}
    # channel,JID -> MS: when a leaf's JID was first missing from the list
    # (a whole list read after that without it makes the leaf unvouched).
    variable Absent {}
    # {service kind} -> {queue {ITEM ...} sent {MS ...} timer ID backoff MS
    # until MS}: the IQs waiting for the service's rate (Paced), kind
    # handshake or info; ITEM {c what payload command onsend tries gen}.
    variable Pace {}
    # "channel what" -> N: bumped when the channel's queued IQs of that
    # kind are dropped (Unqueue), so an answer to an older one is not sent
    # again.
    variable Gen {}
    # channel -> after-id: the wait for our commit's verdict, counted from
    # when the commit went on the wire.
    variable CommitTimers {}
    # Application messages opened from a leaf not judged yet (its OMEMO key
    # being fetched, its JID not in the list read so far): hash ->
    # {c node m sender key plain mam until}, shown or dropped once the
    # judgement settles, at most HOLD_MS later (A7 b).
    variable HeldMsgs {}
    # channel -> {occupant-id JID ...}: who the participant list says each
    # occupant is (a frame key names its sender by occupant id, §12.1).
    variable Occupants {}
    # channel -> {command ...}: who waits for the group to be ready (a
    # voice call, §12.4), told 1 once it is, 0 when it fails.
    variable Waiters {}
    # channel -> the service's words on the last refusal of our join (its
    # group-info read or external commit), until a join goes through: a
    # voice call that gave up waiting says them (JoinRefusal).
    variable Refused {}
    # channel -> {epoch devices} last said in a <ChannelStatus>: a commit
    # that leaves the state ready (someone joined or left) is said too, or
    # a host kept the old epoch and devices until it asked again.
    variable Told {}
    # channel -> {{JID FRAME-KEY} ...}: keys whose occupant id the list
    # read so far does not name, looked at again once it is read anew.
    variable KeysWaiting {}
    # channel -> {JID nick ...}: the participant list's nick for each JID
    # (a row's nick comes from its vouched JID).
    variable JidNicks {}
    # channel -> the epoch its disco#info said last.
    variable LastInfo {}
    # channel -> why its last disco#info read did not say MLS (the error's
    # condition and text, or that the answer names no MLS group), for the
    # failure a join reports.
    variable InfoWhy {}
    # channel -> {{identity index key} ...}: our voice frame keys due while
    # the group was verifying, sent once it is ready (M5).
    variable KeysOut {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set mls $options(-mls)
        $self Restore
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self mux:<Joined> [mymethod OnRoomJoined]
        $client bus subscribe $self mux:<Left> [mymethod OnRoomLeft]
        # A trust decision changes what our own policy declines (H2).
        $client bus subscribe $self omemo:<TrustChanged> [mymethod OnTrustChanged]
        # Blind trust switched decides the undecided devices anew (since
        # 1.3.0-rc7: a channel stayed ready with untrusted devices in it
        # until the next commit or trust change).
        $client bus subscribe $self omemo:<BlindTrust> [mymethod OnTrustChanged]
        $self ArmTick
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {tacky::clock after cancel $TickId}
        dict for {n id} $Timers { catch {tacky::clock after cancel $id} }
        array unset ::_mlsds_pinwait $self,*
        array unset ::_mlsds_nicks $self,*
        dict for {c id} $Hints { catch {tacky::clock after cancel $id} }
        dict for {c id} $CommitTimers { catch {tacky::clock after cancel $id} }
        dict for {q p} $Pace { catch {tacky::clock after cancel [dict get $p timer]} }
        dict for {c m} $Members { catch {tacky::clock after cancel [dict get $m timer]} }
    }

    # Run $command once after $ms (errors caught), unless the module goes
    # first.
    method Later {ms command} {
        set n [incr TimerN]
        dict set Timers $n [tacky::clock after $ms [mymethod Fired $n $command]]
    }

    method Fired {n command} {
        dict unset Timers $n
        catch {{*}$command}
    }

    # -- the service's rates (mls-1 §10a) ---------------------------------------

    # Send an MLS IQ to the channel $c under its service's rate: KIND
    # handshake (a set: WHAT commit, proposal or remove) or info (the
    # group-info get). COMMAND hears the answer; ONSEND, when given, runs
    # as the IQ goes on the wire (a wait counted from then). One refused
    # for the rate goes again by itself (Answered).
    method Paced {kind what c payload command {onsend ""}} {
        set q [$self PaceKey $kind $c]
        set item [dict create c $c what $what payload $payload command $command onsend $onsend \
            tries 0 gen [dict getdef $Gen "$c $what" 0]]
        dict set Pace $q queue [concat [dict getdef [dict getdef $Pace $q {}] queue {}] [list $item]]
        $self Pump $q
    }

    method PaceKey {kind c} {
        if {[catch {jid domain $c} svc] || $svc eq ""} { set svc $c }
        list $svc $kind
    }

    # Send what the queue holds as the rate allows; a pump timer waits for
    # the next slot.
    method Pump {q} {
        if {[dict exists $Pace $q timer]} return
        while {[llength [dict getdef [dict getdef $Pace $q {}] queue {}]]} {
            set now [tacky::clock milliseconds]
            set wait [$self PaceWait $q $now]
            if {$wait > 0} {
                dict set Pace $q timer [tacky::clock after $wait [mymethod Pumped $q]]
                return
            }
            set queue [lassign [dict get $Pace $q queue] item]
            dict set Pace $q queue $queue
            dict set Pace $q sent [concat [dict getdef [dict get $Pace $q] sent {}] [list $now]]
            set type [expr {[lindex $q 1] eq "info" ? "get" : "set"}]
            if {[catch {$client iq request -type $type -to [dict get $item c] \
                    -payload [dict get $item payload] -command [mymethod Answered $q $item]} err]} {
                # Not sent at all (no stream): the asker hears a refusal.
                jlog warn "mls: [dict get $item c]: a [dict get $item what] was not sent: $err"
                catch {{*}[dict get $item command] [j iq -type error -from [dict get $item c] {
                    j error -type cancel {
                        j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                        j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $err
                    }
                }]}
                continue
            }
            if {[dict get $item onsend] ne ""} { catch {{*}[dict get $item onsend]} }
        }
    }

    method Pumped {q} {
        dict unset Pace $q timer
        $self Pump $q
    }

    # How long the queue's next IQ waits: the back-off a refusal set, the
    # minute's count, and for handshakes the gap since the last.
    method PaceWait {q now} {
        set p [dict getdef $Pace $q {}]
        set kind [lindex $q 1]
        set sent [lmap t [dict getdef $p sent {}] { if {$now - $t >= $RATE_WINDOW_MS} continue; set t }]
        dict set Pace $q sent $sent
        set wait [expr {[dict getdef $p until 0] - $now}]
        set perMin [expr {$kind eq "info" ? $RATE_INFO_PER_MIN : $RATE_PER_MIN}]
        if {[llength $sent] >= $perMin} {
            set wait [expr {max($wait, [lindex $sent end-[expr {$perMin - 1}]] + $RATE_WINDOW_MS - $now)}]
        }
        if {$kind ne "info" && [llength $sent]} {
            set wait [expr {max($wait, [lindex $sent end] + $RATE_GAP_MS - $now)}]
        }
        expr {max($wait, 0)}
    }

    # The service's answer: one refused for the rate (resource-constraint,
    # or type wait) backs the queue off and goes again, unless its channel
    # dropped it meanwhile (Unqueue) or it was tried RATE_TRIES times; any
    # other answer goes to the asker.
    method Answered {q item stanza} {
        set err [expr {[xsearch $stanza -get @type] ne "result"}]
        if {$err} {
            set cond [dict get [stanza_error $stanza] condition]
            if {[xsearch $stanza error -get @type] eq "wait" || $cond eq "resource-constraint"} {
                set back [expr {min(max($RATE_BACKOFF_MS, 2 * [dict getdef [dict get $Pace $q] backoff 0]), $RATE_BACKOFF_MAX_MS)}]
                dict set Pace $q backoff $back
                set back [expr {$back + int(rand() * ($back / 4 + 1))}]
                dict set Pace $q until [expr {[tacky::clock milliseconds] + $back}]
                dict incr item tries
                set c [dict get $item c]
                # Its words kept for a voice call that stops waiting (JoinRefusal).
                if {[dict get $item what] in {commit info}} {
                    dict set Refused $c [$self Refusal $stanza "The channel did not take the join"]
                }
                if {[dict get $item tries] < $RATE_TRIES
                        && [dict get $item gen] == [dict getdef $Gen "$c [dict get $item what]" 0]} {
                    jlog inform "mls: $c: the service asked for a wait on our [dict get $item what] ($cond); again in $back ms"
                    dict set Pace $q queue [linsert [dict getdef [dict get $Pace $q] queue {}] 0 $item]
                    $self Pump $q
                    return
                }
            }
        } else {
            dict set Pace $q backoff 0
        }
        if {[catch {{*}[dict get $item command] $stanza} err]} {
            jlog warn "mls: [dict get $item c]: the answer to our [dict get $item what]: $err"
        }
    }

    # Drop the channel's IQs still waiting for the rate (all, or of the
    # kinds WHATS): the group they were made for is gone (a rejoin, a
    # leave) or their wait is over.
    method Unqueue {c {whats {commit proposal remove info}}} {
        foreach w $whats { dict incr Gen "$c $w" }
        dict for {q p} $Pace {
            dict set Pace $q queue [lmap it [dict getdef $p queue {}] {
                if {[dict get $it c] eq $c && [dict get $it what] in $whats} continue
                set it
            }]
        }
    }

    # -- the store ---------------------------------------------------------------

    method Restore {} {
        set Channels {}
        set kept [$mls Stored channels]
        if {[catch {dict size $kept}]} return
        dict for {c v} $kept {
            if {[catch {dict size $v}]} continue
            dict set Channels $c [dict merge [$self Fresh] $v]
        }
    }

    method Fresh {} {
        dict create group "" sender "" max 300 history since-join hfm 0 state none \
            joined -1 after "" removed 0 error "" room "" updated 0 requires {} joined_at 0 \
            pinned 0 lock "" pending {}
    }

    method SaveChannels {} {
        set out {}
        dict for {c v} $Channels {
            dict set out $c [dict filter $v key group sender max history hfm state joined after \
                removed room updated requires joined_at pinned lock pending]
        }
        catch {$mls Store channels $out}
    }

    method Get {c {k ""}} {
        set v [dict getdef $Channels $c [$self Fresh]]
        if {$k eq ""} { return $v }
        dict get $v $k
    }

    method Set {c args} {
        set v [$self Get $c]
        foreach {k x} $args { dict set v $k $x }
        dict set Channels $c $v
    }

    # -- who is a channel ----------------------------------------------------------

    method IsChannel {jid} {
        if {[catch {jid norm [jid bare $jid]} jid]} { return 0 }
        expr {[dict exists $Channels $jid] && [dict get $Channels $jid group] ne ""
            && ([dict get $Channels $jid state] ne "off" || [dict get $Channels $jid pinned])}
    }

    method Handles {jid} { $self IsChannel $jid }

    method Me {} { $mls Me }

    # A channel's disco#info read: an MLS channel's fields kept ($command
    # hears 1), anything else forgotten here ($command hears 0).
    method Discover {c command} {
        $client iq request -type get -to $c -payload [j query -ns $NS_INFO] \
            -command [mymethod OnInfo $c $command]
    }

    method OnInfo {c command stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set err [stanza_error $stanza]
            set why "its info was refused ([dict get $err condition][expr {[dict get $err text] ne "" ? ": [dict get $err text]" : ""}])"
            dict set InfoWhy $c $why
            jlog warn "mls: $c: $why"
            if {$command ne ""} { {*}$command 0 }
            return
        }
        catch {$client mux LearnInfo $c $stanza}
        set info [$self InfoOf $stanza]
        if {$info eq ""} {
            dict set InfoWhy $c "its info names no MLS group (https://ns.another.im/mls/1 not required, or its mls# fields missing or not usable)"

            if {[dict exists $Channels $c] && [dict get $Channels $c state] ne "off"} {
                # Never a silent downgrade (mls-1 §9): a
                # channel this device was in is locked until the user says.
                if {[dict get $Channels $c pinned]} {
                    $self Lock $c off ""
                } else {
                    $self Off $c
                }
            }
            if {$command ne ""} { {*}$command 0 }
            return
        }
        set v [$self Get $c]
        if {[dict get $v group] ne "" && [dict get $v group] ne [dict get $info group]} {
            if {[dict get $v pinned]} {
                # Another group under the same channel: locked, the old
                # group kept, until the user takes the new one (H3).
                $self Lock $c regroup $info
                if {$command ne ""} { {*}$command 0 }
                return
            }
            catch {tacky::mls::call delete [$mls Device] [binary decode base64 [dict get $v group]]}
            dict set v joined -1
            dict set v state none
            dict set v after ""
        }
        if {[dict get $v state] eq "locked"} {
            dict set Channels $c $v
            if {$command ne ""} { {*}$command 0 }
            return
        }
        foreach k {group sender max history hfm requires} { dict set v $k [dict get $info $k] }
        dict set LastInfo $c [dict get $info epoch]
        if {[dict get $v state] eq "off"} { dict set v state none }
        catch {dict set v room [$client mux RoomOf $c]}
        dict set Channels $c $v
        $self SaveChannels
        if {$command ne ""} { {*}$command 1 }
    }

    # The MLS fields of a disco#info answer (§3): {group B64 sender B64 max N
    # history H hfm 0|1 epoch E}, "" for a channel that is not MLS.
    method InfoOf {stanza} {
        set query [lindex [xsearch $stanza query -ns $NS_INFO] 0]
        if {$query eq ""} { return "" }
        set f {}
        set requires {}
        foreach x [xsearch $query x -ns jabber:x:data] {
            set type ""
            set g {}
            foreach field [xsearch $x field] {
                set var [xsearch $field -get @var]
                set vals [xsearch $field value -gather body]
                if {$var eq "FORM_TYPE"} { set type [lindex $vals 0]; continue }
                if {$var eq "requires"} { lappend requires {*}$vals }
                dict set g $var [lindex $vals 0]
            }
            if {[dict exists $g mls#group-id]} { set f $g }
        }
        # An MLS channel: `requires` names mls/1 (mux-0 7.1, mls-1 §3),
        # its disco#info lists the feature; mls#* fields either way.
        if {$NS ni $requires && $NS ni [xsearch $query feature -gather @var]} { return "" }
        set group [dict getdef $f mls#group-id ""]
        set sender [dict getdef $f mls#external-sender ""]
        if {$group eq "" || [catch {binary decode base64 -strict $group}]
                || $sender eq "" || [catch {binary decode base64 -strict $sender}]} { return "" }
        set max [dict getdef $f mls#max-devices 300]
        if {![string is integer -strict $max] || $max < 1} { set max 300 }
        set suite [dict getdef $f mls#ciphersuite MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519]
        if {$suite ne "MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519"} { return "" }
        set epoch [dict getdef $f mls#epoch 0]
        if {![string is wideinteger -strict $epoch]} { set epoch 0 }
        dict create group $group sender $sender max $max epoch $epoch requires [lsort -unique $requires] \
            history [dict getdef $f history since-join] \
            hfm [expr {[dict getdef $f history-from-members 0] in {1 true}}]
    }

    # MLS turned off for the channel: the group goes; the channel is a
    # plaintext one again (its chat stays).
    method Off {c} {
        $self Unqueue $c
        set g [$self Get $c group]
        if {$g ne ""} { catch {tacky::mls::call delete [$mls Device] [binary decode base64 $g]} }
        $self Set $c state off joined -1 group "" removed 0
        $self SaveChannels
        $mls Save
        $self Release $c
        $self Tell $c
    }

    # The channel's encryption turned off (WHY off: a disabled row or
    # disco#info without the requirement) or its group replaced (WHY
    # regroup, INFO the new fields), on a channel this device was in: the
    # group kept, nothing sent or joined, the host told; channel_unlock is
    # the user's confirmation (mls-1 §9).
    method Lock {c why info} {
        if {[$self Get $c state] eq "locked"} return
        $self Unqueue $c
        jlog warn "mls: $c: its encryption was [expr {$why eq "off" ? "turned off" : "replaced"}]; locked until the user confirms"
        $self Set $c state locked lock $why pending $info error [expr {$why eq "off"
            ? "Encryption was turned off by the owner" : "The channel's encryption group was replaced"}]
        $self SaveChannels
        $self Release $c
        $self Notice $c locked [dict create reason $why]
        $self Tell $c
    }

    # The user confirmed a locked channel: turned off, it is a plaintext
    # channel from now on (the pin dropped); regrouped, the old group goes
    # and the new one is joined.
    method Unlock {c} {
        if {[$self Get $c state] ne "locked"} { error "not_locked" }
        set why [$self Get $c lock]
        set info [$self Get $c pending]
        set g [$self Get $c group]
        if {$g ne ""} { catch {tacky::mls::call delete [$mls Device] [binary decode base64 $g]} }
        $mls Save
        if {$why eq "off"} {
            $self Set $c pinned 0 lock "" pending {} error ""
            $self Off $c
            return
        }
        set v [$self Get $c]
        foreach k {group sender max history hfm requires} {
            if {[dict exists $info $k]} { dict set v $k [dict get $info $k] }
        }
        dict set v state none
        dict set v joined -1
        dict set v after ""
        dict set v lock ""
        dict set v pending {}
        dict set v error ""
        dict set Channels $c $v
        $self SaveChannels
        $self Join $c
    }

    # -- status --------------------------------------------------------------------

    method GroupId {c} { binary decode base64 [$self Get $c group] }

    method Has {c} {
        set g [$self Get $c group]
        expr {$g ne "" && ![catch {$mls Device} d]
            && [lindex [tacky::mls::call has $d [binary decode base64 $g]] 0] eq "1"}
    }

    # The group's leaves as Classify and the policy judge them:
    # {index verdict jid dev ...}, verdict ok, unpinned or bad.
    method Judge {c} {
        set d [$mls Device]
        set out {}
        foreach {i identity key} [tacky::mls::call leaves $d [$self GroupId $c]] {
            lappend out $i {*}[$self Verdict $c $identity $key]
        }
        return $out
    }

    # A leaf's verdict: {VERDICT JID DEV}, VERDICT ok, unpinned (being
    # judged: its key fetched, or a fetch that found none made again later,
    # or its JID not read in the whole participant list yet; never
    # reported), untrusted (its credential
    # checks but this device's own trust policy declines it: our sends
    # hold, the rows are marked, nobody is asked to remove it; the A7
    # review's H2), gone (off its JID's device list, read again for it:
    # mls Reread) or bad (the
    # credential does not verify under the key fetched, names no device,
    # or its JID is not in the whole participant list read).
    method Verdict {c identity key} {
        lassign [$mls Classify $identity $key] state jid dev
        if {$state eq "unknown"} { set state unpinned }
        if {$state eq "ok" && ![$mls Allowed $jid $dev]} {
            # Off the list as held here: judged on that list read again (it
            # may be older than the device: a member that is no contact
            # sends no +notify), unpinned meanwhile.
            if {![$mls Gone $jid $dev]} {
                set state untrusted
                # A device its member's list as held here does not name
                # (a member who is no contact, only the device's bundle
                # fetched): the list read, so the device is offered for a
                # decision where the gate sends the user (since 1.3.0-rc7).
                $mls ListFor $jid $dev [mymethod LeafPinned $jid $dev]
            } elseif {[$mls Reread $jid $dev [mymethod LeafPinned $jid $dev]]} {
                set state unpinned
            } else {
                set state gone
            }
        }
        if {$state in {ok untrusted}} {
            switch -- [$self Member $c $jid] {
                wait { set state unpinned }
                no { set state bad }
            }
        }
        list $state $jid $dev
    }

    # Whether $jid is in the channel's participant list (mls-1 §8): ok, no,
    # or wait while the list is read. Only a whole list counts (every page
    # of it here): a JID missing from one is asked again, and it is no
    # member only when a whole read begun after it was first missed lacks
    # it; a list that cannot be read leaves it unknown (wait), never
    # unvouched. Our own JID always is.
    method Member {c jid} {
        if {$jid eq [$self Me]} { return ok }
        set m [dict getdef $Members $c {}]
        if {![dict exists $m jids]} {
            $self ReadMembers $c
            return wait
        }
        if {[dict exists [dict get $m jids] $jid]} {
            dict unset Absent $c,$jid
            return ok
        }
        if {![dict exists $Absent $c,$jid]} {
            dict set Absent $c,$jid [tacky::clock milliseconds]
            $self ReadMembers $c
            return wait
        }
        if {[dict get $m since] >= [dict get $Absent $c,$jid]} { return no }
        $self ReadMembers $c
        return wait
    }

    # The channel's participant list, asked at the channel's JID (else
    # its room's), page after page; every leaf judged again once the whole
    # of it is here. One read at a time; one that failed is asked again
    # after a while (MEMBERS_GAP_MS, doubled while it keeps failing).
    method ReadMembers {c} {
        set m [dict getdef $Members $c {}]
        if {[dict getdef $m asking 0] || [dict exists $m timer]} return
        dict set Members $c asking 1
        dict set Members $c began [tacky::clock milliseconds]
        $self ReadPages $c {} "" [mymethod OnMembers $c $c] [mymethod OnMembersFailed $c]
    }

    # The participant list of $target, page by page (RSM: the service's
    # page cap, J2-N1), ROWS the pages so far; COMMAND hears
    # {participants ROWS} once the whole list is here, ONERROR a text.
    method ReadPages {target rows after command onerror} {
        if {[catch {$client mux participants -room $target -max $MEMBERS_PAGE -after $after \
                -command [mymethod OnPage $target $rows $after $command $onerror] -onerror $onerror} err]} {
            {*}$onerror $err
        }
    }

    method OnPage {target rows after command onerror result} {
        set got [dict getdef $result participants {}]
        set rows [concat $rows $got]
        set last [dict getdef $result last ""]
        set count [dict getdef $result count -1]
        set page [dict create first [dict getdef $result first ""] last $last \
            count [expr {$count < 0 ? "" : $count}]]
        if {[llength $got] && $last ne "" && $last ne $after && [::tacky::rsm::more $page [llength $rows]]
                && [llength $rows] < $MEMBERS_PAGE * $MEMBERS_PAGES_MAX} {
            $self ReadPages $target $rows $last $command $onerror
            return
        }
        {*}$command [dict create participants $rows]
    }

    # Every channel's participant list read again (a member's change
    # told by the room, and the suites).
    method ReadMembersAgain {} {
        foreach c [dict keys $Members] {
            catch {tacky::clock after cancel [dict getdef [dict get $Members $c] timer ""]}
            dict unset Members $c timer
            dict set Members $c asking 0
            $self ReadMembers $c
        }
    }

    method OnMembersFailed {c text} {
        set room [$self Get $c room]
        if {$room ne "" && $room ne $c} {
            $self ReadPages $room {} "" [mymethod OnMembers $c $room] [mymethod OnMembersGone $c]
            return
        }
        $self OnMembersGone $c $text
    }

    # The list could not be read: what is known stays, the unknown stay
    # unknown, and it is asked again later.
    method OnMembersGone {c text} {
        jlog inform "mls: $c: its participant list was not read: $text"
        set fails [dict getdef [dict getdef $Members $c {}] fails 0]
        set wait [expr {min($MEMBERS_GAP_MS * (1 << min($fails, 10)), $MEMBERS_GAP_MAX_MS)}]
        dict set Members $c asking 0
        dict set Members $c fails [expr {$fails + 1}]
        dict set Members $c timer [tacky::clock after $wait [mymethod MembersAgain $c]]
    }

    method MembersAgain {c} {
        dict unset Members $c timer
        if {![dict exists $Channels $c]} return
        $self ReadMembers $c
    }

    method OnMembers {c from result} {
        set jids {}
        set nicks {}
        set occs {}
        foreach p [dict getdef $result participants {}] {
            if {[dict exists $p jid]} { dict set jids [dict get $p jid] 1 }
            set occ [dict getdef $p occupant_id ""]
            if {$occ ne "" && [dict exists $p jid]} { dict set occs $occ [dict get $p jid] }
            if {$occ ne "" && [dict getdef $p nick ""] ne ""} { dict set nicks $occ [dict get $p nick] }
        }
        set began [dict getdef [dict getdef $Members $c {}] began 0]
        dict set Members $c [dict create jids $jids since $began at [tacky::clock milliseconds] asking 0 fails 0]
        dict set Occupants $c $occs
        set byJid {}
        foreach p [dict getdef $result participants {}] {
            if {[dict exists $p jid] && [dict getdef $p nick ""] ne ""} { dict set byJid [dict get $p jid] [dict get $p nick] }
        }
        dict set JidNicks $c $byJid
        set waiting [dict getdef $KeysWaiting $c {}]
        dict unset KeysWaiting $c
        foreach w $waiting { catch {$self OnFrameKey $c {*}$w 1} }
        set room [$self Get $c room]
        if {$room ne ""} {
            set known [expr {[info exists ::_mlsds_nicks($self,$room)] ? $::_mlsds_nicks($self,$room) : {}}]
            set ::_mlsds_nicks($self,$room) [dict merge $known $nicks]
        }
        if {[$self Has $c]} { catch {$self Recount $c} }
        $self SettleHeld
    }

    # Whether the group's external_senders is the service's published one
    # and nothing more (§8).
    method SenderOk {c} {
        set got [tacky::mls::call external_senders [$mls Device] [$self GroupId $c]]
        expr {[llength $got] == 1 && [lindex $got 0] eq [binary decode base64 [$self Get $c sender]]}
    }

    # MlsChannelStatus (channel_status, <ChannelStatus>).
    method Status {c} {
        set v [$self Get $c]
        set state [dict get $v state]
        # A channel whose group is not known is `off`, but a join that
        # failed before its info said one (refused, not MLS) says so: the
        # host showed `off` as still joining, with no word why.
        if {[dict get $v group] eq "" && $state ne "failed"} { set state off }
        set has [$self Has $c]
        set devices 0
        set people {}
        set unvouched 0
        set epoch 0
        set untrusted 0
        set auth ""
        if {$has && $state in {ready compromised verifying untrusted locked}} {
            foreach {i verdict jid dev} [$self Judge $c] {
                incr devices
                if {$verdict in {ok untrusted}} { dict set people $jid 1 } else { incr unvouched }
                if {$verdict eq "untrusted"} { incr untrusted }
            }
            set epoch [lindex [tacky::mls::call epoch [$mls Device] [$self GroupId $c]] 0]
            # For a comparison out of band (a fork).
            catch {set auth [binary encode hex [lindex [tacky::mls::call epoch_authenticator [$mls Device] [$self GroupId $c]] 0]]}
        }
        dict create jid $c state $state epoch $epoch devices $devices people [dict size $people] \
            unvouched $unvouched joined_epoch [dict get $v joined] joined_at [dict get $v joined_at] \
            max_devices [dict get $v max] \
            history [dict get $v history] history_from_members [dict get $v hfm] \
            error [dict get $v error] untrusted $untrusted authenticator $auth \
            lock [dict get $v lock]
    }

    method Tell {c} {
        set st [$self Status $c]
        if {[dict exists $Waiters $c] && [dict get $st state] in {ready failed compromised removed left off locked untrusted}} {
            set ok [expr {[dict get $st state] eq "ready"}]
            set ws [dict get $Waiters $c]
            dict unset Waiters $c
            foreach w $ws { catch {{*}$w $ok} }
        }
        dict set Told $c [list [dict get $st epoch] [dict get $st devices]]
        set args {}
        dict for {k x} $st { lappend args -$k $x }
        $client emit mls <ChannelStatus> {*}$args
        catch {$client emit chatlist <Changed>}
    }

    # MlsChannelDevice list (channel_members): every leaf of the group.
    method Members {c} {
        if {![$self Has $c]} { return {} }
        set me [$self Me]
        set mine [$mls MyDev]
        set out {}
        foreach {i verdict jid dev} [$self Judge $c] {
            if {$jid eq ""} {
                lappend out [dict create jid "" device 0 fingerprint "" trust unknown verified 0 \
                    vouched 0 leaf $i]
                continue
            }
            if {$jid eq $me && $dev == $mine} {
                set fp [$client omemo Fingerprint $me $mine]
                set trust own
            } else {
                set fp [$client omemo Fingerprint $jid $dev]
                if {[catch {$client omemo trustOf $jid $dev} trust]} { set trust unknown }
            }
            set verified [expr {![catch {$client omemo handle} h] && $h ne ""
                && ![catch {::tacky_pte_seal::OwnDeviceVerified $h $jid $dev} v] && $v}]
            lappend out [dict create jid $jid device $dev fingerprint $fp trust $trust \
                verified $verified vouched [expr {$verdict in {ok untrusted}}] leaf $i]
        }
        return $out
    }

    # -- history from members (mls-1 §10, historyrelay.tcl) -----------------

    # The channels whose history members' verified devices may hand each
    # other here: ready, history-from-members on.
    method RelayChannels {} {
        set out {}
        dict for {c v} $Channels {
            if {[dict get $v state] eq "ready" && [dict get $v hfm] && [$self Has $c]} { lappend out $c }
        }
        return $out
    }

    # Whether $jid's device $dev is a vouched leaf of $c's group now (the
    # membership the asked device sees).
    method HasMember {c jid dev} {
        if {![$self Has $c]} { return 0 }
        foreach {i verdict j d} [$self Judge $c] {
            if {$verdict eq "ok" && $j eq $jid && $d == $dev} { return 1 }
        }
        return 0
    }

    # The vouched devices of $c's group other than our account's: {jid dev ...}.
    method OtherMembers {c} {
        if {![$self Has $c]} { return {} }
        set me [$self Me]
        set out {}
        foreach {i verdict j d} [$self Judge $c] {
            if {$verdict eq "ok" && $j ne $me} { lappend out $j $d }
        }
        return $out
    }

    # The channels this module knows as MLS (chatlist: each a group chat).
    method Channels {} {
        set out {}
        dict for {c v} $Channels {
            if {[dict get $v group] ne "" && [dict get $v state] ne "off"} { lappend out $c }
        }
        return $out
    }

    # A notice in the channel's chat (Message type mls_channel): joined,
    # left, removed, enabled, disabled, unvouched.
    method Notice {c kind {extra {}}} {
        set chat ${c}?join
        set notice [dict merge [dict create type mls_channel kind $kind] $extra]
        set body [dict get {
            joined "You joined the encrypted channel; history starts here"
            left "You left the encrypted channel"
            removed "You were removed from the encrypted channel"
            enabled "End-to-end encryption was turned on"
            disabled "End-to-end encryption was turned off"
            unvouched "A device that is not verified joined the channel"
            refused "The channel's service did what it may not; nothing is sent there"
            locked "The channel's encryption was turned off or replaced; nothing is sent until you confirm"
        } $kind]
        set msg [dict create timestamp [tacky::clock microseconds] chat_jid $chat from_jid "" \
            body $body server_status "" notice $notice]
        if {[catch {dict get [$client message messagestore store [list $msg]] inserted} inserted]} {
            jlog warn "mls: $c: a notice could not be filed: $inserted"
            return
        }
        if {![llength $inserted]} return
        $client emit message <New> -jid $chat \
            -message [lindex [$client message messagestore get ids $chat $inserted] 0]
    }

    # An `enabled` or `disabled` notice naming who did it (since
    # 1.3.0-rc7): `by` the occupant id the service gives, `nick` that
    # occupant's nick and `own` whether it is us, as the room's participant
    # list (or our native join) says. One the list read so far does not
    # name is filed once the room's list is read again, named or not.
    method NoticeBy {c kind by} {
        set who [$self ByWho $c $by]
        if {$by eq "" || $who ne ""} {
            $self Notice $c $kind [dict merge [dict create by $by nick "" own 0] $who]
            return
        }
        set done [mymethod NoticeByRead $c $kind $by]
        set fail [list apply {{done text} { {*}$done {} }} $done]
        if {[catch {$self ReadPages $c {} "" $done $fail}]} { {*}$done {} }
    }

    method NoticeByRead {c kind by result} {
        if {[llength [dict getdef $result participants {}]]} {
            set room [$self Get $c room]
            if {$room eq ""} { set room $c }
            set known [expr {[info exists ::_mlsds_nicks($self,$room)] ? $::_mlsds_nicks($self,$room) : {}}]
            set occs [dict getdef $Occupants $c {}]
            foreach p [dict get $result participants] {
                set occ [dict getdef $p occupant_id ""]
                if {$occ eq ""} continue
                if {[dict getdef $p nick ""] ne ""} { dict set known $occ [dict get $p nick] }
                if {[dict exists $p jid]} { dict set occs $occ [dict get $p jid] }
            }
            set ::_mlsds_nicks($self,$room) $known
            dict set Occupants $c $occs
        }
        set who [$self ByWho $c $by]
        $self Notice $c $kind [dict merge [dict create by $by nick "" own 0] $who]
    }

    # {nick N own 0|1} for the occupant id $by in channel $c, "" when
    # nothing here names it: our own native join's id, the participant
    # list's JID (ours) and nick.
    method ByWho {c by} {
        if {$by eq ""} { return "" }
        set own 0
        if {![catch {$client mux OwnOccupantId $c} mine] && $mine ne "" && $mine eq $by} { set own 1 }
        set jid [dict getdef [dict getdef $Occupants $c {}] $by ""]
        if {$jid ne "" && ![catch {jid norm [jid bare $jid]} b] && $b eq [jid bare [$client cget -jid]]} {
            set own 1
        }
        set room [$self Get $c room]
        if {$room eq ""} { set room $c }
        set nick ""
        if {[info exists ::_mlsds_nicks($self,$room)]} {
            set nick [dict getdef $::_mlsds_nicks($self,$room) $by ""]
        }
        if {$nick eq "" && $jid ne ""} { set nick [dict getdef [dict getdef $JidNicks $c {}] $jid ""] }
        if {$nick eq "" && $own} {
            catch {set nick [dict getdef [$client mux JoinedRoom $room] nick ""]}
        }
        if {!$own && $nick eq ""} { return "" }
        dict create nick $nick own $own
    }

    # The owner asks the service to remove a leaf (§5.4 <remove/>).
    method Remove {c leaf reason command onerror} {
        $self Paced handshake remove $c [j remove -ns $NS -leaf $leaf {
            if {$reason ne ""} { j reason -body $reason }
        }] [list apply {{self command onerror stanza} {
            if {[xsearch $stanza -get @type] eq "result"} {
                if {$command ne ""} { {*}$command "" }
            } elseif {$onerror ne ""} {
                {*}$onerror [$self Refusal $stanza "The device was not removed"]
            }
        }} $self $command $onerror]
    }

    # -- joining -------------------------------------------------------------------

    # Join the channel's group: its disco#info, then the GroupInfo, then an
    # external commit (§7); a channel with no group yet gets ours (Create).
    method Join {c {tries 0}} {
        if {[dict exists $Busy $c]} return
        if {![$mls Usable]} {
            $self Fail $c "MLS is not ready on this device"
            return
        }
        dict set Busy $c join
        $self Set $c state joining error ""
        $self Tell $c
        $self Discover $c [mymethod Joining $c $tries]
    }

    method Joining {c tries isMls} {
        if {!$isMls} {
            dict unset Busy $c
            # Join set `joining`; a channel its info took out of MLS (Off,
            # Lock) keeps what OnInfo made of it. Before, a join whose info
            # read failed stayed `joining` for good, and said nothing.
            $self NotMls $c joining
            return
        }
        # A channel requiring what this client lacks besides MLS is not
        # joined (mls-1 note 96eb81c: unknown requires vars refused).
        if {![catch {$client mux Missing $c} missing] && [llength $missing]} {
            $self Fail $c "The channel needs features this app lacks: [join $missing {, }]"
            return
        }
        $self Paced info info $c [j group-info -ns $NS] [mymethod OnGroupInfo $c $tries]
    }

    # A join (or channel_join's first look) whose info did not say MLS: a
    # failure the host shows and the log says, unless OnInfo locked the
    # channel (H3), which stays as it is. STATES: the states that fail.
    method NotMls {c {states {joining none off failed}}} {
        if {[$self Get $c state] in $states} {
            $self Fail $c "The channel was not joined: [dict getdef $InfoWhy $c {its info did not say MLS}]"
        } else {
            $self Tell $c
        }
    }

    method Fail {c text} {
        dict unset Busy $c
        $self Set $c state failed error $text
        # A failed join is the user's to see in the log at its default
        # level (warning); it was `inform`, under it.
        jlog warn "mls: $c: $text"
        $self Release $c
        $self Tell $c
    }

    method OnGroupInfo {c tries stanza} {
        if {[xsearch $stanza -get @type] ne "result"} {
            set cond [dict get [stanza_error $stanza] condition]
            if {$cond eq "item-not-found"} {
                $self Create $c
                return
            }
            dict set Refused $c [$self Refusal $stanza "The channel did not serve its group"]
            $self Fail $c "The channel's group was not served ($cond)"
            return
        }
        set gi [lindex [xsearch $stanza group-info -ns $NS] 0]
        set treeB64 [xsearch $stanza tree -ns $NS -get body]
        if {$gi eq "" || [catch {binary decode base64 -strict [xsearch $gi -get body]} info]
                || [catch {binary decode base64 -strict [lindex $treeB64 0]} tree]} {
            $self Fail $c "The channel served no group info"
            return
        }
        if {[catch {tacky::mls::call inspect_group_info $info $tree} view]} {
            $self Fail $c "The channel's group info does not check: $view"
            return
        }
        set group [lindex $view 0]
        set epoch [lindex $view 1]
        set signer [lindex $view 2]
        set n [lindex $view 3]
        set senders [lrange $view 4 [expr {3 + $n}]]
        set leaves [lrange $view [expr {4 + $n}] end]
        if {$group ne [$self GroupId $c]} {
            $self Fail $c "The channel served another group"
            return
        }
        if {$senders ne [list [binary decode base64 [$self Get $c sender]]]} {
            $self Fail $c "The channel's group names another external sender"
            return
        }
        # §8 before the commit: every leaf bound to its OMEMO identity, the
        # signer among them. A leaf whose key is not here yet is fetched
        # and waited for.
        set unpinned {}
        foreach {i identity key} $leaves {
            lassign [$mls Classify $identity $key] state jid dev
            if {$state in {unpinned unknown}} { $mls PinLeaf $c $jid $dev }
            if {$state eq "unpinned"} { lappend unpinned $jid $dev }
        }
        if {[llength $unpinned] && $tries >= 0} {
            # Read again once the keys are fetched (or the wait is over).
            $self Later $PIN_WAIT_MS [mymethod Rejudge $c $info $tree $epoch $tries]
            set ::_mlsds_pinwait($self,$c) [list $info $tree $epoch $tries]
            return
        }
        $self External $c $info $tree $epoch $tries
    }

    # The joiner's wait for its leaves' keys is over.
    method Rejudge {c info tree epoch tries} {
        if {![info exists ::_mlsds_pinwait($self,$c)]} return
        unset ::_mlsds_pinwait($self,$c)
        $self External $c $info $tree $epoch $tries
    }

    # A leaf's key fetch ended (tacky_mls LeafPinned): a joiner waiting
    # for it goes on, a group holding it is judged again.
    method LeafPinned {jid dev} {
        foreach k [array names ::_mlsds_pinwait $self,*] {
            set c [string range $k [string length $self,] end]
            lassign $::_mlsds_pinwait($k) info tree epoch tries
            set waiting 0
            if {![catch {tacky::mls::call inspect_group_info $info $tree} view]} {
                set n [lindex $view 3]
                foreach {i identity key} [lrange $view [expr {4 + $n}] end] {
                    if {[lindex [$mls Classify $identity $key] 0] eq "unpinned"} { set waiting 1; break }
                }
            }
            if {!$waiting} {
                unset ::_mlsds_pinwait($k)
                $self External $c $info $tree $epoch $tries
            }
        }
        dict for {c v} $Channels {
            if {[dict get $v state] in {ready verifying compromised untrusted}} { catch {$self Recount $c} }
        }
        $self SettleHeld
    }

    # The external commit (§5.2): built from the served GroupInfo, already
    # applied here (OpenMLS merges at once); the service's conflict means
    # another commit came first, and the group built is dropped and the
    # join made again.
    method External {c info tree epoch tries} {
        set d [$mls Device]
        set g [$self GroupId $c]
        if {[catch {tacky::mls::call join_external $d $info $g $tree} got]} {
            $self Fail $c "The external commit was not made: $got"
            return
        }
        set commit [lindex $got 0]
        set after [lindex [tacky::mls::call group_info $d $g 1] 0]
        $mls Save
        $self Paced handshake commit $c [j commit -ns $NS -epoch $epoch {
            j message -body [binary encode base64 $commit]
            j group-info -body [binary encode base64 $after]
        }] [mymethod OnJoinVerdict $c $epoch $tries]
    }

    method OnJoinVerdict {c epoch tries stanza} {
        set d [$mls Device]
        set g [$self GroupId $c]
        if {[xsearch $stanza -get @type] eq "result"} {
            dict unset Busy $c
            set now [lindex [tacky::mls::call epoch $d $g] 0]
            $self Set $c joined $now removed 0
            $self Joined $c
            return
        }
        set cond [dict get [stanza_error $stanza] condition]
        catch {tacky::mls::call delete $d $g}
        $mls Save
        if {$cond ne "conflict"} { dict set Refused $c [$self Refusal $stanza "The channel did not take the join"] }
        # The service counts every attempt (mls-1 §10a: one commit per
        # 2 s, 30 a minute): a conflict is tried again after RETRY_MS and
        # a bit; a rate refusal (resource-constraint, type wait) backs off.
        set wait [expr {[xsearch $stanza error -get @type] eq "wait" || $cond eq "resource-constraint"}]
        if {($cond eq "conflict" || $wait) && $tries + 1 < $JOIN_TRIES} {
            dict unset Busy $c
            set ms [expr {$wait ? $BACKOFF_MS * (1 << $tries) : $RETRY_MS + int(rand() * 1000)}]
            $self Set $c state joining
            $self Later $ms [mymethod Join $c [expr {$tries + 1}]]
            return
        }
        $self Fail $c [$self Refusal $stanza "The channel did not take the join"]
    }

    # A channel with no group (§9: the first native device makes it): an
    # epoch-0 commit carrying our GroupInfo alone (QUESTIONS FOR EF Q2).
    method Create {c} {
        set d [$mls Device]
        set g [$self GroupId $c]
        catch {tacky::mls::call delete $d $g}
        if {[catch {tacky::mls::call create_ds_raw $d $g [binary decode base64 [$self Get $c sender]]} err]} {
            $self Fail $c "The channel's group was not made: $err"
            return
        }
        set info [lindex [tacky::mls::call group_info $d $g 1] 0]
        $mls Save
        $self Paced handshake commit $c [j commit -ns $NS -epoch 0 {
            j group-info -body [binary encode base64 $info]
        }] [mymethod OnCreated $c]
    }

    method OnCreated {c stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            dict unset Busy $c
            $self Set $c joined 0 removed 0
            $self Joined $c
            return
        }
        catch {tacky::mls::call delete [$mls Device] [$self GroupId $c]}
        $mls Save
        set cond [dict get [stanza_error $stanza] condition]
        dict unset Busy $c
        if {$cond eq "conflict"} {
            # Another device made it first: joined like anyone else, after
            # the service's rate allows (RETRY_MS).
            $self Later [expr {$RETRY_MS + int(rand() * 1000)}] [mymethod Join $c 1]
            return
        }
        $self Fail $c [$self Refusal $stanza "The channel did not take its group"]
    }

    method Joined {c} {
        dict unset Refused $c
        # "Was MLS": a downgrade from now on needs the user (H3).
        $self Set $c pinned 1 removed 0
        # Its live wire is the room's subscription at level all (mls-1
        # §6.1; mentions the service cannot read): set, whatever the host
        # asked at the room's join.
        set room [$self Get $c room]
        if {$room eq ""} { catch {set room [$client mux RoomOf $c]} }
        if {$room ne "" && $room ne $c} {
            catch {$client mux set_subscription -room $room -channel $c -level all \
                -command [list apply {{args} {}}] -onerror [list apply {{e} { jlog inform "mls: subscription: $e" }}]}
        }
        dict unset Members $c
        $self ReadMembers $c
        $mls Save
        $self Set $c joined_at [tacky::clock microseconds]
        # The join's commit gave this device a fresh leaf: the daily
        # self-update counts from it.
        $self Set $c updated [$mls Now]
        $self Notice $c joined
        dict set Reported $c {}
        $self Recount $c
        $self SaveChannels
        $self Walk $c
    }

    # The service's words on the last refusal of our join of $c since the
    # last one that went through ("" when none).
    method JoinRefusal {c} { dict getdef $Refused $c "" }

    # The words of a refusal.
    method Refusal {stanza fallback} {
        set err [stanza_error $stanza]
        if {[dict get $err text] ne ""} { return [dict get $err text] }
        return "$fallback ([dict get $err condition])"
    }

    # Leave the group: a SelfRemove (§7), the group forgotten here.
    method Leave {c} {
        if {![$self Has $c]} {
            $self Set $c state left joined -1
            $self SaveChannels
            $self Tell $c
            return
        }
        set d [$mls Device]
        set g [$self GroupId $c]
        set epoch [lindex [tacky::mls::call epoch $d $g] 0]
        $self Unqueue $c
        if {![catch {tacky::mls::call self_remove $d $g} got]} {
            $self Paced handshake proposal $c [j proposal -ns $NS -epoch $epoch {
                j message -body [binary encode base64 [lindex $got 0]]
            }] [list apply {{args} {}}]
        }
        catch {tacky::mls::call delete $d $g}
        $mls Save
        $self Set $c state left joined -1
        $self SaveChannels
        $self Notice $c left
        $self Release $c
        $self Tell $c
    }

    # -- trust (§8) ----------------------------------------------------------------

    # Judge the group again: ready when every leaf checks and the external
    # senders are the service's; verifying while a leaf's key is fetched;
    # compromised otherwise, and each unvouched leaf reported to the
    # service once an epoch.
    method Recount {c} {
        if {![$self Has $c]} return
        set d [$mls Device]
        set g [$self GroupId $c]
        set epoch [lindex [tacky::mls::call epoch $d $g] 0]
        set bad {}
        set waiting 0
        set me [$self Me]
        set mine [$mls MyDev]
        set untrusted 0
        foreach {i state jid dev} [$self Judge $c] {
            switch -- $state {
                ok {}
                untrusted { incr untrusted }
                unpinned {
                    set waiting 1
                    $mls PinLeaf $c $jid $dev
                }
                gone { lappend bad $i $jid $dev gone }
                default { lappend bad $i $jid $dev unvouched }
            }
        }
        set senderOk [$self SenderOk $c]
        set was [$self Get $c state]
        # A fault of the service's (Compromised) stays until a leave; a
        # lock until the user confirms.
        if {$was eq "compromised" && [string match "The channel's service*" [$self Get $c error]]} return
        if {$was eq "locked"} return
        if {!$senderOk} {
            set state compromised
        } elseif {[llength $bad]} {
            set state compromised
        } elseif {$waiting} {
            set state verifying
        } elseif {$untrusted} {
            set state untrusted
        } else {
            set state ready
        }
        $self Set $c state $state error [expr {$senderOk ? "" : "The group names another external sender"}]
        # Each unvouched leaf asked out once an epoch; one of our own JID
        # whose device OMEMO no longer lists, as gone.
        set rep [dict getdef $Reported $c {}]
        foreach {i jid dev reason} $bad {
            if {[dict exists $rep $epoch/$i]} continue
            dict set rep $epoch/$i 1
            $self Paced handshake remove $c [j remove -ns $NS -leaf $i {
                j reason -body $reason
            }] [list apply {{args} {}}]
            jlog warn "mls: $c holds an unvouched device (leaf $i, $jid/$dev): asked out"
            $self Notice $c unvouched [dict create jid $jid device [expr {$dev eq "" ? 0 : $dev}] leaf $i]
        }
        dict set Reported $c $rep
        $self SaveChannels
        if {$state eq "ready"} {
            $self Release $c
            $self FlushKeys $c
        } elseif {$state eq "compromised"} {
            dict unset KeysOut $c
        }
        # Ready before and after: said when the group itself changed (a
        # member's join or leave moved the epoch), so the host's devices
        # and epoch follow without a restart.
        if {$state ne $was || $state ne "ready"
                || [dict getdef $Told $c {}] ne [list $epoch [expr {[llength [tacky::mls::call leaves $d $g]] / 3}]]} { $self Tell $c }
    }

    # The voice frame keys queued while the group was verifying (M5).
    method FlushKeys {c} {
        set due [dict getdef $KeysOut $c {}]
        dict unset KeysOut $c
        foreach k $due { catch {$self SendFrameKey $c {*}$k} }
    }

    # -- the archive walk ----------------------------------------------------------

    # Walk the channel's archive forward from what was applied; a walk
    # running is let be.
    method Walk {c} {
        if {[dict exists $Walks $c]} return
        dict set Walks $c {}
        $self WalkPage $c
    }

    method WalkPage {c} {
        set after [$self Get $c after]
        set q [list -to $c -max $PAGE -command [mymethod OnWalkPage $c]]
        if {$after ne ""} { lappend q -after $after }
        if {[catch {$client mam query {*}$q} err]} {
            jlog warn "mls: $c: the archive was not asked: $err"
            $self WalkDone $c
        }
    }

    method OnWalkPage {c result} {
        if {[dict exists $result error] && [dict get $result error] ne ""} {
            jlog warn "mls: $c: the archive answered [dict getdef $result error_condition [dict get $result error]]"
            # The id we walk after is gone (retention, a reset floor): we
            # cannot catch up; joined again.
            if {[dict getdef $result error_condition ""] eq "item-not-found"} {
                dict unset Walks $c
                $self Set $c after ""
                $self SaveChannels
                $self Rejoin $c
                return
            }
            $self WalkDone $c
            return
        }
        set chat ${c}?join
        if {[llength [dict get $result messages]]} {
            if {[catch {
                lassign [$client message IngestMamBatch $chat $result] parsed toStore
                if {[llength $toStore]} {
                    set stored [$client message messagestore store $toStore]
                    if {[llength [dict get $stored inserted]]} { catch {$client message EmitTail $chat} }
                }
            } err]} {
                jlog warn "mls: $c: an archive page was not filed: $err"
            }
        }
        set last [dict getdef $result last ""]
        if {$last ne ""} {
            $self Set $c after $last
            $self SaveChannels
        }
        if {![dict getdef $result complete 1] && $last ne ""} {
            $self WalkPage $c
            return
        }
        $self WalkDone $c
    }

    # The walk is over: the live messages that waited for it, in their
    # order (one the walk brought is applied once).
    method WalkDone {c} {
        set waiting [dict getdef $Walks $c {}]
        dict unset Walks $c
        foreach st $waiting { catch {$self Live $c $st} }
        $self Recount $c
        # A walk that left us behind the channel's epoch (rows we were not
        # given: a reset floor) is a dead end: joined again (M4).
        if {[$self Has $c]} { $self Discover $c [mymethod BehindCheck $c] }
    }

    method BehindCheck {c isMls} {
        if {!$isMls || ![$self Has $c] || [dict exists $Busy $c] || [dict exists $Walks $c]} return
        set theirs [dict getdef $LastInfo $c -1]
        set ours [lindex [tacky::mls::call epoch [$mls Device] [$self GroupId $c]] 0]
        if {$theirs > $ours} {
            jlog inform "mls: $c: the channel is at epoch $theirs, we at $ours after a walk; joining again"
            $self Rejoin $c
        }
    }

    # -- what comes from a channel -------------------------------------------------

    # The message chain (client.tcl, before muc): 1 when $stanza was a
    # channel's.
    method OnMessage {stanza} {
        set from [xsearch $stanza -get @from]
        if {$from eq "" || [catch {jid norm [jid bare $from]} c]} { return 0 }
        # The live wire (mls-1 §6.1): the MUC/Sub `messages` item the
        # service sends a subscribed member's bare JID, the channel's
        # groupchat inside it. 0 for a wrapper with no <mls/> in it: muc's
        # and mucsub's.
        if {[jid resource $from] eq "" && [xsearch $stanza -get @type] in {"" normal}} {
            set inner {}
            foreach ev [xsearch $stanza event -ns $NS_EVENT] {
                foreach items [xsearch $ev items] {
                    if {[xsearch $items -get @node] ne $NODE_MESSAGES} continue
                    foreach it [xsearch $items item] {
                        foreach m [xsearch $it message] {
                            if {[llength [xsearch $m mls -ns $NS]]} { lappend inner $m }
                        }
                    }
                }
            }
            if {[llength $inner]} {
                foreach m $inner {
                    # The wrapper is the channel's word on its own messages only.
                    if {[catch {jid norm [jid bare [xsearch $m -get @from]]} mc] || $mc ne $c} {
                        jlog warn "mls: $c relayed a message of '[xsearch $m -get @from]': dropped"
                        continue
                    }
                    $self OnMessage $m
                }
                return 1
            }
        }
        set node [lindex [xsearch $stanza mls -ns $NS] 0]
        set type [xsearch $stanza -get @type]
        if {$node eq ""} {
            # A send of ours the channel refused.
            if {$type eq "error" && [$self IsChannel $c]} {
                set id [xsearch $stanza -get @id]
                if {$id ne ""} {
                    set err [stanza_error $stanza]
                    set cond [dict get $err condition]
                    if {[xsearch $stanza error stale-epoch -ns $NS] ne ""} {
                        # The group moved on while we sealed: walk, the
                        # send fails for the host to retry.
                        $self Walk $c
                    }
                    catch {$client message MarkOutgoingFailed ${c}?join $id $cond 1 [dict get $err text]}
                }
                return 1
            }
            return 0
        }
        if {[jid resource $from] ne ""} { return 1 }
        set kind [xsearch $node -get @type]
        if {$kind eq "welcome"} {
            # mls/1 has no Welcomes (mls-1 §4: nobody is
            # added without knowing it; a device joins by its own external
            # commit): one that comes is nobody's business here.
            jlog inform "mls: $c sent a welcome; mls/1 has none: dropped"
            return 1
        }
        if {$type ne "groupchat"} { return 1 }
        if {![$self IsChannel $c]} {
            # A channel we did not know as MLS: learnt, then read.
            if {![dict exists $Channels $c] || [dict get $Channels $c state] ne "off"} {
                $self Discover $c [list apply {{self c stanza isMls} {
                    if {$isMls} { $self Live $c $stanza }
                }} $self $c $stanza]
            }
            return 1
        }
        $self Live $c $stanza
        return 1
    }

    # A live message of a channel: applied now, or after the walk running.
    method Live {c stanza} {
        if {[dict exists $Walks $c]} {
            dict lappend Walks $c $stanza
            return
        }
        set node [$self Apply $c $stanza 0]
        if {$node eq ""} return
        lassign $node node own ownId
        $client message ingestLive ${c}?join $node $own $ownId
        set sid [$self StanzaId $c $stanza]
        if {$sid ne ""} {
            $self Set $c after $sid
            $self SaveChannels
        }
    }

    # An archived message of a channel (message.tcl, through tacky_mls
    # decryptForwarded): the message it held, or "", or one marked unread.
    method Decrypt {msgNode ts} {
        set from [xsearch $msgNode -get @from]
        if {[catch {jid norm [jid bare $from]} c]} { return "" }
        if {![$self IsChannel $c]} {
            return [$self Unreadable $msgNode]
        }
        set r [$self Apply $c $msgNode 1]
        if {$r eq ""} { return "" }
        lindex $r 0
    }

    method StanzaId {c node} {
        foreach s [xsearch $node stanza-id -ns urn:xmpp:sid:0] {
            set by [xsearch $s -get @by]
            if {![catch {jid norm $by} by] && $by eq $c} { return [xsearch $s -get @id] }
        }
        return ""
    }

    # Apply one fanned-out message (§6.1) in its turn: a commit, a
    # proposal, a hint, a transition, or an application message, which
    # comes back as {NODE IS_OWN OWN_ID} in the room shape message.tcl files.
    method Apply {c node isMam} {
        set m [lindex [xsearch $node mls -ns $NS] 0]
        set kind [xsearch $m -get @type]
        set sid [$self StanzaId $c $node]
        set applied [dict getdef $Applied $c {}]
        if {$sid ne "" && [dict exists $applied $sid] && $kind ne "app"} { return "" }
        if {$sid ne ""} {
            dict set applied $sid 1
            if {[dict size $applied] > $APPLIED_KEEP} {
                set applied [dict remove $applied [lindex [dict keys $applied] 0]]
            }
            dict set Applied $c $applied
        }
        switch -- $kind {
            commit {
                # One past our epoch is applied when the walk brings it in
                # its turn: not marked applied now.
                if {[$self OnCommit $c $m $isMam] eq "later" && $sid ne ""} {
                    dict unset Applied $c $sid
                }
                return ""
            }
            proposal {
                if {[$self OnProposal $c $m] eq "later" && $sid ne ""} { dict unset Applied $c $sid }
                return ""
            }
            commit-needed { $self OnHint $c; return "" }
            enabled {
                $self NoticeBy $c enabled [xsearch $m -get @by]
                if {!$isMam} { $self Discover $c [mymethod AfterEnabled $c] }
                return ""
            }
            disabled {
                $self NoticeBy $c disabled [xsearch $m -get @by]
                if {[$self Get $c pinned]} {
                    $self Lock $c off ""
                } else {
                    $self Off $c
                }
                return ""
            }
            app { return [$self OnApp $c $node $m $isMam] }
        }
        return ""
    }

    method AfterEnabled {c isMls} {
        if {$isMls} { $self Join $c }
    }

    method Bytes {m} {
        if {[catch {binary decode base64 -strict [xsearch $m -get body]} b]} { return "" }
        return $b
    }

    method OnCommit {c m isMam} {
        if {![$self Has $c]} return
        set bytes [$self Bytes $m]
        if {$bytes eq ""} return
        set d [$mls Device]
        set g [$self GroupId $c]
        set ours [lindex [tacky::mls::call epoch $d $g] 0]
        set at [xsearch $m -get @epoch]
        if {![string is wideinteger -strict $at]} {
            if {[catch {tacky::mls::call peek $bytes} p]} return
            set at [lindex $p 1]
        }
        # A row of another group (an old one under this channel: a backup
        # import, MLS off and on) is none of ours: skipped, no rejoin (L7).
        if {![catch {tacky::mls::call peek $bytes} pk] && [lindex $pk 0] ne $g} { return }
        if {$at < $ours} return
        if {$at > $ours} {
            # A commit past our epoch: we missed one, the archive has it.
            if {!$isMam} { $self Walk $c }
            return later
        }
        # The service stamps every handshake row: one without its stamp is
        # its fault, refused as a wrong one.
        set stamped [xsearch $m -get @from]
        if {$stamped eq "" || [catch {jid norm $stamped} stamped]} { set stamped "-" }
        set before [lmap {i id k} [tacky::mls::call leaves $d $g] { set id }]
        if {[catch {tacky::mls::call process_ds $d $bytes $stamped} got]} {
            # Our own commit, merged at its verdict, comes back here too.
            if {[string match "*own message*" $got]} return
            if {[string match "*refused:*" $got]} {
                # A commit that adds someone, or whose committer is not the
                # JID the service stamped (mls-1 §4, §8, A7 a): not merged.
                # The service took it, so the group moved on without us:
                # nothing is sent, the channel says so.
                $self Compromised $c [expr {[string match "*adds*" $got]
                    ? "The channel's service took a commit that adds a member"
                    : [string match "*stamped*" $got]
                    ? "The channel's service gave a commit to another sender"
                    : "The channel's service took a commit mls/1 forbids ([string range $got [string first refused: $got]+9 end])"}]
                return
            }
            jlog warn "mls: $c: a commit at our epoch does not apply ($got); joining again"
            $self Rejoin $c
            return
        }
        lassign $got what epoch active committer external
        $mls Save
        if {$active ne "1"} {
            # Put out of the group (access lost, or our SelfRemove taken).
            catch {tacky::mls::call delete $d $g}
            $mls Save
            $self Set $c state removed joined -1 removed 1
            $self SaveChannels
            $self Notice $c removed
            $self Release $c
            $self Tell $c
            return
        }
        dict set Reported $c {}
        $self Recount $c
        $self GroupChanged $c $before $external
    }

    # A commit changed the group's leaves: a voice channel's publishers
    # send their key again (one added) or a new one (one removed), §12.2.
    # EXTERNAL: the commit was an external one, a device's join. A device
    # joining again (out of a voice call and back in) takes the place of
    # its own old leaf under the same credential and signature key, so the
    # leaves read the same before and after; it is still one added, which
    # holds none of our keys.
    method GroupChanged {c before {external 0}} {
        if {![$self Has $c]} return
        set after [lmap {i id k} [tacky::mls::call leaves [$mls Device] [$self GroupId $c]] { set id }]
        set added [lmap id $after { if {$id in $before} continue; set id }]
        set removed [lmap id $before { if {$id in $after} continue; set id }]
        if {$external eq "1" && ![llength $added]} { set added [list rejoined] }
        if {![llength $added] && ![llength $removed]} return
        catch {$client muxvoice OnGroupChange $c [llength $added] [llength $removed]}
    }

    method OnProposal {c m} {
        if {![$self Has $c]} return
        set bytes [$self Bytes $m]
        if {$bytes eq ""} return
        set d [$mls Device]
        set stamped [xsearch $m -get @from]
        if {$stamped eq "" || [catch {jid norm $stamped} stamped]} { set stamped "-" }
        if {[catch {tacky::mls::call process_ds $d $bytes $stamped} got]} {
            # A stale one (its epoch gone), our own, or an external one
            # that is no Remove (tacky-mls refuses it): nothing kept. One
            # of a later epoch is the walk's to bring again in its turn (M4).
            jlog warn "mls: $c: a proposal not kept: $got"
            if {![catch {tacky::mls::call peek $bytes} pk]
                    && [lindex $pk 1] > [lindex [tacky::mls::call epoch $d [$self GroupId $c]] 0]} {
                return later
            }
            return
        }
        $mls Save
    }

    # The service holds proposals no commit took up (§5.4): every member
    # may commit them; each waits a moment, and the first wins.
    method OnHint {c} {
        if {![$self Has $c] || [dict exists $Busy $c] || [dict exists $Hints $c]} return
        set leaves [expr {[llength [tacky::mls::call leaves [$mls Device] [$self GroupId $c]]] / 3}]
        set span [expr {min($HINT_JITTER_MS * (1 + $leaves / $HINT_PER_LEAVES), $HINT_JITTER_MAX_MS)}]
        set wait [expr {int(rand() * $span)}]
        dict set Hints $c [tacky::clock after $wait [mymethod CommitHeld $c]]
    }

    method CommitHeld {c} {
        dict unset Hints $c
        if {![$self Has $c] || [dict exists $Busy $c]} return
        if {[dict exists $Walks $c]} {
            # The walk brings what was missed first; the hint waits for it.
            $self OnHint $c
            return
        }
        set d [$mls Device]
        set g [$self GroupId $c]
        if {[lindex [tacky::mls::call pending_proposals $d $g] 0] == 0} return
        $self SendCommit $c {}
    }

    # Our commit of the held proposals (and $removes), at the service. It
    # stays pending until the verdict: merged on the result, dropped on a
    # refusal (its proposals kept unless the epoch moved on).
    method SendCommit {c removes} {
        set d [$mls Device]
        set g [$self GroupId $c]
        set epoch [lindex [tacky::mls::call epoch $d $g] 0]
        if {[catch {tacky::mls::call commit_ds $d $g 0 {*}$removes} got]} {
            jlog inform "mls: $c: no commit made: $got"
            return
        }
        lassign $got commit welcome info
        dict set Busy $c commit
        $mls Save
        $self Paced handshake commit $c [j commit -ns $NS -epoch $epoch {
            j message -body [binary encode base64 $commit]
            j group-info -body [binary encode base64 $info]
        }] [mymethod OnCommitVerdict $c $epoch] [mymethod CommitSent $c $epoch]
    }

    # Our commit went on the wire: its verdict is waited for from now.
    method CommitSent {c epoch} {
        catch {tacky::clock after cancel [dict getdef $CommitTimers $c ""]}
        dict set CommitTimers $c [tacky::clock after $COMMIT_WAIT_MS [list catch [mymethod CommitTimedOut $c $epoch]]]
    }

    method OnCommitVerdict {c epoch stanza} {
        if {[dict getdef $Busy $c ""] ne "commit"} return
        dict unset Busy $c
        catch {tacky::clock after cancel [dict getdef $CommitTimers $c ""]}
        dict unset CommitTimers $c
        set d [$mls Device]
        set g [$self GroupId $c]
        if {[xsearch $stanza -get @type] eq "result"} {
            set before [lmap {i id k} [tacky::mls::call leaves $d $g] { set id }]
            if {[catch {tacky::mls::call merge $d $g} err]} {
                jlog warn "mls: $c: our commit taken but not merged: $err"
                $self Rejoin $c
                return
            }
            $mls Save
            $self Set $c updated [$mls Now]
            dict set Reported $c {}
            $self Recount $c
            $self GroupChanged $c $before
            return
        }
        set cond [dict get [stanza_error $stanza] condition]
        catch {tacky::mls::call discard_keeping $d $g [expr {$cond ne "conflict"}]}
        $mls Save
        jlog inform "mls: $c: our commit was refused ($cond)"
        if {$cond eq "conflict"} { $self Walk $c }
        if {$cond eq "resource-constraint"} {
            # Too fast for the service: the held proposals again later.
            $self Later $BACKOFF_MS [mymethod CommitHeld $c]
        }
        $self Release $c
    }

    method CommitTimedOut {c epoch} {
        dict unset CommitTimers $c
        if {[dict getdef $Busy $c ""] ne "commit"} return
        dict unset Busy $c
        $self Unqueue $c commit
        catch {tacky::mls::call discard_keeping [$mls Device] [$self GroupId $c] 0}
        $mls Save
        $self Walk $c
    }

    # The service did what it may not (a commit that adds, a commit given
    # to another sender): nothing is sent to the group any more, and the
    # user is told (A7 a). Leaving and joining again is the user's.
    method Compromised {c why} {
        jlog warn "mls: $c: $why; nothing is sent there"
        $self Set $c state compromised error $why
        $self SaveChannels
        $self Notice $c refused [dict create reason $why]
        $self Tell $c
    }

    # The group moved on without us: dropped, and joined again.
    method Rejoin {c} {
        $self Unqueue $c
        catch {tacky::mls::call delete [$mls Device] [$self GroupId $c]}
        $mls Save
        $self Set $c joined -1
        $self Join $c
    }

    # An application message (§6.2): opened, its sender checked three ways
    # (the service's stamp, the credential, the envelope), in the room shape.
    method OnApp {c node m isMam} {
        set bytes [$self Bytes $m]
        if {$bytes eq ""} { return "" }
        set hash [::tacky::MlsCtHash $bytes]
        if {[dict exists $Sent $hash]} {
            lassign [dict get $Sent $hash] inside ownId
            if {[$self FrameKeyOf $inside] ne ""} { return "" }
            set out [$self Shape $c $node $inside [$self Me] [$mls MyDev]]
            if {$out eq ""} { return "" }
            if {$ownId eq ""} { set ownId [xsearch $node origin-id -ns urn:xmpp:sid:0 -get @id] }
            return [list $out 1 $ownId]
        }
        if {[dict exists $OpenedMsgs $hash]} {
            lassign [dict get $OpenedMsgs $hash] content jid dev osid
            # The same ciphertext under another archive id: the service
            # replayed it; not a second row.
            set sid [$self StanzaId $c $node]
            if {$osid ne "" && $sid ne "" && $sid ne $osid} {
                jlog warn "mls: $c: a message replayed under another id ($sid, first $osid): dropped"
                return ""
            }
            set out [$self Shape $c $node $content $jid $dev]
            if {$out eq ""} { return "" }
            set own [expr {$jid eq [$self Me]}]
            return [list $out $own [expr {$own ? [xsearch $node origin-id -ns urn:xmpp:sid:0 -get @id] : ""}]]
        }
        if {![$self Has $c]} {
            return [list [$self Unreadable $node] 0 ""]
        }
        set d [$mls Device]
        set g [$self GroupId $c]
        set ours [lindex [tacky::mls::call epoch $d $g] 0]
        set at [xsearch $m -get @epoch]
        if {[string is wideinteger -strict $at] && $at > $ours} {
            if {!$isMam} { $self Walk $c }
            return [list [$self NotForUs $node] 0 ""]
        }
        if {[string is wideinteger -strict $at] && $at < [$self Get $c joined]} {
            return [list [$self NotForUs $node] 0 ""]
        }
        if {[catch {tacky::mls::call process_ds $d $bytes ""} got]} {
            jlog debug "mls: $c: a message does not open: $got"
            return [list [$self NotForUs $node] 0 ""]
        }
        $mls Save
        lassign $got kind sender plain
        if {$kind ne "application"} { return "" }
        set key ""
        foreach {i identity k} [tacky::mls::call leaves $d $g] {
            if {$identity eq $sender} { set key $k; break }
        }
        return [$self Judged $c $node $m $sender $key $plain $hash $isMam 0]
    }

    # An opened application message, its sender judged: {NODE IS_OWN
    # OWN_ID}, "" for one not shown, or "" now and held while the sender's
    # leaf is not judged yet (its OMEMO key fetched, its JID read in the
    # participant list), at most HOLD_MS (A7 b); $final 1 once that wait
    # is over.
    method Judged {c node m sender key plain hash isMam final} {
        lassign [$self Verdict $c $sender $key] state jid dev
        # A device this device's own policy does not trust is still the
        # sender: shown, its row marked (untrusted_sender, OMEMO's).
        if {$state eq "untrusted"} { set state ok }
        if {$state eq "unpinned" && !$final} {
            if {$jid ne ""} { $mls PinLeaf $c $jid $dev }
            dict set HeldMsgs $hash [dict create c $c node $node m $m sender $sender key $key \
                plain $plain mam $isMam until [expr {[tacky::clock milliseconds] + $HOLD_MS}]]
            $self Later $HOLD_MS [mymethod SettleHeld]
            return ""
        }
        if {$state ne "ok"} {
            jlog inform "mls: $c: a message from a device that is not vouched ($jid/$dev) is not shown"
            catch {$self Recount $c}
            return ""
        }
        set stamped [xsearch $m -get @from]
        if {$stamped eq "" || [catch {jid norm $stamped} stamped] || $stamped ne $jid} {
            jlog warn "mls: $c: a message the service gives to '$stamped' is signed by $jid; not shown"
            return ""
        }
        if {[catch {::tacky::xmpp::sce::unwrap $plain -from $jid -to $c -groupchat 1} env]} {
            jlog warn "mls: $c: a message from $jid has an envelope that does not check: $env"
            return ""
        }
        # A voice channel's frame key (§12.1): no row; muxvoice takes it.
        set fk [$self FrameKeyOf [dict get $env content]]
        if {$fk ne ""} {
            $self OnFrameKey $c $jid $fk
            return ""
        }
        dict set OpenedMsgs $hash [list [dict get $env content] $jid $dev [$self StanzaId $c $node]]
        if {[dict size $OpenedMsgs] > $APPLIED_KEEP} {
            set OpenedMsgs [dict remove $OpenedMsgs [lindex [dict keys $OpenedMsgs] 0]]
        }
        set out [$self Shape $c $node [dict get $env content] $jid $dev]
        if {$out eq ""} { return "" }
        set own [expr {$jid eq [$self Me]}]
        set ownId ""
        if {$own} {
            # Ours from another device of the account: a carbon of sorts.
            set ownId [xsearch $node origin-id -ns urn:xmpp:sid:0 -get @id]
        }
        list $out $own $ownId
    }

    # The held messages whose sender's judgement settled (or whose wait is
    # over): shown, filed in the channel's chat, or dropped.
    method SettleHeld {} {
        set now [tacky::clock milliseconds]
        dict for {hash h} $HeldMsgs {
            dict with h {}
            lassign [$mls Classify $sender $key] state jid dev
            set over [expr {$now >= $until}]
            if {$state eq "ok"} {
                set member [$self Member $c $jid]
                if {$member eq "wait" && !$over} continue
            } elseif {$state in {unpinned unknown} && !$over} {
                continue
            }
            dict unset HeldMsgs $hash
            if {[catch {$self Judged $c $node $m $sender $key $plain $hash $mam 1} r]} {
                jlog warn "mls: $c: a held message: $r"
                continue
            }
            if {$r eq ""} continue
            lassign $r out own ownId
            if {[catch {$client message ingestLive ${c}?join $out $own $ownId} err]} {
                jlog warn "mls: $c: a held message was not filed: $err"
            }
        }
    }

    # -- voice frame keys (mls-1 §12) -------------------------------------------------

    # The <frame-key/> of an envelope's content, "" for none.
    method FrameKeyOf {content} {
        foreach c $content {
            if {[dict get $c tag] eq "frame-key" && [dict getdef $c ns ""] eq $NS_VOICE} { return $c }
        }
        return ""
    }

    # A frame key from $jid's vouched device: taken only when the
    # participant list gives the occupant id it names to that JID, for
    # this channel, well formed; else dropped and said (§12.1).
    method OnFrameKey {c jid fk {again 0}} {
        set occ [xsearch $fk -get @identity]
        set index [xsearch $fk -get @index]
        set ch [xsearch $fk -get @channel]
        if {$ch ne "" && ([catch {jid norm $ch} ch] || $ch ne $c)} {
            jlog warn "mls: $c: a frame key from $jid names another channel ($ch): dropped"
            return
        }
        if {![string is integer -strict $index] || $index < 0 || $index > 255
                || [catch {binary decode base64 -strict [xsearch $fk -get body]} key]
                || [string length $key] != 32 || $occ eq ""} {
            jlog warn "mls: $c: a malformed frame key from $jid: dropped"
            return
        }
        set owner [dict getdef [dict getdef $Occupants $c {}] $occ ""]
        if {$owner eq "" && !$again} {
            # The list may be older than the occupant: read again, and the
            # key looked at once more then.
            dict lappend KeysWaiting $c [list $jid $fk]
            dict unset Members $c
            $self ReadMembers $c
            return
        }
        if {$owner ne $jid} {
            jlog warn "mls: $c: a frame key for occupant $occ ([expr {$owner eq "" ? "unknown" : $owner}]) sent by $jid: dropped"
            return
        }
        if {[catch {$client muxvoice OnFrameKey $c $occ $index $key} err]} {
            jlog inform "mls: $c: a frame key not taken: $err"
        }
    }

    # Our frame key for the voice channel $c, sent as an application
    # message of its group (§12.1). An error when the group is not ready.
    method SendFrameKey {c identity index key} {
        if {[$self Get $c state] eq "verifying" && [$self Has $c]} {
            # A newcomer being judged: sent once it is vouched (M5).
            dict lappend KeysOut $c [list $identity $index $key]
            return
        }
        if {[$self Get $c state] ne "ready" || ![$self Has $c]} { error "the voice channel's group is not ready" }
        set st [j message -to $c -type groupchat -id fk[tacky::clock microseconds] {
            j frame-key -ns $NS_VOICE -channel $c -identity $identity -index $index \
                -body [binary encode base64 $key]
            j store -ns urn:xmpp:hints
        }]
        $client write [$self Seal $c $st]
    }

    # $command hears 1 once $c's group is ready (joined first when it is
    # not), 0 when it failed or READY_WAIT_MS passed (§12.4).
    method WhenReady {c command} {
        if {[$self Get $c state] eq "ready" && [$self Has $c]} {
            tacky::clock after 0 [list {*}$command 1]
            return
        }
        dict lappend Waiters $c $command
        $self Later $READY_WAIT_MS [mymethod ReadyTimedOut $c $command]
        if {[$self Get $c state] ni {joining verifying}} {
            dict unset Refused $c
            $self Discover $c [list apply {{self c isMls} {
                if {$isMls} { $self Join $c } else { $self Tell $c }
            }} $self $c]
        }
    }

    method ReadyTimedOut {c command} {
        if {![dict exists $Waiters $c]} return
        set ws [dict get $Waiters $c]
        set i [lsearch -exact $ws $command]
        if {$i < 0} return
        dict set Waiters $c [lreplace $ws $i $i]
        if {![llength [dict get $Waiters $c]]} { dict unset Waiters $c }
        catch {{*}$command 0}
    }

    # $node in the room shape: from channel/NICK, the envelope's content
    # (but what is the server's to say), the outside children that may
    # stand in the clear, our marks.
    method Shape {c node content jid dev} {
        set nick [$self NickOf $c $node $jid]
        if {[catch {jid norm $c/$nick} full] || ![jid valid $full]} { return "" }
        set out [$mls Opened $node $content $jid $dev]
        dict set out attrs from $full
        # An occupant id the participant list gives another JID is not
        # this row's (M3): dropped, so the row is not keyed as theirs.
        set occ [xsearch $out occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
        set owner [dict getdef [dict getdef $Occupants $c {}] $occ ""]
        if {$occ ne "" && $owner ne "" && $owner ne $jid} {
            dict set out children [lmap ch [dict get $out children] {
                if {[dict get $ch tag] eq "occupant-id"} continue
                set ch
            }]
        }
        return $out
    }

    # The sender's nick: the room's participant list by occupant id where
    # it is known, else the local part of the JID.
    # The sender's nick from its vouched JID through the participant list,
    # never from the occupant id the service stamps:
    # an occupant id the list gives another JID is ignored and said.
    method NickOf {c node jid} {
        set occ [xsearch $node occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
        set owner [dict getdef [dict getdef $Occupants $c {}] $occ ""]
        if {$occ ne "" && $owner ne "" && $owner ne $jid} {
            jlog warn "mls: $c: a row of $jid stamped with $owner's occupant id; the id ignored"
        }
        set nick [dict getdef [dict getdef $JidNicks $c {}] $jid ""]
        if {$nick ne ""} { return $nick }
        set local [jid username $jid]
        expr {$local eq "" ? $jid : $local}
    }

    # -- what goes to a channel -----------------------------------------------------

    # A groupchat message with content to an MLS channel: sealed, or ""
    # while it waits for the group (joined, then judged).
    method Outgoing {stanza} {
        set c [jid norm [jid bare [xsearch $stanza -get @to]]]
        set content 0
        foreach child [dict get $stanza children] {
            if {[dict get $child tag] eq "mls" && [dict getdef $child ns ""] eq $NS} { return $stanza }
            if {![$mls IsOutsideChild $child] || [dict get $child tag] eq "subject"} { set content 1 }
        }
        if {!$content} { return $stanza }
        set state [$self Get $c state]
        if {$state ne "ready" || ![$self Has $c] || [dict exists $Walks $c] || [dict exists $Busy $c]} {
            dict lappend Held $c $stanza
            if {$state in {none failed} || ![$self Has $c] && $state ni {left removed joining}} { $self Join $c }
            return ""
        }
        $self Seal $c $stanza
    }

    # What waited goes, once the group is ready; a failed or left one
    # fails what waited.
    method Release {c} {
        set held [dict getdef $Held $c {}]
        if {![llength $held]} return
        set state [$self Get $c state]
        if {$state eq "ready" && [$self Has $c]} {
            dict unset Held $c
            foreach st $held { catch {$client write $st} }
            return
        }
        if {$state in {failed none off left removed locked}} {
            dict unset Held $c
            foreach st $held {
                set id [xsearch $st -get @id]
                if {$id ne ""} {
                    catch {$client message MarkOutgoingFailed ${c}?join $id not-acceptable 1 \
                        "The channel's MLS group is not ready"}
                }
            }
        }
    }

    method Seal {c stanza} {
        set d [$mls Device]
        set g [$self GroupId $c]
        # A subject is content here (mls/0's rule keeps it outside for a
        # room): inside the envelope.
        lassign [$mls Envelope $c $stanza {subject}] plain inside outside
        set ct [lindex [tacky::mls::call encrypt $d $g $plain] 0]
        $mls Save
        set epoch [lindex [tacky::mls::call epoch $d $g] 0]
        set id [xsearch $stanza -get @id]
        set origin [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
        dict set Sent [::tacky::MlsCtHash $ct] [list $inside [expr {$origin ne "" ? $origin : $id}]]
        if {[dict size $Sent] > $APPLIED_KEEP} { set Sent [dict remove $Sent [lindex [dict keys $Sent] 0]] }
        set attrs [list -to $c -type groupchat]
        if {$id ne ""} { lappend attrs -id $id }
        j message {*}$attrs {
            j mls -ns $NS -type app -epoch $epoch -body [binary encode base64 $ct]
            j store -ns urn:xmpp:hints
            j encryption -ns urn:xmpp:eme:0 -namespace $NS -name MLS
            foreach o $outside {
                if {[dict get $o tag] in {store encryption}} continue
                j #as-is $o
            }
        }
    }

    # -- unreadable shapes ---------------------------------------------------------

    method Unreadable {msgNode} {
        # Every path that marks a line unreadable says so here, with the
        # method that decided it.
        if {[catch {lindex [self caller] 2} why]} { set why "" }
        jlog debug "mls/1: the line [xsearch $msgNode -get @id] from\
            [xsearch $msgNode -get @from] is marked unreadable ($why)"
        dict set msgNode children [lmap c [dict get $msgNode children] {
            if {[dict get $c tag] eq "mls"} continue
            set c
        }]
        dict set msgNode unreadable unreadable:$NS
        return $msgNode
    }

    method NotForUs {msgNode} {
        dict set msgNode children [lmap c [dict get $msgNode children] {
            if {[dict get $c tag] eq "mls"} continue
            set c
        }]
        dict set msgNode mls_decrypted 1
        dict set msgNode omemo_unreadable not_for_us
        return $msgNode
    }

    method OnTrustChanged {args} {
        dict for {c v} $Channels {
            if {[dict get $v state] in {ready verifying untrusted}} { catch {$self Recount $c} }
        }
    }

    # -- rooms and sessions ----------------------------------------------------------

    # A session up: every channel we are in is walked (what came while we
    # were away), one that was joining joins again.
    method OnReady {args} {
        dict for {c v} $Channels {
            switch -- [dict get $v state] {
                ready - verifying - compromised {
                    if {[catch {$self Walk $c} err]} { jlog warn "mls: $c: $err" }
                }
                joining {
                    dict unset Busy $c
                    catch {$self Join $c}
                }
            }
        }
        $self ArmTick
        $self Tick
    }

    # Hourly: the daily self-updates that are due, while connected.
    method ArmTick {} {
        catch {tacky::clock after cancel $TickId}
        set TickId [tacky::clock after $TICK_MS [mymethod Ticked]]
    }

    method Ticked {} {
        $self ArmTick
        if {![catch {$client iq IsLive} live] && !$live} return
        if {[catch {$self Tick} err]} { jlog inform "mls: no update: $err" }
    }

    # The daily self-update of every group we are in (PCS): an empty
    # commit, once a day. Not while the channel's archive is walked (the
    # commit would be made at the epoch before what the walk brings) or
    # one of ours is out: the next tick looks again.
    method Tick {} {
        set now [$mls Now]
        dict for {c v} $Channels {
            if {[dict get $v state] ne "ready" || $now - [dict get $v updated] < $DAY_MS} continue
            if {[dict exists $Walks $c] || [dict exists $Busy $c]} continue
            if {[catch {$self SendCommit $c {}} err]} { jlog inform "mls: $c: no update: $err" }
        }
    }

    # A MUX room joined natively: its MLS channels (the room's channel
    # list says which) are joined too, and its participants' nicks learnt.
    method OnRoomJoined {args} {
        set room [dict getdef $args -room ""]
        if {$room eq ""} return
        if {![$mls Usable]} {
            jlog warn "mls: $room joined, but MLS is not usable on this device (no tacky::mls, OMEMO identity or store): its MLS channels are not joined"
            return
        }
        if {[catch {$client mux channels -room $room -command [mymethod OnRoomChannels $room] \
                -onerror [list apply {{room args} { jlog warn "mls: $room: its channel list was not read: [join $args]" }} $room]} err]} {
            jlog warn "mls: $room: its channel list was not asked: $err"
        }
        $self LearnNicks $room
    }

    method OnRoomChannels {room items} {
        foreach ch $items {
            if {![dict getdef $ch mls 0] || [dict getdef $ch kind text] ne "text"} continue
            set c [dict get $ch jid]
            if {[$self Has $c] && [$self Get $c state] in {ready verifying compromised untrusted}} {
                $self Walk $c
                continue
            }
            # Removed, left or locked: the user's to join again (no loop).
            if {[$self Get $c state] in {removed left locked}} continue
            if {[catch {$self Join $c} err]} { jlog warn "mls: $c: not joined: $err" }
        }
    }

    method LearnNicks {room} {
        catch {$self ReadPages $room {} "" [mymethod OnNicks $room] [list apply {{args} {}}]}
    }

    method OnNicks {room result} {
        set map {}
        foreach p [dict getdef $result participants {}] {
            set occ [dict getdef $p occupant_id ""]
            set nick [dict getdef $p nick ""]
            if {$occ ne "" && $nick ne ""} { dict set map $occ $nick }
        }
        set ::_mlsds_nicks($self,$room) $map
    }

    # Out of a MUX room: out of its channels' groups too (SelfRemove).
    method OnRoomLeft {args} {
        set room [dict getdef $args -room ""]
        dict for {c v} $Channels {
            if {[dict get $v room] eq $room && [$self Has $c]} { catch {$self Leave $c} }
        }
    }
}
