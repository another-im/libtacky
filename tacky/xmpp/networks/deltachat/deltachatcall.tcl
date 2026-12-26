# Calls with a Delta Chat contact (chatmail core's src/calls.rs, 2.73 and
# 2.74: 1:1 only), signalled for the call module's calls. Such a call is a
# tacky_calls call in every respect -- the same record, states, methods and
# events, so a host's call screen, ring and history need nothing new -- and
# only its signalling differs: three encrypted, signed mails in the chat.
# calls.tcl hands every JMI message and Jingle iq of such a call to this
# driver ("The signalling seam" there), which turns them into the mails and
# sends them through the chatmail module, and turns the mails that module
# opens into synthesized JMI messages and Jingle iqs fed back to the call
# module, marked `driver_call chatmail` so nothing is answered on the wire
# for them. Owned by the chatmail module, one per client, there only while
# that module is (the account's chatmail_enabled) and the client has calls.
#
# The mails (protected headers; the call's id is the start mail's
# Message-ID, which the two others name in In-Reply-To):
#   start    Chat-Content: call, Chat-Webrtc-Room: <the SDP offer>,
#            Chat-Webrtc-Has-Video-Initially: 0|1          shown by core
#   accept   Chat-Content: call-accepted, Chat-Webrtc-Accepted: <the SDP
#            answer>                                        hidden
#   end      Chat-Content: call-ended (decline, cancel, hang-up)  hidden
# An SDP is one RFC 2047 B word, as core writes it. Each mail goes with
# <mail expires='120'/> (mail-0.md): a gateway gives up after the ring.
#
# No trickle over mail: both descriptions are complete. Ours is sent when
# the backend has gathered its candidates (GatheringDone), or, where the
# backend does not say so (the page's pc), GATHER_QUIET_MS after a relay
# candidate came with none following, or GATHER_MAX_MS after the
# description at the latest; the candidates are written into the SDP
# (a=candidate), under ice_relay_only the relays alone (calls.tcl drops the
# rest before they come here). None at all by then fails the call.
# Core's app sends when its first relay candidate is in and hands later
# ones over a data channel of the call (negotiated, id 1 `iceTrickling`,
# JSON; id 3 `mutedState`). Where the page or the app holds the pc
# (backends `remote` and `host`) the SDP passes as it is and <MediaOpen>
# carries -candidate_channel 1 (the pc option `-candidate-channel`) for it
# to speak both channels. A pc of this process (webrtc, datachannel) takes
# no data channel beside media (jinglenodes.tcl calls_without_datachannels): the
# peer's m=application line is taken out of its offer and rejected in our
# answer, ours offers none, and the call lives on the candidates of the two
# descriptions: every one of ours, and of theirs what they had by their
# first relay.
#
# What authenticates the call is the mail: the descriptions with their
# DTLS fingerprints are inside the signature. So
#   - a start mail rings only when signed by a key known before it to speak
#     for the chat's contact (deltachat.tcl Speaks); any other is an
#     ordinary row of the chat, and never rings;
#   - an accept counts only from the contact we called, signed so, for a
#     call of ours that has no answer yet and is not over; an end only from
#     the call's other side (or our own other device), for a call we hold;
#   - `encryption` stays none in <Security> (no OMEMO); the SAS is the DTLS
#     one over the two signed fingerprints.
# A start mail rings once: its id is kept (module_state call/<id> of the
# chatmail module, CALLS_MAX of them) with how the call stands, so a mail
# seen again, live, replayed or from the archive, rings only while the same
# call still may (a restart inside the ring), never one that ended.
# When it rings. Three clocks meet: the signed Date is the caller's; the
# arrival is ours for a mail that came just now or that the call tier
# sealed, and our server's (a <delay/> of its own, the archive's stamp) for
# one it held, which is an adversary's as far as the server is one; now is
# ours. The Date alone can make a call ring, since nobody but the caller
# can write it: a mail whose Date is more than RING_S + SKEW_S behind now
# never rings, however fresh its arrival is said to be (a mail held back
# and handed over late), nor one dated more than SKEW_S after it came. The
# arrival can only take a ring away: one that came more than RING_S ago is
# missed. Between those a caller whose clock is off by up to SKEW_S still
# rings: the ring began at min(arrival, Date + SKEW_S) and lasts RING_S
# from there. What is past is a missed call, told once.
# A start that did not come live (the server held it, the archive or the
# call tier's sealed rows brought it) does not ring before the chat's
# catch-up is over (message Quiet): an end, or our other device's accept,
# that the same catch-up brings settles it first; it then rings for what
# is left. One past its ring waits as well, and is then a missed call
# unless our other device took it, which leaves no row here; a missed call
# is told (calls:<Missed>) when its mail came within TELL_S, an older one
# (a new device reading the archive) is its row in the chat alone.
# Strangers: the chatmail module hands on nothing a stranger writes to the
# account alone (messages_from_strangers); the call's own rule (calls_from_strangers) is
# the call module's, on the propose fed to it.
# One call at a time, as for every call: another start meanwhile is answered
# with an end (busy has no word here) and is a missed call.
#
# Not done: our own other device's outgoing call leaves no row here (its
# start mail is ours and is dropped); renegotiation (core has none: both
# sides offer audio and video lines at once; we offer video only for a
# video call and answer what is offered); calls in groups (core has none).

