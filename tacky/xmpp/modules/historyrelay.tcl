# tacky_historyrelay - messages a device cannot read, asked of another
# device of the account that the user verified, and handed over without a
# question (https://ns.another.im/history-relay/0, docs/protocol/history-relay-0.md).
# One per account.
#
# historytransfer.tcl hands a device everything at once, on the word of two
# people at two screens. This is the other half: once the user verified a
# device of theirs (OMEMO's own verification, on both sides), that device
# is answered when it asks for messages by their ids, a few at a time, and
# nobody is asked anything. A device nobody verified is told nothing.
#
# Every stanza is an iq between two full JIDs of the account; one from any
# other bare JID is refused.
#
#   asker -> holder   <info xmlns=NS/>                       (iq get)
#   holder -> asker   <info xmlns=NS device='D'/>
#
# which OMEMO device the holder is: the asker needs it to seal to, and
# takes it on no more than that -- the answer's signature is what counts.
#
#   asker -> holder   <request xmlns=NS id='R'><sealed xmlns='https://ns.another.im/sealed/1' .../></request>   (iq set)
#   holder -> asker   <relay xmlns=NS id='R'><sealed xmlns='https://ns.another.im/sealed/1' .../></relay>       (the result)
#
# R is the asker's, 32 hex digits. Both envelopes are pte_seal.tcl's under
# the context {NS R}, signed by the sender's OMEMO identity. The request
# is sealed to the holder's seal key alone (https://ns.another.im/drafts-keys/0,
# checked under the identity OMEMO pinned for it); the answer to `key`, a
# one-time X25519 key the asker drew for this request and forgets when it
# ends, so a kept answer cannot be opened later. The request's text:
#   <ask xmlns=NS id='R' key='B64'>
#     <msg chat='JID' id='STANZA-ID' origin='ORIGIN-ID' from='JID'/>...
#   </ask>
# at most ASK_MAX of them; the answer's:
#   <told xmlns=NS id='R'>
#     <result xmlns='urn:xmpp:mam:2' ...>...</result>...     (as a transfer's record)
#     <missing chat='JID' id='STANZA-ID' origin='ORIGIN-ID'/>...
#   </told>
# a <result/> for each message the holder read and may hand over
# (messagestore transferLookup: OMEMO, never a secret chat's), <missing/>
# for the rest. A holder that would write more than TOLD_BYTES leaves the
# rest out, named in neither list: they are asked for again.
#
# The holder answers only a device of ours that the user verified, whose
# request is signed under the key pinned for it and is no older than
# FRESH_MS; anything else is <forbidden/>, with nothing said of why. It
# answers at most REQUESTS_MAX requests and MESSAGES_MAX messages in
# WINDOW_MS per device. The setting `history_relay` "0" turns the answering
# off (the asking too).
#
# The asker asks START_MS after a session starts and after the last
# catch-up that stored something,
# when an own device that speaks this comes online or is verified, once
# when a history transfer here ends (never while one runs), and when told
# to (`ask`): the messages its runs count and its placeholders, newest
# first, of one device at a time (Candidates: own devices online that
# speak this and that the user verified here, present ones first, then
# the one active last). It keeps what comes as a transfer's rows are kept
# (messagestore adoptTransferred: in place of the run, `transferred_from`
# the holder's device id, no sender_fp) and tells the chats as a transfer
# does. What a device said it has not is not asked of it again in this
# session; what it left out for its answer's size is, in a later request.
# A device that answered nothing usable is not asked for DEAF_MS, one at
# its bound for BOUND_MS. With something to ask
# for and nobody to ask it looks again every RETRY_MS, RETRY_MAX times.
#
# Members of an MLS channel (since 1.3.0-rc1, the MUX MLS addendum's A4,
# mls-1 §10). A MUX channel with MLS whose `history-from-members` is on
# lets its members' devices fill each other's history in, not only the
# account's own: the asker asks a device of another account that is a
# vouched member of the channel's group (mlschannel.tcl) and that the user
# verified (OMEMO's verification of that contact's device), for that
# channel's messages alone. The holder answers only a device it verified
# in turn, that is a vouched member of the same channel now, for that
# channel's chat alone. The request carries the channel:
#   asker -> holder   <info xmlns=NS channel='C'/>                  (iq get)
#   holder -> asker   <info xmlns=NS device='D' key='B64'/>
# `key` a one-time X25519 key the holder drew for this asker (the asker's
# account has no seal key of the holder's to seal to), which the request
# is sealed to and which the holder forgets once it is used or FRESH_MS
# old; then <request id='R' channel='C'/> and <relay/> as above, signed
# by each side's OMEMO identity under the key pinned for it. Candidates:
# the channel's other members' vouched devices online (their presence
# shows them, their caps name NS), after our own devices.
#
# Tacky API (historyrelay):
#   ask                        ask now; -> how many messages are asked for
#   <Relayed>  -count N -chats L -device D   messages kept from one answer of our device D

