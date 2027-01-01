# Matrix 1:1 calls (the Matrix VoIP module, spec.matrix.org v1.19
# client-server API "Voice over IP": m.call.invite, candidates, answer,
# select_answer, negotiate, reject, hangup, sdp_stream_metadata_changed,
# version "1") signalled for the call module's calls. A call with a Matrix
# user through a gateway (matrixgateway.tcl) is a tacky_calls call in every
# respect -- the same record, states, methods and events, so a host's call
# screen, ring and history need no change -- and only its signalling differs,
# in an encrypted DM and through a gateway that takes nothing else (since
# 1.5.0; in any other DM it is an ordinary Jingle call, matrixgateway.tcl
# CallWay):
# calls.tcl hands every JMI message and Jingle iq of such a call to this
# driver (SendJmi, SendJingle: "The signalling seam" in calls.tcl), which
# turns it into the Matrix event and sends it through the matrix module as a
# room event of the DM (Megolm-encrypted when the DM is, the plain <event/>
# otherwise), and turns every m.call.* event the matrix module opens into a
# synthesized JMI message or Jingle iq fed back to the call module, marked
# `driver_call` so nothing is answered on the wire for it. Both ends are
# WebRTC (ICE, DTLS-SRTP), so the media runs between the two clients as in
# any call; only the words change. Owned by matrixgateway.tcl, one per
# client.
#
# What a Matrix call has no word for: the peer's device alerting (no
# <Ringing> on the caller's side), JMI's <finish/>, OMEMO-sealed fingerprints
# (`encryption` stays `none`; <Security> still carries the DTLS SAS), ICE
# credentials on every candidate. What Matrix has that Jingle lacks:
# select_answer (the caller names the answer it took; a callee not named
# ends with `other_device`), reject as "decline everywhere", the invite's
# lifetime (the ring timeout), stream metadata (mute flags, read as
# <PeerState>), negotiate (followed as an ICE restart when it carries new
# credentials; a change of directions alone is read as hold), glare by the
# lesser call id with the loser's invite answered on the user's behalf.
#
# Ids: our calls' sids (tk-<hex>) are the call_id; a peer's call_id is the
# sid of its call here. party_id: eight alphanumerics drawn per call.
#
# Out of scope: Element Call / MatrixRTC (m.call.member, m.rtc.*), calls in
# rooms, DTMF, transfer (m.call.replaces), screen sharing streams.

namespace eval ::tacky::xmpp::client::matrixcall {
    variable NS_JMI      urn:xmpp:jingle-message:0
    variable NS_JINGLE   urn:xmpp:jingle:1
    variable NS_RTP      urn:xmpp:jingle:apps:rtp:1
    variable NS_RTP_INFO urn:xmpp:jingle:apps:rtp:info:1
    variable NS_ICE      urn:xmpp:jingle:transports:ice-udp:1
    variable VERSION 1
    # The invite's lifetime: calls.tcl's RING_TIMEOUT_MS, so both ends give
    # up together; a negotiate's, the spec's shape.
    variable LIFETIME_MS 60000
    variable NEGOTIATE_MS 10000
    # Candidates are batched (the spec's guidance, "ICE Candidate Batching").
    variable BATCH_MS 200
    # XEP-0166 reason -> m.call.hangup reason.
    variable HANGUP {
        success user_hangup decline user_hangup gone user_hangup cancel user_hangup
        busy user_busy expired invite_timeout
        connectivity-error ice_failed failed-transport ice_failed
        media-error user_media_failed timeout ice_timeout
    }
    # m.call.hangup reason -> XEP-0166 reason (the rest: success).
    variable TERMINATE {
        ice_failed connectivity-error ice_timeout connectivity-error
        user_media_failed media-error unknown_error general-error user_busy busy
        invite_timeout expired
    }
}

