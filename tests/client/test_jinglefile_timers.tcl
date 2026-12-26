# tacky_jinglefile's clocks and its refusals: an offer nobody answers, a
# transport that never comes up, a receiver that never confirms, the row
# memory running out, and the session-initiates it answers with an iq
# error. The same two clients as test_jinglefile.tcl -- juliet (c) and
# romeo (d) on mock conns, this file carrying stanzas between them -- with
# the module's timers shortened so each one fires within the test.
package require tcltest
namespace import ::tcltest::*

# Writes a value the schema's bounds would refuse (`setting set` checks
# them since the settings table): the readers' own leniency for a value a
# store holds from before, or one written by hand, is what is tested.
proc ::unchecked {script} {
    set saved $::tacky::core::wire::settings
    set ::tacky::core::wire::settings {}
    try { uplevel 1 $script } finally { set ::tacky::core::wire::settings $saved }
}
package require tacky::testhelpers
package require tacky::mockrtc

namespace eval ::fjt {
    variable JBARE juliet@capulet.lit
    variable JFULL juliet@capulet.lit/balcony
    variable RBARE romeo@montague.lit
    variable RFULL romeo@montague.lit/garden
    variable NS_FT  urn:xmpp:jingle:apps:file-transfer:5
    variable NS_DC  urn:xmpp:jingle:transports:webrtc-datachannel:1
    variable NS_IBB urn:xmpp:jingle:transports:ibb:1
    variable NS_JINGLE urn:xmpp:jingle:1
    variable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    variable Wire   ;# who -> stanzas it wrote for the other, in order
    variable Drop {} ;# a command prefix; a stanza it returns 1 for is not carried
    variable Dirs
    variable TIMERS {CONNECT_TIMEOUT_MS STALL_TIMEOUT_MS STALL_SLACK_MS OFFER_TTL_MS OFFER_WAIT_MS DONE_GRACE_MS ROW_MEMORY_MS TERMINATE_WAIT_MS}
    variable Saved
}

set ::fjt::root [file join [temporaryDirectory] fjt]
foreach who {c d} {
    set ::fjt::Dirs($who) [list [file join $::fjt::root $who data] [file join $::fjt::root $who cache]]
}

set ::fjt::common [tacky_env -mock conn -capture-emit 1 \
    -backend-client [list -host capulet.lit -port 5222 -username juliet -password pass \
        -resource balcony -owner ::tacky \
        -data-dir [lindex $::fjt::Dirs(c) 0] -cache-dir [lindex $::fjt::Dirs(c) 1]] \
    -extra-setup {
        set ::tacky_tap_offers 1
        file delete -force -- $::fjt::root
        foreach who {c d} { foreach dir $::fjt::Dirs($who) { file mkdir $dir } }
        tacky_client d -host montague.lit -port 5222 -username romeo -password pass \
            -resource garden -owner ::tacky \
            -data-dir [lindex $::fjt::Dirs(d) 0] -cache-dir [lindex $::fjt::Dirs(d) 1]
        foreach {cl full} [list c $::fjt::JFULL d $::fjt::RFULL] {
            $cl conn configure -bound-jid $full
            $cl conn fire_ready 0
            $cl conn clear
        }
        array unset ::fjt::Wire
        array set ::fjt::Wire {c {} d {}}
        set ::fjt::Drop {}
        mockrtc::reset
        catch {tacky setting set -key file_transfer_p2p -value 1}
        c omemo set_enabled -jid $::fjt::RBARE -value 0
        d omemo set_enabled -jid $::fjt::JBARE -value 0
        foreach t $::fjt::TIMERS {
            set ::fjt::Saved($t) [set ::tacky_jinglefile::$t]
        }
    } -extra-cleanup {
        foreach t $::fjt::TIMERS {
            set ::tacky_jinglefile::$t $::fjt::Saved($t)
        }
        catch {d destroy}
        file delete -force -- $::fjt::root
    }]

mockrtc::install

# ---- the two servers ------------------------------------------------------

proc ::fjt::pump {{rounds 40}} {
    variable Wire
    variable Drop
    set moved 1
    for {set i 0} {$i < $rounds && $moved} {incr i} {
        update
        set moved 0
        foreach {src dst dstBare} [list c d $::fjt::RBARE d c $::fjt::JBARE] {
            set stanzas [$src conn get_written]
            $src conn clear
            foreach s $stanzas {
                if {[dict get $s tag] ni {iq message}} continue
                set to ""
                if {[dict exists $s attrs to]} { set to [dict get $s attrs to] }
                if {$to eq "" || [string first @ $to] < 0} {
                    if {[::fjt::answer_server $src $s]} { set moved 1 }
                    continue
                }
                if {[jid bare $to] ne $dstBare} continue
                dict set s attrs from [$src cget -jid]
                lappend Wire($src) $s
                if {$Drop ne "" && [{*}$Drop $src $s]} continue
                $dst conn feed $s
                set moved 1
            }
        }
        update
        tacky_tap_offers c
        tacky_tap_offers d
    }
}

