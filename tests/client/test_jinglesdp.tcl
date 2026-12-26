# Tests for jinglesdp module (Jingle <-> SDP conversion).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval jinglesdp_test {}

# Reset the candidate id counter so test results stay deterministic.
proc jinglesdp_test::reset {} {
    set ::jinglesdp::_candidateCounter 0
}

set NS_JINGLE       urn:xmpp:jingle:1
set NS_RTP          urn:xmpp:jingle:apps:rtp:1
set NS_DTLS         urn:xmpp:jingle:apps:dtls:0
set NS_GROUPING     urn:xmpp:jingle:apps:grouping:0
set NS_ICE_UDP      urn:xmpp:jingle:transports:ice-udp:1
set NS_RTP_HDREXT   urn:xmpp:jingle:apps:rtp:rtp-hdrext:0
set NS_RTP_FEEDBACK urn:xmpp:jingle:apps:rtp:rtcp-fb:0
set NS_RTP_SSMA     urn:xmpp:jingle:apps:rtp:ssma:0

proc jinglesdp_test::lines {s} {
    set out {}
    foreach line [split $s "\n"] {
        set line [string trimright $line "\r"]
        if {$line ne ""} { lappend out $line }
    }
    return $out
}

# --- to_sdp tests ---------------------------------------------------------

test jinglesdp-to_sdp-minimal-audio "minimal audio: payload-types + ICE + fingerprint -> SDP" -body {
    jinglesdp_test::reset
    set jingle [j jingle -ns $NS_JINGLE {
        j content -ns $NS_JINGLE -creator initiator -name audio -senders both {
            j description -ns $NS_RTP -media audio {
                j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                j payload-type -id 0 -name PCMU -clockrate 8000
            }
            j transport -ns $NS_ICE_UDP -ufrag abc -pwd xyz {
                j fingerprint -ns $NS_DTLS -hash sha-256 -setup actpass -body AA:BB:CC
            }
        }
    }]
    set sdp [jinglesdp::to_sdp $jingle]
    set ls [jinglesdp_test::lines $sdp]
    list \
        [lindex $ls 0] \
        [expr {"a=msid-semantic: WMS my-media-stream" in $ls}] \
        [expr {"m=audio 9 UDP/TLS/RTP/SAVPF 111 0" in $ls}] \
        [expr {"c=IN IP4 0.0.0.0" in $ls}] \
        [expr {"a=rtpmap:111 opus/48000/2" in $ls}] \
        [expr {"a=rtpmap:0 PCMU/8000" in $ls}] \
        [expr {"a=ice-ufrag:abc" in $ls}] \
        [expr {"a=ice-pwd:xyz" in $ls}] \
        [expr {"a=fingerprint:sha-256 AA:BB:CC" in $ls}] \
        [expr {"a=setup:actpass" in $ls}] \
        [expr {"a=mid:audio" in $ls}] \
        [expr {"a=sendrecv" in $ls}]
} -result {v=0 1 1 1 1 1 1 1 1 1 1 1}

test jinglesdp-to_sdp-fmtp-and-rtcp-fb "payload parameters and rtcp-fb attach to right payload" -body {
    jinglesdp_test::reset
    set jingle [j jingle -ns $NS_JINGLE {
        j content -ns $NS_JINGLE -creator initiator -name video {
            j description -ns $NS_RTP -media video {
                j payload-type -id 96 -name VP8 -clockrate 90000 {
                    j parameter -ns $NS_RTP -name max-fr -value 60
                    j rtcp-fb -ns $NS_RTP_FEEDBACK -type nack
                    j rtcp-fb -ns $NS_RTP_FEEDBACK -type nack -subtype pli
                }
                j payload-type -id 97 -name rtx -clockrate 90000 {
                    j parameter -ns $NS_RTP -name apt -value 96
                    j parameter -ns $NS_RTP -name rtx-time -value 3000
                }
                j rtcp-fb -ns $NS_RTP_FEEDBACK -type goog-remb
            }
            j transport -ns $NS_ICE_UDP -ufrag abc -pwd xyz {
                j fingerprint -ns $NS_DTLS -hash sha-256 -setup actpass -body AA
            }
        }
    }]
    set sdp [jinglesdp::to_sdp $jingle]
    set ls [jinglesdp_test::lines $sdp]
    list \
        [expr {"a=fmtp:96 max-fr=60" in $ls}] \
        [expr {"a=fmtp:97 apt=96;rtx-time=3000" in $ls}] \
        [expr {"a=rtcp-fb:96 nack" in $ls}] \
        [expr {"a=rtcp-fb:96 nack pli" in $ls}] \
        [expr {"a=rtcp-fb:* goog-remb" in $ls}]
} -result {1 1 1 1 1}

test jinglesdp-to_sdp-candidates "ICE candidates -> a=candidate" -body {
    jinglesdp_test::reset
    set jingle [j jingle -ns $NS_JINGLE {
        j content -ns $NS_JINGLE -creator initiator -name audio {
            j description -ns $NS_RTP -media audio {
                j payload-type -id 0 -name PCMU -clockrate 8000
            }
            j transport -ns $NS_ICE_UDP -ufrag abc -pwd xyz {
                j fingerprint -ns $NS_DTLS -hash sha-256 -setup actpass -body AA
                j candidate -foundation 1 -component 1 -protocol udp \
                    -priority 2122260223 -ip 192.0.2.1 -port 54321 -type host -generation 0
                j candidate -foundation 2 -component 1 -protocol udp \
                    -priority 1686052607 -ip 198.51.100.1 -port 56789 \
                    -type srflx -rel-addr 10.0.0.1 -rel-port 54321 -generation 0
            }
        }
    }]
    set sdp [jinglesdp::to_sdp $jingle]
    set ls [jinglesdp_test::lines $sdp]
    list \
        [expr {"a=candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host generation 0" in $ls}] \
        [expr {"a=candidate:2 1 udp 1686052607 198.51.100.1 56789 typ srflx raddr 10.0.0.1 rport 54321 generation 0" in $ls}]
} -result {1 1}

test jinglesdp-to_sdp-bundle-and-extmap "BUNDLE group and extmap, the group naming only the contents present" -body {
    jinglesdp_test::reset
    set jingle [j jingle -ns $NS_JINGLE {
        j group -ns $NS_GROUPING -semantics BUNDLE {
            j content -ns $NS_GROUPING -name audio
            j content -ns $NS_GROUPING -name video
        }
        j content -ns $NS_JINGLE -creator initiator -name audio {
            j description -ns $NS_RTP -media audio {
                j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                j rtp-hdrext -ns $NS_RTP_HDREXT -id 1 -uri urn:ietf:params:rtp-hdrext:ssrc-audio-level
                j extmap-allow-mixed -ns $NS_RTP_HDREXT
                j rtcp-mux -ns $NS_RTP
            }
            j transport -ns $NS_ICE_UDP -ufrag a -pwd b {
                j fingerprint -ns $NS_DTLS -hash sha-256 -setup actpass -body AA
            }
        }
    }]
    set sdp [jinglesdp::to_sdp $jingle]
    set ls [jinglesdp_test::lines $sdp]
    list \
        [expr {"a=group:BUNDLE audio" in $ls}] \
        [expr {"a=extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level" in $ls}] \
        [expr {"a=extmap-allow-mixed" in $ls}] \
        [expr {"a=rtcp-mux" in $ls}]
} -result {1 1 1 1}

# Kaidan 0.16's session-accept (interop #9 C36): no <rtcp-mux/>, no BUNDLE
# group, a candidate for each of RTP's and RTCP's components. The SDP must
# say neither a=rtcp-mux nor a=group (a backend multiplexing on its own
# would leave the peer's RTCP port unanswered) and keep component 2.
test jinglesdp-to_sdp-no-rtcp-mux "an accept without rtcp-mux or BUNDLE maps to SDP without either, RTCP's candidates kept" -body {
    jinglesdp_test::reset
    set jingle [j jingle -ns $NS_JINGLE {
        j content -ns $NS_JINGLE -creator initiator -name 0 -senders both {
            j description -ns $NS_RTP -media audio -ssrc 2344770923 {
                j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                j payload-type -id 0 -name PCMU -clockrate 8000
            }
            j transport -ns $NS_ICE_UDP -ufrag CKhP -pwd tRElue1ZhehLzIBZB9lVux {
                j candidate -component 1 -foundation f57e -generation 0 -id a -ip 10.0.2.15 \
                    -network 0 -port 49152 -priority 2130706431 -protocol udp -type host
                j candidate -component 2 -foundation f57e -generation 0 -id b -ip 10.0.2.15 \
                    -network 0 -port 49153 -priority 2130706430 -protocol udp -type host
                j fingerprint -ns $NS_DTLS -hash sha-256 -setup active -body CF:CE
            }
        }
    }]
    set ls [jinglesdp_test::lines [jinglesdp::to_sdp $jingle -initiator 0]]
    list \
        [expr {"a=rtcp-mux" in $ls}] \
        [llength [lsearch -all $ls a=group:*]] \
        [expr {"a=candidate:f57e 1 udp 2130706431 10.0.2.15 49152 typ host generation 0" in $ls}] \
        [expr {"a=candidate:f57e 2 udp 2130706430 10.0.2.15 49153 typ host generation 0" in $ls}]
} -result {0 0 1 1}