tacky::type tacky_matrixcall {
    option -client -readonly yes
    option -matrix -readonly yes
    option -gateway -readonly yes

    variable client
    variable matrix
    variable gateway
    # sid -> {chat dir party their_party offer mids their_ice stream their_stream
    #         batch batch_timer muted}
    variable Calls
    variable Afters {}
    variable Seq 0

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set matrix $options(-matrix)
        set gateway $options(-gateway)
        set Calls [dict create]
    }

    destructor {
        foreach id $Afters { tacky::clock after cancel $id }
        dict for {sid rec} $Calls {
            if {[dict get $rec batch_timer] ne ""} { tacky::clock after cancel [dict get $rec batch_timer] }
        }
    }

    proc J {cmd args} { tailcall ::tacky::xmpp::matrix::$cmd {*}$args }

    # =====================================================================
    # Records
    # =====================================================================

    method New {sid chat dir} {
        dict set Calls $sid [dict create chat $chat dir $dir party [$self PartyId] \
            their_party "" offer "" mids {} their_ice {} stream "" their_stream "" \
            batch {} batch_timer "" muted {audio 0 video 0} answered 0]
    }

    method Forget {sid} {
        if {![dict exists $Calls $sid]} return
        set t [dict get $Calls $sid batch_timer]
        if {$t ne ""} { tacky::clock after cancel $t }
        dict unset Calls $sid
    }

    method PartyId {} {
        set out ""
        set chars ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789
        while {[string length $out] < 8} {
            foreach b [split [::tacky::crypto::random 16] ""] {
                scan $b %c v
                if {$v >= 248} continue
                append out [string index $chars [expr {$v % 62}]]
                if {[string length $out] == 8} break
            }
        }
        return $out
    }

    method Holds {sid} { dict exists $Calls $sid }

    # The seam's questions about a chat (calls.tcl "The signalling seam"),
    # answered by the matrix module: whether it is a Matrix chat, whether
    # it is one known encrypted, why a call to it has no way, and its way.
    method Claims {bare} { expr {[$gateway GatewaysChat $bare] == 1} }
    method Sealed {bare} { expr {[$gateway GatewaysChat $bare] == 1 && [$matrix ChatWasEncrypted $bare]} }
    method NoWay {bare} {
        if {[$gateway CallRefused $bare]} { return "$bare is a Matrix chat whose gateway takes no calls" }
        return ""
    }
    method Way {bare cb} { $gateway CallWay $bare $cb }

    # The record, or "" for a call this driver does not hold.
    method Rec {sid} { dict getdef $Calls $sid "" }

    # Every call of ours to CHAT that no answer has reached yet (the glare
    # rule looks at them).
    method OutstandingTo {chat} {
        set out {}
        dict for {sid rec} $Calls {
            if {[dict get $rec chat] eq $chat && [dict get $rec dir] eq "out"
                    && [dict get $rec their_party] eq ""} { lappend out $sid }
        }
        return $out
    }

    # Every call in CHAT the call module still holds, either way, ringing
    # or up: a MatrixRTC ring in the same DM is turned away while there is
    # one (matrixrtc.tcl Crossing: the first call rings).
    method LiveIn {chat} {
        set out {}
        dict for {sid rec} $Calls {
            if {[dict get $rec chat] ne $chat} continue
            if {[$self State $sid] ne ""} { lappend out $sid }
        }
        return $out
    }

    # The peer's invite SID turned away unrung while a MatrixRTC call holds
    # the DM (the first call rings): m.call.hangup with the spec's reason
    # user_busy (m.call.reject has no reason), as a busy client answers.
    method BusyReject {sid chat} {
        set c [J jobj call_id [J jstr $sid] party_id [J jstr [$self PartyId]] \
            version [J jstr $::tacky::xmpp::client::matrixcall::VERSION] reason [J jstr user_busy]]
        $gateway SendEvent $chat m.call.hangup $c
    }

    # Deferred: a stanza fed to the call module runs after the method that
    # asked for it returned (calls.tcl's accept writes its <proceed/> and
    # then sets its state; an initiate fed inside the write would be undone).
    method Later {args} {
        set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
        lappend Afters [tacky::clock after 0 [list {*}[mymethod {*}$args]]]
    }

    method FeedMessage {stanza} {
        if {![$client has calls]} return
        if {[catch {$client calls OnMessage $stanza} err]} {
            jlog inform "matrix call: the call module refused a message: $err"
        }
    }

    method FeedIq {stanza} {
        if {![$client has calls]} return
        $client calls OnJingleIq $stanza
    }

    method Accept {sid} {
        if {![$client has calls]} return
        catch {$client calls accept -sid $sid}
    }

    method ForeignEnd {sid outcome {reason ""}} {
        catch {$client calls ForeignEnd $sid $outcome $reason}
        $self Forget $sid
    }

    # The call module's view of SID, "" when it holds none.
    method State {sid} {
        if {![$client has calls]} { return "" }
        $client calls DriverState $sid
    }

    method Me {} { $client cget -jid }

    # =====================================================================
    # SDP facts
    # =====================================================================

    # The mids of an SDP's media lines in order (the media kind when a line
    # names none, as jinglesdp names its content).
    proc Mids {sdp} {
        set out {}
        foreach m [dict get [::jinglesdp::ParseSdp $sdp] media] {
            lappend out [::jinglesdp::mm_first [dict get $m attrs] mid [dict get $m media]]
        }
        return $out
    }

    # kind -> mid of the first audio and the first video line not rejected.
    proc KindMids {sdp} {
        set out {}
        foreach m [::jinglesdp::live_media $sdp] {
            set kind [dict get $m media]
            if {$kind in {audio video} && ![dict exists $out $kind]} {
                dict set out $kind [::jinglesdp::mm_first [dict get $m attrs] mid $kind]
            }
        }
        return $out
    }

    proc HasVideo {sdp} {
        foreach m [::jinglesdp::live_media $sdp] {
            if {[dict get $m media] eq "video"} { return 1 }
        }
        return 0
    }

    # The first stream id an SDP's a=msid names, "" when none.
    proc StreamId {sdp} {
        if {[regexp -line {^a=msid:([^ \r\n]+)} $sdp -> id]} { return $id }
        return ""
    }

    # Whether every media line is one the peer will not take from us
    # (a=inactive or a=sendonly from its side): a hold.
    proc OnHold {sdp} {
        set lines 0
        foreach m [::jinglesdp::live_media $sdp] {
            if {[dict get $m media] ni {audio video}} continue
            incr lines
            set attrs [dict get $m attrs]
            if {![::jinglesdp::mm_has $attrs inactive] && ![::jinglesdp::mm_has $attrs sendonly]} {
                return 0
            }
        }
        expr {$lines > 0}
    }

    # content name -> {ufrag pwd} of an SDP.
    proc IceOf {sdp} {
        if {[catch {::jinglesdp::from_sdp $sdp -creator initiator -initiator 1} jingle]} { return {} }
        calls_ice_credentials $jingle
    }

    # =====================================================================
    # From the call module: JMI messages and Jingle iqs of a Matrix call
    # =====================================================================

    # A JMI message of call SID (its <to/> is the chat): what Matrix says
    # for it, if anything.
    method Jmi {sid stanza} {
        set ns $::tacky::xmpp::client::matrixcall::NS_JMI
        set chat [jid norm [jid bare [xsearch $stanza -get @to]]]
        foreach action {propose proceed ringing reject retract finish} {
            set child [xsearch $stanza $action -ns $ns -get node]
            if {$child eq ""} continue
            set reason [lindex [xsearch $child reason * -get tag] 0]
            switch -- $action {
                propose {
                    # Matrix rings with the offer itself: the call module
                    # is told to proceed at once and makes the offer.
                    $self New $sid $chat out
                    $self Later FeedMessage [$self JmiStanza proceed $sid $chat]
                }
                proceed {
                    # Our accept: the peer's offer, kept since its invite,
                    # and the candidates that came with it.
                    $self Later FeedOffer $sid
                }
                reject {
                    switch -- $reason {
                        timeout { # Ignored: the user's other devices keep ringing.
                        }
                        busy { $self Hangup $sid user_busy }
                        expired { $self Hangup $sid user_hangup }
                        default { $self Send $sid m.call.reject [J jobj] }
                    }
                    $self Forget $sid
                }
                retract {
                    $self Hangup $sid user_hangup
                    $self Forget $sid
                }
                ringing - finish {}
            }
            return
        }
    }

    # A Jingle iq of call SID; CB hears a bare result at once.
    method Jingle {sid jingle {cb ""}} {
        set action [xsearch $jingle -get @action]
        set rec [$self Rec $sid]
        if {$rec ne ""} {
            switch -- $action {
                session-initiate { $self Describe $sid m.call.invite offer }
                session-accept   { $self Describe $sid m.call.answer answer }
                transport-info   { $self TransportInfo $sid $jingle }
                session-info     { $self SessionInfo $sid $jingle }
                session-terminate {
                    set reason [lindex [lsearch -all -inline -not -exact \
                        [xsearch $jingle reason * -gather tag] text] 0]
                    if {$reason eq "decline" && [dict get $rec dir] eq "in"
                            && ![dict get $rec answered]} {
                        $self Send $sid m.call.reject [J jobj]
                    } else {
                        $self Hangup $sid [dict getdef $::tacky::xmpp::client::matrixcall::HANGUP \
                            $reason unknown_error]
                    }
                    $self Forget $sid
                }
                default {
                    jlog debug "matrix call $sid: Jingle $action has no Matrix form; not sent"
                }
            }
        }
        if {$cb ne ""} {
            set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
            lappend Afters [tacky::clock after 0 [list {*}$cb [j iq -type result -id mxc[incr Seq]]]]
        }
    }

    # Our offer or answer: the backend's own SDP, with our stream named.
    method Describe {sid etype key} {
        set rec [$self Rec $sid]
        set sdp [$client calls LocalSdp $sid]
        if {$sdp eq ""} {
            jlog warn "matrix call $sid: no local description to send"
            return
        }
        dict set Calls $sid stream [StreamId $sdp]
        if {[dict get $rec mids] eq ""} { dict set Calls $sid mids [Mids $sdp] }
        set c [J jobj $key [J jobj type [J jstr $key] sdp [J jstr $sdp]]]
        if {$etype eq "m.call.invite"} {
            set c [J jput $c lifetime [J jint $::tacky::xmpp::client::matrixcall::LIFETIME_MS]]
            set peer [$gateway PeerMxid [dict get $rec chat]]
            if {$peer ne ""} { set c [J jput $c invitee [J jstr $peer]] }
        } else {
            dict set Calls $sid answered 1
        }
        set meta [$self OurMetadata $sid]
        if {$meta ne ""} { set c [J jput $c sdp_stream_metadata $meta] }
        $self Send $sid $etype $c
    }

    # Our stream's metadata object, "" when our SDP names no stream.
    method OurMetadata {sid} {
        set rec [$self Rec $sid]
        if {[dict get $rec stream] eq ""} { return "" }
        set m [dict get $rec muted]
        J jobj [dict get $rec stream] [J jobj purpose [J jstr m.usermedia] \
            audio_muted [J jbool [dict get $m audio]] video_muted [J jbool [dict get $m video]]]
    }

    # Candidates batched; credentials alone are our ICE restart, which
    # Matrix renegotiates with the whole description.
    method TransportInfo {sid jingle} {
        set rec [$self Rec $sid]
        set mids [dict get $rec mids]
        set restart 0
        xsearch $jingle content -script content {
            set name [xsearch $content -get @name]
            set transport [xsearch $content transport -ns $::tacky::xmpp::client::matrixcall::NS_ICE -get node]
            if {$transport eq ""} continue
            set cands [xsearch $transport candidate -gather node]
            if {![llength $cands] && [xsearch $transport -get @ufrag] ne ""
                    && [xsearch $transport -get @pwd] ne ""} {
                set restart 1
                continue
            }
            foreach cand $cands {
                if {[catch {::jinglesdp::CandidateToSdp $cand} value]} continue
                set idx [lsearch -exact $mids $name]
                set c [J jobj candidate [J jstr "candidate:$value"] sdpMid [J jstr $name]]
                if {$idx >= 0} { set c [J jput $c sdpMLineIndex [J jint $idx]] }
                dict with Calls $sid { lappend batch $c }
            }
        }
        if {$restart} {
            set sdp [$client calls LocalSdp $sid]
            if {$sdp ne ""} {
                set type [expr {[dict get $rec dir] eq "out" ? "offer" : "answer"}]
                $self Send $sid m.call.negotiate [J jobj \
                    description [J jobj type [J jstr $type] sdp [J jstr $sdp]] \
                    lifetime [J jint $::tacky::xmpp::client::matrixcall::NEGOTIATE_MS]]
            }
        }
        if {[llength [dict get $Calls $sid batch]] && [dict get $Calls $sid batch_timer] eq ""} {
            dict set Calls $sid batch_timer \
                [tacky::clock after $::tacky::xmpp::client::matrixcall::BATCH_MS [mymethod Flush $sid]]
        }
    }

    method Flush {sid {done 0}} {
        if {![dict exists $Calls $sid]} return
        set t [dict get $Calls $sid batch_timer]
        if {$t ne ""} { tacky::clock after cancel $t }
        dict set Calls $sid batch_timer ""
        set batch [dict get $Calls $sid batch]
        dict set Calls $sid batch {}
        if {$done} { lappend batch [J jobj candidate [J jstr ""] sdpMid [J jstr ""]] }
        if {![llength $batch]} return
        $self Send $sid m.call.candidates [J jobj candidates [J jarr {*}$batch]]
    }

    # The backend has no more candidates: the spec's end-of-candidates.
    method GatheringDone {sid} {
        if {![dict exists $Calls $sid]} return
        $self Flush $sid 1
    }

    # Hold and mute: our stream's flags, no renegotiation.
    method SessionInfo {sid jingle} {
        set rec [$self Rec $sid]
        set m [dict get $rec muted]
        set changed 0
        foreach p [dict get $jingle children] {
            if {[dict get $p ns] ne $::tacky::xmpp::client::matrixcall::NS_RTP_INFO} continue
            switch -- [dict get $p tag] {
                hold   { set m {audio 1 video 1}; set changed 1 }
                unhold - active { set m {audio 0 video 0}; set changed 1 }
                mute - unmute {
                    set on [expr {[dict get $p tag] eq "mute"}]
                    set name [xsearch $p -get @name]
                    set kinds {audio video}
                    if {$name ne ""} {
                        set kinds {}
                        dict for {kind mid} [$self KindMidsOf $sid] {
                            if {$mid eq $name} { lappend kinds $kind }
                        }
                    }
                    foreach kind $kinds { dict set m $kind $on; set changed 1 }
                }
            }
        }
        if {!$changed} return
        dict set Calls $sid muted $m
        set meta [$self OurMetadata $sid]
        if {$meta eq ""} return
        $self Send $sid m.call.sdp_stream_metadata_changed [J jobj sdp_stream_metadata $meta]
    }

    # kind -> content name of the call's media, from the offer's SDP.
    method KindMidsOf {sid} {
        set rec [$self Rec $sid]
        set sdp [dict get $rec offer]
        if {$sdp eq ""} { set sdp [$client calls LocalSdp $sid] }
        if {$sdp eq ""} { return {} }
        KindMids $sdp
    }

    method Hangup {sid reason} {
        $self Send $sid m.call.hangup [J jobj reason [J jstr $reason]]
    }

    # One event of call SID to its chat, through the matrix module (the
    # room's encryption decides its form).
    method Send {sid etype content} {
        set rec [$self Rec $sid]
        if {$rec eq ""} return
        set c [J jput $content call_id [J jstr $sid]]
        set c [J jput $c party_id [J jstr [dict get $rec party]]]
        set c [J jput $c version [J jstr $::tacky::xmpp::client::matrixcall::VERSION]]
        $gateway SendEvent [dict get $rec chat] $etype $c \
            [if {$etype in {m.call.invite m.call.answer}} {mymethod Later ForeignEnd $sid failed}]
    }

    # The call module refused a stanza of ours: for a session it no longer
    # holds (a candidate after the call's end) the record goes too, with no
    # second hangup to the peer; anything else is a log line.
    method Refused {sid condition} {
        if {![dict exists $Calls $sid]} return
        if {[$self State $sid] eq ""} {
            $self Forget $sid
            return
        }
        jlog inform "matrix call $sid: the call module refused a Matrix action ($condition)"
    }

    # =====================================================================
    # From the matrix module: an m.call.* event of a DM
    # =====================================================================

    # CHAT is the DM's bare JID, SENDER the event's MXID ("" for our own
    # carbon), STANZA the message it came in (its <delay/> is the age).
    method OnEvent {chat room sender etype content stanza} {
        set sid [J jval $content call_id]
        set party [J jval $content party_id]
        if {$sid eq ""} return
        set rec [$self Rec $sid]
        if {$rec ne "" && $party ne "" && $party eq [dict get $rec party]} return
        if {$sender eq "" || $sender eq [$matrix OwnMxid]} {
            # Another device of ours: its answer, decline or hangup of a
            # call we ring on ends the ring here.
            if {$rec ne "" && [dict get $rec dir] eq "in" && ![dict get $rec answered]
                    && $etype in {m.call.answer m.call.reject m.call.hangup}} {
                if {$etype eq "m.call.reject"} {
                    $self ForeignEnd $sid declined other_device
                } else {
                    $self ForeignEnd $sid other_device
                }
            }
            return
        }
        if {$rec ne "" && [dict get $rec chat] ne $chat} return
        switch -- $etype {
            m.call.invite     { $self Invited $sid $chat $party $content $stanza }
            m.call.candidates { $self Candidates $sid $content }
            m.call.answer     { $self Answered $sid $party $content }
            m.call.select_answer { $self Selected $sid $content }
            m.call.negotiate  { $self Negotiated $sid $content }
            m.call.reject     { $self Rejected $sid }
            m.call.hangup     { $self HungUp $sid [J jval $content reason] }
            m.call.sdp_stream_metadata_changed { $self Metadata $sid [J jget $content sdp_stream_metadata] }
            default { jlog debug "matrix call: $etype ignored" }
        }
    }

    method Invited {sid chat party content stanza} {
        if {[dict exists $Calls $sid]} return
        set invitee [J jval $content invitee]
        if {$invitee ne "" && $invitee ne [$matrix OwnMxid]} return
        if {[J jval $content offer type] ne "offer"} return
        set sdp [J jval $content offer sdp]
        if {$sdp eq ""} return
        # A MatrixRTC call in the same DM came first (we are in it or
        # starting it, or its ring rings here): this one is turned away.
        if {[$client has matrixrtc] && ![catch {$client matrixrtc Busy $chat} busy] && $busy} {
            jlog inform "matrix call $sid: a MatrixRTC call holds $chat; the invite is answered busy"
            $self BusyReject $sid $chat
            catch {$client matrixrtc Crossed [jid norm [jid bare $chat]] \
                "[string range [$gateway PeerMxid $chat] 1 end] called with a legacy call while a MatrixRTC call was there; it was turned away"}
            return
        }
        # Glare (the spec's rule): the lesser call id wins; ours losing
        # is hung up and theirs taken on the user's behalf.
        set auto 0
        foreach ours [$self OutstandingTo $chat] {
            if {[string compare $sid $ours] < 0} {
                $self Hangup $ours user_hangup
                $self ForeignEnd $ours unanswered tie-break
                set auto 1
            } else {
                return
            }
        }
        $self New $sid $chat in
        dict set Calls $sid their_party $party
        dict set Calls $sid offer $sdp
        dict set Calls $sid mids [Mids $sdp]
        dict set Calls $sid their_ice [IceOf $sdp]
        set meta [J jget $content sdp_stream_metadata]
        if {$meta ne ""} { $self NoteTheirStream $sid $meta }
        set delays [xsearch $stanza delay -ns urn:xmpp:delay -gather node]
        set propose [j message -from $chat -to [$self Me] -type chat {
            j propose -ns $::tacky::xmpp::client::matrixcall::NS_JMI -id $sid {
                j description -ns $::tacky::xmpp::client::matrixcall::NS_RTP -media audio
                if {[HasVideo $sdp]} {
                    j description -ns $::tacky::xmpp::client::matrixcall::NS_RTP -media video
                }
            }
            foreach d $delays { j #as-is $d }
        }]
        dict set propose driver_call matrix
        $self Later FeedMessage $propose
        if {$auto} { $self Later Accept $sid }
        if {$meta ne ""} { $self Later Metadata $sid $meta }
    }

    # Our proceed: the peer's offer as a session-initiate.
    method FeedOffer {sid} {
        set rec [$self Rec $sid]
        if {$rec eq "" || [dict get $rec offer] eq ""} return
        set sdp [dict get $rec offer]
        if {[catch {::jinglesdp::from_sdp $sdp -creator initiator -initiator 1} jingle]} {
            jlog warn "matrix call $sid: the offer does not read as a session: $jingle"
            $self Hangup $sid unknown_error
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

    method Candidates {sid content} {
        set rec [$self Rec $sid]
        if {$rec eq ""} return
        set mids [dict get $rec mids]
        set byMid {}
        foreach c [J jlist [J jget $content candidates]] {
            set value [J jval $c candidate]
            if {$value eq ""} continue
            if {[string match "candidate:*" $value]} { set value [string range $value 10 end] }
            set node [::jinglesdp::BuildCandidate $value]
            if {$node eq ""} continue
            set mid [J jval $c sdpMid]
            if {$mid eq ""} {
                set idx [J jval $c sdpMLineIndex]
                if {[string is integer -strict $idx] && $idx >= 0 && $idx < [llength $mids]} {
                    set mid [lindex $mids $idx]
                }
            }
            if {$mid eq ""} { set mid [lindex $mids 0] }
            if {$mid eq ""} continue
            dict lappend byMid $mid $node
        }
        if {![dict size $byMid]} return
        set jingle [j jingle -ns $::tacky::xmpp::client::matrixcall::NS_JINGLE {
            dict for {mid nodes} $byMid {
                j content -creator initiator -name $mid {
                    j transport -ns $::tacky::xmpp::client::matrixcall::NS_ICE {
                        foreach n $nodes { j #as-is $n }
                    }
                }
            }
        }]
        dict set jingle attrs action transport-info
        dict set jingle attrs sid $sid
        $self Later FeedIq [$self IqStanza $sid $jingle]
    }

    method Answered {sid party content} {
        set rec [$self Rec $sid]
        if {$rec eq "" || [dict get $rec dir] ne "out"} return
        # One answer is taken; a second party's is ignored (it learns from
        # our select_answer that the call went elsewhere).
        if {[dict get $rec their_party] ne ""} return
        if {[J jval $content answer type] ne "answer"} return
        set sdp [J jval $content answer sdp]
        if {$sdp eq ""} return
        if {[catch {::jinglesdp::from_sdp $sdp -creator initiator -initiator 0} jingle]} {
            jlog warn "matrix call $sid: the answer does not read as a session: $jingle"
            return
        }
        dict set Calls $sid their_party $party
        dict set Calls $sid their_ice [IceOf $sdp]
        dict set Calls $sid answered 1
        dict set jingle attrs action session-accept
        dict set jingle attrs sid $sid
        dict set jingle attrs responder [dict get $rec chat]
        set iq [$self IqStanza $sid $jingle]
        dict set iq remote_sdp $sdp
        $self Later FeedIq $iq
        $self Send $sid m.call.select_answer [J jobj selected_party_id [J jstr $party]]
        set meta [J jget $content sdp_stream_metadata]
        if {$meta ne ""} {
            $self NoteTheirStream $sid $meta
            $self Later Metadata $sid $meta
        }
    }

    method Selected {sid content} {
        set rec [$self Rec $sid]
        if {$rec eq "" || [dict get $rec dir] ne "in"} return
        if {[J jval $content selected_party_id] ne [dict get $rec party]} {
            $self ForeignEnd $sid other_device
        }
    }

    method Rejected {sid} {
        set rec [$self Rec $sid]
        if {$rec eq ""} return
        set st [$self State $sid]
        if {$st eq ""} { $self Forget $sid; return }
        if {[dict get $st state] eq "proposed"} {
            $self Later FeedMessage [$self JmiStanza reject $sid [dict get $rec chat] decline]
        } else {
            $self Later FeedIq [$self IqStanza $sid [jingle_terminate_payload $sid decline]]
        }
        $self Later Forget $sid
    }

    method HungUp {sid reason} {
        set rec [$self Rec $sid]
        if {$rec eq ""} return
        set st [$self State $sid]
        if {$st eq ""} { $self Forget $sid; return }
        set chat [dict get $rec chat]
        if {[dict get $rec dir] eq "in" && ![dict get $st jingle]} {
            # The caller gave up (or was told we are busy) before we
            # answered: retracted, or busy's missed-while-busy.
            if {$reason eq "user_busy"} {
                $self Later FeedMessage [$self JmiStanza reject $sid $chat busy]
            } else {
                $self Later FeedMessage [$self JmiStanza retract $sid $chat cancel]
            }
        } elseif {[dict get $st state] eq "proposed"} {
            $self Later FeedMessage [$self JmiStanza reject $sid $chat \
                [expr {$reason eq "user_busy" ? "busy" : "decline"}]]
        } else {
            set why [dict getdef $::tacky::xmpp::client::matrixcall::TERMINATE $reason success]
            $self Later FeedIq [$self IqStanza $sid [jingle_terminate_payload $sid $why]]
        }
        $self Later Forget $sid
    }

    # A negotiate: new ICE credentials are a restart the call module
    # follows (and answers through TransportInfo); otherwise the directions
    # say whether the peer holds us, and nothing is applied.
    method Negotiated {sid content} {
        set rec [$self Rec $sid]
        if {$rec eq ""} return
        set type [J jval $content description type]
        set sdp [J jval $content description sdp]
        if {$sdp eq "" || $type ni {offer answer}} return
        set meta [J jget $content sdp_stream_metadata]
        if {$meta ne ""} { $self Later Metadata $sid $meta }
        set ice [IceOf $sdp]
        if {$ice ne [dict get $rec their_ice] && [dict size $ice]} {
            dict set Calls $sid their_ice $ice
            if {[catch {::jinglesdp::from_sdp $sdp -creator initiator \
                    -initiator [expr {[dict get $rec dir] eq "in"}]} jingle]} return
            set transports [j jingle -ns $::tacky::xmpp::client::matrixcall::NS_JINGLE {
                xsearch $jingle content -script content {
                    set t [xsearch $content transport -ns $::tacky::xmpp::client::matrixcall::NS_ICE -get node]
                    if {$t eq ""} continue
                    j content -creator initiator -name [xsearch $content -get @name] {
                        j #as-is $t
                    }
                }
            }]
            dict set transports attrs action transport-info
            dict set transports attrs sid $sid
            $self Later FeedIq [$self IqStanza $sid $transports]
            return
        }
        if {$type ne "offer"} return
        set held [OnHold $sdp]
        jlog inform "matrix call $sid: the peer renegotiated ([expr {$held ? "a hold" : "directions"}]); not applied"
        $self Later FeedIq [$self IqStanza $sid [$self InfoPayload $sid \
            [list [j [expr {$held ? "hold" : "unhold"}] -ns $::tacky::xmpp::client::matrixcall::NS_RTP_INFO]]]]
    }

    method NoteTheirStream {sid meta} {
        foreach id [J jkeys $meta] {
            if {[J jval $meta $id purpose] in {m.usermedia ""}} {
                dict set Calls $sid their_stream $id
                return
            }
        }
    }

    # The peer's stream flags as <mute/>/<unmute/> per content.
    method Metadata {sid meta} {
        set rec [$self Rec $sid]
        if {$rec eq "" || $meta eq ""} return
        set id [dict get $rec their_stream]
        if {$id eq "" || ![J jhas $meta $id]} { $self NoteTheirStream $sid $meta; set id [dict get [$self Rec $sid] their_stream] }
        if {$id eq ""} return
        set payload {}
        dict for {kind mid} [$self KindMidsOf $sid] {
            set on [expr {[J jval $meta $id ${kind}_muted] eq "true"}]
            lappend payload [j [expr {$on ? "mute" : "unmute"}] \
                -ns $::tacky::xmpp::client::matrixcall::NS_RTP_INFO -creator initiator -name $mid]
        }
        if {![llength $payload]} return
        $self Later FeedIq [$self IqStanza $sid [$self InfoPayload $sid $payload]]
    }

    # =====================================================================
    # Synthesized stanzas
    # =====================================================================

    method JmiStanza {action sid chat {reason ""}} {
        set s [j message -from $chat -to [$self Me] -type chat {
            j $action -ns $::tacky::xmpp::client::matrixcall::NS_JMI -id $sid {
                if {$reason ne ""} {
                    j reason -ns $::tacky::xmpp::client::matrixcall::NS_JINGLE { j $reason }
                }
            }
        }]
        dict set s driver_call matrix
        return $s
    }

    method IqStanza {sid jingle} {
        set chat [dict get [$self Rec $sid] chat]
        set s [j iq -type set -from $chat -to [$self Me] -id mxi[incr Seq] {
            j #as-is $jingle
        }]
        dict set s driver_call matrix
        return $s
    }

    method InfoPayload {sid payload} {
        set jingle [j jingle -ns $::tacky::xmpp::client::matrixcall::NS_JINGLE {
            foreach p $payload { j #as-is $p }
        }]
        dict set jingle attrs action session-info
        dict set jingle attrs sid $sid
        return $jingle
    }
}