proc ::fjt::answer_server {src st} {
    if {[dict get $st tag] ne "iq"} { return 0 }
    if {![llength [dict get $st children]]} { return 0 }
    set child [lindex [dict get $st children] 0]
    if {[dict get $child tag] ne "services"} { return 0 }
    set full [$src cget -jid]
    jid explode $full e
    $src conn feed [j iq -type result -from $e(domain) -to $full \
        -id [dict get $st attrs id] {
        j services -ns urn:xmpp:extdisco:2
    }]
    return 1
}

# Pump, letting timers run, until $cond holds; 1 if it did.
proc ::fjt::until {cond {ms 3000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $cond]]} {
        if {[clock milliseconds] > $deadline} { return 0 }
        after 10 {set ::fjt::tick 1}
        vwait ::fjt::tick
        ::fjt::pump 5
    }
    return 1
}

proc ::fjt::give_caps {who peerFull features} {
    set queryNode [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Other
        foreach f $features { j feature -var $f }
    }]
    set ver [$who caps HashDiscoQuery $queryNode]
    $who conn feed [j presence -from $peerFull {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 \
            -node http://other.example -ver $ver
    }]
    foreach s [$who conn get_written] {
        if {[dict get $s tag] eq "iq"
                && [llength [xsearch $s query -ns http://jabber.org/protocol/disco#info]] > 0
                && [xsearch $s -get @to] eq $peerFull} {
            $who conn feed [j iq -type result -from $peerFull -to [$who cget -jid] \
                -id [xsearch $s -get @id] {
                j #as-is $queryNode
            }]
        }
    }
    $who conn clear
}

proc ::fjt::contacts {} {
    c roster StoreItem [j item -jid $::fjt::RBARE -subscription both]
    d roster StoreItem [j item -jid $::fjt::JBARE -subscription both]
}

proc ::fjt::write_file {name n} {
    set path [file join $::fjt::root $name]
    set f [open $path wb]
    puts -nonewline $f [string repeat "0123456789abcdef" [expr {$n / 16}]]
    close $f
    return $path
}

proc ::fjt::updates {who} {
    set acc [jid bare [$who cget -jid]]
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Update>"} continue
        set args [lrange $e 2 end]
        if {[dict get $args -acc] ne $acc} continue
        lappend out [dict remove $args -acc]
    }
    return $out
}

proc ::fjt::last_update {who} {
    set u [lindex [::fjt::updates $who] end]
    return [list [dict get $u -state] [dict get $u -error]]
}

# The method the session's clock (its `timer` slot) will call.
proc ::fjt::clock_of {who sid} {
    set t [dict get [::fjt::session $who $sid] timer]
    if {$t eq "" || [catch {tacky::clock after info $t} info]} { return "" }
    set script [lindex $info 0]
    foreach m {OnOfferUnanswered OnConnectTimeout OnStall} {
        if {[string first $m $script] >= 0} { return $m }
    }
    return $script
}

proc ::fjt::sids {who} { return [dict keys [$who jinglefile sessions]] }

proc ::fjt::session {who sid} { return [dict get [$who jinglefile sessions] $sid] }

proc ::fjt::pc {who sid} {
    return [dict get [::fjt::session $who $sid] pc]
}
# The binding addresses a data pc's one channel by the pc.
proc ::fjt::dc {who sid} { return [::fjt::pc $who $sid] }

# The channel of pc $pc opens, as libtackymedia reports it: dataChannel
# open, then the one dataLow that releases a sender that waited for it.
proc ::fjt::opened {pc} {
    mockrtc::fire $pc dataChannel state open label file
    mockrtc::fire $pc dataLow
}