test jinglesdp-to_sdp-sources "ssrc and ssrc-group" -body {
    jinglesdp_test::reset
    set jingle [j jingle -ns $NS_JINGLE {
        j content -ns $NS_JINGLE -creator initiator -name video {
            j description -ns $NS_RTP -media video {
                j payload-type -id 96 -name VP8 -clockrate 90000
                j ssrc-group -ns $NS_RTP_SSMA -semantics FID {
                    j source -ns $NS_RTP_SSMA -ssrc 1111
                    j source -ns $NS_RTP_SSMA -ssrc 2222
                }
                j source -ns $NS_RTP_SSMA -ssrc 1111 {
                    j parameter -name cname -value alice
                    j parameter -name msid -value "stream-id track-id"
                }
            }
            j transport -ns $NS_ICE_UDP -ufrag a -pwd b {
                j fingerprint -ns $NS_DTLS -hash sha-256 -setup actpass -body AA
            }
        }
    }]
    set sdp [jinglesdp::to_sdp $jingle]
    set ls [jinglesdp_test::lines $sdp]
    list \
        [expr {"a=ssrc-group:FID 1111 2222" in $ls}] \
        [expr {"a=ssrc:1111 cname:alice" in $ls}] \
        [expr {"a=ssrc:1111 msid:stream-id track-id" in $ls}]
} -result {1 1 1}

test jinglesdp-to_sdp-senders "senders mapping respects initiator flag" -body {
    jinglesdp_test::reset
    set buildJingle [list apply {{senders} {
        j jingle -ns urn:xmpp:jingle:1 {
            j content -ns urn:xmpp:jingle:1 -creator initiator -name audio -senders $senders {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 0 -name PCMU -clockrate 8000
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag a -pwd b {
                    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA
                }
            }
        }
    }}]
    set tests {}
    foreach {senders init expected} {
        both       1 sendrecv
        none       1 inactive
        initiator  1 sendonly
        initiator  0 recvonly
        responder  1 recvonly
        responder  0 sendonly
    } {
        set s [{*}$buildJingle $senders]
        set sdp [jinglesdp::to_sdp $s -initiator $init]
        lappend tests [expr {"a=$expected" in [jinglesdp_test::lines $sdp]}]
    }
    set tests
} -result {1 1 1 1 1 1}

# --- from_sdp tests ------------------------------------------------------

test jinglesdp-from_sdp-minimal "parses SDP into jingle with content/description/transport" -body {
    jinglesdp_test::reset
    set sdp "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111 0\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=rtpmap:0 PCMU/8000\r\na=ice-ufrag:abc\r\na=ice-pwd:xyz\r\na=fingerprint:sha-256 AA:BB:CC\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\na=rtcp-mux\r\n"
    set jingle [jinglesdp::from_sdp $sdp]
    set content [xsearch $jingle content -get node]
    set description [xsearch $content description -ns $::NS_RTP -get node]
    set transport [xsearch $content transport -ns $::NS_ICE_UDP -get node]
    set pt0 [lindex [xsearch $description payload-type -gather node] 0]
    set fp [xsearch $transport fingerprint -ns $::NS_DTLS -get node]
    list \
        [dict get $jingle ns] \
        [xsearch $content -get @name] \
        [xsearch $content -get @creator] \
        [xsearch $pt0 -get @id] \
        [xsearch $pt0 -get @name] \
        [xsearch $pt0 -get @clockrate] \
        [xsearch $pt0 -get @channels] \
        [xsearch $transport -get @ufrag] \
        [xsearch $transport -get @pwd] \
        [xsearch $fp -get @hash] \
        [xsearch $fp -get @setup] \
        [xsearch $fp -get body] \
        [expr {[llength [xsearch $description rtcp-mux -ns $::NS_RTP]] > 0}]
} -result [list $NS_JINGLE audio initiator 111 opus 48000 2 abc xyz sha-256 actpass AA:BB:CC 1]

test jinglesdp-from_sdp-bundle "BUNDLE -> group element" -body {
    jinglesdp_test::reset
    set sdp "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE audio video\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA\r\na=setup:actpass\r\na=mid:audio\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:96 VP8/90000\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA\r\na=setup:actpass\r\na=mid:video\r\n"
    set jingle [jinglesdp::from_sdp $sdp]
    set group [xsearch $jingle group -ns $::NS_GROUPING -get node]
    set groupContents [xsearch $group content -gather @name]
    set jcontents [xsearch $jingle content -gather @name]
    list \
        [xsearch $group -get @semantics] \
        [llength $groupContents] \
        [lindex $groupContents 0] \
        [lindex $groupContents 1] \
        [llength $jcontents] \
        [lindex $jcontents 0] \
        [lindex $jcontents 1]
} -result {BUNDLE 2 audio video 2 audio video}

test jinglesdp-from_sdp-sources "ssrc lines become source elements with parameters" -body {
    jinglesdp_test::reset
    set sdp "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:96 VP8/90000\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA\r\na=setup:actpass\r\na=mid:video\r\na=ssrc-group:FID 1111 2222\r\na=ssrc:1111 cname:alice\r\na=ssrc:1111 msid:tacky v\r\na=ssrc:2222 cname:alice\r\n"
    set jingle [jinglesdp::from_sdp $sdp]
    set description [xsearch $jingle content description -ns $::NS_RTP -get node]
    set sources [xsearch $description source -ns $::NS_RTP_SSMA -gather node]
    set params [xsearch [lindex $sources 0] parameter -gather node]
    list \
        [llength $sources] \
        [xsearch [lindex $sources 0] -get @ssrc] \
        [xsearch [lindex $sources 1] -get @ssrc] \
        [llength $params] \
        [xsearch [lindex $params 0] -get @name] \
        [xsearch [lindex $params 0] -get @value] \
        [xsearch [lindex $params 1] -get @name] \
        [xsearch [lindex $params 1] -get @value]
} -result {2 1111 2222 2 cname alice msid {tacky v}}

test jinglesdp-from_sdp-candidate "parses candidate line into <candidate> child" -body {
    jinglesdp_test::reset
    set sdp "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 0\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:0 PCMU/8000\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA\r\na=setup:actpass\r\na=mid:audio\r\na=candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host generation 0\r\na=candidate:2 1 udp 1686052607 198.51.100.1 56789 typ srflx raddr 10.0.0.1 rport 54321 generation 0\r\n"
    set jingle [jinglesdp::from_sdp $sdp]
    set transport [xsearch $jingle content transport -ns $::NS_ICE_UDP -get node]
    set cands [xsearch $transport candidate -gather node]
    set c0 [lindex $cands 0]
    set c1 [lindex $cands 1]
    list \
        [llength $cands] \
        [xsearch $c0 -get @foundation] \
        [xsearch $c0 -get @protocol] \
        [xsearch $c0 -get @ip] \
        [xsearch $c0 -get @type] \
        [xsearch $c1 -get @type] \
        [xsearch $c1 -get @rel-addr] \
        [xsearch $c1 -get @rel-port]
} -result {2 1 udp 192.0.2.1 host srflx 10.0.0.1 54321}

