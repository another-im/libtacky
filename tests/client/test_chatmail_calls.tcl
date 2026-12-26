# Calls with a Delta Chat contact (tacky/xmpp/networks/deltachat/deltachatcall.tcl over
# calls.tcl's signalling seam): a call is a tacky_calls call whose JMI and
# Jingle are three encrypted, signed mails. On chatmail_fixture.tcl's two
# accounts and gateways (ann = c, bob = e), with tacky::mockmedia for the
# media (driven by hand), and mails written as chatmail core 2.73/2.74
# writes them (src/mimefactory.rs: one B word for an SDP, the call's id the
# start mail's Message-ID) around the browsers' own descriptions of
# tests/client/fixtures/sdp-browsers.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture
package require tacky::callshelpers
package require tacky::mockmedia

namespace eval ::mc {}
set ::mc::common [::mf::makeEnv {
    mockmedia::reset
    ::tacky::media open mock
    set ::tacky::xmpp::client::chatmailcall::HOLD_MS 60
    set ::tacky::xmpp::client::chatmailcall::GATHER_QUIET_MS 40
    set ::tacky::xmpp::client::chatmailcall::GATHER_MAX_MS 150
    set ::mc::missed {}
}]

namespace eval ::mc {
    variable dir [file join [file dirname [info script]] fixtures sdp-browsers]
    variable HOST "candidate:1 1 udp 2122260223 192.0.2.1 50000 typ host"
    variable SRFLX "candidate:2 1 udp 1686052607 198.51.100.7 50001 typ srflx raddr 192.0.2.1 rport 50000"
    variable RELAY "candidate:3 1 udp 41885439 203.0.113.9 60000 typ relay raddr 198.51.100.7 rport 50001"
    # What core's app adds to a browser's description: the line of its two
    # data channels, first in the bundle, and the candidates it had.
    variable DATA "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\nc=IN IP4 0.0.0.0\r\na=ice-ufrag:aaUa\r\na=ice-pwd:gRyEr4T9Q78aEPmyFvXPnomz\r\na=fingerprint:sha-256 38:3C:95:B5:CD:90:77:2B:BD:7A:BF:3C:E4:34:F6:09:D0:BA:16:EB:78:7C:19:D8:40:3F:52:44:34:2B:AE:1A\r\na=setup:actpass\r\na=mid:2\r\na=sctp-port:5000\r\na=max-message-size:262144\r\na=candidate:9 1 udp 41885439 203.0.113.77 61000 typ relay raddr 0.0.0.0 rport 0\r\n"
}

# The fixture's server lists a TURN service (XEP-0215) when asked to.
set ::mc::turn 0
if {[info commands ::mf::server0] eq ""} {
    rename ::mf::server ::mf::server0
    proc ::mf::server {cl s q ns} {
        if {$ns eq "urn:xmpp:extdisco:2" && $::mc::turn} {
            ::mf::answer $cl $s result [j services -ns urn:xmpp:extdisco:2 {
                j service -type stun -host stun.example.net -port 3478
                j service -type turn -host turn.example.net -port 3478 -transport udp -username u -password p
            }]
            return
        }
        ::mf::server0 $cl $s $q $ns
    }
}

proc ::mc::sdp {name} {
    set f [open [file join $::mc::dir $name.sdp] rb]
    try { set s [read $f] } finally { close $f }
    encoding convertfrom utf-8 $s
}
# A browser's offer as core's app sends it: with the data channels' line.
proc ::mc::appOffer {{name chromium-156.0.8078.80-voice-video-offer}} {
    set s [string trimright [string map {"\r\n" "\n"} [sdp $name]] "\n"]
    set s [string map [list "\n" "\r\n"] $s]
    regsub {a=group:BUNDLE ([^\r\n]*)} $s {a=group:BUNDLE \1 2} s
    return "$s\r\n$::mc::DATA"
}
proc ::mc::word {text} { return "=?utf-8?B?[binary encode base64 [encoding convertto utf-8 $text]]?=" }
proc ::mc::unword {v} { ::tacky::xmpp::client::chatmailcall::Unword $v }

proc ::mf::rowsOf {cl chat} {
    lmap r [$cl message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
        set r
    }
}
proc ::mc::bobJid {} { ::mf::contact c bob@example.org }
proc ::mc::annJid {} { ::mf::contact e ann@example.net }

# Both know each other's keys (a first exchange of messages).
proc ::mc::hello {} {
    ::mf::up
    ::mf::keys
    ::mf::firstWord e c "hello ann"
    c message send -chat [::mc::bobJid] -body "hi bob"
    ::mf::pump
    set ::_emitted {}
    c bus subscribe ::mctest calls:<Missed> {apply {{args} { lappend ::mc::missed [dict get $args -reason] }}}
}