proc ::fjt::sdp {type} {
    set setup [expr {$type eq "offer" ? "actpass" : "active"}]
    return [join [list "v=0" "o=- 1 1 IN IP4 0.0.0.0" "s=-" "t=0 0" \
        "a=group:BUNDLE 0" \
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel" \
        "c=IN IP4 0.0.0.0" \
        "a=ice-ufrag:abcd" "a=ice-pwd:xyzxyzxyzxyzxyzxyzxyzx" "a=ice-options:trickle" \
        "a=fingerprint:sha-256 AA:BB:CC:DD" "a=setup:$setup" "a=mid:0" \
        "a=sctp-port:5000" "a=max-message-size:262144"] "\r\n"]\r\n
}

# The jingle payloads of $action $who wrote for the other.
proc ::fjt::jingles {who action} {
    set out {}
    foreach s $::fjt::Wire($who) {
        set jg [xsearch $s jingle -ns $::fjt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq $action} { lappend out $jg }
    }
    return $out
}

# An IBB offer of a small text file from juliet, straight into romeo's conn.
proc ::fjt::ibb_offer {sid {fileScript default}} {
    if {$fileScript eq "default"} {
        set fileScript {
            j file {
                j name -body notes.txt
                j size -body 100
                j media-type -body text/plain
            }
        }
    }
    return [j iq -type set -from $::fjt::JFULL -to $::fjt::RFULL -id i-$sid {
        j jingle -ns $::fjt::NS_JINGLE -action session-initiate -sid $sid \
                -initiator $::fjt::JFULL {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::fjt::NS_FT $fileScript
                j transport -ns $::fjt::NS_IBB -block-size 4096 -sid ibb-$sid
            }
        }
    }]
}

# The stanza-error condition romeo answered the iq $id with, or "".
proc ::fjt::refusal {id} {
    foreach s [d conn get_written] {
        if {[dict get $s tag] ne "iq" || [xsearch $s -get @id] ne $id} continue
        if {[xsearch $s -get @type] ne "error"} { return "" }
        return [list [xsearch $s -get @to] \
            [xsearch $s error * -ns $::fjt::NS_STANZAS -get tag]]
    }
    return ""
}

# ---- refusals ----------------------------------------------------------------

test jinglefile-offer-without-a-file-is-bad-request \
    {a file-transfer offer whose description holds no <file/> is refused bad-request and starts nothing} \
    {*}$::fjt::common -body {
    d conn feed [::fjt::ibb_offer ft-nofile {}]
    list [::fjt::refusal i-ft-nofile] [::fjt::sids d] [::fjt::updates d]
} -result [list [list $::fjt::JFULL bad-request] {} {}]

test jinglefile-offer-with-the-file-in-another-content-is-bad-request \
    {a session-initiate whose first content has no file-transfer description, or none at all, is refused bad-request and starts nothing, whatever its second content offers} \
    {*}$::fjt::common -body {
    foreach {id first} {
        ft-none  {j description -ns urn:example:other}
        ft-empty {}
    } {
        d conn feed [j iq -type set -from $::fjt::JFULL -to $::fjt::RFULL -id i-$id {
            j jingle -ns $::fjt::NS_JINGLE -action session-initiate -sid $id \
                    -initiator $::fjt::JFULL {
                j content -creator initiator -name other $first
                j content -creator initiator -senders initiator -name file {
                    j description -ns $::fjt::NS_FT {
                        j file {
                            j name -body notes.txt
                            j size -body 100
                        }
                    }
                    j transport -ns $::fjt::NS_IBB -block-size 4096 -sid ibb-$id
                }
            }
        }]
    }
    list [::fjt::refusal i-ft-none] [::fjt::refusal i-ft-empty] [::fjt::sids d] [::fjt::updates d]
} -result [list [list $::fjt::JFULL bad-request] [list $::fjt::JFULL bad-request] {} {}]

test jinglefile-offer-with-a-bad-size-is-bad-request \
    {an offer whose size is not a number is refused bad-request} \
    {*}$::fjt::common -body {
    d conn feed [::fjt::ibb_offer ft-badsize {
        j file {
            j name -body notes.txt
            j size -body lots
        }
    }]
    list [::fjt::refusal i-ft-badsize] [::fjt::sids d]
} -result [list [list $::fjt::JFULL bad-request] {}]

test jinglefile-offer-from-a-bare-jid-is-bad-request \
    {an offer that names no resource to answer is refused bad-request} \
    {*}$::fjt::common -body {
    set iq [::fjt::ibb_offer ft-bare]
    dict set iq attrs from $::fjt::JBARE
    d conn feed $iq
    list [lindex [::fjt::refusal i-ft-bare] 1] [::fjt::sids d]
} -result {bad-request {}}

test jinglefile-second-offer-for-a-sid-is-a-conflict \
    {a session-initiate for a sid already in progress is refused conflict, the first left standing} \
    {*}$::fjt::common -body {
    d conn feed [::fjt::ibb_offer ft-twice]
    set iq [::fjt::ibb_offer ft-twice]
    dict set iq attrs id again
    d conn feed $iq
    list [::fjt::refusal again] [::fjt::sids d] \
        [dict get [::fjt::session d ft-twice] state]
} -result [list [list $::fjt::JFULL conflict] ft-twice offered]

# ---- the offer's clock ------------------------------------------------------------

test jinglefile-unanswered-offer-expires \
    {an offer the user never answers expires when its time runs out: ended timeout, so the sender uploads} \
    {*}$::fjt::common -body {
    set ::tacky_jinglefile::OFFER_TTL_MS 20
    set ::tacky_tap_offers 0
    d conn feed [::fjt::ibb_offer ft-wait]
    set waited [dict get [::fjt::session d ft-wait] state]
    set gone [::fjt::until {[llength [::fjt::sids d]] == 0}]
    set term [lindex [::fjt::jingles d session-terminate] 0]
    list $waited $gone [xsearch $term -get @sid] [xsearch $term reason * -get tag] \
        [::fjt::last_update d]
} -result {offered 1 ft-wait timeout {failed expired}}

test jinglefile-answered-offer-is-not-expired \
    {an offer declined before its time is not declined a second time when the clock runs out} \
    {*}$::fjt::common -body {
    set ::tacky_jinglefile::OFFER_TTL_MS 30
    d conn feed [::fjt::ibb_offer ft-early]
    d jinglefile decline -sid ft-early
    ::fjt::pump
    after 60 {set ::fjt::tick 1}
    vwait ::fjt::tick
    ::fjt::pump
    llength [::fjt::jingles d session-terminate]
} -result 1

test jinglefile-row-memory-runs-out \
    {the row an offer made is found by its sid after the session ends, until its memory runs out} \
    {*}$::fjt::common -body {
    set ::tacky_jinglefile::ROW_MEMORY_MS 40
    d conn feed [::fjt::ibb_offer ft-row]
    d jinglefile decline -sid ft-row
    set kept [llength [d jinglefile RowForSid ft-row]]
    set forgot [::fjt::until {[d jinglefile RowForSid ft-row] eq ""}]
    list $kept [::fjt::sids d] $forgot
} -result {3 {} 1}

# ---- the transport's clock ----------------------------------------------------------

test jinglefile-accepted-offer-with-no-transport-fails \
    {an accepted offer whose transport never opens fails with connectivity-error} \
    {*}$::fjt::common -body {
    ::fjt::contacts
    set ::tacky_jinglefile::CONNECT_TIMEOUT_MS 20
    # The offer was hand-made, so juliet holds no session to open IBB on:
    # romeo's accept is kept from her and nothing ever opens.
    set ::fjt::Drop {apply {{src s} { expr {$src eq "d"} }}}
    d conn feed [::fjt::ibb_offer ft-silent]
    # The user's tap (since 1.2.13 nothing is accepted by itself).
    tacky_tap_offers d
    set accepted [dict get [::fjt::session d ft-silent] state]
    set gone [::fjt::until {[llength [::fjt::sids d]] == 0}]
    set term [lindex [::fjt::jingles d session-terminate] 0]
    lassign [::fjt::last_update d] state why
    list $accepted $gone [xsearch $term reason * -get tag] $state \
        [string match "no transport within * s" $why]
} -result {connecting 1 connectivity-error failed 1}

# ---- the receipt's clock ------------------------------------------------------------

test jinglefile-sender-unconfirmed-without-a-receipt \
    {a sender whose receiver never confirms fails unconfirmed once the grace period ends, and nothing is uploaded} \
    {*}$::fjt::common -body {
    ::fjt::contacts
    ::fjt::give_caps c $::fjt::RFULL [list $::fjt::NS_FT $::fjt::NS_DC $::fjt::NS_IBB]
    set ::tacky_jinglefile::DONE_GRACE_MS 500
    set path [::fjt::write_file pic.png 20000]
    c message send_file -chat $::fjt::RBARE -path $path
    ::fjt::pump
    set sid [lindex [::fjt::sids c] 0]
    mockrtc::fire [::fjt::pc c $sid] localDescription sdp [::fjt::sdp offer] sdpType offer
    ::fjt::pump
    mockrtc::fire [::fjt::pc d $sid] localDescription sdp [::fjt::sdp answer] sdpType answer
    ::fjt::pump
    # From here romeo's word never reaches juliet: no receipt, no terminate.
    set ::fjt::Drop {apply {{src s} { expr {$src eq "d"} }}}
    set ddc [::fjt::pc d $sid]
    ::fjt::opened $ddc
    set cdc [::fjt::dc c $sid]
    ::fjt::opened $cdc
    update
    foreach chunk [mockrtc::sent $cdc] {
        mockrtc::fire $ddc dataMessage bytes $chunk
        update
    }
    ::fjt::pump
    set flushing [dict get [::fjt::session c $sid] state]
    set gone [::fjt::until {[llength [::fjt::sids c]] == 0}]
    set crow [lindex [c message messagestore rows $::fjt::RBARE] 0]
    list $flushing $gone [::fjt::last_update c] \
        [llength [::fjt::jingles c session-info]] \
        [dict get $crow server_status]/[dict get $crow fail_reason] \
        [llength [lsearch -all -index 1 $::_emitted <UploadNeeded>]]
} -result {flushing 1 {failed unconfirmed} 0 failed/unconfirmed 0}

# Juliet sends a file over the data channel to romeo, every byte crosses,
# and from then on romeo's word never reaches her: the test speaks for him.
# The sid.
proc ::fjt::send_until_flushing {} {
    ::fjt::contacts
    ::fjt::give_caps c $::fjt::RFULL [list $::fjt::NS_FT $::fjt::NS_DC $::fjt::NS_IBB]
    set path [::fjt::write_file pic.png 20000]
    c message send_file -chat $::fjt::RBARE -path $path
    ::fjt::pump
    set sid [lindex [::fjt::sids c] 0]
    mockrtc::fire [::fjt::pc c $sid] localDescription sdp [::fjt::sdp offer] sdpType offer
    ::fjt::pump
    mockrtc::fire [::fjt::pc d $sid] localDescription sdp [::fjt::sdp answer] sdpType answer
    ::fjt::pump
    set ::fjt::Drop {apply {{src s} { expr {$src eq "d"} }}}
    set ddc [::fjt::pc d $sid]
    ::fjt::opened $ddc
    set cdc [::fjt::dc c $sid]
    ::fjt::opened $cdc
    update
    foreach chunk [mockrtc::sent $cdc] {
        mockrtc::fire $ddc dataMessage bytes $chunk
        update
    }
    ::fjt::pump
    c conn clear
    return $sid
}

# Romeo's session-info or session-terminate for $sid, as iq $id.
proc ::fjt::from_romeo {sid id what} {
    c conn feed [j iq -type set -from $::fjt::RFULL -to $::fjt::JFULL -id $id {
        if {$what eq "received"} {
            j jingle -ns $::fjt::NS_JINGLE -action session-info -sid $sid {
                j received -ns $::fjt::NS_FT -creator initiator -name 0
            }
        } else {
            j jingle -ns $::fjt::NS_JINGLE -action session-terminate -sid $sid {
                j reason { j success }
            }
        }
    }]
    update
}

# The type juliet answered iq $id with, and the actions of the jingles she wrote.
proc ::fjt::juliet_wrote {id} {
    set type ""
    set actions {}
    foreach s [c conn get_written] {
        if {[dict get $s tag] ne "iq"} continue
        if {[xsearch $s -get @id] eq $id && [xsearch $s -get @type] in {result error}} {
            set type [xsearch $s -get @type]
        }
        set jg [xsearch $s jingle -ns $::fjt::NS_JINGLE -get node]
        if {$jg ne ""} {
            lappend actions [xsearch $jg -get @action]/[xsearch $jg reason * -get tag]
        }
    }
    return [list $type $actions]
}

test jinglefile-sender-acks-the-terminate-after-the-receipt \
    {the receiver's success terminate that follows its <received/> is acknowledged, not refused unknown-session: the host hears done at the receipt and the session ends at the terminate (XEP-0166 6.7, interop 2026-11-07)} \
    {*}$::fjt::common -body {
    set ::tacky_jinglefile::TERMINATE_WAIT_MS 60000
    set sid [::fjt::send_until_flushing]
    ::fjt::from_romeo $sid r1 received
    set afterReceipt [list [::fjt::last_update c] [dict get [::fjt::session c $sid] state] \
        [c jinglefile live_count]]
    ::fjt::from_romeo $sid t1 terminate
    set answer [::fjt::juliet_wrote t1]
    list $afterReceipt [lindex [::fjt::juliet_wrote r1] 0] $answer \
        [expr {$sid in [::fjt::sids c]}] \
        [lsearch -all -inline [lmap u [::fjt::updates c] {dict get $u -state}] failed]
} -result {{{done {}} done 0} result {result {}} 0 {}}

test jinglefile-sender-ends-a-session-the-receiver-leaves-open \
    {a receiver that confirms with <received/> and never terminates gets our success terminate once the wait is over, and the transfer stays done} \
    {*}$::fjt::common -body {
    set ::tacky_jinglefile::TERMINATE_WAIT_MS 50
    set sid [::fjt::send_until_flushing]
    ::fjt::from_romeo $sid r1 received
    set gone [::fjt::until {$sid ni [::fjt::sids c]}]
    set ours [lmap jg [::fjt::jingles c session-terminate] {xsearch $jg reason * -get tag}]
    list $gone $ours [::fjt::last_update c] \
        [llength [lsearch -all [lmap u [::fjt::updates c] {dict get $u -state}] done]]
} -result {1 success {done {}} 1}

# ---- the stall watch ------------------------------------------------------------

test jinglefile-stalled-receive-fails \
    {a transfer whose bytes stop moving once the channel is open fails, rather than waiting for ever} \
    {*}$::fjt::common -body {
    ::fjt::contacts
    ::fjt::give_caps c $::fjt::RFULL [list $::fjt::NS_FT $::fjt::NS_DC]
    # The sender's side is not to be the one that ends it.
    set ::tacky_jinglefile::STALL_TIMEOUT_MS 60000
    set ::tacky_jinglefile::STALL_SLACK_MS -59960
    set path [::fjt::write_file pic.png 20000]
    c message send_file -chat $::fjt::RBARE -path $path
    ::fjt::pump
    set sid [lindex [::fjt::sids c] 0]
    mockrtc::fire [::fjt::pc c $sid] localDescription sdp [::fjt::sdp offer] sdpType offer
    ::fjt::pump
    mockrtc::fire [::fjt::pc d $sid] localDescription sdp [::fjt::sdp answer] sdpType answer
    ::fjt::pump
    # Both channels open, one chunk crosses, and then nothing more does.
    set ddc [::fjt::pc d $sid]
    ::fjt::opened $ddc
    set cdc [::fjt::dc c $sid]
    ::fjt::opened $cdc
    update
    mockrtc::fire $ddc dataMessage bytes [lindex [mockrtc::sent $cdc] 0]
    update
    set active [dict get [::fjt::session d $sid] state]
    set gone [::fjt::until {$sid ni [::fjt::sids d]}]
    lassign [::fjt::last_update d] state why
    list $active $gone $state [string match "no byte moved for * s" $why]
} -result {active 1 failed 1}

test jinglefile-stall-clock-of-a-system-set-back \
    {the system's time set back an hour while a file arrives: the next byte starts the stall watch anew by the new time, so bytes that go on are not taken for a stall, and a stall after them ends the transfer in the watch's own time, not an hour later} \
    {*}$::fjt::common -body {
    ::fjt::contacts
    ::fjt::give_caps c $::fjt::RFULL [list $::fjt::NS_FT $::fjt::NS_DC]
    set path [::fjt::write_file back.png 60000]
    c message send_file -chat $::fjt::RBARE -path $path
    ::fjt::pump
    set sid [lindex [::fjt::sids c] 0]
    mockrtc::fire [::fjt::pc c $sid] localDescription sdp [::fjt::sdp offer] sdpType offer
    ::fjt::pump
    mockrtc::fire [::fjt::pc d $sid] localDescription sdp [::fjt::sdp answer] sdpType answer
    ::fjt::pump
    set ::tacky_jinglefile::STALL_TIMEOUT_MS 5000
    set ::tacky_jinglefile::STALL_SLACK_MS 0
    tacky::clock freeze 1700000000000000
    try {
        set ddc [::fjt::pc d $sid]
        ::fjt::opened $ddc
        set cdc [::fjt::dc c $sid]
        ::fjt::opened $cdc
        set pieces [mockrtc::sent $cdc]
        mockrtc::fire $ddc dataMessage bytes [lindex $pieces 0]
        tacky::clock advance 4000
        # An hour back. Tcl's `after` waits by the system's time.
        tacky::clock freeze [expr {1700000004000000 - 3600 * 1000000}]
        mockrtc::fire $ddc dataMessage bytes [lindex $pieces 1]
        tacky::clock advance 4900
        set out [list [expr {$sid in [::fjt::sids d]}]]
        tacky::clock advance 200
        lappend out [expr {$sid in [::fjt::sids d]}] [lindex [::fjt::last_update d] 0]
    } finally { tacky::clock thaw -drop }
} -result {1 0 failed}

test jinglefile-destroyed-module-leaves-no-timer-behind \
    {the module destroyed with an offer pending leaves neither the offer's clock nor the row memory to fire into a command that is gone} \
    {*}$::fjt::common -body {
    ::fjt::contacts
    set ::tacky_jinglefile::OFFER_TTL_MS 30
    set ::tacky_jinglefile::ROW_MEMORY_MS 30
    # Over the autofetch cap, so the offer waits for the user.
    d conn feed [::fjt::ibb_offer ft-gone {
        j file {
            j name -body big.bin
            j size -body 900000000
        }
    }]
    set offered [dict get [::fjt::session d ft-gone] state]
    set saved [interp bgerror {}]
    set ::fjt::bg {}
    interp bgerror {} [list apply {{msg opts} { lappend ::fjt::bg $msg }}]
    try {
        d.jinglefile destroy
        after 100 {set ::fjt::tick 1}; vwait ::fjt::tick
        list $offered $::fjt::bg
    } finally {
        interp bgerror {} $saved
    }
} -result {offered {}}

# ---- the sender's wait for the tap (libtacky #41, lane DF of r14) -----------------

test jinglefile-sender-waits-for-the-tap-past-the-connect-minute \
    {a sender's offer waits for the receiver's Accept past CONNECT_TIMEOUT_MS, and the file crosses once it comes} \
    {*}$::fjt::common -body {
    ::fjt::contacts
    ::fjt::give_caps c $::fjt::RFULL [list $::fjt::NS_FT $::fjt::NS_IBB]
    set ::tacky_jinglefile::CONNECT_TIMEOUT_MS 20
    set ::tacky_tap_offers 0
    set path [::fjt::write_file late.txt 1024]
    c message send_file -chat $::fjt::RBARE -path $path
    ::fjt::pump
    set sid [lindex [::fjt::sids c] 0]
    # Well past the transport's minute (20 ms here) with nobody tapping.
    after 200 {set ::fjt::tick 1}
    vwait ::fjt::tick
    ::fjt::pump
    set waiting [list [dict get [::fjt::session c $sid] state] \
        [dict get [::fjt::session d $sid] state]]
    # The tap, late.
    set ::tacky_jinglefile::CONNECT_TIMEOUT_MS 60000
    set ::tacky_tap_offers 1
    tacky_tap_offers d
    set moved [::fjt::until {![dict exists [c jinglefile sessions] $sid]
        || [dict get [::fjt::session c $sid] state] ni {offering}}]
    set done [::fjt::until {[lindex [::fjt::last_update c] 0] in {done failed}}]
    list $waiting $moved $done [lindex [::fjt::last_update c] 0] \
        [llength [lsearch -all -index 1 $::_emitted <UploadNeeded>]]
} -result {{offering offered} 1 1 done 0}

test jinglefile-sender-gives-an-unanswered-offer-up \
    {an offer with no answer at all is ended timeout once OFFER_WAIT_MS has run, and the file goes another way} \
    {*}$::fjt::common -body {
    ::fjt::contacts
    ::fjt::give_caps c $::fjt::RFULL [list $::fjt::NS_FT $::fjt::NS_IBB]
    set ::tacky_jinglefile::OFFER_WAIT_MS 40
    # A device that never answers: nothing reaches romeo.
    set ::fjt::Drop {apply {{src s} { expr {$src eq "c"} }}}
    set path [::fjt::write_file gone.txt 1024]
    c message send_file -chat $::fjt::RBARE -path $path
    ::fjt::pump
    set sid [lindex [::fjt::sids c] 0]
    set offering [dict get [::fjt::session c $sid] state]
    set gone [::fjt::until {[llength [::fjt::sids c]] == 0}]
    set term [lindex [::fjt::jingles c session-terminate] 0]
    list $offering $gone [expr {[xsearch $term -get @sid] eq $sid}] [xsearch $term reason * -get tag]
} -result {offering 1 1 timeout}

test jinglefile-unanswered-offer-expires-on-both-sides-and-uploads \
    {an offer not accepted within the offer timeout: the sender ends it timeout and sends the file through the server, the receiver's row says the offer expired} \
    {*}$::fjt::common -body {
    ::fjt::contacts
    ::fjt::give_caps c $::fjt::RFULL [list $::fjt::NS_FT $::fjt::NS_IBB]
    set ::tacky_jinglefile::OFFER_WAIT_MS 60
    set ::tacky_tap_offers 0
    set path [::fjt::write_file late2.txt 1024]
    set ts [c message send_file -chat $::fjt::RBARE -path $path]
    ::fjt::pump
    set sid [lindex [::fjt::sids c] 0]
    set offered [dict get [::fjt::session d $sid] state]
    set gone [::fjt::until {[llength [::fjt::sids c]] == 0 && [llength [::fjt::sids d]] == 0}]
    set term [lindex [::fjt::jingles c session-terminate] 0]
    set drow [lindex [d message messagestore rows $::fjt::JBARE] 0]
    set crow [lindex [c message messagestore rows $::fjt::RBARE] 0]
    list $offered $gone [xsearch $term reason * -get tag] \
        [dict get $drow fail_reason] [dict get [lindex [dict get $drow attachments] 0] p2p_state] \
        [::fjt::last_update d] [dict get $crow server_status]
} -result {offered 1 timeout expired expired {failed expired} uploading}

test jinglefile-receiver-expiry-first-still-uploads \
    {the two installations' offer_timeout apart, the receiver's offer runs out first: it ends the session timeout, not decline, and the sender sends the file through the server (r14 review M1)} \
    {*}$::fjt::common -body {
    ::fjt::contacts
    ::fjt::give_caps c $::fjt::RFULL [list $::fjt::NS_FT $::fjt::NS_IBB]
    # The sender waits long (its own setting, 300 s say), the receiver's
    # offer runs out early (its setting, 60 s + slack).
    set ::tacky_jinglefile::OFFER_WAIT_MS 5000
    set ::tacky_jinglefile::OFFER_TTL_MS 60
    set ::tacky_tap_offers 0
    set path [::fjt::write_file apart.txt 1024]
    set ts [c message send_file -chat $::fjt::RBARE -path $path]
    ::fjt::pump
    set sid [lindex [::fjt::sids c] 0]
    set offered [dict get [::fjt::session d $sid] state]
    set gone [::fjt::until {[llength [::fjt::sids c]] == 0 && [llength [::fjt::sids d]] == 0} 2000]
    set term [lindex [::fjt::jingles d session-terminate] 0]
    set drow [lindex [d message messagestore rows $::fjt::JBARE] 0]
    set crow [lindex [c message messagestore rows $::fjt::RBARE] 0]
    list $offered $gone [xsearch $term reason * -get tag] \
        [dict get [lindex [dict get $drow attachments] 0] p2p_state] \
        [::fjt::last_update d] [dict get $crow server_status]
} -result {offered 1 timeout expired {failed expired} uploading}

# The user's ruling of 2026-11-18 (libtacky #41): one offer timeout for a
# call's ring and a direct file's offer, the installation setting
# offer_timeout in seconds.
test jinglefile-offer-timeout-is-the-calls-ring {offer_timeout sets how long a direct file's offer and a call's ring wait, 60 s unset or out of bounds, the receiver's offer half a minute longer} \
    {*}$::fjt::common -body {
    set out {}
    foreach v {"" 15 600 5 601 abc} {
        unchecked {tacky setting set -key offer_timeout -value $v}
        lappend out [list $v [c jinglefile OfferWaitMs] [c jinglefile OfferTtlMs] [c calls RingMs]]
    }
    tacky setting set -key offer_timeout -value ""
    set out
} -result {{{} 60000 90000 60000} {15 15000 45000 15000} {600 600000 630000 600000} {5 60000 90000 60000} {601 60000 90000 60000} {abc 60000 90000 60000}}

test jinglefile-sender-transport-minute-starts-at-the-accept \
    {the sender's clock is the offer's wait until the accept, the transport's minute from it on} \
    {*}$::fjt::common -body {
    ::fjt::contacts
    ::fjt::give_caps c $::fjt::RFULL [list $::fjt::NS_FT $::fjt::NS_DC]
    set path [::fjt::write_file pic.png 2048]
    c message send_file -chat $::fjt::RBARE -path $path
    ::fjt::pump
    set sid [lindex [::fjt::sids c] 0]
    set clock {}
    lappend clock [::fjt::clock_of c $sid]
    mockrtc::fire [::fjt::pc c $sid] localDescription sdp [::fjt::sdp offer] sdpType offer
    ::fjt::pump
    lappend clock [::fjt::clock_of c $sid]
    mockrtc::fire [::fjt::pc d $sid] localDescription sdp [::fjt::sdp answer] sdpType answer
    ::fjt::pump
    lappend clock [dict get [::fjt::session c $sid] state] [::fjt::clock_of c $sid]
} -result {OnOfferUnanswered OnOfferUnanswered connecting OnConnectTimeout}

mockrtc::uninstall