test jinglesdp-from_sdp-fmtp-and-fb "fmtp + rtcp-fb attach to right payload-type" -body {
    jinglesdp_test::reset
    set sdp "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=video 9 UDP/TLS/RTP/SAVPF 96 97\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:96 VP8/90000\r\na=rtpmap:97 rtx/90000\r\na=fmtp:96 max-fr=60\r\na=fmtp:97 apt=96;rtx-time=3000\r\na=rtcp-fb:96 nack\r\na=rtcp-fb:96 nack pli\r\na=rtcp-fb:* goog-remb\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA\r\na=setup:actpass\r\na=mid:video\r\n"
    set jingle [jinglesdp::from_sdp $sdp]
    set description [xsearch $jingle content description -ns $::NS_RTP -get node]
    set pts [xsearch $description payload-type -gather node]
    set descFbs [xsearch $description rtcp-fb -gather node]
    set pt96 [lindex $pts 0]
    set pt96Fbs [xsearch $pt96 rtcp-fb -gather node]
    set pt96Params [xsearch $pt96 parameter -gather node]
    set pt97 [lindex $pts 1]
    set pt97Params [xsearch $pt97 parameter -gather node]
    list \
        [llength $pts] \
        [llength $descFbs] \
        [xsearch [lindex $descFbs 0] -get @type] \
        [llength $pt96Fbs] \
        [xsearch [lindex $pt96Fbs 0] -get @type] \
        [xsearch [lindex $pt96Fbs 1] -get @subtype] \
        [llength $pt96Params] \
        [xsearch [lindex $pt96Params 0] -get @name] \
        [xsearch [lindex $pt96Params 0] -get @value] \
        [llength $pt97Params] \
        [xsearch [lindex $pt97Params 0] -get @name] \
        [xsearch [lindex $pt97Params 0] -get @value] \
        [xsearch [lindex $pt97Params 1] -get @name] \
        [xsearch [lindex $pt97Params 1] -get @value]
} -result {2 1 goog-remb 2 nack pli 1 max-fr 60 2 apt 96 rtx-time 3000}

test jinglesdp-from_sdp-senders "SDP direction -> content senders attr" -body {
    jinglesdp_test::reset
    set make [list apply {{direction} {
        return "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 0\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:0 PCMU/8000\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA\r\na=setup:actpass\r\na=mid:audio\r\na=$direction\r\n"
    }}]
    set results {}
    foreach {direction init expected} {
        sendrecv 1 ""
        inactive 1 none
        sendonly 1 initiator
        sendonly 0 responder
        recvonly 1 responder
        recvonly 0 initiator
    } {
        set sdp [{*}$make $direction]
        set jingle [jinglesdp::from_sdp $sdp -initiator $init]
        set content [xsearch $jingle content -get node]
        lappend results [xsearch $content -get @senders]
    }
    set results
} -result {{} none initiator responder responder initiator}

test jinglesdp-from_sdp-garbage "input with no media sections yields an empty jingle" -body {
    set jingle [jinglesdp::from_sdp "not an sdp at all\r\nrandom junk\r\n"]
    list [dict get $jingle tag] [llength [xsearch $jingle content -gather node]]
} -result {jingle 0}

# --- candidate helpers ---------------------------------------------------

test jinglesdp-BuildCandidate-incomplete "candidate value with fewer than six fields yields empty" -body {
    list \
        [jinglesdp::BuildCandidate ""] \
        [jinglesdp::BuildCandidate "1 1 udp 2122260223 192.0.2.1"]
} -result {{} {}}

test jinglesdp-CandidateToSdp-non-udp "non-udp candidate is rejected" -body {
    jinglesdp::CandidateToSdp [j candidate -foundation 1 -component 1 \
        -protocol tcp -priority 2122260223 -ip 192.0.2.1 -port 9 -type host]
} -returnCodes error -result {'tcp' is not a supported protocol}

test jinglesdp-CandidateToSdp-names-no-host-to-look-up "a candidate's address is an IP literal or an mDNS name, never another host name, which the ICE agent would resolve" -body {
    set out {}
    foreach ip {192.0.2.1 2001:db8::1 abcd-ef01.local leak.example.com 192.0.2.256 bad%zone::1} {
        lappend out [catch {jinglesdp::CandidateToSdp [j candidate -foundation 1 -component 1 \
            -protocol udp -priority 1 -ip $ip -port 9 -type host]}]
    }
    lappend out [catch {jinglesdp::CandidateToSdp [j candidate -foundation 1 -component 1 \
        -protocol udp -priority 1 -ip 192.0.2.1 -port 9 -type srflx -rel-addr turn.example.com -rel-port 9]}]
} -result {0 0 0 1 1 1 1}

test jinglesdp-CandidateToSdp-missing-field "candidate without a port is rejected" -body {
    jinglesdp::CandidateToSdp [j candidate -foundation 1 -component 1 \
        -protocol udp -priority 2122260223 -ip 192.0.2.1 -type host]
} -returnCodes error -result {candidate missing port}

# --- roundtrip -----------------------------------------------------------

test jinglesdp-roundtrip-audio "from_sdp -> to_sdp preserves key audio attributes" -body {
    jinglesdp_test::reset
    set sdp "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE audio\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111 0\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=rtpmap:0 PCMU/8000\r\na=fmtp:111 minptime=10;useinbandfec=1\r\na=rtcp-fb:111 transport-cc\r\na=ice-ufrag:abc\r\na=ice-pwd:xyz\r\na=fingerprint:sha-256 AA:BB:CC\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\na=rtcp-mux\r\na=candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host generation 0\r\n"
    set jingle [jinglesdp::from_sdp $sdp]
    set sdp2 [jinglesdp::to_sdp $jingle]
    set ls [jinglesdp_test::lines $sdp2]
    list \
        [expr {"v=0" in $ls}] \
        [expr {"m=audio 9 UDP/TLS/RTP/SAVPF 111 0" in $ls}] \
        [expr {"a=group:BUNDLE audio" in $ls}] \
        [expr {"a=rtpmap:111 opus/48000/2" in $ls}] \
        [expr {"a=rtpmap:0 PCMU/8000" in $ls}] \
        [expr {"a=fmtp:111 minptime=10;useinbandfec=1" in $ls}] \
        [expr {"a=rtcp-fb:111 transport-cc" in $ls}] \
        [expr {"a=ice-ufrag:abc" in $ls}] \
        [expr {"a=ice-pwd:xyz" in $ls}] \
        [expr {"a=fingerprint:sha-256 AA:BB:CC" in $ls}] \
        [expr {"a=setup:actpass" in $ls}] \
        [expr {"a=mid:audio" in $ls}] \
        [expr {"a=sendrecv" in $ls}] \
        [expr {"a=rtcp-mux" in $ls}] \
        [expr {"a=candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host generation 0" in $ls}]
} -result {1 1 1 1 1 1 1 1 1 1 1 1 1 1 1}

test jinglesdp-roundtrip-candidate "BuildCandidate -> CandidateToSdp preserves a trickled candidate" -body {
    jinglesdp_test::reset
    set value "1 1 udp 1686052607 198.51.100.1 56789 typ srflx raddr 10.0.0.1 rport 54321 generation 0"
    jinglesdp::CandidateToSdp [jinglesdp::BuildCandidate $value]
} -result {1 1 udp 1686052607 198.51.100.1 56789 typ srflx raddr 10.0.0.1 rport 54321 generation 0}

# -- What a peer may not put in a description --

proc jinglesdp_test_session {ptScript {transportAttrs {-ufrag abc -pwd xyzxyzxyzxyz}}} {
    j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid s1 {
        j content -creator initiator -name audio {
            j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio $ptScript
            j transport -ns urn:xmpp:jingle:transports:ice-udp:1 {*}$transportAttrs {
                j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA:BB
            }
        }
    }
}

test jinglesdp-to_sdp-channels-not-a-number "a channels count that is a word is rejected, not string-compared into the SDP" -body {
    jinglesdp::to_sdp [jinglesdp_test_session {
        j payload-type -id 111 -name opus -clockrate 48000 -channels stereo
    }]
} -returnCodes error -result {payload-type 111 channels is not a count}

test jinglesdp-to_sdp-clockrate-not-a-number "a clockrate that is a word is rejected" -body {
    jinglesdp::to_sdp [jinglesdp_test_session {
        j payload-type -id 111 -name opus -clockrate fast
    }]
} -returnCodes error -result {payload-type 111 clockrate is not a number}

test jinglesdp-to_sdp-no-payload-types "a description with no payload-type is rejected" -body {
    jinglesdp::to_sdp [jinglesdp_test_session {}]
} -returnCodes error -result {description audio has no payload-type}