# A mail of a call from bob's address to ann (client c) as core writes it:
# WHAT call|call-accepted|call-ended, with -sdp, -video, -reply (the call's
# id), -date, -msgid, -sign (a secret key; bob's own by default), -from
# (the stanza's contact address), -delay (seconds our server held it).
proc ::mc::mail {what args} {
    set o [dict merge [dict create -sdp "" -video "" -reply "" -date [clock seconds] \
        -msgid "[binary encode hex [::tacky::crypto::random 16]]@localhost" -sign [e ox secret] \
        -from bob@example.org -delay "" -own 0 -key [e ox public] -feed live -at ""] $args]
    set extra [list [list Chat-Content $what]]
    if {$what eq "call"} {
        lappend extra [list Chat-Webrtc-Room [word [dict get $o -sdp]]]
        if {[dict get $o -video] ne ""} {
            lappend extra [list Chat-Webrtc-Has-Video-Initially [word [dict get $o -video]]]
        }
    } elseif {$what eq "call-accepted"} {
        lappend extra [list Chat-Webrtc-Accepted [word [dict get $o -sdp]]]
    }
    set from [dict get $o -from]
    set opts [dict create from [dict create addr $from name Bob] to ann@example.net \
        msgid [dict get $o -msgid] date [dict get $o -date] text "\[call\]" extra $extra \
        autocrypt [::tacky::xmpp::chatmail::autocrypt header $from [dict get $o -key]]]
    if {[dict get $o -reply] ne ""} { dict set opts in_reply_to [dict get $o -reply] }
    if {[dict get $o -own]} {
        dict set opts from [dict create addr ann@example.net name Ann]
        dict set opts to bob@example.org
    }
    set c [::tacky::xmpp::chatmail compose $opts]
    set ea [list -to [list [c ox public] [e ox public]]]
    if {[dict get $o -sign] ne ""} { lappend ea -sign [dict get $o -sign] }
    set ct [::tacky::openpgp encrypt [dict get $c message] {*}$ea]
    set msgid [dict get $o -msgid]
    set sFrom [::mf::contact c $from]
    set sTo ann@example.net
    if {[dict get $o -own]} { set sFrom ann@example.net/tablet; set sTo [::mf::contact c bob@example.org] }
    set st [j message -type chat -from $sFrom -to $sTo -id $msgid {
        j mail -ns $::mf::NS -id $msgid -from [expr {[dict get $o -own] ? "ann@example.net" : $from}] {
            j to -body [expr {[dict get $o -own] ? "bob@example.org" : "ann@example.net"}]
            j encrypted -body [binary encode base64 $ct]
        }
        j body -body "Encrypted message from Delta Chat"
        if {[dict get $o -delay] ne ""} {
            j delay -ns urn:xmpp:delay -from example.net -stamp [clock format \
                [expr {[clock seconds] - [dict get $o -delay]}] -format "%Y-%m-%dT%H:%M:%SZ" -timezone :UTC]
        }
    }]
    if {[dict get $o -feed] eq "archive"} {
        # As the archive (or the unlock's replay of a sealed page) hands it
        # to the carrier: where it is filed, and its stamp.
        c chatmail decryptForwarded $st [dict get $o -at] {}
    } else {
        c conn feed $st
    }
    ::mf::pump
    return $msgid
}

# The events of module `calls` of account ACC (ann@example.net by default),
# without the stamps that vary.
proc ::mc::events {{acc ann@example.net}} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "calls"} continue
        set d [lrange $e 2 end]
        if {[dict getdef $d -acc ""] ne $acc} continue
        foreach k {-since -duration_ms -acc} { if {[dict exists $d $k]} { dict unset d $k } }
        lappend out [list [lindex $e 1] {*}$d]
    }
    return $out
}
proc ::mc::names {{acc ann@example.net}} { lmap e [events $acc] { lindex $e 0 } }
proc ::mc::last {name {acc ann@example.net}} { lindex [lsearch -all -inline -index 0 [events $acc] $name] end }

# The pcs made, in order.
proc ::mc::pcs {} { lmap x [mockmedia::calls CreatePeer] { lindex $x 0 } }
proc ::mc::pc {} { lindex [pcs] end }

# The backend of PC made its description TYPE and gathered: host, server
# reflexive and relay, then no more.
proc ::mc::gathered {pc sdp type} {
    mockmedia::drive localDescription $pc $sdp $type
    foreach c [list $::mc::HOST $::mc::SRFLX $::mc::RELAY] { mockmedia::drive iceCandidate $pc $c 0 }
    mockmedia::drive gatheringState $pc complete
    ::mf::pump
}

# The mails client CL wrote that carry <encrypted/>, opened with OPENER's
# key: {what sdp video reply expires msgid} each.
proc ::mc::sent {cl {opener e}} {
    set out {}
    foreach m [::mf::mails $cl] {
        set mail [xsearch $m mail -ns $::mf::NS -get node]
        set b64 [xsearch $mail encrypted -get body]
        if {$b64 eq ""} continue
        set o [::tacky::xmpp::chatmail decrypt [binary decode base64 $b64] [$opener ox secret] \
            -self [$cl ox public] -own 1]
        set h [dict get [dict get $o read] headers]
        set what [dict getdef $h chat-content ""]
        if {$what ni {call call-accepted call-ended}} continue
        set sdp [unword [dict getdef $h chat-webrtc-room [dict getdef $h chat-webrtc-accepted ""]]]
        lappend out [dict create what $what sdp $sdp \
            video [unword [dict getdef $h chat-webrtc-has-video-initially ""]] \
            reply [dict get [dict get $o read] in_reply_to] expires [xsearch $mail -get @expires] \
            msgid [dict get [dict get $o read] msgid] signer [dict get $o signer]]
    }
    return $out
}

proc ::mc::callRows {cl chat} {
    set out {}
    foreach m [dict get [$cl message messagestore get latest $chat] messages] {
        set c [dict get $m content]
        if {[dict get $c type] ne "call"} continue
        lappend out [list [dict get $c state] [dict get $c direction] [dict get $c video]]
    }
    return $out
}

set ::mc::OFFER "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0\r\na=msid-semantic: WMS ours\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyzxyzxyzxyzxy\r\na=fingerprint:sha-256 AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99\r\na=setup:actpass\r\na=mid:0\r\na=sendrecv\r\na=msid:ours track1\r\n"
set ::mc::ANSWER [string map {actpass active "WMS ours" "WMS theirs" "msid:ours" "msid:theirs" AA:BB:CC 11:22:33 "ufrag:abc" "ufrag:def"} $::mc::OFFER]

# ---- the three mails, both ways, between two of our devices ----------------------

