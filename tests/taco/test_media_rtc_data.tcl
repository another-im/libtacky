# The rtc media backend's data channel callbacks and its handling of an
# offer with several m-lines, driven through tacky::mockrtc so no peer
# connection exists. The shared contract is test_media_conformance.tcl's;
# a real channel over the loopback is test_jinglefile_rtc.tcl's.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tackymedia
package require tackymedia::another_rtc
package require tacky::mockrtc

mockrtc::install

proc rd_sink {ev} { lappend ::rd_events $ev }

proc rd_setup {} {
    set ::rd_was [::tacky::media backend]
    set ::rd_events {}
    mockrtc::reset
    ::tacky::media open another-rtc
}

proc rd_cleanup {} {
    ::tacky::media close
    if {$::rd_was ne ""} { ::tacky::media open $::rd_was }
}

set rd_env [list -setup rd_setup -cleanup rd_cleanup]

# A data pc with the channel this side opened; returns the channel's id.
proc rd_data_pc {h} {
    ::tacky::media createPeer $h -command rd_sink -data 1
    ::tacky::media openDataChannel $h
    return $::tacky::media::another_rtc::Dc($h)
}

proc rd_types {} { lmap ev $::rd_events { dict get $ev type } }

# -- data channel callbacks ---------------------------------------------------

test media-rtc-dc-error-is-fatal {a channel error reaches the pc as a fatal dataChannel error} \
    {*}$rd_env -body {
        set dc [rd_data_pc d1]
        mockrtc::fireDc $dc error "sctp association lost"
        set ev [lindex $::rd_events end]
        list [dict get $ev pc] [dict get $ev type] [dict get $ev op] \
            [dict get $ev reason] [dict get $ev fatal]
    } -result {d1 error dataChannel {sctp association lost} 1}

test media-rtc-dc-low-releases-the-sender \
    {libdatachannel's buffered-amount-low becomes one dataLow on the pc} \
    {*}$rd_env -body {
        set dc [rd_data_pc d1]
        mockrtc::fireDc $dc buffered-amount-low
        rd_types
    } -result dataLow

test media-rtc-dc-closed-reaches-the-pc \
    {libdatachannel closing the channel is a dataChannel state closed on the pc, and nothing once it is torn down} \
    {*}$rd_env -body {
        set dc [rd_data_pc d1]
        set closedCb [set ::mockrtc::Cb($dc,closed)]
        mockrtc::fireDc $dc closed
        set ev [lindex $::rd_events end]
        set first [list [dict get $ev pc] [dict get $ev type] [dict get $ev state]]
        ::tacky::media closePeer d1
        set ::rd_events {}
        {*}$closedCb $dc
        list $first $::rd_events
    } -result {{d1 dataChannel closed} {}}

# libdatachannel's low-water callback fires only when the buffered amount
# crosses the threshold downwards, so a send that never queued is followed
# by one dataLow of the backend's own, at idle, coalesced over the sends
# made in one go and checked again when it runs.
test media-rtc-send-on-a-low-buffer-is-one-datalow-at-idle \
    {sends that leave the buffer at or under DATA_LOW give one dataLow, after them, at idle} \
    {*}$rd_env -body {
        set dc [rd_data_pc d1]
        mockrtc::buffered $::tacky::media::DATA_LOW
        ::tacky::media sendData d1 abc
        ::tacky::media sendData d1 def
        set before [rd_types]
        update idletasks
        list $before [rd_types] [mockrtc::sent $dc] \
            [info exists ::tacky::media::another_rtc::LowPending(d1)]
    } -result {{} dataLow {abc def} 0}

test media-rtc-send-low-then-filled-waits-for-libdatachannel \
    {a buffer that filled between the send and idle gives no dataLow of ours; the real callback still does} \
    {*}$rd_env -body {
        set dc [rd_data_pc d1]
        mockrtc::buffered 0
        ::tacky::media sendData d1 abc
        mockrtc::buffered [expr {$::tacky::media::DATA_LOW + 1}]
        update idletasks
        set quiet [rd_types]
        mockrtc::fireDc $dc buffered-amount-low
        list $quiet [rd_types]
    } -result {{} dataLow}