test jinglesdp-to_sdp-no-usable-content "a session whose only content lacks a transport is rejected rather than an SDP with no media" -body {
    jinglesdp::to_sdp [j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid s1 {
        j content -creator initiator -name audio {
            j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                j payload-type -id 0 -name PCMU -clockrate 8000
            }
        }
    }]
} -returnCodes error -result {no content carries both an RTP description and an ice-udp transport}

test jinglesdp-to_sdp-transport-without-ufrag "a transport with no ufrag is rejected" -body {
    jinglesdp::to_sdp [jinglesdp_test_session {
        j payload-type -id 0 -name PCMU -clockrate 8000
    } {}]
} -returnCodes error -result {transport missing ufrag}

# -- What a peer may not smuggle into the SDP --
#
# An XML attribute keeps &#13;&#10; through normalisation, so a value with
# a line break in it is what a hostile server can hand in; the DTLS layer
# takes the last a=fingerprint of the m-section, which is the line it
# would add.

set jinglesdp_test_evil "0\r\na=fingerprint:sha-256 EE:EE:EE"

proc jinglesdp_test_fingerprints {sdp} {
    lsearch -all -inline -glob [jinglesdp_test::lines $sdp] a=fingerprint:*
}

test jinglesdp-to_sdp-candidate-line-break "a candidate whose generation carries a line and a second fingerprint is dropped, and the SDP holds the sealed fingerprint alone" -body {
    set sdp [jinglesdp::to_sdp [j jingle -ns urn:xmpp:jingle:1 {
        j content -creator initiator -name audio {
            j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                j payload-type -id 0 -name PCMU -clockrate 8000
            }
            j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyz {
                j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA:BB
                j candidate -foundation 1 -component 1 -protocol udp -priority 1 \
                    -ip 192.0.2.1 -port 9 -type host -generation $::jinglesdp_test_evil
            }
        }
    }]]
    list [jinglesdp_test_fingerprints $sdp] [llength [lsearch -all -glob [jinglesdp_test::lines $sdp] a=candidate:*]]
} -result {{{a=fingerprint:sha-256 AA:BB}} 0}

test jinglesdp-CandidateToSdp-field-grammar "a trickled candidate is refused when any field breaks its word's grammar" -body {
    set base {-foundation 1 -component 1 -protocol udp -priority 1 -ip 192.0.2.1 -port 9 -type host}
    set out {}
    foreach {attr value} [list \
            foundation "1 2" component 0 component x priority -1 priority 4294967296 \
            ip "192.0.2.1 9" port 65536 type "host\r\na=x" type bogus \
            rel-addr "10.0.0.1\n" rel-port 1e3 generation $::jinglesdp_test_evil] {
        set a [dict replace $base -$attr $value]
        lappend out [catch {jinglesdp::CandidateToSdp [j candidate {*}$a]}]
    }
    set out
} -result {1 1 1 1 1 1 1 1 1 1 1 1}

test jinglesdp-to_sdp-ufrag-line-break "a ufrag or pwd that is not ice-chars is refused" -body {
    list \
        [catch {jinglesdp::to_sdp [jinglesdp_test_session {
            j payload-type -id 0 -name PCMU -clockrate 8000
        } [list -ufrag "abc\r\na=fingerprint:sha-256 EE" -pwd xyz]]} e1] $e1 \
        [catch {jinglesdp::to_sdp [jinglesdp_test_session {
            j payload-type -id 0 -name PCMU -clockrate 8000
        } [list -ufrag abc -pwd "x y"]]} e2] $e2
} -result {1 {transport ufrag is not ice-chars} 1 {transport pwd is not ice-chars}}

test jinglesdp-to_sdp-fingerprint-grammar "a fingerprint, hash or setup that is not its grammar is refused" -body {
    set out {}
    foreach {hash setup body} [list \
            sha-256 actpass "AA:BB\r\na=x" \
            "sha-256 x" actpass AA:BB \
            sha-256 "actpass\r\na=x" AA:BB] {
        lappend out [catch {jinglesdp::to_sdp [j jingle -ns urn:xmpp:jingle:1 {
            j content -creator initiator -name audio {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                    j payload-type -id 0 -name PCMU -clockrate 8000
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyz {
                    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash $hash -setup $setup -body $body
                }
            }
        }]}]
    }
    set out
} -result {1 1 1}

test jinglesdp-to_sdp-content-name-line-break "a content name with a line break is refused, since it is the mid" -body {
    jinglesdp::to_sdp [j jingle -ns urn:xmpp:jingle:1 {
        j content -creator initiator -name "audio\r\na=fingerprint:sha-256 EE" {
            j description -ns urn:xmpp:jingle:apps:rtp:1 -media audio {
                j payload-type -id 0 -name PCMU -clockrate 8000
            }
            j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyz
        }
    }]
} -returnCodes error -result {content name is not a token}

test jinglesdp-to_sdp-any-value-line-break "a line break in any other value (a payload name, an fmtp value, an extmap uri) refuses the description" -body {
    set out {}
    foreach pt [list \
            [list j payload-type -id 0 -name "PCMU/8000\r\na=fingerprint:sha-256 EE" -clockrate 8000] \
            [list j payload-type -id 0 -name PCMU -clockrate 8000 [list j parameter -name a -value "1\na=x"]]] {
        lappend out [catch {jinglesdp::to_sdp [jinglesdp_test_session $pt]} e] $e
    }
    lappend out [catch {jinglesdp::to_sdp [jinglesdp_test_session {
        j payload-type -id 0 -name PCMU -clockrate 8000
        j rtp-hdrext -ns urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 -id 1 -uri "urn:x\r\na=x"
    }]} e] $e
} -result {1 {a value carries a control character} 1 {a value carries a control character} 1 {a value carries a control character}}

test jinglesdp-to_sdp-datachannel-line-break "a data channel's candidate carrying a second fingerprint is dropped as well" -body {
    set inner [j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyz {
        j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA:BB
        j candidate -foundation 1 -component 1 -protocol udp -priority 1 \
            -ip 192.0.2.1 -port 9 -type host -generation $::jinglesdp_test_evil
    }]
    set sdp [jinglesdp::to_sdp [j jingle -ns urn:xmpp:jingle:1 {
        j content -creator initiator -name 0 {
            j #as-is [jinglesdp::wrap_transport $inner 5000]
        }
    }]]
    jinglesdp_test_fingerprints $sdp
} -result {{a=fingerprint:sha-256 AA:BB}}

# -- fmtp that is not a list of pairs, and values holding `=` --

proc jinglesdp_test_media {mline attrs} {
    set sdp "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\n$mline\r\nc=IN IP4 0.0.0.0\r\n"
    foreach a $attrs { append sdp "a=$a\r\n" }
    append sdp "a=ice-ufrag:abc\r\na=ice-pwd:xyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\n"
    return $sdp
}

# The fmtp <parameter/>s of a Jingle node, as {payload-id name value}.
proc jinglesdp_test_params {jingle} {
    set out {}
    foreach pt [xsearch $jingle content description payload-type -gather node] {
        foreach p [xsearch $pt parameter -gather node] {
            lappend out [list [xsearch $pt -get @id] [xsearch $p -get @name] [xsearch $p -get @value]]
        }
    }
    return $out
}

test jinglesdp-from_sdp-fmtp-nameless "an fmtp that is no list of pairs (telephone-event 0-16, RED 111/111) has no name to go by in XEP-0167 and is left out, the payload-types kept; read back, RED has it again and telephone-event its default" -body {
    set sdp [jinglesdp_test_media "m=audio 9 UDP/TLS/RTP/SAVPF 111 63 101" {
        mid:audio {rtpmap:111 opus/48000/2} {rtpmap:63 red/48000/2}
        {rtpmap:101 telephone-event/8000} {fmtp:111 minptime=10} {fmtp:63 111/111} {fmtp:101 0-16}
    }]
    set jingle [jinglesdp::from_sdp $sdp]
    set ls [jinglesdp_test::lines [jinglesdp::to_sdp $jingle]]
    list [jinglesdp_test_params $jingle] [xsearch $jingle content description payload-type -gather @id] \
        [lsearch -all -inline $ls a=fmtp:*]
} -result {{{111 minptime 10}} {111 63 101} {{a=fmtp:111 minptime=10} {a=fmtp:63 111/111}}}