test mailcall-a-call-is-three-mails-and-an-ordinary-call \
    {ann calls bob: nothing is written before her candidates are gathered; then one encrypted start mail with the whole offer, its candidates inside, expires 120; bob's device rings as for any call; his accept is a mail with the whole answer in reply to the call's id, which ann's pc is given as it came; the hang-up is the third mail; both keep the call's row} \
    {*}$::mc::common -body {
        ::mc::hello
        set sid [c calls start -to [::mc::bobJid]]
        ::mf::pump
        set pcA [::mc::pc]
        mockmedia::drive localDescription $pcA $::mc::OFFER offer
        mockmedia::drive iceCandidate $pcA $::mc::HOST 0
        ::mf::pump
        set before [llength [::mc::sent c]]
        mockmedia::drive iceCandidate $pcA $::mc::SRFLX 0
        mockmedia::drive iceCandidate $pcA $::mc::RELAY 0
        mockmedia::drive gatheringState $pcA complete
        ::mf::pump
        set start [lindex [::mc::sent c] 0]
        set rang [::mc::last <Incoming> bob@example.org]
        e calls accept -sid [dict get $start msgid]
        ::mf::pump
        set pcB [::mc::pc]
        ::mc::gathered $pcB $::mc::ANSWER answer
        set accept [lindex [::mc::sent e c] end]
        set applied [lindex [mockmedia::calls SetRemoteDescription] end]
        mockmedia::drive connectionState $pcA connected
        mockmedia::drive connectionState $pcB connected
        ::mf::pump
        set up [list [lindex [::mc::last <Active>] 0] [lindex [::mc::last <Active> bob@example.org] 0]]
        c calls hangup -sid $sid
        ::mf::pump
        set end [lindex [::mc::sent c] end]
        list $before [dict get $start what] [dict get $start expires] [dict get $start video] \
            [llength [regexp -all -inline {a=candidate:} [dict get $start sdp]]] \
            [regexp {a=end-of-candidates} [dict get $start sdp]] \
            [expr {[dict get $start signer] ne ""}] \
            [expr {$rang eq [list <Incoming> -sid [dict get $start msgid] -from [::mc::annJid] -video 0]}] \
            [dict get $accept what] [expr {[dict get $accept reply] eq [dict get $start msgid]}] [dict get $accept expires] \
            [expr {[lindex $applied 0] eq $pcA}] [expr {[dict get [lrange $applied 1 end] -sdp] eq [dict get $accept sdp]}] \
            [llength [regexp -all -inline {a=candidate:} [dict get $accept sdp]]] $up \
            [dict get $end what] [expr {[dict get $end reply] eq [dict get $start msgid]}] [dict get $end expires] \
            [lindex [::mc::last <Ended> bob@example.org] 0] \
            [::mc::callRows c [::mc::bobJid]] [::mc::callRows e [::mc::annJid]]
    } -result {0 call 120 0 3 1 1 1 call-accepted 1 120 1 1 3 {<Active> <Active>} call-ended 1 120 <Ended> {{ended out 0}} {{ended in 0}}}

# ---- helpers of the cases below -----------------------------------------------------

# Bob's (core's) call rings at ann's: the call's id.
proc ::mc::ring {args} {
    ::mc::mail call -sdp [::mc::appOffer] -video 0 {*}$args
}
proc ::mc::state {cl} {
    foreach v [$cl calls record info vars] { if {[string match *::Calls $v]} { return [set $v] } }
}
# A sync that covers every chat runs, or is over.
proc ::mc::syncing {cl on} {
    foreach v [$cl message syncs info vars] {
        if {![string match *::CatchupInFlight $v]} continue
        if {$on} { dict set $v "" 1 } else { dict unset $v "" }
    }
}
proc ::mc::wait {ms} { after $ms {set ::mc::waited 1}; vwait ::mc::waited; ::mf::pump }
# A key nobody knows, for mallory.
proc ::mc::strangerKey {} {
    if {![info exists ::mc::Mallory]} {
        set ::mc::Mallory [::tacky::openpgp keygen Bob bob@example.org]
    }
    return $::mc::Mallory
}

# ---- core's mails ---------------------------------------------------------------------