test media-rtc-send-on-a-full-buffer-schedules-nothing \
    {a send that filled the buffer leaves the dataLow to libdatachannel's callback} \
    {*}$rd_env -body {
        rd_data_pc d1
        ::tacky::media sendData d1 abc
        set pending [info exists ::tacky::media::another_rtc::LowPending(d1)]
        update idletasks
        list $pending [rd_types]
    } -result {0 {}}

test media-rtc-datalow-of-ours-for-a-channel-gone-is-dropped \
    {closing the pc before idle cancels the pending dataLow, and one that runs after the channel went is quiet} \
    {*}$rd_env -body {
        rd_data_pc d1
        mockrtc::buffered 0
        ::tacky::media sendData d1 abc
        set pending [info exists ::tacky::media::another_rtc::LowPending(d1)]
        ::tacky::media closePeer d1
        update idletasks
        set afterClose [rd_types]
        ::tacky::media::another_rtc::MaybeLow d1
        list $pending $afterClose [rd_types]
    } -result {1 {} {}}

test media-rtc-dc-callbacks-after-close-are-dropped \
    {an error or low mark queued for a channel already torn down reaches nobody} \
    {*}$rd_env -body {
        set dc [rd_data_pc d1]
        set errCb [set ::mockrtc::Cb($dc,error)]
        set lowCb [set ::mockrtc::Cb($dc,buffered-amount-low)]
        ::tacky::media closePeer d1
        {*}$errCb $dc late
        {*}$lowCb $dc
        set ::rd_events
    } -result {}

test media-rtc-close-data-closes-the-channel \
    {closeData closes the channel and leaves the pc standing} \
    {*}$rd_env -body {
        set dc [rd_data_pc d1]
        ::tacky::media closeData d1
        list [mockrtc::calls ::tacky::media::datachannel::rtc::common::close] \
            [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::close]] \
            [expr {[::tacky::media::another_rtc::pc-id d1] >= 0}]
    } -result [list [list 501] 0 1]

test media-rtc-close-data-without-a-channel-is-quiet \
    {closeData on a pc that has no channel touches nothing} \
    {*}$rd_env -body {
        ::tacky::media createPeer d1 -command rd_sink -data 1
        ::tacky::media closeData d1
        list [mockrtc::calls ::tacky::media::datachannel::rtc::common::close] $::rd_events
    } -result {{} {}}

# -- an offer with several m-lines ------------------------------------------------

# A peer's audio+video offer with its own numeric mids and a direction on
# each line: what libwebrtc sends for a camera-off, speaker-only call.
proc rd_offer {audioDir videoDir {audioMid 0} {videoMid 1}} {
    return [join [list "v=0" "o=- 1 1 IN IP4 0.0.0.0" "s=-" "t=0 0" \
        "a=group:BUNDLE $audioMid $videoMid" \
        "m=audio 9 UDP/TLS/RTP/SAVPF 111 0" "c=IN IP4 0.0.0.0" \
        "a=mid:$audioMid" "a=$audioDir" \
        "a=rtpmap:111 opus/48000/2" "a=fmtp:111 minptime=10" "a=rtpmap:0 PCMU/8000" \
        "m=video 9 UDP/TLS/RTP/SAVPF 96 97" "c=IN IP4 0.0.0.0" \
        "a=mid:$videoMid" "a=$videoDir" \
        "a=rtpmap:96 VP8/90000" "a=rtcp-fb:96 nack" "a=rtpmap:97 H264/90000" \
        ""] "\r\n"]
}

# The m-lines add-track was given: {kind mid direction}.
proc rd_added {} {
    set out {}
    foreach call [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-track] {
        set desc [lindex $call 1]
        regexp {^(\w+) } $desc -> kind
        regexp {a=mid:(\S+)} $desc -> mid
        regexp {a=(sendrecv|sendonly|recvonly|inactive)} $desc -> dir
        lappend out [list $kind $mid $dir]
    }
    return $out
}