tacky::type tacky_historyrelay {
    option -client -readonly yes

    typevariable NS https://ns.another.im/history-relay/0
    typevariable NS_SEALED1 https://ns.another.im/sealed/1
    typevariable SETTING history_relay
    # The most messages one request names, and the most an answer's text
    # holds before the rest is left for the next request.
    typevariable ASK_MAX 50
    typevariable TOLD_BYTES 131072
    # What the texts are padded to (XEP-0420's <rpad/>, last child): the
    # server learns their sizes in these steps, not the count.
    typevariable NS_SCE urn:xmpp:sce:1
    typevariable ASK_PAD 1024
    typevariable TOLD_PAD 16384
    # How old a request may be, and what one device is answered in a window.
    typevariable FRESH_MS 300000
    typevariable WINDOW_MS 3600000
    typevariable REQUESTS_MAX 120
    typevariable MESSAGES_MAX 2000
    # Long enough for an answer queued behind a large one on a shaped
    # stream (ejabberd's c2s shaper took 15-22 s over a 70 KiB answer,
    # review13 R13-INTEROP-5).
    typevariable INFO_TIMEOUT_MS 30000
    typevariable ANSWER_TIMEOUT_MS 30000
    # How long after the last catch-up the asking starts, and between two
    # requests.
    typevariable START_MS 10000
    typevariable NEXT_MS 500
    # How often, and how many times in a row, it looks again for a device
    # to ask while there is something to ask for and nobody to ask: right
    # after a sign-in the other devices' presence and caps are often not in
    # yet, and a device may be deaf for a while.
    typevariable RETRY_MS 15000
    typevariable RETRY_MAX 20
    # How long a device that answered nothing usable is not asked again,
    # and one that said it answered us enough this hour.
    typevariable DEAF_MS 600000
    typevariable BOUND_MS 3600000
    # How long one whose answer did not come in time is let be: a late
    # answer is no refusal, and the question is put to it again.
    typevariable LATE_MS 60000

    variable client
    # The asker: the request that is out, "" for none: {rid R jid J device D
    # asked {key ...}}.
    variable Out ""
    variable Timer ""
    # device JID -> {key 1 ...}: what was asked of it in this session.
    variable Asked {}
    # Devices that refused, or answered nothing usable: full JID -> the
    # clock (Now) until which they are not asked.
    variable Deaf {}
    # Full JID -> the OMEMO device it said it is (<info/>), while online.
    variable Devs {}
    # Our full JIDs online that speak this, as last seen (presence).
    variable Online {}
    # The holder: device id -> {requests {ms ...} messages {{ms n} ...}}.
    variable Served {}
    # Request ids answered, the last few hundred: a request is answered once.
    variable Seen {}
    # 1 while this module tells a chat what it kept (message <CatchupDone>),
    # which is not a catch-up to ask after.
    variable Telling 0
    # How many times in a row Pump found nobody to ask.
    variable Idle 0
    # The holder, for a channel's member (since 1.3.0-rc1): asker full
    # JID -> {channel C secret S until MS}, the one-time key its <info/>
    # answer handed out.
    variable MemberKeys {}

    constructor args {
        $self configurelist $args
        set client $options(-client)
        $client iq handler set $NS [mymethod OnRequest]
        $client iq handler get $NS [mymethod OnInfo]
        $client caps addFeature $NS
        $client bus subscribe $self message:<CatchupDone> [mymethod OnCatchup]
        # And at every session's start: a device that still holds messages
        # it cannot read asks, though no catch-up stored anything this time.
        $client bus subscribe $self <Ready> [mymethod OnSession]
        $client bus subscribe $self presence:<Changed> [mymethod OnPresence]
        $client bus subscribe $self omemo:<TrustChanged> [mymethod OnTrust]
        $client bus subscribe $self historytransfer:<Done> [mymethod OnTransferEnd]
        $client bus subscribe $self historytransfer:<Failed> [mymethod OnTransferEnd]
    }

    destructor {
        catch {$client iq unhandler set $NS}
        catch {$client iq unhandler get $NS}
        catch {$client bus unsubscribe $self}
        catch {tacky::clock after cancel $Timer}
    }

    # -- what both sides need ------------------------------------------------

    method Handle {} {
        if {[catch {$client omemo handle} h]} { return "" }
        return $h
    }

    method Me {} { jid norm [jid bare [$client cget -jid]] }

    method On {} {
        expr {[catch {$client setting get -key $SETTING} v] || $v ne "0"}
    }

    method IsOwnDevice {from} {
        if {$from eq "" || [catch {jid norm $from} full]} { return 0 }
        if {[string first / $full] < 0 || [jid bare $full] ne [$self Me]} { return 0 }
        if {![catch {jid norm [$client cget -jid]} mine] && $mine eq $full} { return 0 }
        return 1
    }

    # Whether the user verified our device $dev here.
    method Verified {h dev} {
        expr {[::xmpp::client::omemo::isDeviceId $dev] && $dev != [$h device_id]
            && [::tacky_pte_seal::OwnDeviceVerified $h [$h account_jid] $dev]}
    }

    # The text sealed to our device $dev under the request $rid: to its
    # seal key, "" when it has none that verifies, or to $pub when given
    # (the request's one-time key, for the answer).
    method Seal {h dev rid text {pub ""}} {
        if {$pub eq ""} { set pub [$client pte_seal VerifiedKey $h $dev] }
        if {$pub eq ""} { return "" }
        ::xmpp::client::pte_seal::seal [list $NS $rid] [tacky::clock microseconds] $text \
            [list [list $dev $pub]] $h $NS_SEALED1
    }

    # What a sealed envelope under $rid holds: {device text stamp}, an error
    # when it is not signed by a device of ours under its pinned key or not
    # sealed to this one: to its seal key, or to the one-time key whose
    # secret is $priv when given (an answer).
    method Unseal {h rid sealed {priv ""} {acc ""}} {
        if {$acc eq ""} { set acc [$h account_jid] }
        set context [list $NS $rid]
        set ts [::xmpp::client::pte_seal::stampOf $sealed]
        lassign [::xmpp::client::pte_seal::signature $acc $context $ts $sealed] dev msg sig
        if {[$h verify $acc $dev $msg $sig] ne "ok"} { error "the signature does not verify" }
        if {$priv eq ""} { set priv [lindex [$client pte_seal DraftKeypair] 0] }
        set text [::xmpp::client::pte_seal::open $context $ts $sealed [$h device_id] $priv]
        list $dev $text $ts
    }

    proc Key {chat id origin} { list $chat $id $origin }

    # 1 when $row's sender is the one a message was asked by ($sender:
    # {from_jid from_resource occupant_id} as it came here): the same JID
    # and, in a room, the same occupant id when both have one, else the
    # same nick. A room message whose occupant was not kept here matches
    # nothing.
    proc SameSender {sender row} {
        lassign $sender from resource occupant
        if {[catch {expr {[jid norm [jid bare $from]] eq [jid norm [jid bare [dict get $row from_jid]]]}} same]
                || !$same} { return 0 }
        set theirs [dict getdef $row occupant_id ""]
        if {$occupant ne "" && $theirs ne ""} { return [expr {$occupant eq $theirs}] }
        if {$resource eq ""} { return 0 }
        expr {$resource eq [dict getdef $row from_resource ""]}
    }

    # 1 for the answer the iq module gives a request nobody answered in
    # time (remote-server-timeout), as a server also says of a resource
    # that did not answer.
    proc TimedOut {stanza} {
        expr {[xsearch $stanza -get @type] eq "error"
            && [xsearch $stanza error remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas] ne ""}
    }

    # The text {*}$build $fill writes, with $fill (the <rpad/>'s text)
    # long enough that its UTF-8 bytes are a multiple of $step.
    proc Padded {step build} {
        set one [string length [encoding convertto utf-8 [{*}$build x]]]
        set n [expr {$step - (($one - 1) % $step)}]
        set alphabet ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789
        set fill ""
        foreach b [split [tacky::crypto::random $n] ""] {
            append fill [string index $alphabet [expr {[scan $b %c] % 62}]]
        }
        {*}$build $fill
    }

    # -- the holder ------------------------------------------------------------

    method OnInfo {stanza} {
        set channel [xsearch $stanza info -ns $NS -get @channel]
        if {$channel ne ""} {
            $self OnMemberInfo $stanza $channel
            return
        }
        if {![$self IsOwnDevice [xsearch $stanza -get @from]]} { ::tacky::xmpp::fail forbidden }
        set h [$self Handle]
        if {$h eq "" || ![$self On]} { ::tacky::xmpp::fail service-unavailable }
        $client iq respond -for $stanza -payload [j info -ns $NS -device [$h device_id]]
    }

    # Whether device $dev may be answered $n more messages now; counted when so.
    method Allow {dev n} {
        set now [tacky::clock milliseconds]
        set since [expr {$now - $WINDOW_MS}]
        set s [dict getdef $Served $dev {requests {} messages {}}]
        set requests [lmap at [dict get $s requests] { if {$at <= $since} continue; set at }]
        set messages [lmap m [dict get $s messages] { if {[lindex $m 0] <= $since} continue; set m }]
        set told 0
        foreach m $messages { incr told [lindex $m 1] }
        if {[llength $requests] >= $REQUESTS_MAX || $told + $n > $MESSAGES_MAX} {
            dict set Served $dev [dict create requests $requests messages $messages]
            return 0
        }
        lappend requests $now
        lappend messages [list $now $n]
        dict set Served $dev [dict create requests $requests messages $messages]
        return 1
    }

    method OnRequest {stanza} {
        set from [xsearch $stanza -get @from]
        set node [lindex [xsearch $stanza request -ns $NS] 0]
        if {$node ne "" && [xsearch $node -get @channel] ne ""} {
            $self OnMemberRequest $stanza $node
            return
        }
        if {![$self IsOwnDevice $from]} { ::tacky::xmpp::fail forbidden }
        if {$node eq ""} { ::tacky::xmpp::fail bad-request }
        set rid [xsearch $node -get @id]
        set sealed [lindex [xsearch $node sealed -ns $NS_SEALED1] 0]
        if {![regexp {^[0-9a-f]{32}$} $rid] || $sealed eq ""} { ::tacky::xmpp::fail bad-request }
        set h [$self Handle]
        # One answer for everything that is not a verified device's fresh
        # request: what was wrong is nobody's to learn.
        if {$h eq "" || ![$self On] || [dict exists $Seen $rid]
                || [catch {$self Unseal $h $rid $sealed} opened]} { ::tacky::xmpp::fail forbidden }
        lassign $opened dev text ts
        if {![$self Verified $h $dev] || abs([tacky::clock microseconds] - $ts) > $FRESH_MS * 1000
                || [catch {::tacky::core::xml::parse $text} doc]
                || [dict get $doc tag] ne "ask" || [dict get $doc ns] ne $NS
                || [xsearch $doc -get @id] ne $rid
                || [catch {binary decode base64 -strict [xsearch $doc -get @key]} answerKey]
                || [string length $answerKey] != 32} { ::tacky::xmpp::fail forbidden }
        set asks {}
        xsearch $doc msg -script m {
            lassign [xsearch $m -get {@chat @id @origin @from}] chat id origin sender
            if {$chat eq "" || ($id eq "" && $origin eq "")} continue
            lappend asks [list $chat $id $origin $sender]
        }
        if {![llength $asks] || [llength $asks] > $ASK_MAX} { ::tacky::xmpp::fail forbidden }
        if {![$self Allow $dev [llength $asks]]} {
            ::tacky::xmpp::fail resource-constraint -text "asked too often"
        }
        dict set Seen $rid 1
        if {[dict size $Seen] > 512} { set Seen [dict remove $Seen [lindex [dict keys $Seen] 0]] }
        $self Answer $stanza $h $dev $rid $asks $answerKey ""
    }

    # The answer to request $rid of device $dev: each asked message this
    # device read and may hand over, as a transfer's record; the rest named
    # missing. $chatOnly, when given, is the one chat a member may be told
    # of (anything else asked is missing).
    method Answer {stanza h dev rid asks answerKey chatOnly} {
        set me [$self Me]
        set store [list $client message messagestore]
        set bytes 0
        set results {}
        set missing {}
        foreach ask $asks {
            lassign $ask chat id origin sender
            set row ""
            if {$chatOnly eq "" || $chat eq $chatOnly} {
                set row [{*}$store transferLookup $chat $id $origin $sender]
            }
            if {$row eq ""} {
                lappend missing $ask
                continue
            }
            set rid2 "local-[dict get $row timestamp]"
            foreach cand [list [dict get $row server_id] [dict get $row origin_id] [dict get $row own_id]] {
                if {$cand ne ""} { set rid2 $cand; break }
            }
            set el [::tacky_backup::Node result urn:xmpp:mam:2 [dict create id $rid2] "" [list \
                [::tacky_backup::Node forwarded urn:xmpp:forward:0 {} "" [list \
                    [::tacky_backup::Node delay urn:xmpp:delay \
                        [dict create stamp [::tacky_backup::Stamp [dict get $row timestamp]]]] \
                    [::tacky_backup::MessageElement $row $me]]] \
                [::tacky_backup::RowExtension $row]]]
            set n [string length [encoding convertto utf-8 [::tacky::core::xml::write $el]]]
            # The rest is asked for again; one message always goes.
            if {[llength $results] && $bytes + $n > $TOLD_BYTES} break
            incr bytes $n
            lappend results $el
        }
        set told [Padded $TOLD_PAD [list apply {{ns nsSce rid results missing fill} {
            ::tacky::core::xml::write [j told -ns $ns -id $rid {
                foreach el $results { j #as-is $el }
                foreach m $missing {
                    lassign $m chat id origin
                    j missing -chat $chat -id $id -origin $origin
                }
                j rpad -ns $nsSce -body $fill
            }]
        }} $NS $NS_SCE $rid $results $missing]]
        # To the request's one-time key, not to the asker's seal key: an
        # answer somebody kept is dead once the asker forgot the secret.
        set envelope [$self Seal $h $dev $rid $told $answerKey]
        jlog inform "historyrelay: [llength $results] messages to device $dev, [llength $missing] it asked for are not here"
        $client iq respond -for $stanza -payload [j relay -ns $NS -id $rid { j #as-is $envelope }]
    }

    # -- the holder, for a channel's member (since 1.3.0-rc1) ---------------

    # Whether a channel's member may be answered at all: history from
    # members on for that channel here, the relay on.
    method MemberChannel {channel} {
        if {[catch {jid norm $channel} c]} { return "" }
        if {[catch {$client mls RelayChannels} cs] || $c ni $cs} { return "" }
        return $c
    }

    method OnMemberInfo {stanza channel} {
        set from [xsearch $stanza -get @from]
        set h [$self Handle]
        if {$h eq "" || ![$self On] || [catch {jid norm $from} full] || [string first / $full] < 0} {
            ::tacky::xmpp::fail forbidden
        }
        set c [$self MemberChannel $channel]
        set jid [jid bare $full]
        # A member of the channel now: one of its vouched devices is this JID's.
        set member 0
        if {$c ne "" && ![catch {$client mls ChannelOtherMembers $c} others]} {
            foreach {j d} $others { if {$j eq $jid} { set member 1; break } }
        }
        if {!$member} { ::tacky::xmpp::fail forbidden }
        lassign [tacky::crypto::generate_keypair] secret pub
        dict set MemberKeys $full [dict create channel $c secret $secret until [expr {[tacky::clock milliseconds] + $FRESH_MS}]]
        if {[dict size $MemberKeys] > 64} { set MemberKeys [dict remove $MemberKeys [lindex [dict keys $MemberKeys] 0]] }
        $client iq respond -for $stanza -payload [j info -ns $NS -device [$h device_id] -key [binary encode base64 $pub]]
    }

    method OnMemberRequest {stanza node} {
        set from [xsearch $stanza -get @from]
        set rid [xsearch $node -get @id]
        set sealed [lindex [xsearch $node sealed -ns $NS_SEALED1] 0]
        if {![regexp {^[0-9a-f]{32}$} $rid] || $sealed eq "" || [catch {jid norm $from} full]} {
            ::tacky::xmpp::fail bad-request
        }
        set h [$self Handle]
        set c [$self MemberChannel [xsearch $node -get @channel]]
        set k [dict getdef $MemberKeys $full ""]
        dict unset MemberKeys $full
        set jid [jid bare $full]
        # One answer for whatever is wrong, as for our own devices.
        if {$h eq "" || ![$self On] || $c eq "" || $k eq "" || [dict get $k channel] ne $c
                || [dict get $k until] < [tacky::clock milliseconds] || [dict exists $Seen $rid]
                || [catch {$self Unseal $h $rid $sealed [dict get $k secret] $jid} opened]} {
            ::tacky::xmpp::fail forbidden
        }
        lassign $opened dev text ts
        if {![::tacky_pte_seal::OwnDeviceVerified $h $jid $dev]
                || ![$client mls ChannelHasMember $c $jid $dev]
                || abs([tacky::clock microseconds] - $ts) > $FRESH_MS * 1000
                || [catch {::tacky::core::xml::parse $text} doc]
                || [dict get $doc tag] ne "ask" || [dict get $doc ns] ne $NS
                || [xsearch $doc -get @id] ne $rid
                || [catch {binary decode base64 -strict [xsearch $doc -get @key]} answerKey]
                || [string length $answerKey] != 32} { ::tacky::xmpp::fail forbidden }
        set asks {}
        xsearch $doc msg -script m {
            lassign [xsearch $m -get {@chat @id @origin @from}] chat id origin sender
            if {$chat eq "" || ($id eq "" && $origin eq "")} continue
            lappend asks [list $chat $id $origin $sender]
        }
        if {![llength $asks] || [llength $asks] > $ASK_MAX} { ::tacky::xmpp::fail forbidden }
        if {![$self Allow $jid/$dev [llength $asks]]} {
            ::tacky::xmpp::fail resource-constraint -text "asked too often"
        }
        dict set Seen $rid 1
        if {[dict size $Seen] > 512} { set Seen [dict remove $Seen [lindex [dict keys $Seen] 0]] }
        $self Answer $stanza $h $dev $rid $asks $answerKey ${c}?join
    }

    # -- the asker -------------------------------------------------------------

    # Now, in ms, on the process's clock (tacky::clock, which a suite
    # moves; until 2026-11-26 this type's own Skew).
    method Now {} { tacky::clock milliseconds }

    # A catch-up that stored something: asked START_MS after the last one,
    # when the walk has settled (a catch-up of many chats tells many).
    method OnCatchup {args} {
        if {$Telling} return
        if {![string is entier -strict [dict getdef $args -count 0]]
                || [dict getdef $args -count 0] <= 0} return
        set Idle 0
        tacky::clock after cancel $Timer
        set Timer [tacky::clock after $START_MS [mymethod Pump]]
    }

    # A session started: asked START_MS later, as after a catch-up. Runs
    # an earlier build left at their old stamps are put where they belong
    # first (messagestore settleRuns), and their chats' rows told.
    method OnSession {args} {
        if {![catch {$client message messagestore settleRuns} moved]} {
            foreach chat $moved { catch {$client chatlist EmitEntry $chat} }
        }
        set Idle 0
        tacky::clock after cancel $Timer
        set Timer [tacky::clock after $START_MS [mymethod Pump]]
    }

    # A device of ours that speaks this coming online is asked.
    method OnPresence {args} {
        if {[catch {$self Me} me] || [dict getdef $args -jid ""] ne $me} return
        set now [lmap o [$self OnlineDevices] { lindex $o 0 }]
        set fresh 0
        foreach jid $now { if {$jid ni $Online} { set fresh 1 } }
        foreach jid $Online { if {$jid ni $now} { dict unset Devs $jid } }
        set Online $now
        if {$fresh} { $self Soon $NEXT_MS }
    }

    # A device of ours the user just verified is asked.
    method OnTrust {args} {
        if {[catch {$self Me} me] || [dict getdef $args -jid ""] ne $me
                || [dict getdef $args -state ""] ne "trusted"} return
        $self Soon $NEXT_MS
    }

    method Soon {ms} {
        if {$Timer ne ""} return
        set Timer [tacky::clock after $ms [mymethod Pump]]
    }

    # What a history transfer did not bring is asked of the others.
    method OnTransferEnd {args} { $self Soon $NEXT_MS }

    # Whether a history transfer is under way here (lane TR's
    # `historytransfer active`; a build without it reads as not busy).
    method Busy {} {
        expr {![catch {$client historytransfer active} a] && [string is true -strict $a]}
    }

    tackymethod ask {args} {
        set h [$self Handle]
        if {$h eq ""} { error "This device has no OMEMO identity yet" }
        if {![$self On]} { error "Asking other devices for messages is turned off" }
        set n [llength [$self Wanted "" $ASK_MAX]]
        tacky::clock after cancel $Timer
        set Timer ""
        set Idle 0
        $self Pump
        return $n
    }

    # Up to $limit messages this device cannot read and has not asked $jid
    # for ("" for any device): {chat id origin from} each, newest first.
    method Wanted {jid limit {chatOnly ""}} {
        set asked [dict getdef $Asked $jid {}]
        set out {}
        set wide [expr {$chatOnly eq "" ? $limit + [dict size $asked] : 2000}]
        foreach m [$client message messagestore unreadableList $wide] {
            lassign $m chat id origin sender
            if {$chatOnly ne "" && $chat ne $chatOnly} continue
            if {[dict exists $asked [Key $chat $id $origin]]} continue
            lappend out $m
            if {[llength $out] >= $limit} break
        }
        return $out
    }

    # Our devices online that speak this: {full-JID show} each.
    method OnlineDevices {} {
        set out {}
        set me [$self Me]
        set mine ""
        catch {set mine [jid resource [$client cget -jid]]}
        dict for {res entry} [$client presence resources -jid $me] {
            if {$res eq "" || $res eq $mine} continue
            set info [dict getdef $entry client {}]
            if {$info eq "" || $NS ni [dict getdef $info features {}]} continue
            lappend out [list $me/$res [dict getdef $entry show ""]]
        }
        return $out
    }

    # The devices to ask, in order: our devices online that speak this,
    # not deaf, and the user verified here -- one whose device is not
    # known yet (it says so in <info/>) only while a verified device of
    # ours is not matched to any askable one; none at all while none is
    # verified. A deaf resource matches nothing: one that claimed a
    # device and was dropped does not keep that device's own resource
    # from being asked. Present ones first (away, xa, dnd after), then
    # the one that was active last.
    method Candidates {} {
        set h [$self Handle]
        if {$h eq ""} { return {} }
        set verified {}
        foreach row [$h trust_list -jid [$h account_jid]] {
            if {[dict get $row verified] && [dict get $row device] != [$h device_id]} {
                dict set verified [dict get $row device] [dict get $row last_active]
            }
        }
        if {![dict size $verified]} { return {} }
        set online [$self OnlineDevices]
        set now [$self Now]
        set unmatched [dict keys $verified]
        foreach o $online {
            set jid [lindex $o 0]
            if {[dict getdef $Deaf $jid 0] > $now} continue
            set dev [dict getdef $Devs $jid ""]
            set unmatched [lsearch -all -inline -not -exact $unmatched $dev]
        }
        set out {}
        foreach o $online {
            lassign $o jid show
            if {[dict getdef $Deaf $jid 0] > $now} continue
            set dev [dict getdef $Devs $jid ""]
            if {$dev eq ""} {
                if {![llength $unmatched]} continue
                set last -1
            } elseif {![dict exists $verified $dev]} {
                continue
            } else {
                set last [dict get $verified $dev]
            }
            lappend out [list $jid [expr {$show in {away xa dnd}}] $last]
        }
        lmap o [lsort -integer -index 1 [lsort -integer -decreasing -index 2 $out]] { lindex $o 0 }
    }

    # Members' devices to ask (since 1.3.0-rc1): for each MLS channel
    # whose members may fill each other's history, the other accounts'
    # vouched devices the user verified, online here (presence) and
    # speaking this: {full-JID channel device} each, not deaf.
    method MemberCandidates {} {
        set h [$self Handle]
        if {$h eq "" || [catch {$client mls RelayChannels} channels]} { return {} }
        set now [$self Now]
        set out {}
        foreach c $channels {
            if {[catch {$client mls ChannelOtherMembers $c} others]} continue
            set devs {}
            foreach {jid dev} $others {
                if {[::tacky_pte_seal::OwnDeviceVerified $h $jid $dev]} { dict lappend devs $jid $dev }
            }
            dict for {jid ds} $devs {
                foreach full [$self MemberResources $jid] {
                    if {[dict getdef $Deaf $full 0] > $now} continue
                    # Which of its devices it is, <info/> says; one known
                    # already must be one of the verified ones.
                    set known [dict getdef $Devs $full ""]
                    if {$known ne "" && $known ni $ds} continue
                    lappend out [list $full $c $known]
                }
            }
        }
        return $out
    }

    # $jid's full JIDs online that speak this (their presence, their caps).
    method MemberResources {jid} {
        if {[catch {$client presence resources -jid $jid} resources]} { return {} }
        set out {}
        dict for {res entry} $resources {
            if {$res eq ""} continue
            set info [dict getdef $entry client {}]
            if {$info eq "" || $NS ni [dict getdef $info features {}]} continue
            lappend out $jid/$res
        }
        return $out
    }

    # One step: the next device that may have something, asked which device
    # it is; nothing while a request is out or a history transfer runs.
    method Pump {} {
        set Timer ""
        if {$Out ne "" || ![$self On] || [$self Handle] eq "" || [$self Busy]} return
        foreach jid [$self Candidates] {
            if {![llength [$self Wanted $jid 1]]} continue
            set Out [dict create rid "" jid $jid device "" asked {}]
            set Idle 0
            $client iq request -type get -to $jid -timeout $INFO_TIMEOUT_MS \
                -payload [j info -ns $NS] -command [mymethod OnInfoAnswer $jid]
            return
        }
        # Members of an MLS channel whose history they may fill in for each
        # other (since 1.3.0-rc1): that channel's messages alone.
        foreach m [$self MemberCandidates] {
            lassign $m jid c dev
            if {![llength [$self Wanted $jid 1 ${c}?join]]} continue
            set Out [dict create rid "" jid $jid device "" asked {} channel $c member $dev]
            set Idle 0
            $client iq request -type get -to $jid -timeout $INFO_TIMEOUT_MS \
                -payload [j info -ns $NS -channel $c] -command [mymethod OnInfoAnswer $jid]
            return
        }
        # Nobody to ask now. While there is something to ask for, look
        # again: a device of ours may come online, its caps arrive or its
        # deafness end. RETRY_MAX times, counted from the last catch-up,
        # session start, `ask` or request.
        if {$Idle < $RETRY_MAX && [llength [$self Wanted "" 1]]} {
            incr Idle
            $self Soon $RETRY_MS
        }
    }

    # The request to $jid ends; $ms (DEAF_MS by default, 0 for none) it
    # is not asked again.
    method Drop {jid {ms ""}} {
        if {$ms eq ""} { set ms $DEAF_MS }
        if {$ms > 0} { dict set Deaf $jid [expr {[$self Now] + $ms}] }
        set Out ""
        $self Soon $NEXT_MS
    }

    method OnInfoAnswer {jid stanza} {
        if {$Out eq "" || [dict get $Out jid] ne $jid || [dict get $Out rid] ne ""} return
        set h [$self Handle]
        set dev [xsearch $stanza info -ns $NS -get @device]
        if {[xsearch $stanza -get @type] eq "result" && [::xmpp::client::omemo::isDeviceId $dev]} {
            dict set Devs $jid $dev
        }
        set channel [dict getdef $Out channel ""]
        set holderKey ""
        if {$channel ne ""} {
            # A member's device: verified by the user, a vouched member of
            # the channel, and the one-time key its answer drew to seal to.
            set bare [jid bare $jid]
            set ok [expr {$h ne "" && [xsearch $stanza -get @type] eq "result"
                && [::xmpp::client::omemo::isDeviceId $dev]
                && [::tacky_pte_seal::OwnDeviceVerified $h $bare $dev]
                && ![catch {$client mls ChannelHasMember $channel $bare $dev} m] && $m
                && ![catch {binary decode base64 -strict [xsearch $stanza info -ns $NS -get @key]} holderKey]
                && [string length $holderKey] == 32}]
        } else {
            set ok [expr {$h ne "" && [xsearch $stanza -get @type] eq "result" && [$self Verified $h $dev]}]
        }
        if {!$ok} {
            $self Drop $jid [expr {[TimedOut $stanza] ? $LATE_MS : $DEAF_MS}]
            return
        }
        set wanted [$self Wanted $jid $ASK_MAX [expr {$channel eq "" ? "" : "${channel}?join"}]]
        set rid [binary encode hex [tacky::crypto::random 16]]
        # The answer is sealed to this one-time key; its secret lives in
        # Out until the request ends.
        lassign [tacky::crypto::generate_keypair] secret pub
        set text [Padded $ASK_PAD [list apply {{ns nsSce rid key wanted fill} {
            ::tacky::core::xml::write [j ask -ns $ns -id $rid -key $key {
                foreach m $wanted {
                    lassign $m chat id origin sender
                    j msg -chat $chat -id $id -origin $origin -from $sender
                }
                j rpad -ns $nsSce -body $fill
            }]
        }} $NS $NS_SCE $rid [binary encode base64 $pub] $wanted]]
        set envelope [$self Seal $h $dev $rid $text $holderKey]
        if {![llength $wanted] || $envelope eq ""} {
            $self Drop $jid
            return
        }
        # Each key names the sender its message came from: {from_jid
        # from_resource occupant_id}.
        set asked {}
        foreach m $wanted {
            lassign $m chat id origin
            dict set asked [Key $chat $id $origin] [lrange $m 3 5]
        }
        set Out [dict create rid $rid jid $jid device $dev asked $asked secret $secret channel $channel]
        # Asked now, whatever comes of it: the same question is not put to
        # this device twice in a session.
        dict set Asked $jid [dict merge [dict getdef $Asked $jid {}] $asked]
        set attrs [list -id $rid]
        if {$channel ne ""} { lappend attrs -channel $channel }
        $client iq request -type set -to $jid -timeout $ANSWER_TIMEOUT_MS \
            -payload [j request -ns $NS {*}$attrs { j #as-is $envelope }] \
            -command [mymethod OnRelay $rid]
    }

    method OnRelay {rid stanza} {
        if {$Out eq "" || [dict get $Out rid] ne $rid} return
        set jid [dict get $Out jid]
        set dev [dict get $Out device]
        set h [$self Handle]
        set secret [dict get $Out secret]
        set channel [dict getdef $Out channel ""]
        set acc [expr {$channel eq "" ? "" : [jid bare $jid]}]
        set node [lindex [xsearch $stanza relay -ns $NS] 0]
        set sealed [expr {$node eq "" ? "" : [lindex [xsearch $node sealed -ns $NS_SEALED1] 0]}]
        if {$h eq "" || [xsearch $stanza -get @type] ne "result" || $sealed eq ""
                || [catch {jid norm [xsearch $stanza -get @from]} from] || $from ne $jid
                || [xsearch $node -get @id] ne $rid
                || [catch {$self Unseal $h $rid $sealed $secret $acc} opened]
                || [lindex $opened 0] != $dev
                || ($channel eq "" && ![$self Verified $h $dev])
                || ($channel ne "" && (![::tacky_pte_seal::OwnDeviceVerified $h $acc $dev]
                    || [catch {$client mls ChannelHasMember $channel $acc $dev} m] || !$m))
                || [catch {::tacky::core::xml::parse [lindex $opened 1]} doc]
                || [dict get $doc tag] ne "told" || [dict get $doc ns] ne $NS
                || [xsearch $doc -get @id] ne $rid} {
            jlog inform "historyrelay: our device at $jid gave no answer to keep"
            # Its <info/> claim did not hold (or cannot be told from one
            # that did not): forgotten, it is asked which device it is again.
            dict unset Devs $jid
            # An answer that did not come in time: what it was asked is
            # asked of it again a minute later.
            if {[TimedOut $stanza]} {
                set mine [dict getdef $Asked $jid {}]
                dict for {key -} [dict get $Out asked] { dict unset mine $key }
                dict set Asked $jid $mine
                $self Drop $jid $LATE_MS
                return
            }
            # One that answered us enough this hour is let be for the hour.
            $self Drop $jid [expr {[xsearch $stanza error resource-constraint] ne "" ? $BOUND_MS : $DEAF_MS}]
            return
        }
        set me [$self Me]
        set asked [dict get $Out asked]
        set rows {}
        # What the answer named, as a result or as missing.
        set answered {}
        xsearch $doc result -ns urn:xmpp:mam:2 -script el {
            set row ""
            catch {set row [::tacky_backup::RowFromResult $el $me]}
            if {$row eq ""} continue
            # Only what was asked for is kept: a device answers questions,
            # it does not get to add to the store what it likes.
            set hit ""
            set chat [dict get $row chat_jid]
            set origin [dict get $row origin_id]
            foreach key [list [Key $chat [dict get $row server_id] $origin] \
                    [Key $chat [dict get $row server_id] ""] [Key $chat "" $origin]] {
                if {[dict exists $asked $key]} { set hit $key; break }
            }
            # A row the holder has no stanza-id for (its own send before a
            # catch-up filled it) is matched by its origin-id alone, and
            # takes the stanza-id we asked by (review13 R13-INTEROP-4).
            if {$hit eq "" && [dict get $row server_id] eq "" && $origin ne ""} {
                dict for {key -} $asked {
                    lassign $key kc ks ko
                    if {$kc eq $chat && $ko eq $origin} {
                        set hit $key
                        dict set row server_id $ks
                        break
                    }
                }
            }
            if {$hit eq ""} continue
            dict set answered $hit 1
            # Another account's device fills a message only under the
            # sender it came from here: one naming another is dropped.
            if {$channel ne "" && ![SameSender [dict get $asked $hit] $row]} {
                jlog warn "historyrelay: $jid answered $chat [dict get $row server_id] under another sender; not kept"
                continue
            }
            lappend rows $row
        }
        xsearch $doc missing -script m {
            set key [Key {*}[xsearch $m -get {@chat @id @origin}]]
            if {[dict exists $asked $key]} { dict set answered $key 1 }
        }
        set Out ""
        # What the holder named in neither list it left out for the size of
        # its answer: asked of it again in a later request. An answer that
        # names nothing it was asked would have the same asked forever: the
        # device is let be a while instead.
        if {![dict size $answered]} {
            jlog inform "historyrelay: our device at $jid answered nothing it was asked"
            $self Drop $jid
            return
        }
        set mine [dict getdef $Asked $jid {}]
        dict for {key -} $asked {
            if {![dict exists $answered $key]} { dict unset mine $key }
        }
        dict set Asked $jid $mine
        set count 0
        set chats {}
        set kept {}
        set stamps {}
        if {[llength $rows] && [catch {$client message messagestore adoptAllTransferred $rows $dev} stamps]} {
            # The store's fault, not the device's: it stays askable.
            jlog warn "historyrelay: the messages from our device $dev were not kept: $stamps"
            $self Soon $NEXT_MS
            return
        }
        if {[llength $rows]} {
            foreach row $rows at $stamps {
                if {$at eq ""} continue
                incr count
                set chat [dict get $row chat_jid]
                if {$at > [dict getdef $chats $chat 0]} { dict set chats $chat $at }
                dict incr kept $chat
            }
        }
        # Told as a history transfer tells them (historytransfer Finish):
        # the read mark no further than markTransferredRead moves it, the
        # chat list, and message <CatchupDone> with the count, on which a
        # host reads an open chat's page again.
        dict for {chat ts} $chats {
            catch {$client message messagestore markTransferredRead $chat $ts}
            catch {$client chats OnMessage $chat $ts}
            catch {$client chatlist EmitEntry $chat}
            set Telling 1
            try {
                $client emit message <CatchupDone> -jid $chat -count [dict get $kept $chat]
            } finally {
                set Telling 0
            }
        }
        if {!$count} {
            # Nothing to keep: let it be a while.
            $self Drop $jid
            return
        }
        jlog inform "historyrelay: $count messages kept from our device $dev"
        $client emit historyrelay <Relayed> -count $count -chats [dict keys $chats] -device $dev \
            -jid [jid bare $jid]
        $self Soon $NEXT_MS
    }
}