test jinglesdp-to_sdp-fmtp-nameless "the nameless parameter libtacky before 1.5 sends is the whole fmtp, and is not made up for a second time" -body {
    set ls [jinglesdp_test::lines [jinglesdp::to_sdp [jinglesdp_test_session {
        j payload-type -id 111 -name opus -clockrate 48000 -channels 2
        j payload-type -id 63 -name red -clockrate 48000 -channels 2 { j parameter -value 111/111/111 }
        j payload-type -id 101 -name telephone-event -clockrate 8000 { j parameter -value 0-16 }
    }]]]
    lsearch -all -inline $ls a=fmtp:*
} -result {{a=fmtp:63 111/111/111} {a=fmtp:101 0-16}}

test jinglesdp-to_sdp-red "a RED with no parameter wraps the first voice codec of its clock rate and channels, not comfort noise or DTMF, and wherever it stands in the list; one with none such, and video's, get no fmtp" -body {
    set out {}
    foreach ::jinglesdp_test::Pts {
        {{63 red 48000 2} {110 telephone-event 48000 2} {13 CN 48000 2} {9 G722 8000 1} {111 opus 48000 2} {112 opus 48000 2}}
        {{63 red 48000 2} {0 PCMU 8000 1}}
    } {
        set ls [jinglesdp_test::lines [jinglesdp::to_sdp [jinglesdp_test_session {
            foreach pt $::jinglesdp_test::Pts {
                lassign $pt id name clock channels
                j payload-type -id $id -name $name -clockrate $clock -channels $channels
            }
        }]]]
        lappend out [lsearch -all -inline $ls a=fmtp:*]
    }
    set video [jinglesdp::from_sdp [jinglesdp_test_media "m=video 9 UDP/TLS/RTP/SAVPF 96 104" {
        mid:video {rtpmap:96 VP8/90000} {rtpmap:104 red/90000}
    }]]
    lappend out [lsearch -all -inline [jinglesdp_test::lines [jinglesdp::to_sdp $video]] a=fmtp:*]
} -result {{{a=fmtp:63 111/111}} {} {}}

test jinglesdp-from_sdp-fmtp-value-with-equals "an fmtp value holding `=` (H.264 sprop-parameter-sets) is kept whole, both ways" -body {
    set sdp [jinglesdp_test_media "m=video 9 UDP/TLS/RTP/SAVPF 102" {
        mid:video {rtpmap:102 H264/90000}
        {fmtp:102 packetization-mode=1;sprop-parameter-sets=Z0IAH5WoFAFuQA==,aM48gA==;level-asymmetry-allowed}
    }]
    set jingle [jinglesdp::from_sdp $sdp]
    set params [xsearch $jingle content description payload-type parameter -gather node]
    set ls [jinglesdp_test::lines [jinglesdp::to_sdp $jingle]]
    list [lmap p $params { list [xsearch $p -get @name] [xsearch $p -get @value] }] \
        [expr {"a=fmtp:102 packetization-mode=1;sprop-parameter-sets=Z0IAH5WoFAFuQA==,aM48gA==;level-asymmetry-allowed" in $ls}]
} -result {{{packetization-mode 1} {sprop-parameter-sets Z0IAH5WoFAFuQA==,aM48gA==} {level-asymmetry-allowed {}}} 1}

test jinglesdp-to_sdp-fmtp-separator-in-value "a parameter value carrying the pair separator is refused, since it would add a pair of the peer's choosing" -body {
    jinglesdp::to_sdp [jinglesdp_test_session {
        j payload-type -id 111 -name opus -clockrate 48000 {
            j parameter -name minptime -value "10;useinbandfec=0"
            j parameter -name stereo -value 1
        }
    }]
} -returnCodes error -result {fmtp parameter value is not one word}

# -- XEP-0294 header extensions --

test jinglesdp-from_sdp-extmap "a=extmap lines become rtp-hdrext: the plain form, the direction form as senders, and the words after the URI as parameters" -body {
    set sdp [jinglesdp_test_media "m=audio 9 UDP/TLS/RTP/SAVPF 111" {
        mid:audio {rtpmap:111 opus/48000/2}
        {extmap:1 urn:ietf:params:rtp-hdrext:ssrc-audio-level vad=on}
        {extmap:2/recvonly urn:example:gps}
        {extmap:3/sendonly urn:example:toffset flag}
    }]
    set out {}
    foreach init {0 1} {
        set jingle [jinglesdp::from_sdp $sdp -initiator $init]
        foreach e [xsearch $jingle content description rtp-hdrext \
                -ns urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 -gather node] {
            lappend out [list [xsearch $e -get @id] [xsearch $e -get @uri] [xsearch $e -get @senders] \
                [lmap p [xsearch $e parameter -gather node] { list [xsearch $p -get @name] [xsearch $p -get @value] }]]
        }
    }
    set out
} -result {{1 urn:ietf:params:rtp-hdrext:ssrc-audio-level {} {{vad on}}} {2 urn:example:gps initiator {}} {3 urn:example:toffset responder {{flag {}}}} {1 urn:ietf:params:rtp-hdrext:ssrc-audio-level {} {{vad on}}} {2 urn:example:gps responder {}} {3 urn:example:toffset initiator {{flag {}}}}}

test jinglesdp-to_sdp-extmap "rtp-hdrext senders and parameters go out as the direction form and extension attributes, seen from the SDP's author" -body {
    set jingle [jinglesdp_test_session {
        j payload-type -id 111 -name opus -clockrate 48000 -channels 2
        j rtp-hdrext -ns urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 -id 1 -uri urn:example:level {
            j parameter -name vad -value on
        }
        j rtp-hdrext -ns urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 -id 2 -uri urn:example:gps -senders initiator
        j rtp-hdrext -ns urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 -id 3 -uri urn:example:both -senders both
    }]
    set out {}
    foreach init {1 0} {
        lappend out [lsearch -all -inline -glob \
            [jinglesdp_test::lines [jinglesdp::to_sdp $jingle -initiator $init]] a=extmap:*]
    }
    set out
} -result {{{a=extmap:1 urn:example:level vad=on} {a=extmap:2/sendonly urn:example:gps} {a=extmap:3 urn:example:both}} {{a=extmap:1 urn:example:level vad=on} {a=extmap:2/recvonly urn:example:gps} {a=extmap:3 urn:example:both}}}

test jinglesdp-to_sdp-extmap-id-not-a-number "an rtp-hdrext id that is not an extension id is refused" -body {
    set out {}
    foreach id {x 0 256 "1/sendonly" 4352} {
        set script "j payload-type -id 111 -name opus -clockrate 48000\n"
        append script [list j rtp-hdrext -ns urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 -id $id -uri urn:x]
        lappend out [catch {jinglesdp::to_sdp [jinglesdp_test_session $script]} e] $e
    }
    set out
} -result {1 {rtp-hdrext id is not an extension id} 1 {rtp-hdrext id is not an extension id} 1 {rtp-hdrext id is not an extension id} 1 {rtp-hdrext id is not an extension id} 1 {rtp-hdrext id is not an extension id}}

test jinglesdp-from_sdp-extmap-allow-mixed-session-level "a session-level a=extmap-allow-mixed lands in every RTP description" -body {
    set sdp "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=extmap-allow-mixed\r\na=group:BUNDLE a v\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=mid:a\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:96 VP8/90000\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=mid:v\r\n"
    set jingle [jinglesdp::from_sdp $sdp]
    lmap d [xsearch $jingle content description -ns urn:xmpp:jingle:apps:rtp:1 -gather node] {
        llength [xsearch $d extmap-allow-mixed -ns urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 -gather node]
    }
} -result {1 1}

test jinglesdp-roundtrip-extmap "an offer's extmap lines survive SDP -> Jingle -> SDP" -body {
    set sdp [jinglesdp_test_media "m=audio 9 UDP/TLS/RTP/SAVPF 111" {
        mid:audio {rtpmap:111 opus/48000/2} extmap-allow-mixed
        {extmap:1 urn:ietf:params:rtp-hdrext:sdes:mid}
        {extmap:4/recvonly urn:example:x a=1 b}
    }]
    lsearch -all -inline -glob [jinglesdp_test::lines \
        [jinglesdp::to_sdp [jinglesdp::from_sdp $sdp -initiator 0] -initiator 0]] a=extmap*
} -result {{a=extmap:1 urn:ietf:params:rtp-hdrext:sdes:mid} {a=extmap:4/recvonly urn:example:x a=1 b} a=extmap-allow-mixed}

# -- XEP-0339 sources --