namespace eval ::tacky::xmpp::client::chatmailcall {
    variable NS_JMI      urn:xmpp:jingle-message:0
    variable NS_JINGLE   urn:xmpp:jingle:1
    variable NS_RTP      urn:xmpp:jingle:apps:rtp:1
    variable NS_ICE      urn:xmpp:jingle:transports:ice-udp:1
    # core's RINGING_SECONDS.
    variable RING_S 120
    # How far a caller's clock may be off, either way.
    variable SKEW_S 120
    variable GATHER_QUIET_MS 400
    variable GATHER_MAX_MS 8000
    # How often a held start asks whether the catch-up is over.
    variable HOLD_MS 500
    # The largest description taken or sent (bytes), the candidates kept
    # for one of ours, and the calls remembered.
    variable SDP_MAX 65536
    variable CANDS_MAX 64
    variable CALLS_MAX 256
    variable KEEP_S 172800
    # A missed call is told (calls:<Missed>) when its mail came within
    # this many seconds; an older one is its row alone.
    variable TELL_S 86400
    # The words of the three mails, core's.
    variable TEXT {call "Outgoing call" video "Outgoing video call"
        accepted "\[Call accepted\]" ended "\[Call ended\]"}
}

# An SDP out of a header's value: one RFC 2047 B word (core's b_encode), or
# several, whatever white space a mailer folded into them; "" when it is
# none or over the bound.
proc ::tacky::xmpp::client::chatmailcall::Unword {value} {
    variable SDP_MAX
    if {[string length $value] > 2 * $SDP_MAX} { return "" }
    set v [regsub -all {\s+} $value ""]
    if {$v eq ""} { return "" }
    # The words in one pass, and nothing between them.
    set out ""
    set size 0
    foreach {word b64} [regexp -all -inline -nocase {=\?utf-8\?b\?([A-Za-z0-9+/=]*)\?=} $v] {
        incr size [string length $word]
        if {[catch {binary decode base64 -strict $b64} bytes]} { return "" }
        append out $bytes
    }
    if {$size != [string length $v]} { return "" }
    if {[catch {encoding convertfrom -profile strict utf-8 $out} text]} { return "" }
    if {[string length $text] > $SDP_MAX} { return "" }
    return $text
}

proc ::tacky::xmpp::client::chatmailcall::Word {text} {
    return "=?utf-8?B?[binary encode base64 [encoding convertto utf-8 $text]]?="
}

# SDP without its m=application sections (and their mids in the bundle).
proc ::tacky::xmpp::client::chatmailcall::NoData {sdp} {
    set parts [calls_sdp_split $sdp]
    set gone {}
    set kept {}
    foreach s [dict get $parts sections] {
        if {[dict get $s media] eq "application"} { lappend gone [dict get $s mid]; continue }
        lappend kept $s
    }
    if {![llength $gone]} { return $sdp }
    set lines {}
    foreach line [dict get $parts head] {
        if {[string match "a=group:BUNDLE*" $line]} {
            set named [lmap mid [lrange [split $line " "] 1 end] { if {$mid in $gone} continue; set mid }]
            if {![llength $named]} continue
            set line "a=group:BUNDLE [join $named { }]"
        }
        lappend lines $line
    }
    foreach s $kept { lappend lines {*}[dict get $s lines] }
    return "[join $lines "\r\n"]\r\n"
}