test mailcall-cores-start-mail-rings-and-is-answered-whole \
    {a start mail as core writes it (the offer one B word, the id <uuid>@localhost, the app's data channel line first in the bundle) rings with the call's id as its sid and makes no row of words; accepted, this process's pc is given the offer without the data line, and our answer keeps every line of the offer in place, the data line rejected and out of the bundle, with all our candidates} \
    {*}$::mc::common -body {
        ::mc::hello
        set id [::mc::ring -video 1]
        set rang [::mc::last <Incoming>]
        set rows [llength [::mf::rowsOf c [::mc::bobJid]]]
        c calls accept -sid $id
        ::mf::pump
        set given [dict get [lrange [lindex [mockmedia::calls SetRemoteDescription] end] 1 end] -sdp]
        set ours [string map {"a=mid:0" "a=mid:0"} $::mc::ANSWER]
        ::mc::gathered [::mc::pc] [string map [list "a=group:BUNDLE 0" "a=group:BUNDLE 0 1"] $ours]m=video\ 9\ UDP/TLS/RTP/SAVPF\ 96\r\nc=IN\ IP4\ 0.0.0.0\r\na=rtpmap:96\ VP8/90000\r\na=mid:1\r\na=sendrecv\r\n answer
        set a [dict get [lindex [::mc::sent c] end] sdp]
        list [expr {$rang eq [list <Incoming> -sid $id -from [::mc::bobJid] -video 1]}] $rows \
            [regexp {m=application} $given] [regexp -line {^a=group:BUNDLE 0 1\r?$} $given] \
            [lmap l [regexp -all -inline -line {^m=\S+ \d+} $a] { set l }] \
            [regexp -line {^a=group:BUNDLE 0 1\r?$} $a] \
            [llength [regexp -all -inline {a=candidate:} $a]] [dict get [lindex [::mc::sent c] end] what]
    } -result {1 2 0 1 {{m=audio 9} {m=video 9} {m=application 0}} 1 3 call-accepted}

test mailcall-every-browsers-description-crosses-a-mail-unchanged \
    {each description of the browser fixtures, written as one B word and read back, is the same bytes; folded by a mailer into several lines it still is; what is no word, or over the bound, is nothing} \
    -body {
        set out {}
        foreach f [lsort [glob -directory $::mc::dir *.sdp]] {
            set s [::mc::sdp [file rootname [file tail $f]]]
            set w [::tacky::xmpp::client::chatmailcall::Word $s]
            set folded [join [regexp -all -inline {.{1,70}} $w] "\r\n "]
            if {[::mc::unword $w] ne $s || [::mc::unword $folded] ne $s} { lappend out [file tail $f] }
        }
        list $out [::mc::unword "v=0 plain"] [::mc::unword "=?utf-8?B?!!!?="] \
            [::mc::unword [::mc::word [string repeat x 70000]]]
    } -result {{} {} {} {}}

test mailcall-the-data-line-comes-out-of-every-fixture-offer-and-back-rejected \
    {NoData takes core's data channel line and its mid out of a description and leaves one without it alone; WithCandidates writes each candidate into its line once and the end mark when gathering is done} \
    -body {
        set o [::mc::appOffer]
        set n [::tacky::xmpp::client::chatmailcall::NoData $o]
        set plain [::mc::sdp firefox-157.0-voice-offer]
        set w [::tacky::xmpp::client::chatmailcall::WithCandidates $n {0 {{1 1 udp 1 192.0.2.1 1 typ host}} 9 {{2 1 udp 1 192.0.2.2 2 typ host}}} 1]
        set w2 [::tacky::xmpp::client::chatmailcall::WithCandidates $w {0 {{1 1 udp 1 192.0.2.1 1 typ host}}} 1]
        list [regexp {m=application} $n] [regexp -line {^a=group:BUNDLE 0 1\r?$} $n] \
            [expr {[::tacky::xmpp::client::chatmailcall::NoData $plain] eq $plain}] \
            [llength [regexp -all -inline {a=candidate:} $w]] [llength [regexp -all -inline {a=end-of-candidates} $w]] \
            [expr {$w eq $w2}]
    } -result {0 1 1 2 2 1}

# ---- ringing, accept, decline, cancel, missed, busy --------------------------------------

test mailcall-declined-is-an-end-mail-and-a-declined-call \
    {ann declines bob's call: one hidden end mail in reply to the call's id, expires 120, the row declined; outside the encryption the mail names no other mail (a reply to one sent a moment ago would tell the gateway what the two are); the same start mail seen again does not ring} \
    {*}$::mc::common -body {
        ::mc::hello
        set id [::mc::ring]
        c calls reject -sid $id
        ::mf::pump
        set end [lindex [::mc::sent c] end]
        ::mc::ring -msgid $id
        list [dict get $end what] [expr {[dict get $end reply] eq $id}] [dict get $end expires] \
            [::mc::callRows c [::mc::bobJid]] [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] \
            [xsearch [lindex [::mf::mails c] end] mail header -gather @name]
    } -result {call-ended 1 120 {{declined in 0}} 1 {}}

test mailcall-the-caller-giving-up-is-a-missed-call \
    {bob's end mail while his call rings stops the ring: missed, told as missed, nothing sent back} \
    {*}$::mc::common -body {
        ::mc::hello
        set id [::mc::ring]
        set n [llength [::mc::sent c]]
        ::mc::mail call-ended -reply $id
        list [dict get [lrange [::mc::last <Ended>] 1 end] -outcome] $::mc::missed \
            [expr {[llength [::mc::sent c]] - $n}] [::mc::callRows c [::mc::bobJid]]
    } -result {missed retracted 0 {{missed in 0}}}

test mailcall-a-ring-nobody-answers-runs-out-by-the-callers-date \
    {a start mail dated 119 s ago rings for the second that is left, then is missed, and no mail says so (core's callee says nothing either)} \
    {*}$::mc::common -body {
        ::mc::hello
        set id [::mc::ring -date [expr {[clock seconds] - 239}]]
        set rang [lindex [::mc::last <Incoming>] 0]
        set n [llength [::mc::sent c]]
        ::mc::wait 1400
        list $rang [dict get [lrange [::mc::last <Ended>] 1 end] -outcome] $::mc::missed [expr {[llength [::mc::sent c]] - $n}]
    } -result {<Incoming> missed timeout 0}

test mailcall-our-call-rings-two-minutes-and-ends-with-a-mail \
    {our own call is watched for 120 s from its start mail, not for the setup watch's 60: its timer says so; bob's end mail before he answers is a declined call} \
    {*}$::mc::common -body {
        ::mc::hello
        set sid [c calls start -to [::mc::bobJid]]
        ::mf::pump
        ::mc::gathered [::mc::pc] $::mc::OFFER offer
        set timer [calls_timer $sid watch]
        set ms 0
        foreach t [after info] { if {$t eq $timer} { set ms 1 } }
        set start [lindex [::mc::sent c] 0]
        # Bob's device (e) rang; bob declines there.
        e calls reject -sid [dict get $start msgid]
        ::mf::pump
        list $ms [dict get [lrange [::mc::last <Ended>] 1 end] -outcome] [::mc::callRows c [::mc::bobJid]] \
            [::mc::callRows e [::mc::annJid]]
    } -result {1 declined {{declined out 0}} {{declined in 0}}}

# The gateway's refusal of the mail ID, in the contact JID's name.
proc ::mc::refuse {jid id} {
    c conn feed [j message -type error -from $jid -to ann@example.net/x -id $id {
        j error -type wait {
            j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Not delivered: Connection refused"
        }
    }]
    ::mf::pump
}
proc ::mc::ended {} { set e [::mc::last <Ended>]; if {$e eq ""} { return - }; dict get [lrange $e 1 end] -outcome }

test mailcall-a-refused-start-mail-ends-our-call \
    {the start mail comes back as an error: our call fails at once and no end mail follows it; an error for another mail, or for this one in another contact's name or a stranger's, ends nothing} \
    {*}$::mc::common -body {
        ::mc::hello
        set sid [c calls start -to [::mc::bobJid]]
        ::mf::pump
        ::mc::gathered [::mc::pc] $::mc::OFFER offer
        set id [dict get [lindex [::mc::sent c] 0] msgid]
        ::mc::refuse [::mc::bobJid] other@localhost
        ::mc::refuse [::mf::contact c carol@example.org] $id
        ::mc::refuse mallory@evil.example $id
        set out [list [::mc::ended] [dict exists [::mc::state c] $sid]]
        ::mc::refuse [::mc::bobJid] $id
        lappend out [::mc::ended] [dict exists [::mc::state c] $sid] [llength [::mc::sent c]] \
            [::mc::callRows c [::mc::bobJid]]
    } -result {- 1 failed 0 1 {{failed out 0}}}

test mailcall-a-refusal-after-the-answer-ends-nothing \
    {an error for the start mail of a call that was answered, and one for the accept of a call that stands: both go on; the accept's refusal before it connects ends the call} \
    {*}$::mc::common -body {
        ::mc::hello
        set sid [c calls start -to [::mc::bobJid]]
        ::mf::pump
        ::mc::gathered [::mc::pc] $::mc::OFFER offer
        set id [dict get [lindex [::mc::sent c] 0] msgid]
        ::mc::mail call-accepted -sdp $::mc::ANSWER -reply $id
        ::mc::refuse [::mc::bobJid] $id
        set out [list [dict exists [::mc::state c] $sid]]
        c calls hangup -sid $sid
        ::mf::pump
        foreach connected {1 0} {
            set in [::mc::ring]
            c calls accept -sid $in
            ::mf::pump
            set pc [::mc::pc]
            ::mc::gathered $pc $::mc::ANSWER answer
            set accept [lindex [::mc::sent c] end]
            if {$connected} { mockmedia::drive connectionState $pc connected; ::mf::pump }
            ::mc::refuse [::mc::bobJid] [dict get $accept msgid]
            lappend out [dict get $accept what] [dict exists [::mc::state c] $in]
            if {$connected} { c calls hangup -sid $in; ::mf::pump }
        }
        lappend out [::mc::ended]
    } -result {1 call-accepted 1 call-accepted 0 failed}

test mailcall-busy-is-an-end-mail-and-a-missed-call \
    {while a call rings a second start mail never rings: it is answered with an end mail naming it and is a missed call; the first rings on} \
    {*}$::mc::common -body {
        ::mc::hello
        set first [::mc::ring]
        set second [::mc::ring]
        set end [lindex [::mc::sent c] end]
        list [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] [dict get $end what] \
            [expr {[dict get $end reply] eq $second}] $::mc::missed [dict exists [::mc::state c] $first]
    } -result {1 call-ended 1 busy 1}

test mailcall-video-is-the-headers-word \
    {Chat-Webrtc-Has-Video-Initially decides whether the call is told as a video call, whatever lines the offer has (core always offers both); our own video call says 1} \
    {*}$::mc::common -body {
        ::mc::hello
        set id [::mc::ring -video 0]
        set v0 [dict get [lrange [::mc::last <Incoming>] 1 end] -video]
        c calls reject -sid $id
        ::mf::pump
        set id [::mc::ring -video 1]
        set v1 [dict get [lrange [::mc::last <Incoming>] 1 end] -video]
        c calls reject -sid $id
        ::mf::pump
        set sid [c calls start -to [::mc::bobJid] -video 1]
        ::mf::pump
        ::mc::gathered [::mc::pc] $::mc::OFFER offer
        list $v0 $v1 [dict get [lindex [::mc::sent c] end] video]
    } -result {0 1 1}

# ---- stale, repeated, replayed ---------------------------------------------------------

test mailcall-a-stale-start-mail-never-rings \
    {a start mail whose signed Date is five minutes old is a missed call, told once, though it came just now (a mail held back and handed over late is caught by the Date alone); seen again it changes nothing} \
    {*}$::mc::common -body {
        ::mc::hello
        set id [::mc::ring -date [expr {[clock seconds] - 300}]]
        ::mc::ring -msgid $id -date [expr {[clock seconds] - 300}]
        list [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] $::mc::missed [::mc::callRows c [::mc::bobJid]]
    } -result {0 stale {{missed in 0}}}

test mailcall-a-callers-clock-two-minutes-off-still-rings \
    {a live start mail dated 100 s in the past, or 100 s in the future, rings (the caller's clock is wrong, the mail is fresh); one dated five minutes ahead is not believed and is a missed call} \
    {*}$::mc::common -body {
        ::mc::hello
        set out {}
        foreach off {-100 100 300} {
            set ::_emitted {}
            set id [::mc::ring -date [expr {[clock seconds] + $off}]]
            lappend out [llength [lsearch -all -index 0 [::mc::events] <Incoming>]]
            catch {c calls reject -sid $id}
            ::mf::pump
        }
        set out
    } -result {1 1 0}

test mailcall-an-old-arrival-takes-the-ring-away \
    {a start mail our server held for five minutes does not ring whatever its Date says (the arrival can only take a ring away)} \
    {*}$::mc::common -body {
        ::mc::hello
        set at [expr {([clock seconds] - 300) * 1000000}]
        set id "[binary encode hex [::tacky::crypto::random 16]]@localhost"
        set started [c chatmail Arrival {} [list archive $at]]
        ::mc::ring -msgid $id -date [clock seconds] -feed archive -at $at
        ::mc::wait 150
        list [expr {$started == $at}] [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] [::mc::callRows c [::mc::bobJid]]
    } -result {1 0 {{missed in 0}}}

test mailcall-a-start-from-the-archive-rings-after-the-catch-up-with-what-is-left \
    {a start mail that did not come live (read from the archive, as the unlock reads the sealed rows) and is 30 s old does not ring while the catch-up runs; once it is over it rings, for about the 90 s that are left} \
    {*}$::mc::common -body {
        ::mc::hello
        ::mc::syncing c 1
        set at [expr {([clock seconds] - 30) * 1000000}]
        set id [::mc::ring -date [expr {[clock seconds] - 30}] -feed archive -at $at]
        ::mc::wait 200
        set held [list [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] [dict get [c chatmail judged] pending]]
        ::mc::syncing c 0
        ::mc::wait 200
        set left [c chatmail CallLeft $id]
        list $held [lindex [::mc::last <Incoming>] 0] [expr {$left > 80000 && $left <= 90000}] \
            [dict get [c chatmail judged] pending] [llength [::mf::events chatmail <Judged>]]
    } -result {{0 1} <Incoming> 1 0 1}

test mailcall-a-start-our-server-held-is-not-live \
    {a start mail that comes on the stream with our server's own <delay/> (held while we were away; the unlock's replay of a sealed row stamps its arrival the same way) is judged by that arrival: 40 s old it waits for the catch-up and rings for what is left, 200 s old it is a missed call} \
    {*}$::mc::common -body {
        ::mc::hello
        c conn fire_ready 0
        ::mc::syncing c 1
        set id [::mc::ring -date [expr {[clock seconds] - 40}] -delay 40]
        set held [llength [lsearch -all -index 0 [::mc::events] <Incoming>]]
        ::mc::syncing c 0
        ::mc::wait 200
        set left [c chatmail CallLeft $id]
        c calls reject -sid $id
        ::mf::pump
        c conn fire_ready 0
        ::mc::ring -date [clock seconds] -delay 200
        ::mc::wait 200
        list $held [expr {$left > 70000 && $left <= 80000}] [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] $::mc::missed
    } -result {0 1 1 stale}

test mailcall-an-end-in-the-same-catch-up-settles-the-call-before-it-rings \
    {a start mail and the caller's end both read in one catch-up never ring: a missed call, told once; and one our other device accepted meanwhile leaves nothing here} \
    {*}$::mc::common -body {
        ::mc::hello
        ::mc::syncing c 1
        set at [expr {([clock seconds] - 20) * 1000000}]
        set id [::mc::ring -date [expr {[clock seconds] - 20}] -feed archive -at $at]
        ::mc::mail call-ended -reply $id -feed archive -at $at
        set id2 [::mc::ring -date [expr {[clock seconds] - 20}] -feed archive -at $at]
        ::mc::mail call-accepted -reply $id2 -own 1 -sdp $::mc::ANSWER -sign [c ox secret] -feed archive -at $at
        ::mc::syncing c 0
        ::mc::wait 200
        list [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] $::mc::missed [::mc::callRows c [::mc::bobJid]]
    } -result {0 stale {{missed in 0}}}

test mailcall-old-calls-in-the-archive-are-rows-and-no-news \
    {a new device reading the archive: a call of three days ago that nobody answered is a missed call in the chat, told to nobody; one our other device answered then leaves no row here; neither rings} \
    {*}$::mc::common -body {
        ::mc::hello
        ::mc::syncing c 1
        set then [expr {[clock seconds] - 3 * 86400}]
        ::mc::ring -date $then -feed archive -at [expr {$then * 1000000}]
        set id2 [::mc::ring -date $then -feed archive -at [expr {$then * 1000000}]]
        ::mc::mail call-accepted -reply $id2 -own 1 -sdp $::mc::ANSWER -sign [c ox secret] -feed archive -at [expr {$then * 1000000}]
        ::mc::syncing c 0
        ::mc::wait 200
        list [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] $::mc::missed [::mc::callRows c [::mc::bobJid]]
    } -result {0 {} {{missed in 0}}}

test mailcall-an-old-start-mail-handed-in-live-is-no-news \
    {a start mail whose signed Date is days old, handed in as if it had just come (a replay), is a missed call in the chat and told to nobody} \
    {*}$::mc::common -body {
        ::mc::hello
        ::mc::ring -date [expr {[clock seconds] - 3 * 86400}]
        list [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] $::mc::missed [::mc::callRows c [::mc::bobJid]]
    } -result {0 {} {{missed in 0}}}

test mailcall-a-call-rings-once-per-message-id-across-a-restart \
    {the id of a start mail is kept with how its call stands (the protected Message-ID, in the module's store): after the module is made anew a declined call's mail does not ring again, and a call still ringing does, for what is left} \
    {*}$::mc::common -body {
        ::mc::hello
        set id [::mc::ring]
        c calls reject -sid $id
        ::mf::pump
        set id2 [::mc::ring]
        set kept [list [dict get [c chatmail Get call/$id] state] [dict get [c chatmail Get call/$id2] state]]
        # The process went: no call is held or remembered in memory, the
        # store is what it was.
        c calls ForeignEnd $id2 failed
        foreach v [c calls record info vars] { if {[string match *::Settled $v]} { set $v {} } }
        c setting set -key chatmail_enabled -value 0
        c setting set -key chatmail_enabled -value 1
        ::mf::pump
        set ::_emitted {}
        ::mc::ring -msgid $id
        ::mc::ring -msgid $id2
        list $kept [lmap e [lsearch -all -inline -index 0 [::mc::events] <Incoming>] { expr {[dict get [lrange $e 1 end] -sid] eq $id2} }]
    } -result {{over ringing} 1}

# ---- hostile ------------------------------------------------------------------------------

test mailcall-a-start-mail-by-an-unknown-signer-never-rings \
    {a start mail from bob's address signed by a key not known for him (a first sight of it, in this very mail), or not signed at all, is words in his chat and rings nobody} \
    {*}$::mc::common -body {
        ::mc::hello
        set k [::mc::strangerKey]
        ::mc::ring -sign [dict get $k secret] -key [dict get $k public]
        ::mc::ring -sign ""
        list [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] [::mc::callRows c [::mc::bobJid]] \
            [expr {[llength [::mf::rowsOf c [::mc::bobJid]]] > 2}]
    } -result {0 {} 1}

test mailcall-a-forged-accept-answers-nothing \
    {while our call to bob rings: an accept signed by a key that is not bob's, one from another contact naming our call, one naming no call of ours, are all ignored and the pc is given nothing; bob's own is taken; a second one after it is ignored} \
    {*}$::mc::common -body {
        ::mc::hello
        set sid [c calls start -to [::mc::bobJid]]
        ::mf::pump
        ::mc::gathered [::mc::pc] $::mc::OFFER offer
        set id [dict get [lindex [::mc::sent c] 0] msgid]
        set k [::mc::strangerKey]
        set evil [string map {11:22:33 66:66:66} $::mc::ANSWER]
        ::mc::mail call-accepted -reply $id -sdp $evil -sign [dict get $k secret] -key [dict get $k public]
        ::mc::mail call-accepted -reply $id -sdp $evil -sign [dict get $k secret] -key [dict get $k public] -from carol@example.org
        ::mc::mail call-accepted -reply nosuch@localhost -sdp $evil
        set before [llength [mockmedia::calls SetRemoteDescription]]
        ::mc::mail call-accepted -reply $id -sdp $::mc::ANSWER
        set took [dict get [lrange [lindex [mockmedia::calls SetRemoteDescription] end] 1 end] -sdp]
        ::mc::mail call-accepted -reply $id -sdp $evil
        list $before [expr {$took eq $::mc::ANSWER}] [llength [mockmedia::calls SetRemoteDescription]] \
            [dict exists [::mc::state c] $sid]
    } -result {0 1 1 1}

test mailcall-an-end-for-somebody-elses-call-ends-nothing \
    {while bob's call rings: an end naming it that an unknown key signed, one from another contact, one naming another call, leave it ringing; bob's own ends it} \
    {*}$::mc::common -body {
        ::mc::hello
        set id [::mc::ring]
        set k [::mc::strangerKey]
        ::mc::mail call-ended -reply $id -sign [dict get $k secret] -key [dict get $k public]
        ::mc::mail call-ended -reply $id -sign [dict get $k secret] -key [dict get $k public] -from carol@example.org
        ::mc::mail call-ended -reply other@localhost
        set still [dict exists [::mc::state c] $id]
        ::mc::mail call-ended -reply $id
        list $still [dict exists [::mc::state c] $id] [llength [::mf::rowsOf c [::mf::contact c carol@example.org]]]
    } -result {1 0 0}

test mailcall-a-flood-of-start-mails-rings-once-and-keeps-a-bounded-record \
    {three hundred start mails from a known contact: one rings, each other is one missed call answered with one end mail, and the ids kept stay at CALLS_MAX} \
    {*}$::mc::common -body {
        ::mc::hello
        set ::tacky::xmpp::client::chatmailcall::CALLS_MAX 20
        try {
            for {set i 0} {$i < 60} {incr i} { ::mc::ring }
        } finally { set ::tacky::xmpp::client::chatmailcall::CALLS_MAX 256 }
        list [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] [llength $::mc::missed] \
            [llength [::mc::sent c]] [expr {[llength [c chatmail Keys call/*]] <= 20}] [dict size [::mc::state c]]
    } -result {1 59 59 1 1}

test mailcall-a-start-mail-without-a-description-is-no-call \
    {a start mail whose Chat-Webrtc-Room is not a description, or has no DTLS fingerprint, rings nobody and is not answered} \
    {*}$::mc::common -body {
        ::mc::hello
        ::mc::mail call -sdp "not an sdp" -video 0
        ::mc::mail call -sdp [regsub -all -line {^a=fingerprint:[^\r\n]*\r?\n} [::mc::appOffer] ""] -video 0
        list [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] [llength [::mc::sent c]]
    } -result {0 0}

test mailcall-a-header-of-many-words-is-read-in-one-pass \
    {a header of 6500 encoded words is read at once; one with something between, before or after its words is none} \
    -body {
        set w =?utf-8?B?QQ==?=
        set at [clock milliseconds]
        set n [string length [::mc::unword [string repeat "$w\n " 6500]]]
        ::mc::unword [string repeat =?utf-8?b??= 10000]
        set took [expr {[clock milliseconds] - $at}]
        list $n [expr {$took < 1500 ? "" : "$took ms"}] \
            [lmap v [list $w=?UTF-8?b?Qg==?= ${w}x$w x$w ${w}x "" plain] { ::mc::unword $v }]
    } -result {6500 {} {AB {} {} {} {} {}}}

test mailcall-a-call-in-the-clear-from-a-mail-contact-rings-nobody \
    {a JMI propose on the stream from a gateway's contact (with the device's own key such a call can only be the gateway's) is ignored: no ring, nothing answered} \
    {*}$::mc::common -body {
        ::mc::hello
        c conn clear
        c conn feed [j message -type chat -from [::mc::bobJid]/gw -to ann@example.net {
            j propose -ns urn:xmpp:jingle-message:0 -id clear1 { j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio }
        }]
        list [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] \
            [llength [lmap w [c conn get_written] { if {[dict get $w tag] ne "message"} continue; set w }]]
    } -result {0 0}

# ---- strangers, two devices -------------------------------------------------------------------

test mailcall-somebody-we-never-wrote-to-does-not-ring \
    {a contact who wrote to us and was never answered is nobody whose key speaks for them yet: their start mail, signed by the key their own mail brought, rings nobody and is words in the chat, whatever calls_from_strangers says} \
    {*}$::mc::common -body {
        ::mf::up
        ::mf::keys
        ::mf::firstWord e c "hello ann"
        set ::_emitted {}
        ::mc::ring
        list [llength [lsearch -all -index 0 [::mc::events] <Incoming>]] [llength [::mc::sent c]] [dict size [::mc::state c]]
    } -result {0 0 0}

test mailcall-our-other-device-accepting-stops-the-ring-here \
    {the accept mail our other device sent (our own mail, signed by the account's key) ends the ring here as other_device; its decline ends it as declined} \
    {*}$::mc::common -body {
        ::mc::hello
        set id [::mc::ring]
        ::mc::mail call-accepted -reply $id -own 1 -sdp $::mc::ANSWER -sign [c ox secret]
        set a [lrange [::mc::last <Ended>] 1 end]
        set id2 [::mc::ring]
        ::mc::mail call-ended -reply $id2 -own 1 -sign [c ox secret]
        set b [lrange [::mc::last <Ended>] 1 end]
        list [dict get $a -outcome] [dict get $b -outcome] [dict size [::mc::state c]] [llength [::mc::sent c]]
    } -result {other_device declined 0 0}

test mailcall-an-own-mail-not-signed-by-our-key-moves-nothing \
    {an accept that claims to be our own but is signed by another key does not stop the ring} \
    {*}$::mc::common -body {
        ::mc::hello
        set id [::mc::ring]
        set k [::mc::strangerKey]
        ::mc::mail call-accepted -reply $id -own 1 -sdp $::mc::ANSWER -sign [dict get $k secret]
        dict exists [::mc::state c] $id
    } -result 1

# ---- candidates, relay only ---------------------------------------------------------------------

test mailcall-a-backend-that-never-says-done-sends-after-its-relay \
    {where the backend does not say that gathering is over (the page's pc), the offer goes a moment after a relay candidate came with none following, with what was gathered and no end mark; with no candidate at all the call fails and nothing is sent} \
    {*}$::mc::common -body {
        ::mc::hello
        set sid [c calls start -to [::mc::bobJid]]
        ::mf::pump
        set pc [::mc::pc]
        mockmedia::drive localDescription $pc $::mc::OFFER offer
        mockmedia::drive iceCandidate $pc $::mc::HOST 0
        mockmedia::drive iceCandidate $pc $::mc::RELAY 0
        ::mf::pump
        set before [llength [::mc::sent c]]
        ::mc::wait 120
        set s [dict get [lindex [::mc::sent c] 0] sdp]
        c calls hangup -sid $sid
        ::mf::pump
        set n [llength [::mc::sent c]]
        set sid [c calls start -to [::mc::bobJid]]
        ::mf::pump
        mockmedia::drive localDescription [::mc::pc] $::mc::OFFER offer
        ::mc::wait 300
        list $before [llength [regexp -all -inline {a=candidate:} $s]] [regexp {end-of-candidates} $s] \
            [expr {[llength [::mc::sent c]] - $n}] [dict get [lrange [::mc::last <Ended>] 1 end] -outcome] [dict size [::mc::state c]]
    } -result {0 2 0 0 failed 0}

test mailcall-relay-only-sends-relays-alone \
    {under ice_relay_only the description that leaves in the mail names no address of this device: the relay candidate alone} \
    {*}$::mc::common -body {
        ::mc::hello
        tacky setting set -key ice_relay_only -value 1
        set ::mc::turn 1
        try {
            set sid [c calls start -to [::mc::bobJid]]
            ::mf::pump
            ::mc::gathered [::mc::pc] "${::mc::OFFER}a=candidate:7 1 udp 2122260223 192.0.2.44 50000 typ host\r\n" offer
            set s [dict get [lindex [::mc::sent c] 0] sdp]
        } finally { tacky setting set -key ice_relay_only -value ""; set ::mc::turn 0 }
        list [llength [regexp -all -inline {a=candidate:} $s]] [regexp {typ host|typ srflx|192\.0\.2\.} $s] [regexp {typ relay} $s]
    } -result {1 0 1}

test mailcall-the-pages-pc-is-asked-to-speak-the-candidate-channel \
    {where the page holds the pc (the remote backend) a call with a Delta Chat contact opens it with candidate_channel 1, both ways, and core's offer reaches it whole, its data channel line in; an ordinary call's pc has no such flag} \
    {*}$::mc::common -body {
        ::mc::hello
        ::tacky::media close
        ::tacky::media open remote
        try {
            set sid [c calls start -to [::mc::bobJid]]
            ::mf::pump
            set out [dict getdef [lrange [::mc::last <MediaOpen>] 1 end] -candidate_channel 0]
            c calls hangup -sid $sid
            ::mf::pump
            set id [::mc::ring]
            c calls accept -sid $id
            ::mf::pump
            lappend out [dict getdef [lrange [::mc::last <MediaOpen>] 1 end] -candidate_channel 0] \
                [regexp {m=application} [dict get [lrange [::mc::last <MediaRemote>] 1 end] -sdp]]
            c calls reject -sid $id
            ::mf::pump
            c setting set -key chatmail_enabled -value 0
            set sid [c calls start -to juliet@example.net]
            c conn feed [j message -type chat -from juliet@example.net/x -to ann@example.net/phone {
                j proceed -ns urn:xmpp:jingle-message:0 -id $sid
            }]
            ::mf::pump
            lappend out [dict exists [lrange [::mc::last <MediaOpen>] 1 end] -candidate_channel]
        } finally {
            ::tacky::media close
            ::tacky::media open mock
        }
        set out
    } -result {1 1 1 0}

test mailcall-no-key-no-call \
    {a call to a contact whose key is not known is refused before anything is made: a call is an encrypted mail} \
    {*}$::mc::common -body {
        ::mf::up
        ::mf::keys
        list [catch {c calls start -to [::mf::contact c carol@example.org]} err] $err [dict size [::mc::state c]]
    } -result {1 {start: no key is known for carol@example.org yet: a call is an encrypted mail} 0}

test mailcall-turned-off-the-driver-goes \
    {with Delta Chat turned off for the account its call driver is gone: the contact's JID is called as any JID} \
    {*}$::mc::common -body {
        ::mc::hello
        c setting set -key chatmail_enabled -value 0
        c calls PeerDriver [::mc::bobJid]
    } -result {}

# ---- chatmail core 2.73.0's own call mails (captured from a rig: decrypted MIME, rig accounts, dummy SDPs) ----

test mailcall-cores-own-three-mails-read-as-the-driver-reads-them \
    {a start, an accept and an end as core 2.73.0 wrote them: Chat-Content says which, the description is one B word that reads back, the video word too, the call's id is the start mail's Message-ID and the two others name their call in In-Reply-To} \
    -body {
        set out {}
        foreach name {start accepted ended} {
            set f [open [file join [file dirname $::mc::dir] chatmail core-2.73-call-$name.txt] rb]
            set r [::tacky::xmpp::chatmail read [read $f]]
            close $f
            set h [dict get $r headers]
            lappend out [list [dict getdef $h chat-content ""] \
                [::mc::unword [dict getdef $h chat-webrtc-room [dict getdef $h chat-webrtc-accepted ""]]] \
                [::mc::unword [dict getdef $h chat-webrtc-has-video-initially ""]] \
                [dict get $r msgid] [dict get $r in_reply_to] [dict get $r protected]]
        }
        set out
    } -result {{call {v=0 core offer} 0 1777118a-cbe5-4c4f-b12b-bec70d0de93a@localhost Mr.oWr-6sktlYQpzEmCY1YG-PKe@home.test 1} {call-accepted {v=0 core answer} {} 619dc041-a6af-44a4-b6bc-201ac542fe69@localhost Mr.oWr-6sktlYQpzEmCY1YG-PKe@home.test 1} {call-ended {} {} dde50d1b-6f83-487d-aa08-c2dab7a48a25@localhost 1777118a-cbe5-4c4f-b12b-bec70d0de93a@localhost 1}}

cleanupTests