test jinglesdp-from_sdp-source-parameters-namespace "a source's parameters carry the ssma namespace, and a line whose ssrc is not a 32-bit number is left out" -body {
    set sdp [jinglesdp_test_media "m=video 9 UDP/TLS/RTP/SAVPF 96" {
        mid:video {rtpmap:96 VP8/90000}
        {ssrc-group:FID 1111 2222} {ssrc-group:FID 1111 x}
        {ssrc:1111 cname:alice} {ssrc:4294967296 cname:bob} {ssrc:-1 cname:eve} {ssrc:2222 cname:alice}
    }]
    set d [xsearch [jinglesdp::from_sdp $sdp] content description -ns $::NS_RTP -get node]
    set srcs [xsearch $d source -ns $::NS_RTP_SSMA -gather node]
    list [lmap x $srcs { xsearch $x -get @ssrc }] \
        [llength [xsearch [lindex $srcs 0] parameter -ns $::NS_RTP_SSMA -gather node]] \
        [llength [xsearch $d ssrc-group -ns $::NS_RTP_SSMA -gather node]] \
        [xsearch $d ssrc-group source -ns $::NS_RTP_SSMA -gather @ssrc]
} -result {{1111 2222} 1 1 {1111 2222}}

test jinglesdp-to_sdp-ssrc-not-a-number "a source or ssrc-group whose ssrc is not a 32-bit number is refused" -body {
    set out {}
    foreach script {
        {j source -ns urn:xmpp:jingle:apps:rtp:ssma:0 -ssrc 12x { j parameter -name cname -value a }}
        {j source -ns urn:xmpp:jingle:apps:rtp:ssma:0 -ssrc 4294967296 { j parameter -name cname -value a }}
        {j ssrc-group -ns urn:xmpp:jingle:apps:rtp:ssma:0 -semantics FID { j source -ssrc 1; j source -ssrc "2 3" }}
        {j source -ns urn:xmpp:jingle:apps:rtp:ssma:0 -ssrc 1 { j parameter -name "cname x" -value a }}
    } {
        lappend out [catch {jinglesdp::to_sdp [jinglesdp_test_session \
            "j payload-type -id 96 -name VP8 -clockrate 90000\n$script"]} e] $e
    }
    set out
} -result {1 {source ssrc is not an ssrc} 1 {source ssrc is not an ssrc} 1 {ssrc-group source is not an ssrc} 1 {source parameter name is not a token}}