test media-rtc-offer-directions-are-mirrored \
    {each line of ours answers the peer's direction from our side} \
    {*}$rd_env -body {
        ::tacky::media createPeer c1 -command rd_sink
        ::tacky::media setRemoteDescription c1 -sdp [rd_offer sendonly recvonly] -type offer
        rd_added
    } -result {{audio 0 recvonly} {video 1 sendonly}}

test media-rtc-offer-both-ways-stays-both-ways \
    {sendrecv and inactive are their own reciprocal} \
    {*}$rd_env -body {
        ::tacky::media createPeer c1 -command rd_sink
        ::tacky::media setRemoteDescription c1 -sdp [rd_offer sendrecv inactive] -type offer
        rd_added
    } -result {{audio 0 sendrecv} {video 1 inactive}}

test media-rtc-offer-keeps-only-our-codec \
    {a line of ours carries the one codec this backend decodes, under the peer's payload type} \
    {*}$rd_env -body {
        ::tacky::media createPeer c1 -command rd_sink
        ::tacky::media setRemoteDescription c1 -sdp [rd_offer sendrecv sendrecv] -type offer
        set video [lindex [mockrtc::calls ::tacky::media::datachannel::rtc::pc::add-track] 1 1]
        list [string match "video 9 UDP/TLS/RTP/SAVPF 96\r\n*" $video] \
            [string match "*a=rtcp-fb:96 nack*" $video] [string match "*H264*" $video]
    } -result {1 1 0}

test media-rtc-offer-reports-the-stood-in-tracks \
    {the tracks added for the peer's lines are reported as its tracks, by kind and mid} \
    {*}$rd_env -body {
        ::tacky::media createPeer c1 -command rd_sink
        ::tacky::media setRemoteDescription c1 -sdp [rd_offer sendrecv sendrecv] -type offer
        lmap ev $::rd_events {
            if {[dict get $ev type] ne "track"} continue
            list [dict get $ev kind] [dict get $ev mid]
        }
    } -result {{audio 0} {video 1}}

test media-rtc-offer-leaves-a-line-we-already-hold \
    {a mid a track of ours already answers gets no second track} \
    {*}$rd_env -body {
        ::tacky::media createPeer c1 -command rd_sink
        ::tacky::media addTrack c1 mine -kind audio
        ::tacky::media setRemoteDescription c1 \
            -sdp [rd_offer sendrecv sendrecv audio 1] -type offer
        lrange [rd_added] 1 end
    } -result {{video 1 sendrecv}}

test media-rtc-single-line-offer-is-libdatachannels \
    {an audio-only offer is left to libdatachannel: no track of ours is pre-added} \
    {*}$rd_env -body {
        ::tacky::media createPeer c1 -command rd_sink
        set sdp [join [list "v=0" "o=- 1 1 IN IP4 0.0.0.0" "s=-" "t=0 0" \
            "m=audio 9 UDP/TLS/RTP/SAVPF 111" "a=mid:0" "a=sendonly" \
            "a=rtpmap:111 opus/48000/2" ""] "\r\n"]
        ::tacky::media setRemoteDescription c1 -sdp $sdp -type offer
        list [rd_added] [llength [mockrtc::calls ::tacky::media::datachannel::rtc::pc::set-remote-description]]
    } -result {{} 1}

test media-rtc-close-peer-deletes-its-tracks \
    {closing a pc deletes each of its tracks once, the stood-in ones and one added, after the pc itself} \
    {*}$rd_env -body {
        ::tacky::media createPeer c1 -command rd_sink
        ::tacky::media setRemoteDescription c1 -sdp [rd_offer sendrecv sendrecv] -type offer
        ::tacky::media addTrack c1 mine -kind audio
        set added [lsort -unique [dict values \
            [array get ::tacky::media::another_rtc::TrackId c1,*]]]
        ::tacky::media closePeer c1
        set deleted [lmap c [mockrtc::calls ::tacky::media::datachannel::rtc::track::delete] {
            lindex $c 0
        }]
        set log [lmap c [mockrtc::log] { lindex $c 0 }]
        list [llength $added] [expr {[lsort $deleted] eq $added}] \
            [expr {[lsearch $log *::pc::delete] < [lsearch $log *::track::delete]}]
    } -result {3 1 1}


mockrtc::uninstall