# SDP with CANDS (mid -> {candidate-attribute values}) written into their
# sections (the first one for a mid it has not), and a=end-of-candidates
# when DONE.
proc ::tacky::xmpp::client::chatmailcall::WithCandidates {sdp cands done} {
    set parts [calls_sdp_split $sdp]
    set sections [dict get $parts sections]
    set mids [lmap s $sections { dict get $s mid }]
    set first ""
    foreach s $sections { if {![dict get $s rejected]} { set first [dict get $s mid]; break } }
    set by {}
    dict for {mid list} $cands {
        if {$mid ni $mids} { set mid $first }
        if {$mid eq ""} continue
        foreach c $list { dict lappend by $mid $c }
    }
    set lines [dict get $parts head]
    foreach s $sections {
        set own [dict get $s lines]
        set mid [dict get $s mid]
        if {![dict get $s rejected]} {
            foreach c [dict getdef $by $mid {}] {
                if {"a=candidate:$c" ni $own} { lappend own "a=candidate:$c" }
            }
            if {$done && "a=end-of-candidates" ni $own} { lappend own "a=end-of-candidates" }
        }
        lappend lines {*}$own
    }
    return "[join $lines "\r\n"]\r\n"
}

tacky::type tacky_chatmailcall {
    option -client -readonly yes
    option -mail -readonly yes

    variable client
    variable mail
    # sid -> {chat addr dir msgid offer answered sent pending cands relay
    #         done quiet max hold began}
    variable Calls
    # (and `acceptid`, our accept's Message-ID, once it went)
    # start mail's Message-ID -> sid
    variable ById
    variable Afters {}
    variable Seq 0
    # Starts held before they ring (HOLD_MS), for `Pending`.
    variable Held 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set mail $options(-mail)
        set Calls [dict create]
        set ById [dict create]
        $client calls AddDriver chatmail $self "Delta Chat"
    }

    destructor {
        catch {$client calls RemoveDriver chatmail}
        foreach id $Afters { tacky::clock after cancel $id }
        dict for {sid rec} $Calls {
            foreach t {quiet max hold} {
                if {[dict get $rec $t] ne ""} { tacky::clock after cancel [dict get $rec $t] }
            }
        }
    }

    proc V {name} { set ::tacky::xmpp::client::chatmailcall::$name }

    # =====================================================================
    # Records
    # =====================================================================

    method New {sid chat dir msgid} {
        dict set Calls $sid [dict create chat $chat addr [$mail AddrOf $chat] dir $dir \
            msgid $msgid offer "" answered 0 sent 0 pending "" cands {} relay 0 done 0 \
            quiet "" max "" hold "" began 0]
        if {$msgid ne ""} { dict set ById $msgid $sid }
    }

    method Forget {sid} {
        if {![dict exists $Calls $sid]} return
        set rec [dict get $Calls $sid]
        foreach t {quiet max hold} {
            if {[dict get $rec $t] ne ""} { tacky::clock after cancel [dict get $rec $t] }
        }
        dict unset ById [dict get $rec msgid]
        dict unset Calls $sid
        if {[dict get $rec hold] ne ""} { $self Unhold }
    }

    method Rec {sid} { dict getdef $Calls $sid "" }

    # How a call stands, kept across restarts: STATE ringing (it may still
    # ring), out (ours, sent) or over.
    method Note {msgid state {date 0}} {
        if {$msgid eq ""} return
        set was [$mail Get call/$msgid]
        if {$was ne "" && [dict get $was state] eq $state} return
        if {$was ne "" && [dict get $was state] eq "over"} return
        if {$was ne "" && $date == 0} { set date [dict getdef $was date 0] }
        $mail Put call/$msgid [dict create state $state date $date at [tacky::clock seconds]]
        set keys [$mail Keys call/*]
        set now [tacky::clock seconds]
        set old {}
        foreach k $keys {
            if {$now - [dict getdef [$mail Get $k] at 0] > [V KEEP_S]} { lappend old $k }
        }
        set over [expr {[llength $keys] - [llength $old] - [V CALLS_MAX]}]
        if {$over > 0} {
            set rest [lmap k $keys { if {$k in $old} continue; list [dict getdef [$mail Get $k] at 0] $k }]
            foreach x [lrange [lsort -integer -index 0 $rest] 0 [expr {$over - 1}]] { lappend old [lindex $x 1] }
        }
        foreach k $old { $mail Del $k }
    }

    method Noted {msgid} { dict getdef [$mail Get call/$msgid] state "" }

    method Later {args} {
        set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
        lappend Afters [tacky::clock after 0 [list {*}[mymethod {*}$args]]]
    }

    method FeedMessage {stanza} {
        if {![$client has calls]} return
        if {[catch {$client calls OnMessage $stanza} err]} {
            jlog inform "mail call: the call module refused a message: $err"
        }
    }

    method FeedIq {stanza} {
        if {![$client has calls]} return
        $client calls OnJingleIq $stanza
    }

    method ForeignEnd {sid outcome {reason ""}} {
        set msgid [dict getdef [$self Rec $sid] msgid ""]
        catch {$client calls ForeignEnd $sid $outcome $reason}
        $self Note $msgid over
        $self Forget $sid
    }

    # Our other device settled the peer's call SID: the ring here ends, and
    # one held that never rang leaves nothing here (the row is the other
    # device's).
    method Elsewhere {sid outcome {reason ""}} {
        if {[dict get $Calls $sid hold] ne ""} {
            $self Over $sid
            return
        }
        $self ForeignEnd $sid $outcome $reason
    }

    method State {sid} {
        if {![$client has calls]} { return "" }
        $client calls DriverState $sid
    }

    method Me {} { $client cget -jid }

    # Whether the pc is the page's or the app's, which may carry the
    # candidate channel beside the media.
    proc PagePc {} {
        expr {![catch {::tacky::media backend} b] && $b in {remote host}}
    }

    # =====================================================================
    # The seam's questions about a chat
    # =====================================================================

    # A contact's chat (a group has no calls).
    method Claims {bare} { expr {[$mail AddrOf $bare] ne ""} }
    # Nothing of a call is said in the clear to a contact of a gateway: the
    # gateway could write it, and be the call's other end.
    method Sealed {bare} { expr {[$mail AddrOf $bare] ne ""} }
    method NoWay {bare} {
        set addr [$mail AddrOf $bare]
        if {[catch {$client ox public} own] || $own eq ""} { return "this account has no OpenPGP key yet" }
        if {[::tacky::xmpp::chatmail::autocrypt key [$mail Peer $addr]] eq ""} {
            return "no key is known for $addr yet: a call is an encrypted mail"
        }
        return ""
    }
    method Way {bare cb} { {*}$cb event }
    # The gateways: for the call tier, which has no driver and must take no
    # call in the clear from their contacts either.
    method SealedDomains {} { $mail Gateways }
    method Holds {sid} { dict exists $Calls $sid }

    # How many start mails wait to ring (chatmail `judged`).
    method Pending {} { return $Held }

    # =====================================================================
    # From the call module
    # =====================================================================

    method Jmi {sid stanza} {
        set chat [jid norm [jid bare [xsearch $stanza -get @to]]]
        foreach action {propose proceed ringing reject retract finish} {
            set child [xsearch $stanza $action -ns [V NS_JMI] -get node]
            if {$child eq ""} continue
            set reason [lindex [xsearch $child reason * -get tag] 0]
            switch -- $action {
                propose {
                    # The mail rings with the offer itself: the call module
                    # is told to proceed at once and makes the offer.
                    $self New $sid $chat out ""
                    if {[PagePc]} { catch {$client calls DriverPeerOptions $sid {-candidate-channel 1}} }
                    $self Later FeedMessage [$self JmiStanza proceed $sid $chat]
                }
                proceed { $self Later FeedOffer $sid }
                reject {
                    # A ring that ran out here says nothing, as in core: our
                    # other devices ring on, and the caller's stops by itself.
                    if {$reason ne "timeout"} { $self SendEnd $sid }
                    $self Over $sid
                }
                retract {
                    $self SendEnd $sid
                    $self Over $sid
                }
                ringing - finish {}
            }
            return
        }
    }

    method Jingle {sid jingle {cb ""}} {
        set action [xsearch $jingle -get @action]
        set rec [$self Rec $sid]
        if {$rec ne ""} {
            switch -- $action {
                session-initiate { $self Describe $sid offer }
                session-accept   { $self Describe $sid answer }
                transport-info   { $self TransportInfo $sid $jingle }
                session-terminate {
                    $self SendEnd $sid
                    $self Over $sid
                }
                default {
                    jlog debug "mail call $sid: Jingle $action has no mail; not sent"
                }
            }
        }
        if {$cb ne ""} {
            set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
            lappend Afters [tacky::clock after 0 [list {*}$cb [j iq -type result -id mlc[incr Seq]]]]
        }
    }

    # The call is over here: remembered so, and forgotten.
    method Over {sid} {
        $self Note [dict getdef [$self Rec $sid] msgid ""] over
        $self Forget $sid
    }

    # Our offer or answer is made: it goes when its candidates are in.
    method Describe {sid type} {
        set rec [$self Rec $sid]
        if {[dict get $rec sent] || [dict get $rec pending] ne ""} return
        dict set Calls $sid pending $type
        dict set Calls $sid max [tacky::clock after [V GATHER_MAX_MS] [mymethod Ship $sid 0]]
        if {[dict get $rec done]} { $self Ship $sid 1 }
    }

    method TransportInfo {sid jingle} {
        set rec [$self Rec $sid]
        if {[dict get $rec sent]} return
        set relay 0
        xsearch $jingle content -script content {
            set name [xsearch $content -get @name]
            set transport [xsearch $content transport -ns [V NS_ICE] -get node]
            if {$transport eq ""} continue
            foreach cand [xsearch $transport candidate -gather node] {
                if {[catch {::jinglesdp::CandidateToSdp $cand} value]} continue
                set have 0
                dict for {mid list} [dict get $Calls $sid cands] { incr have [llength $list] }
                if {$have >= [V CANDS_MAX]} break
                dict with Calls $sid { dict lappend cands $name $value }
                if {[xsearch $cand -get @type] eq "relay"} { set relay 1 }
            }
        }
        if {$relay} { dict set Calls $sid relay 1 }
        # A relay is in: the rest of the burst, then the description.
        if {[dict get $Calls $sid relay]} {
            set t [dict get $Calls $sid quiet]
            if {$t ne ""} { tacky::clock after cancel $t }
            dict set Calls $sid quiet [tacky::clock after [V GATHER_QUIET_MS] [mymethod Ship $sid 0]]
        }
    }

    method GatheringDone {sid} {
        if {![dict exists $Calls $sid]} return
        dict set Calls $sid done 1
        $self Ship $sid 1
    }

    # The description of call SID as a mail, once: with its candidates,
    # COMPLETE when the backend said there are no more.
    method Ship {sid complete} {
        set rec [$self Rec $sid]
        if {$rec eq "" || [dict get $rec sent] || [dict get $rec pending] eq ""} return
        foreach t {quiet max} {
            if {[dict get $rec $t] ne ""} { tacky::clock after cancel [dict get $rec $t] }
            dict set Calls $sid $t ""
        }
        set type [dict get $rec pending]
        set sdp [$client calls LocalSdp $sid]
        set n 0
        dict for {mid list} [dict get $rec cands] { incr n [llength $list] }
        if {$sdp eq "" || ($n == 0 && ![regexp -line {^a=candidate:} $sdp])} {
            jlog warn "mail call $sid: no candidate was gathered; the call cannot be placed"
            if {$type eq "answer"} { $self SendEnd $sid }
            $self ForeignEnd $sid failed "no candidates"
            return
        }
        set sdp [::tacky::xmpp::client::chatmailcall::WithCandidates $sdp [dict get $rec cands] $complete]
        if {$type eq "answer" && [dict get $rec offer] ne ""} {
            # Every line of the offer is answered, the one taken out of it
            # (NoData) rejected in its place.
            set sdp [calls_sdp_align $sdp [dict get $rec offer]]
        }
        if {[string length $sdp] > [V SDP_MAX]} {
            if {$type eq "answer"} { $self SendEnd $sid }
            $self ForeignEnd $sid failed "the description is too large"
            return
        }
        dict set Calls $sid sent 1
        dict set Calls $sid pending ""
        set texts [V TEXT]
        if {$type eq "offer"} {
            set st [$self State $sid]
            set video [expr {$st ne "" && [dict get $st video] ? 1 : 0}]
            set msgid [$mail NewMsgid [dict get $rec chat]]
            dict set Calls $sid msgid $msgid
            dict set ById $msgid $sid
            $self Note $msgid out [tacky::clock seconds]
            $self SendMail $sid $msgid "" [dict get $texts [expr {$video ? "video" : "call"}]] [list \
                [list Chat-Content call] \
                [list Chat-Webrtc-Room [::tacky::xmpp::client::chatmailcall::Word $sdp]] \
                [list Chat-Webrtc-Has-Video-Initially [::tacky::xmpp::client::chatmailcall::Word $video]]]
            # The callee rings RING_S from now; so do we.
            catch {$client calls DriverRing $sid [expr {[V RING_S] * 1000}]}
        } else {
            dict set Calls $sid answered 1
            set msgid [$mail NewMsgid [dict get $rec chat]]
            dict set Calls $sid acceptid $msgid
            $self SendMail $sid $msgid [dict get $rec msgid] \
                [dict get $texts accepted] [list \
                [list Chat-Content call-accepted] \
                [list Chat-Webrtc-Accepted [::tacky::xmpp::client::chatmailcall::Word $sdp]]]
        }
    }

    # The call's end to its other side (and to our other devices): only for
    # a call whose start mail exists, theirs or ours once sent.
    method SendEnd {sid} {
        set rec [$self Rec $sid]
        if {$rec eq "" || [dict get $rec msgid] eq ""} return
        if {[dict get $rec dir] eq "out" && ![dict get $rec sent]} return
        $self SendMail "" [$mail NewMsgid [dict get $rec chat]] [dict get $rec msgid] \
            [dict get [V TEXT] ended] [list [list Chat-Content call-ended]] [dict get $rec chat]
    }

    # One mail of a call into its chat. A start or an accept that cannot be
    # written ends the call SID.
    method SendMail {sid msgid reply text headers {chat ""}} {
        if {$chat eq ""} { set chat [dict get [$self Rec $sid] chat] }
        set job [dict create kind call chat $chat msgid $msgid text $text reply $reply \
            extra $headers expires [V RING_S]]
        if {$sid ne ""} { dict set job failed [list ::tacky::xmpp::client::chatmail::Back $self MailFailed $sid] }
        $mail Enqueue $job
    }

    method MailFailed {sid why} {
        if {![dict exists $Calls $sid]} return
        jlog inform "mail call $sid: its mail was not sent: $why"
        $self ForeignEnd $sid failed "the mail could not be sent"
    }

    # An error from the gateway (or our own server, in its name): when it
    # answers the start mail of a call nobody has taken yet, or the accept of
    # one that has not connected, that call is over. It rang on here for a
    # mail that had been refused (deltagram, 2026-12-25). The refusal of an
    # end, or one that comes when the call stands, ends nothing.
    method Bounced {stanza} {
        set id [xsearch $stanza -get @id]
        if {$id eq "" || [catch {jid norm [jid bare [xsearch $stanza -get @from]]} chat]} return
        dict for {sid rec} $Calls {
            if {[dict get $rec chat] ne $chat} continue
            if {[dict get $rec dir] eq "out"} {
                if {[dict get $rec msgid] ne $id || [dict get $rec answered]} continue
            } elseif {[dict getdef $rec acceptid ""] ne $id
                    || [dict getdef [$self State $sid] state ""] eq "active"} continue
            set why [xsearch $stanza error text -get body]
            jlog inform "mail call $sid: its mail was refused[if {$why ne ""} {string cat ": " $why}]"
            $self ForeignEnd $sid failed "the mail could not be delivered"
            return
        }
    }

    # The call module refused a stanza of ours: for a session it no longer
    # holds the record goes too.
    method Refused {sid condition} {
        if {![dict exists $Calls $sid]} return
        if {[$self State $sid] eq ""} { $self Forget $sid; return }
        jlog inform "mail call $sid: the call module refused a step ($condition)"
    }

    # =====================================================================
    # From the chatmail module: a call's mail, opened
    # =====================================================================

    # WHAT is the mail's Chat-Content (call, call-accepted, call-ended), CHAT
    # the chat it is of (the contact its signer is, whichever of their
    # addresses it came from; deltachat.tcl CallChat), R
    # what it says (chatmail::read), OWN whether it is our own (another
    # device of ours), KNOWN whether its signature is by a key that spoke
    # for its sender before it, ARRIVAL when it reached us in microseconds
    # ("" for now). 1 when the mail is the call's and makes no row.
    method Mail {what chat r own known arrival} {
        set h [dict get $r headers]
        if {$chat eq "" || [$mail AddrOf $chat] eq ""} { return 0 }
        set msgid [dict get $r msgid]
        if {$what eq "call"} {
            # Our own other device's call: no row of words here.
            if {$own} { return 1 }
            # Unsigned, or signed by a key this mail itself brought: words
            # in the chat, never a ring.
            if {!$known} {
                jlog inform "mail call: a start mail from [$mail AddrOf $chat] whose signer is not known rings nobody"
                return 0
            }
            $self Started $chat $msgid $r $arrival
            return 1
        }
        # An accept or an end is hidden whoever sent it; it moves a call
        # only when its signer is known.
        if {!$known} { return 1 }
        set call [dict get $r in_reply_to]
        if {$call eq ""} { return 1 }
        if {$what eq "call-accepted"} {
            $self Accepted $chat $call $own $h
        } else {
            $self Ended $chat $call $own
        }
        return 1
    }

    method Started {chat msgid r arrival} {
        set h [dict get $r headers]
        if {$msgid eq "" || [string length $msgid] > 255} return
        # Seen before: it rings again only while the same call still may
        # and does not ring here already.
        set noted [$self Noted $msgid]
        if {$noted ni {"" ringing} || [dict exists $ById $msgid]} return
        if {[$self State $msgid] ne ""} return
        set sdp [::tacky::xmpp::client::chatmailcall::Unword [dict getdef $h chat-webrtc-room ""]]
        if {$sdp eq "" || [catch {::jinglesdp::from_sdp $sdp -creator initiator -initiator 1} jingle]
                || ![llength [calls_fingerprints $jingle]]} {
            jlog inform "mail call $msgid: the start mail carries no description that reads; not a call"
            $self Note $msgid over
            return
        }
        set video [::tacky::xmpp::client::chatmailcall::Unword [dict getdef $h chat-webrtc-has-video-initially ""]]
        if {$video eq ""} { set video [string trim [dict getdef $h chat-webrtc-has-video-initially ""]] }
        set video [expr {$video eq "1" ? 1 : 0}]
        # When the ring began (the header, "When it rings"), 0 for never.
        set now [tacky::clock microseconds]
        set live [expr {$arrival eq ""}]
        if {$live} { set arrival $now }
        set arrival [expr {min($arrival, $now)}]
        set date [dict get $r date]
        if {![string is wide -strict $date]} { set date 0 }
        set skewUs [expr {[V SKEW_S] * 1000000}]
        set began 0
        if {$date > 0 && $date * 1000000 <= $arrival + $skewUs} {
            set began [expr {min($arrival, $date * 1000000 + $skewUs)}]
        } elseif {$date > 0} {
            jlog inform "mail call $msgid: dated [expr {$date - $arrival / 1000000}] s after it came; not believed"
        }
        $self New $msgid $chat in $msgid
        dict set Calls $msgid offer $sdp
        dict set Calls $msgid began $began
        dict set Calls $msgid video $video
        set left [$self Left $msgid]
        $self Note $msgid [expr {$left > 0 ? "ringing" : "over"}] $date
        # A call that came long ago (a new device reading the archive) is a
        # row in its chat and no news.
        # (by when it came, and by its own Date: an old mail handed in
        # again as if it had just come is no news either)
        if {$now - $arrival > [V TELL_S] * 1000000
                || ($date > 0 && $now / 1000000 - $date > [V TELL_S])} { dict set Calls $msgid untold 1 }
        if {$left <= 0} { dict set Calls $msgid offer "" }
        if {$live || $Held >= [V CALLS_MAX]} {
            $self Ring $msgid
            return
        }
        # Not live: what the catch-up still brings may settle it, a call
        # past its ring too (our other device's accept: no missed call).
        incr Held
        dict set Calls $msgid hold [tacky::clock after [V HOLD_MS] [mymethod Release $msgid]]
    }

    # What is left of the ring of the peer's call SID, in milliseconds.
    method Left {sid} {
        set began [dict get $Calls $sid began]
        if {$began <= 0} { return 0 }
        expr {max(0, ($began + [V RING_S] * 1000000 - [tacky::clock microseconds]) / 1000)}
    }

    # A held start rings once its chat's catch-up is over, or is missed
    # when the ring ran out meanwhile.
    method Release {sid} {
        if {![dict exists $Calls $sid]} return
        set quiet 0
        catch {set quiet [$client message Quiet [dict get $Calls $sid chat]]}
        if {$quiet} {
            dict set Calls $sid hold [tacky::clock after [V HOLD_MS] [mymethod Release $sid]]
            return
        }
        dict set Calls $sid hold ""
        $self Ring $sid
        $self Unhold
    }

    method Unhold {} {
        if {$Held > 0} { incr Held -1 }
        if {$Held == 0} { catch {$mail JudgedMaybe} }
    }

    # The propose of the peer's call SID to the call module, with what is
    # left of its ring; one it turns away at once (a stranger's, one with
    # nothing left, busy) is over here too.
    method Ring {sid} {
        if {![dict exists $Calls $sid]} return
        set rec [dict get $Calls $sid]
        set chat [dict get $rec chat]
        set video [dict getdef $rec video 0]
        set left [$self Left $sid]
        set propose [j message -from $chat -to [$self Me] -type chat {
            j propose -ns [V NS_JMI] -id $sid {
                j description -ns [V NS_RTP] -media audio
                if {$video} { j description -ns [V NS_RTP] -media video }
            }
        }]
        dict set propose driver_call chatmail
        dict set propose driver_ring_ms $left
        if {[dict getdef $rec untold 0]} { dict set propose driver_untold 1 }
        set began [dict get $rec began]
        dict set propose driver_age_us [expr {$began > 0
            ? [tacky::clock microseconds] - $began : [V RING_S] * 1000000 + 1}]
        if {$left <= 0} { $self Note $sid over }
        $self FeedMessage $propose
        if {[$self State $sid] eq ""} { $self Over $sid }
    }

    # Our accept: the peer's offer as a session-initiate.
    method FeedOffer {sid} {
        set rec [$self Rec $sid]
        if {$rec eq "" || [dict get $rec offer] eq ""} return
        set sdp [dict get $rec offer]
        if {[PagePc]} {
            catch {$client calls DriverPeerOptions $sid {-candidate-channel 1}}
        } else {
            set sdp [::tacky::xmpp::client::chatmailcall::NoData $sdp]
        }
        if {[catch {::jinglesdp::from_sdp $sdp -creator initiator -initiator 1} jingle]} {
            jlog warn "mail call $sid: the offer does not read as a session: $jingle"
            $self SendEnd $sid
            $self ForeignEnd $sid failed "malformed offer"
            return
        }
        dict set jingle attrs action session-initiate
        dict set jingle attrs sid $sid
        dict set jingle attrs initiator [dict get $rec chat]
        set iq [$self IqStanza $sid $jingle]
        dict set iq remote_sdp $sdp
        $self FeedIq $iq
    }

    # An accept naming the call CALL (its start mail's id), from CHAT's
    # contact or from another device of ours.
    method Accepted {chat call own h} {
        set sid [dict getdef $ById $call ""]
        set rec [$self Rec $sid]
        if {$rec eq "" || [dict get $rec chat] ne $chat} {
            jlog inform "mail call: an accept for a call that is none of ours with [$mail AddrOf $chat]; ignored"
            return
        }
        if {$own} {
            # Another device of ours took the call that rings here, or
            # would have rung once the catch-up is over.
            if {[dict get $rec dir] eq "in" && ![dict get $rec answered]} {
                $self Elsewhere $sid other_device
            }
            return
        }
        if {[dict get $rec dir] ne "out" || ![dict get $rec sent]} return
        if {[dict get $rec answered]} {
            jlog inform "mail call $sid: a second answer ignored"
            return
        }
        set sdp [::tacky::xmpp::client::chatmailcall::Unword [dict getdef $h chat-webrtc-accepted ""]]
        if {$sdp eq "" || [catch {::jinglesdp::from_sdp $sdp -creator initiator -initiator 0} jingle]
                || ![llength [calls_fingerprints $jingle]]} {
            jlog warn "mail call $sid: the answer does not read as a session"
            return
        }
        dict set Calls $sid answered 1
        dict set jingle attrs action session-accept
        dict set jingle attrs sid $sid
        dict set jingle attrs responder $chat
        set iq [$self IqStanza $sid $jingle]
        dict set iq remote_sdp $sdp
        $self Later FeedIq $iq
    }

    # An end naming the call CALL.
    method Ended {chat call own} {
        set sid [dict getdef $ById $call ""]
        set rec [$self Rec $sid]
        if {$rec eq "" || [dict get $rec chat] ne $chat} {
            # No call here (not yet, or no more): one that may still ring
            # for a start mail seen again will not.
            if {$rec eq "" && [$self Noted $call] eq "ringing"} { $self Note $call over }
            return
        }
        set st [$self State $sid]
        if {$own} {
            # Another device of ours declined, or ended, what rings here.
            if {[dict get $rec dir] eq "in" && ![dict get $rec answered]} {
                $self Elsewhere $sid declined other_device
            }
            return
        }
        if {[dict get $rec hold] ne ""} {
            # Given up before it rang here: a missed call, told once.
            tacky::clock after cancel [dict get $rec hold]
            dict set Calls $sid hold ""
            dict set Calls $sid began 0
            $self Ring $sid
            $self Unhold
            return
        }
        if {$st eq ""} { $self Over $sid; return }
        if {[dict get $rec dir] eq "in" && ![dict get $st jingle]} {
            $self Later FeedMessage [$self JmiStanza retract $sid $chat cancel]
        } elseif {[dict get $rec dir] eq "out" && ![dict get $rec answered]} {
            $self Later FeedIq [$self IqStanza $sid [jingle_terminate_payload $sid decline]]
        } else {
            $self Later FeedIq [$self IqStanza $sid [jingle_terminate_payload $sid success]]
        }
        $self Later Over $sid
    }

    # =====================================================================
    # Synthesized stanzas
    # =====================================================================

    method JmiStanza {action sid chat {reason ""}} {
        set s [j message -from $chat -to [$self Me] -type chat {
            j $action -ns [V NS_JMI] -id $sid {
                if {$reason ne ""} {
                    j reason -ns [V NS_JINGLE] { j $reason }
                }
            }
        }]
        dict set s driver_call chatmail
        return $s
    }

    method IqStanza {sid jingle} {
        set chat [dict get [$self Rec $sid] chat]
        set s [j iq -type set -from $chat -to [$self Me] -id mli[incr Seq] {
            j #as-is $jingle
        }]
        dict set s driver_call chatmail
        return $s
    }
}