# Conversations names its tracks in no stream: msid "- my-audio-track".
proc jinglesdp_test_msids {contents} {
    j jingle -ns urn:xmpp:jingle:1 {
        foreach {name ssrc params} $contents {
            j content -creator initiator -name $name {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media $name {
                    j payload-type -id 96 -name X -clockrate 90000
                    j source -ns urn:xmpp:jingle:apps:rtp:ssma:0 -ssrc $ssrc {
                        foreach {k v} $params { j parameter -name $k -value $v }
                    }
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyz
            }
        }
    }
}

test jinglesdp-to_sdp-msid-of-no-stream "a source's msid whose stream is \"-\" (RFC 8830: none; Conversations' tracks) is left out of the SDP, for one track and for two, the source's other lines kept: Firefox gives a track with that msid no stream, and one without any msid a stream; an msid that names a stream, also one that begins with \"-\", goes out" -body {
    set audio {audio 11 {cname c1 msid "- my-audio-track"}}
    set video {video 22 {cname c1 msid "- my-video-track"}}
    lmap contents [list $audio [concat $audio $video] {audio 11 {msid -}} \
            {audio 11 {msid "-s my-audio-track"} video 22 {msid "my-stream my-video-track"}}] {
        lsearch -all -inline -glob [jinglesdp_test::lines [jinglesdp::to_sdp [jinglesdp_test_msids $contents]]] a=ssrc:*
    }
} -result {{{a=ssrc:11 cname:c1}} {{a=ssrc:11 cname:c1} {a=ssrc:22 cname:c1}} {} {{a=ssrc:11 msid:-s my-audio-track} {a=ssrc:22 msid:my-stream my-video-track}}}

test jinglesdp-from_sdp-msid-of-no-stream "an msid of no stream in our own SDP goes to the peer as it is" -body {
    xsearch [jinglesdp::from_sdp [jinglesdp_test_media "m=audio 9 UDP/TLS/RTP/SAVPF 111" {
        mid:audio {rtpmap:111 opus/48000/2} {ssrc:11 msid:- t1}
    }]] content description source parameter -gather @value
} -result {{- t1}}

# -- XEP-0338 groups --

proc jinglesdp_test_two_contents {groupScript} {
    j jingle -ns urn:xmpp:jingle:1 {
        eval $groupScript
        foreach {name media} {a audio v video} {
            j content -creator initiator -name $name {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media $media {
                    j payload-type -id 96 -name X -clockrate 90000
                }
                if {$name eq "a"} {
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyz
                }
            }
        }
    }
}

test jinglesdp-to_sdp-every-group-pruned "every group goes out, less the contents skipped for want of a transport, and one left empty is dropped" -body {
    set sdp [jinglesdp::to_sdp [jinglesdp_test_two_contents {
        j group -ns urn:xmpp:jingle:apps:grouping:0 -semantics BUNDLE {
            j content -name a; j content -name v
        }
        j group -ns urn:xmpp:jingle:apps:grouping:0 -semantics LS {
            j content -name a
        }
        j group -ns urn:xmpp:jingle:apps:grouping:0 -semantics FID {
            j content -name v
        }
    }]]
    lsearch -all -inline -glob [jinglesdp_test::lines $sdp] a=group:*
} -result {{a=group:BUNDLE a} {a=group:LS a}}

test jinglesdp-to_sdp-group-names-unknown-content "a group naming a content the session does not have leaves that name out" -body {
    set sdp [jinglesdp::to_sdp [jinglesdp_test_two_contents {
        j group -ns urn:xmpp:jingle:apps:grouping:0 -semantics BUNDLE {
            j content -name a; j content -name zz
        }
    }]]
    lsearch -all -inline -glob [jinglesdp_test::lines $sdp] a=group:*
} -result {{a=group:BUNDLE a}}

test jinglesdp-from_sdp-every-group "every a=group becomes a group, naming only mids the SDP has" -body {
    set sdp "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE a v\r\na=group:LS a ghost\r\na=group:FID ghost\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=mid:a\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:96 VP8/90000\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=mid:v\r\n"
    lmap g [xsearch [jinglesdp::from_sdp $sdp] group -ns $::NS_GROUPING -gather node] {
        list [xsearch $g -get @semantics] [xsearch $g content -gather @name]
    }
} -result {{BUNDLE {a v}} {LS a}}

# -- XEP-0320 fingerprints --

test jinglesdp-from_sdp-fingerprint-without-setup "an SDP with a fingerprint and no a=setup keeps the fingerprint, with no setup" -body {
    set sdp "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=fingerprint:sha-256 AA:BB\r\na=mid:audio\r\n"
    set fp [xsearch [jinglesdp::from_sdp $sdp] content transport fingerprint -ns $::NS_DTLS -get node]
    list [xsearch $fp -get @hash] [xsearch $fp -get body] [dict exists $fp attrs setup]
} -result {sha-256 AA:BB 0}

# -- XEP-0167 ptime, maxptime and bandwidth --

test jinglesdp-from_sdp-ptime-and-bandwidth "a=ptime, a=maxptime and b= lines become the payload-types' ptime and maxptime and <bandwidth/>" -body {
    set sdp "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111 0\r\nc=IN IP4 0.0.0.0\r\nb=AS:64\r\na=rtpmap:111 opus/48000/2\r\na=rtpmap:0 PCMU/8000\r\na=ptime:20\r\na=maxptime:120\r\na=ice-ufrag:a\r\na=ice-pwd:b\r\na=mid:audio\r\n"
    set d [xsearch [jinglesdp::from_sdp $sdp] content description -ns $::NS_RTP -get node]
    list [lmap pt [xsearch $d payload-type -gather node] { list [xsearch $pt -get @ptime] [xsearch $pt -get @maxptime] }] \
        [xsearch $d bandwidth -get @type] [xsearch $d bandwidth -get body]
} -result {{{20 120} {20 120}} AS 64}

test jinglesdp-to_sdp-ptime-and-bandwidth "a payload-type's ptime and maxptime and a <bandwidth/> go out as a=ptime, a=maxptime and b=" -body {
    set ls [jinglesdp_test::lines [jinglesdp::to_sdp [jinglesdp_test_session {
        j payload-type -id 111 -name opus -clockrate 48000 -channels 2 -ptime 20 -maxptime 60
        j payload-type -id 0 -name PCMU -clockrate 8000 -ptime 30
        j bandwidth -type AS -body 64
    }]]]
    list [lsearch -all -inline -regexp $ls {^(b=|a=ptime|a=maxptime)}] \
        [expr {[lsearch $ls b=*] == [lsearch $ls c=*] + 1}]
} -result {{b=AS:64 a=ptime:20 a=maxptime:60} 1}

test jinglesdp-to_sdp-ptime-and-bandwidth-grammar "a ptime or bandwidth that is not a number is refused" -body {
    set out {}
    foreach script {
        {j payload-type -id 0 -name PCMU -clockrate 8000 -ptime 2x}
        {j payload-type -id 0 -name PCMU -clockrate 8000; j bandwidth -type AS -body "64 1"}
        {j payload-type -id 0 -name PCMU -clockrate 8000; j bandwidth -type "A S" -body 64}
    } {
        lappend out [catch {jinglesdp::to_sdp [jinglesdp_test_session $script]} e] $e
    }
    set out
} -result {1 {payload-type 0 ptime is not a duration} 1 {bandwidth is not a number} 1 {bandwidth type is not a token}}

# -- XEP-0293 trr-int, both ways --

test jinglesdp-trr-int-both-ways "a=rtcp-fb trr-int, per payload and for the section, becomes rtcp-fb-trr-int and goes back out" -body {
    set sdp [jinglesdp_test_media "m=video 9 UDP/TLS/RTP/SAVPF 96" {
        mid:video {rtpmap:96 VP8/90000} {rtcp-fb:96 trr-int 100} {rtcp-fb:* trr-int 250} {rtcp-fb:96 nack}
    }]
    set jingle [jinglesdp::from_sdp $sdp]
    set d [xsearch $jingle content description -ns $::NS_RTP -get node]
    set ls [jinglesdp_test::lines [jinglesdp::to_sdp $jingle]]
    list [xsearch $d rtcp-fb-trr-int -ns $::NS_RTP_FEEDBACK -get @value] \
        [xsearch $d payload-type rtcp-fb-trr-int -ns $::NS_RTP_FEEDBACK -get @value] \
        [xsearch $d payload-type rtcp-fb -ns $::NS_RTP_FEEDBACK -gather @type] \
        [lsearch -all -inline -glob $ls a=rtcp-fb:*]
} -result {250 100 nack {{a=rtcp-fb:96 nack} {a=rtcp-fb:96 trr-int 100} {a=rtcp-fb:* trr-int 250}}}

test jinglesdp-to_sdp-trr-int-not-a-number "an rtcp-fb-trr-int whose value is not 0..MAXUINT (XEP-0293 Table 2) is rejected, per payload and for the section, and never reaches the a=rtcp-fb line" -body {
    set out {}
    foreach script {
        { j payload-type -id 111 -name opus -clockrate 48000 {
              j rtcp-fb-trr-int -ns urn:xmpp:jingle:apps:rtp:rtcp-fb:0 -value abc } }
        { j payload-type -id 111 -name opus -clockrate 48000
          j rtcp-fb-trr-int -ns urn:xmpp:jingle:apps:rtp:rtcp-fb:0 -value 4294967296 }
        { j payload-type -id 111 -name opus -clockrate 48000
          j rtcp-fb-trr-int -ns urn:xmpp:jingle:apps:rtp:rtcp-fb:0 -value -1 }
        { j payload-type -id 111 -name opus -clockrate 48000
          j rtcp-fb-trr-int -ns urn:xmpp:jingle:apps:rtp:rtcp-fb:0 -value 4294967295 }
    } {
        set rc [catch {jinglesdp::to_sdp [jinglesdp_test_session $script]} e]
        lappend out $rc [expr {$rc ? $e : [llength [lsearch -all -glob [jinglesdp_test::lines $e] {a=rtcp-fb:* trr-int 4294967295}]]}]
    }
    set out
} -result {1 {rtcp-fb-trr-int value is not a number} 1 {rtcp-fb-trr-int value is not a number} 1 {rtcp-fb-trr-int value is not a number} 0 1}

# -- XEP-0176 candidates we build --

test jinglesdp-BuildCandidate-network-and-generation "a candidate with no generation or network-id gets 0 for each; given ones are kept" -body {
    set a [jinglesdp::BuildCandidate "1 1 udp 2122260223 192.0.2.1 54321 typ host"]
    set b [jinglesdp::BuildCandidate "1 1 udp 2122260223 192.0.2.1 54321 typ host generation 2 network-id 3"]
    list [xsearch $a -get @generation] [xsearch $a -get @network] \
        [xsearch $b -get @generation] [xsearch $b -get @network]
} -result {0 0 2 3}

test jinglesdp-BuildCandidate-tcp "a tcp candidate is not built, since XEP-0176 has no tcptype for a peer to use it by" -body {
    jinglesdp::BuildCandidate "1 1 tcp 1518280447 192.0.2.1 9 typ host tcptype active"
} -result {}

# -- RFC 8843: port zero with a=bundle-only is an offer --

# What Chromium and Firefox wrote under max-bundle (fixtures/sdp-browsers,
# its README): the KIND-SDPTYPE of BROWSER, with a browser's CRLF or as the
# file has it.
set ::jinglesdp_test::Dir [file dirname [file normalize [info script]]]
proc jinglesdp_test_browser {browser kind sdpType {crlf 1}} {
    set dir [file join $::jinglesdp_test::Dir fixtures sdp-browsers]
    set path [lsearch -inline -regexp [glob -directory $dir *.sdp] "/$browser-\[0-9.\]+-$kind-$sdpType\\.sdp\$"]
    set f [open $path rb]
    set sdp [read $f]
    close $f
    expr {$crlf ? [string map {\n \r\n} $sdp] : $sdp}
}

# An SDP's group, and its sections' kind, whether live, mid, credentials
# and setup.
proc jinglesdp_test_shape {sdp} {
    set out {}
    set ls [jinglesdp_test::lines $sdp]
    foreach l $ls {
        if {[regexp {^m=(\S+) (\d+)} $l -> kind port]} { lappend out [list $kind [expr {$port ne "0"}]] }
        if {[regexp {^a=(mid:.*|ice-ufrag:.*|ice-pwd:.*|setup:.*)$} $l -> v] && [llength $out]} {
            lset out end [list {*}[lrange [lindex $out end] 0 1] {*}[lsort [list {*}[lrange [lindex $out end] 2 end] $v]]]
        }
    }
    list [lsearch -inline -glob $ls a=group:*] $out
}

test jinglesdp-browsers-both-ways "every offer and answer of Chromium and Firefox (voice, video, both), with CRLF and with LF, keeps its m-sections, mids, group, credentials and setup through from_sdp and to_sdp, every section live; an answer has as many as its offer" -body {
    set out {}
    foreach browser {chromium firefox} {
        foreach kind {voice video voice-video} {
            foreach crlf {1 0} {
                set counts {}
                foreach {sdpType initiator} {offer 1 answer 0} {
                    set sdp [jinglesdp_test_browser $browser $kind $sdpType $crlf]
                    set jingle [jinglesdp::from_sdp $sdp -initiator $initiator]
                    set back [jinglesdp::to_sdp $jingle -initiator $initiator]
                    # Firefox's bundle-only video is offered: a port to the backend.
                    set want [jinglesdp_test_shape [string map {"m=video 0" "m=video 9"} $sdp]]
                    if {[jinglesdp_test_shape $back] ne $want} { lappend out "$browser $kind $sdpType $crlf" }
                    lappend counts [regexp -all -line {^m=} $back]
                }
                lappend out $counts
            }
        }
    }
    set out
} -result {{1 1} {1 1} {1 1} {1 1} {2 2} {2 2} {1 1} {1 1} {1 1} {1 1} {2 2} {2 2}}

# Every element a schema of XEP-0167, 0293, 0294 or 0339 gives a required
# attribute, and which: Psi refuses a session that lacks one (issue #133).
proc jinglesdp_test_lacking {node {path ""}} {
    set need {
        urn:xmpp:jingle:1/content {creator name}
        urn:xmpp:jingle:apps:rtp:1/description media
        urn:xmpp:jingle:apps:rtp:1/payload-type id
        urn:xmpp:jingle:apps:rtp:1/parameter {name value}
        urn:xmpp:jingle:apps:rtp:rtcp-fb:0/rtcp-fb type
        urn:xmpp:jingle:apps:rtp:rtcp-fb:0/rtcp-fb-trr-int value
        urn:xmpp:jingle:apps:rtp:rtp-hdrext:0/rtp-hdrext {id uri}
        urn:xmpp:jingle:apps:rtp:rtp-hdrext:0/parameter name
        urn:xmpp:jingle:apps:rtp:ssma:0/source ssrc
        urn:xmpp:jingle:apps:rtp:ssma:0/ssrc-group semantics
        urn:xmpp:jingle:apps:rtp:ssma:0/parameter name
    }
    set out {}
    set what [dict get $node ns]/[dict get $node tag]
    foreach attr [dict getdef $need $what {}] {
        if {![dict exists $node attrs $attr] || ($attr ne "value" && [dict get $node attrs $attr] eq "")} {
            lappend out $what@$attr
        }
    }
    foreach c [dict get $node children] { lappend out {*}[jinglesdp_test_lacking $c] }
    return $out
}

test jinglesdp-from_sdp-required-attributes "nothing Jingle says of a description lacks an attribute the XEPs' schemas require, for the browsers' offers and answers and for the odd lines" -body {
    set out {}
    foreach browser {chromium firefox} {
        foreach sdpType {offer answer} {
            lappend out {*}[jinglesdp_test_lacking \
                [jinglesdp::from_sdp [jinglesdp_test_browser $browser voice-video $sdpType]]]
        }
    }
    lappend out {*}[jinglesdp_test_lacking [jinglesdp::from_sdp [jinglesdp_test_media "m=video 9 UDP/TLS/RTP/SAVPF 96 102" {
        mid:video {rtpmap:96 VP8/90000} {rtpmap:102 H264/90000} {fmtp:96 0-16} {fmtp:102 packetization-mode=1;flag}
        {rtcp-fb:96 nack} {rtcp-fb:96 nack pli} {rtcp-fb:* trr-int 100} {rtcp-fb:96 trr-int}
        {extmap:1 urn:example:a flag on=1} {ssrc:5 cname:x} {ssrc:5 flag} {ssrc-group:FID 5 6}
    }]]]
} -result {}

test jinglesdp-from_sdp-bundle-only "Firefox's voice and video offer, the video port 0 with a=bundle-only, is two contents in one group; to_sdp makes two sections with a port of it" -body {
    set sdp [jinglesdp_test_browser firefox voice-video offer]
    set jingle [jinglesdp::from_sdp $sdp]
    list [regexp -all -inline -line {^m=video \d+|^a=bundle-only} $sdp] \
        [xsearch $jingle content -gather @name] [xsearch $jingle group content -gather @name] \
        [xsearch $jingle content description -gather @media] \
        [regexp -all -inline -line {^m=\w+ \d+|^a=bundle-only} [jinglesdp::to_sdp $jingle]]
} -result {{{m=video 0} a=bundle-only} {0 1} {0 1} {audio video} {{m=audio 9} {m=video 9}}}

# The offer with its second section leaving the transport's attributes to
# the first, as RFC 8843 lets it.
proc jinglesdp_test_shared {} {
    set sdp [jinglesdp_test_browser firefox voice-video offer]
    set at [string first m=video $sdp]
    set video [regsub -all -line {^a=(ice-ufrag|ice-pwd|setup|rtcp-mux).*\n} [string range $sdp $at end] ""]
    return [string range $sdp 0 $at-1]$video
}

test jinglesdp-from_sdp-shares-the-transport "a bundled section that leaves the transport's attributes to the group's first gets them in its content, bundle-only in an offer or with a port in an answer; the first's candidates stay there" -body {
    set sdp [jinglesdp_test_shared]
    set sdp [string map {"a=mid:0\r\n" "a=mid:0\r\na=candidate:0 1 UDP 2122252543 192.0.2.1 50000 typ host\r\n"} $sdp]
    lmap s [list $sdp [string map {"m=video 0" "m=video 9" "a=bundle-only\r\n" ""} $sdp]] {
        lmap c [xsearch [jinglesdp::from_sdp $s] content] {
            set t [xsearch $c transport -get node]
            list [xsearch $t -get @ufrag] [string length [xsearch $t -get @pwd]] \
                [string range [xsearch $t fingerprint -get body] 0 4] [xsearch $t fingerprint -get @setup] \
                [llength [xsearch $c description rtcp-mux]] [llength [xsearch $t candidate]]
        }
    }
} -result {{{2a0d34dc 32 E4:23 actpass 1 1} {2a0d34dc 32 E4:23 actpass 1 0}} {{2a0d34dc 32 E4:23 actpass 1 1} {2a0d34dc 32 E4:23 actpass 1 0}}}

test jinglesdp-from_sdp-bundle-only-with-no-transport-to-share "a bundle-only section that no BUNDLE group names, or whose group has no section with a port, is rejected after all; the group's next section with a port will do for its first" -body {
    set sdp [jinglesdp_test_shared]
    set group "a=group:BUNDLE 0 1\r\n"
    set third "m=audio 9 UDP/TLS/RTP/SAVPF 0\r\na=mid:2\r\na=ice-ufrag:third\r\na=ice-pwd:thirdthird\r\n"
    set dead [string map {"m=audio 9" "m=audio 0"} $sdp]
    set out {}
    foreach s [list $sdp [string map [list $group ""] $sdp] \
            [string map [list $group "a=group:LS 0 1\r\n"] $sdp] \
            [string map [list $group "a=group:BUNDLE 0\r\n"] $sdp] \
            $dead [string map [list $group "a=group:BUNDLE 0 1 2\r\n"] $dead]$third] {
        set jingle [jinglesdp::from_sdp $s]
        lappend out [xsearch $jingle content -gather @name]
    }
    lappend out [xsearch $jingle content transport -gather @ufrag]
} -result {{0 1} 0 0 0 {} {1 2} {third third}}

test jinglesdp-from_sdp-rejected-section "a section rejected (port 0, out of the group, no a=bundle-only) is no content" -body {
    set tail "m=video 0 UDP/TLS/RTP/SAVPF 120\r\nc=IN IP4 0.0.0.0\r\na=inactive\r\na=mid:2\r\na=rtpmap:120 VP8/90000\r\n"
    xsearch [jinglesdp::from_sdp "[jinglesdp_test_browser firefox voice-video offer]$tail"] content -gather @name
} -result {0 1}

# -- XEP-0507 categories and RFC 4796's a=content: --

test jinglesdp-to_sdp-video-category-is-a-content-line "a video description's XEP-0507 categories are written as RFC 4796's a=content: line of its m-section, known names only; an audio one's and a video without any write none" -body {
    set mk {{media cats} {
        j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid s1 {
            j content -creator initiator -name m0 {
                j description -ns urn:xmpp:jingle:apps:rtp:1 -media $media {
                    foreach n $cats { j category -ns urn:xmpp:jingle:apps:category:0 -name $n }
                    j payload-type -id 96 -name VP8 -clockrate 90000
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyzxyzxyzxyz {
                    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA:BB
                }
            }
        }
    }}
    lmap {media cats} {video {slides alt} video {speaker bogus} video {} audio {slides}} {
        lsearch -all -inline -glob [jinglesdp_test::lines [jinglesdp::to_sdp [apply $mk $media $cats]]] a=content:*
    }
} -result {a=content:slides,alt a=content:speaker {} {}}

test jinglesdp-from_sdp-content-line-is-the-video-category "an SDP video section's a=content: becomes XEP-0507 <category/> children of its description (unknown names left out, each once), which PeerVideoCategory reads; an audio section's is ignored" -body {
    set v [jinglesdp::from_sdp [jinglesdp_test_media "m=video 9 UDP/TLS/RTP/SAVPF 96" {
        mid:video {rtpmap:96 VP8/90000} content:slides,x-unknown,slides content:main
    }]]
    set a [jinglesdp::from_sdp [jinglesdp_test_media "m=audio 9 UDP/TLS/RTP/SAVPF 111" {
        mid:audio {rtpmap:111 opus/48000/2} content:slides
    }]]
    set vd [xsearch $v content description -get node]
    set ad [xsearch $a content description -get node]
    list [jinglecategory::parse $vd] [jinglecategory::parse $ad] \
        [lsearch -all -inline -glob [jinglesdp_test::lines [jinglesdp::to_sdp $v]] a=content:*]
} -result {{slides main} {} a=content:slides,main}
