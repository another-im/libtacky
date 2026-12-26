# Jingle <-> SDP conversion (XEP-0167 RTP + XEP-0176 ICE-UDP + XEP-0320 DTLS + XEP-0338 BUNDLE).
#
# API:
#   jinglesdp::to_sdp $jingleStanza ?-initiator 1|0?
#       $jingleStanza is the <jingle> element node-dict.
#       Returns an SDP string.
#
#   jinglesdp::from_sdp $sdpString ?-creator initiator|responder?
#                                  ?-initiator 1|0?
#       Returns a <jingle> element node-dict (no action/sid set; caller adds them).
#
# Mirrors eu.siacs.conversations.xmpp.jingle.SessionDescription from Conversations.
#
# The data channel: an `m=application … webrtc-datachannel`
# m-line is a content whose transport is the wrapper Conversations speaks --
# <transport xmlns='urn:xmpp:jingle:transports:webrtc-datachannel:1'
# sctp-port='5000' max-message-size='N'> around the ice-udp transport -- and
# no description: from_sdp emits the content with the transport alone (the
# caller adds its XEP-0234 description), to_sdp takes such a content
# whatever description it carries. `unwrap_transport` / `wrap_transport`
# are for transport-info, which carries candidates inside the same wrapper.
#
# XEP-0507 (since 1.3.0): a video description's <category/> names are the
# m-section's RFC 4796 a=content: line both ways (jinglecategory.tcl).

namespace eval jinglesdp {
    variable LINE_DIVIDER             "\r\n"
    variable HARDCODED_MEDIA_PROTOCOL "UDP/TLS/RTP/SAVPF"
    variable HARDCODED_MEDIA_PORT     9
    variable HARDCODED_CONNECTION     "IN IP4 0.0.0.0"
    variable HARDCODED_ORIGIN         "- 8770656990916039506 2 IN IP4 127.0.0.1"
    variable HARDCODED_ICE_OPTIONS    {trickle}

    variable NS_JINGLE        urn:xmpp:jingle:1
    variable NS_RTP           urn:xmpp:jingle:apps:rtp:1
    variable NS_DTLS          urn:xmpp:jingle:apps:dtls:0
    variable NS_GROUPING      urn:xmpp:jingle:apps:grouping:0
    variable NS_ICE_UDP       urn:xmpp:jingle:transports:ice-udp:1
    variable NS_RTP_HDREXT    urn:xmpp:jingle:apps:rtp:rtp-hdrext:0
    variable NS_RTP_FEEDBACK  urn:xmpp:jingle:apps:rtp:rtcp-fb:0
    variable NS_RTP_SSMA      urn:xmpp:jingle:apps:rtp:ssma:0
    variable NS_ICE_OPTION    "http://gultsch.de/xmpp/drafts/jingle/transports/ice-udp/option"
    variable NS_DATACHANNEL   urn:xmpp:jingle:transports:webrtc-datachannel:1

    variable DATACHANNEL_PROTOCOL "UDP/DTLS/SCTP"
    variable DATACHANNEL_FORMAT   webrtc-datachannel
    variable DEFAULT_SCTP_PORT    5000

    variable ICE_OPTION_WELL_KNOWN {trickle renomination}

    # Counter for deterministic candidate ids when parsing SDP. Real Jingle
    # uses random UUIDs, but a monotonic counter is sufficient for our use.
    variable _candidateCounter 0
}

# --- multimap helpers (for SDP attribute lists, NOT XML nodes) ------------
# An SDP attribute "multimap" is a flat list {key val key val ...} preserving
# insertion order, since SDP cares about order and may repeat keys.

proc jinglesdp::mm_get_all {mm key} {
    set out {}
    foreach {k v} $mm {
        if {$k eq $key} { lappend out $v }
    }
    return $out
}

proc jinglesdp::mm_first {mm key {default ""}} {
    foreach {k v} $mm {
        if {$k eq $key} { return $v }
    }
    return $default
}

proc jinglesdp::mm_has {mm key} {
    foreach {k v} $mm {
        if {$k eq $key} { return 1 }
    }
    return 0
}

# --- senders <-> media-attribute mapping ---------------------------------

# Senders enum value ("both"/"initiator"/"responder"/"none") -> SDP attribute.
proc jinglesdp::senders_to_sdp {senders initiator} {
    switch -- $senders {
        "" -
        both       { return sendrecv }
        none       { return inactive }
        initiator  { return [expr {$initiator ? "sendonly" : "recvonly"}] }
        responder  { return [expr {$initiator ? "recvonly" : "sendonly"}] }
        default    { return sendrecv }
    }
}

# Multimap of media attributes + initiator flag -> senders enum.
proc jinglesdp::senders_from_mm {mm initiator} {
    if {[mm_has $mm sendrecv]} { return both }
    if {[mm_has $mm inactive]} { return none }
    if {[mm_has $mm sendonly]} { return [expr {$initiator ? "initiator" : "responder"}] }
    if {[mm_has $mm recvonly]} { return [expr {$initiator ? "responder" : "initiator"}] }
    return both
}

# --- to_sdp: jingle stanza -> SDP string ---------------------------------

proc jinglesdp::to_sdp {jingleStanza args} {
    variable LINE_DIVIDER
    variable HARDCODED_MEDIA_PROTOCOL
    variable HARDCODED_MEDIA_PORT
    variable HARDCODED_CONNECTION
    variable HARDCODED_ORIGIN
    variable NS_RTP
    variable NS_GROUPING
    variable NS_ICE_UDP
    variable NS_DATACHANNEL

    array set opts {-initiator 1}
    array set opts $args

    # Every XEP-0338 group, not only the first; each is checked against the
    # contents once they are known, below.
    set groups [xsearch $jingleStanza group -ns $NS_GROUPING -gather node]
    set group [lindex $groups 0]

    set mediaBlocks {}
    set used {}
    xsearch $jingleStanza content -script content {
        set name [xsearch $content -get @name]
        # The name is the m-section's mid and a word of the BUNDLE group:
        # an SDP token (RFC 8866 §9).
        if {![regexp {^[A-Za-z0-9!#$%&'*+.^_`{|}~-]{1,64}$} $name]} {
            error "content name is not a token"
        }
        set sendersAttr [xsearch $content -get @senders]
        # A data channel content: the wrapped transport is the whole m-line.
        set wrapped [xsearch $content transport -ns $NS_DATACHANNEL -get node]
        if {$wrapped ne ""} {
            lappend mediaBlocks [jinglesdp::DataChannelBlock $name $wrapped]
            lappend used $name
            continue
        }
        set description [xsearch $content description -ns $NS_RTP -get node]
        set transport [xsearch $content transport -ns $NS_ICE_UDP -get node]
        if {$description eq "" || $transport eq ""} continue
        lappend used $name

        set mediaAttrs {}
        jinglesdp::AppendTransportAttrs $transport mediaAttrs

        set formats {}
        # XEP-0167 carries ptime and maxptime per payload-type, SDP per
        # m-section (RFC 4566 §6): the first payload-type that has one
        # speaks for the section.
        set ptime ""
        set maxptime ""
        set red [jinglesdp::RedFmtps $description]
        xsearch $description payload-type -script pt {
            set id [xsearch $pt -get @id]
            if {$id eq ""} { error "payload-type missing id" }
            if {![::tacky::xmpp::isint $id]} { error "payload-type id is not a number" }
            lappend formats $id
            foreach attr {ptime maxptime} {
                set v [xsearch $pt -get @$attr]
                if {$v eq ""} continue
                if {![IsUint $v 65535] || $v == 0} { error "payload-type $id $attr is not a duration" }
                if {[set $attr] eq ""} { set $attr $v }
            }
            lappend mediaAttrs rtpmap [jinglesdp::PayloadTypeToSdp $pt]

            set params [xsearch $pt parameter -gather node]
            if {[llength $params] >= 1} {
                lappend mediaAttrs fmtp [jinglesdp::ParamsToFmtp $id $params]
            } elseif {[dict exists $red $id]} {
                lappend mediaAttrs fmtp "$id [dict get $red $id]"
            }
            xsearch $pt rtcp-fb -script fb {
                lappend mediaAttrs rtcp-fb [jinglesdp::FbToSdp $id $fb]
            }
            xsearch $pt rtcp-fb-trr-int -script fb {
                lappend mediaAttrs rtcp-fb "$id trr-int [jinglesdp::TrrIntValue $fb]"
            }
        }
        # An m= line with no format is not an offer of anything.
        if {[llength $formats] == 0} { error "description $name has no payload-type" }
        if {$ptime ne ""}    { lappend mediaAttrs ptime $ptime }
        if {$maxptime ne ""} { lappend mediaAttrs maxptime $maxptime }

        # XEP-0167 <bandwidth type='AS'>128</bandwidth> is b=AS:128.
        set bandwidth {}
        xsearch $description bandwidth -script bw {
            set bwtype [xsearch $bw -get @type]
            set bwvalue [string trim [xsearch $bw -get body]]
            if {![regexp {^[A-Za-z0-9!#$%&'*+.^_`{|}~-]{1,32}$} $bwtype]} {
                error "bandwidth type is not a token"
            }
            if {![IsUint $bwvalue 4294967295]} { error "bandwidth is not a number" }
            lappend bandwidth "$bwtype:$bwvalue"
        }

        xsearch $description rtcp-fb -script fb {
            lappend mediaAttrs rtcp-fb [jinglesdp::FbToSdp "*" $fb]
        }
        xsearch $description rtcp-fb-trr-int -script fb {
            lappend mediaAttrs rtcp-fb "* trr-int [jinglesdp::TrrIntValue $fb]"
        }

        xsearch $description rtp-hdrext -script ext {
            lappend mediaAttrs extmap [jinglesdp::HdrextToSdp $ext $opts(-initiator)]
        }
        if {[llength [xsearch $description extmap-allow-mixed]] > 0} {
            lappend mediaAttrs extmap-allow-mixed ""
        }

        # XEP-0339: each ssrc a 32-bit number (RFC 3550), each semantics
        # and parameter name a token (RFC 5576 §4, §5).
        xsearch $description ssrc-group -script sg {
            set sem [xsearch $sg -get @semantics]
            if {![regexp {^[A-Za-z0-9!#$%&'*+.^_`{|}~-]{1,64}$} $sem]} {
                error "ssrc-group semantics is not a token"
            }
            set ssrcs [xsearch $sg source -gather @ssrc]
            foreach ssrc $ssrcs {
                if {![IsUint $ssrc 4294967295]} { error "ssrc-group source is not an ssrc" }
            }
            lappend mediaAttrs ssrc-group "$sem [join $ssrcs { }]"
        }

        xsearch $description source -script src {
            set sid [xsearch $src -get @ssrc]
            if {![IsUint $sid 4294967295]} { error "source ssrc is not an ssrc" }
            xsearch $src parameter -script p {
                set pn [xsearch $p -get @name]
                set pv [xsearch $p -get @value]
                if {![regexp {^[A-Za-z0-9!#$%&'*+.^_`{|}~-]{1,64}$} $pn]} {
                    error "source parameter name is not a token"
                }
                # "- track" (Conversations) is an msid of no stream (RFC
                # 8830). Firefox makes no stream for it, so a page that
                # plays streams stays silent, but does for a track of no
                # msid; no backend needs the track's name.
                if {$pn eq "msid" && [lindex [split $pv " "] 0] eq "-"} continue
                if {$pv eq ""} {
                    lappend mediaAttrs ssrc "$sid $pn"
                } else {
                    lappend mediaAttrs ssrc "$sid $pn:$pv"
                }
            }
        }

        lappend mediaAttrs mid $name
        lappend mediaAttrs [senders_to_sdp $sendersAttr $opts(-initiator)] ""

        # XEP-0507: a video's <category/> names are RFC 4796's a=content:
        # (since 1.3.0), the line a backend's SDP would carry them in.
        if {[xsearch $description -get @media] eq "video"} {
            set cats [::jinglecategory::parse $description]
            if {[llength $cats]} { lappend mediaAttrs content [join $cats ,] }
        }

        if {[llength [xsearch $description rtcp-mux -ns $NS_RTP]] > 0 || $group ne ""} {
            lappend mediaAttrs rtcp-mux ""
        }
        lappend mediaAttrs rtcp "9 IN IP4 0.0.0.0"

        # A candidate we can't express in SDP (non-udp, missing field) is
        # dropped, not fatal: the peer's usable candidates still get through.
        xsearch $transport candidate -script cand {
            if {[catch {jinglesdp::CandidateToSdp $cand} value]} continue
            lappend mediaAttrs candidate $value
        }

        set mediaType [xsearch $description -get @media]
        lappend mediaBlocks [dict create \
            media         $mediaType \
            port          $HARDCODED_MEDIA_PORT \
            protocol      $HARDCODED_MEDIA_PROTOCOL \
            connection    $HARDCODED_CONNECTION \
            bandwidth     $bandwidth \
            formats       $formats \
            attrs         $mediaAttrs]
    }
    # A content is skipped above when it lacks either half; a session with
    # none left has nothing to hand a peer connection, and the caller
    # answers the stanza rather than applying an empty SDP.
    if {[llength $mediaBlocks] == 0} {
        error "no content carries both an RTP description and an ice-udp transport"
    }

    # A group may only name contents of this session (XEP-0338 §3), and
    # the SDP only m-sections it has: a name that is not a content here,
    # or names one skipped above, is left out (an SDP BUNDLE naming a mid
    # that does not exist is refused whole by libwebrtc), and a group left
    # with none is dropped.
    set sessionAttrs {}
    foreach g $groups {
        set semantics [xsearch $g -get @semantics]
        if {![regexp {^[A-Za-z0-9!#$%&'*+.^_`{|}~-]{1,64}$} $semantics]} {
            error "group semantics is not a token"
        }
        set tags {}
        foreach tag [xsearch $g content -gather @name] {
            if {$tag in $used && $tag ni $tags} { lappend tags $tag }
        }
        if {[llength $tags] == 0} continue
        lappend sessionAttrs group "$semantics [join $tags { }]"
    }
    lappend sessionAttrs msid-semantic " WMS my-media-stream"

    set lines {}
    lappend lines "v=0"
    lappend lines "o=$HARDCODED_ORIGIN"
    lappend lines "s=-"
    lappend lines "t=0 0"
    AppendSdpAttrs lines $sessionAttrs

    foreach m $mediaBlocks {
        lappend lines "m=[dict get $m media] [dict get $m port] [dict get $m protocol] [join [dict get $m formats] { }]"
        lappend lines "c=[dict get $m connection]"
        if {[dict exists $m bandwidth]} {
            foreach b [dict get $m bandwidth] { lappend lines "b=$b" }
        }
        AppendSdpAttrs lines [dict get $m attrs]
    }

    # Every value above is the peer's XML, and an attribute keeps a
    # character reference like &#13;&#10; through attribute-value
    # normalisation (XML 1.0 §3.3.3): one such value would start a line
    # of the peer's own -- a second a=fingerprint the DTLS layer takes
    # over the sealed one. No SDP line holds a control character, so any
    # line that does refuses the whole description.
    foreach line $lines {
        if {[regexp {[\x00-\x1f\x7f]} $line]} {
            error "a value carries a control character"
        }
    }

    return [join $lines $LINE_DIVIDER]$LINE_DIVIDER
}

# The m-line block of a data channel content, from its wrapped transport.
proc jinglesdp::DataChannelBlock {name wrapped} {
    variable HARDCODED_MEDIA_PORT
    variable HARDCODED_CONNECTION
    variable DATACHANNEL_PROTOCOL
    variable DATACHANNEL_FORMAT
    variable DEFAULT_SCTP_PORT

    set transport [unwrap_transport $wrapped]
    if {$transport eq ""} { error "webrtc-datachannel transport carries no ice-udp transport" }
    set mediaAttrs {}
    AppendTransportAttrs $transport mediaAttrs
    lappend mediaAttrs mid $name
    set port [xsearch $wrapped -get @sctp-port]
    if {![::tacky::xmpp::isint $port]} { set port $DEFAULT_SCTP_PORT }
    lappend mediaAttrs sctp-port $port
    set maxSize [xsearch $wrapped -get @max-message-size]
    if {[::tacky::xmpp::isint $maxSize]} {
        lappend mediaAttrs max-message-size $maxSize
    }
    xsearch $transport candidate -script cand {
        if {[catch {jinglesdp::CandidateToSdp $cand} value]} continue
        lappend mediaAttrs candidate $value
    }
    return [dict create \
        media      application \
        port       $HARDCODED_MEDIA_PORT \
        protocol   $DATACHANNEL_PROTOCOL \
        connection $HARDCODED_CONNECTION \
        formats    [list $DATACHANNEL_FORMAT] \
        attrs      $mediaAttrs]
}

# The ice-udp transport inside a webrtc-datachannel wrapper; an ice-udp
# transport handed in is returned as it is, anything else is "".
proc jinglesdp::unwrap_transport {transport} {
    variable NS_ICE_UDP
    variable NS_DATACHANNEL
    if {$transport eq ""} { return "" }
    if {[dict get $transport ns] eq $NS_ICE_UDP} { return $transport }
    if {[dict get $transport ns] ne $NS_DATACHANNEL} { return "" }
    return [xsearch $transport transport -ns $NS_ICE_UDP -get node]
}

# An ice-udp transport (with or without candidates) in the wrapper.
proc jinglesdp::wrap_transport {transport {sctpPort ""} {maxMessageSize ""}} {
    variable NS_DATACHANNEL
    set opts {}
    if {$sctpPort ne ""} { lappend opts -sctp-port $sctpPort }
    if {$maxMessageSize ne ""} { lappend opts -max-message-size $maxMessageSize }
    j transport -ns $NS_DATACHANNEL {*}$opts {
        j #as-is $transport
    }
}

proc jinglesdp::AppendSdpAttrs {linesVar mm} {
    upvar 1 $linesVar lines
    foreach {k v} $mm {
        if {$v eq ""} {
            lappend lines "a=$k"
        } else {
            lappend lines "a=$k:$v"
        }
    }
}

proc jinglesdp::AppendTransportAttrs {transport mmVar} {
    variable NS_DTLS
    variable NS_ICE_OPTION
    variable ICE_OPTION_WELL_KNOWN
    variable HARDCODED_ICE_OPTIONS
    upvar 1 $mmVar mm

    set ufrag [xsearch $transport -get @ufrag]
    set pwd [xsearch $transport -get @pwd]
    if {$ufrag eq ""} { error "transport missing ufrag" }
    if {$pwd eq ""}   { error "transport missing pwd" }
    # ice-char only (RFC 8839 §5.4): ALPHA / DIGIT / "+" / "/".
    if {![regexp {^[A-Za-z0-9+/]{1,255}$} $ufrag]} { error "transport ufrag is not ice-chars" }
    if {![regexp {^[A-Za-z0-9+/]{1,255}$} $pwd]}   { error "transport pwd is not ice-chars" }
    lappend mm ice-ufrag $ufrag
    lappend mm ice-pwd $pwd

    set iceOptions {}
    foreach c [xsearch $transport * -ns $NS_ICE_OPTION -gather node] {
        set name [dict get $c tag]
        if {[lsearch -exact $ICE_OPTION_WELL_KNOWN $name] >= 0} {
            lappend iceOptions $name
        }
    }
    if {[llength $iceOptions] == 0} { set iceOptions $HARDCODED_ICE_OPTIONS }
    lappend mm ice-options [join $iceOptions { }]

    set fp [xsearch $transport fingerprint -ns $NS_DTLS -get node]
    if {$fp ne ""} {
        set hash [xsearch $fp -get @hash]
        set body [xsearch $fp -get body]
        if {$hash eq "" || $body eq ""} { error "DTLS-SRTP missing hash" }
        # RFC 8122 §5: a hash-function token and upper-hex pairs joined
        # by colons (either case taken).
        if {![regexp {^[A-Za-z0-9-]{1,32}$} $hash]} { error "DTLS-SRTP hash is not a token" }
        if {![regexp {^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2})*$} $body]} {
            error "DTLS-SRTP fingerprint is not colon-separated hex"
        }
        lappend mm fingerprint "$hash $body"
        set setup [xsearch $fp -get @setup]
        if {$setup ne ""} {
            if {$setup ni {active passive actpass holdconn}} { error "DTLS-SRTP setup '$setup' is not a role" }
            lappend mm setup $setup
        }
    }
}

proc jinglesdp::PayloadTypeToSdp {pt} {
    set id [xsearch $pt -get @id]
    set name [xsearch $pt -get @name]
    set clock [xsearch $pt -get @clockrate]
    set channels [xsearch $pt -get @channels]
    if {$name eq ""} { error "payload-type missing name" }
    # The peer's numbers are checked before they are compared: `==` on a
    # word falls back to a string compare and would let junk into the SDP.
    if {$clock ne "" && ![::tacky::xmpp::isint $clock]} {
        error "payload-type $id clockrate is not a number"
    }
    if {$channels ne "" && (![::tacky::xmpp::isint $channels] || $channels < 1)} {
        error "payload-type $id channels is not a count"
    }
    if {$channels eq "" || $channels == 1} {
        return "$id $name/$clock"
    } else {
        return "$id $name/$clock/$channels"
    }
}

proc jinglesdp::FbToSdp {id fb} {
    set type [xsearch $fb -get @type]
    set sub [xsearch $fb -get @subtype]
    if {$type eq ""} { error "rtcp-fb missing type" }
    if {$sub eq ""} {
        return "$id $type"
    } else {
        return "$id $type $sub"
    }
}

# The <parameter/>s of a payload-type as an fmtp line. A parameter with no
# name is a format-specific value that is not a list of pairs (RFC 4733's
# telephone-event `0-16`, RFC 2198's RED `111/111`), and is the whole fmtp:
# libtacky before 1.5 wrote it so, against XEP-0167's schema. A named one
# with no value is a bare flag.
proc jinglesdp::ParamsToFmtp {id params} {
    if {[llength $params] == 1} {
        set p [lindex $params 0]
        set name [xsearch $p -get @name]
        set value [xsearch $p -get @value]
        if {$name eq ""} {
            if {$value eq ""} { error "fmtp parameter missing name and value" }
            if {[string match {*[; ]*} $value]} { error "fmtp value is not one word" }
            return "$id $value"
        }
    }
    set parts {}
    foreach p $params {
        set name [xsearch $p -get @name]
        set value [xsearch $p -get @value]
        # A pair list: a name that is not a token, or a value with the
        # separator in it, would change which pairs the peer reads.
        if {![regexp {^[A-Za-z0-9!#$%&'*+.^_`{|}~-]{1,64}$} $name]} {
            error "fmtp parameter name is not a token"
        }
        if {[string match {*[; ]*} $value]} { error "fmtp parameter value is not one word" }
        if {$value eq ""} {
            lappend parts $name
        } else {
            lappend parts "$name=$value"
        }
    }
    return "$id [join $parts {;}]"
}

# The fmtp a RED payload-type (RFC 2198) of an audio description has when it
# came without one, by payload id: nobody can say it in Jingle
# (FmtpToParams), and libwebrtc takes RED for nothing without it. It is what
# libwebrtc writes itself: the voice codec RED wraps, the first of its clock
# rate and channels, twice.
proc jinglesdp::RedFmtps {description} {
    if {[xsearch $description -get @media] ne "audio"} { return {} }
    set reds {}
    set voices {}
    xsearch $description payload-type -script pt {
        set form [list [xsearch $pt -get @clockrate] [xsearch $pt -get @channels]]
        switch -- [string tolower [xsearch $pt -get @name]] {
            red { dict set reds [xsearch $pt -get @id] $form }
            cn - telephone-event {}
            default {
                if {![dict exists $voices $form]} { dict set voices $form [xsearch $pt -get @id] }
            }
        }
    }
    set out {}
    dict for {id form} $reds {
        if {![dict exists $voices $form]} continue
        set voice [dict get $voices $form]
        dict set out $id $voice/$voice
    }
    return $out
}

# The inverse: an fmtp value (after the payload id) as <parameter/>s, each
# with the name and the value XEP-0167's schema requires: Psi refuses the
# whole session for one that lacks either (issue #133). So a value that is no
# list of pairs is left out, as Conversations and Movim leave it: a RED's is
# told from its description (RedFmtps), a telephone-event's says little beside
# the default 0-15 (RFC 4733 2.4.1). Pairs are `;` separated, each split at
# its first `=` only, so a value that holds one -- H.264's
# sprop-parameter-sets is base64 -- survives whole; a bare flag among them has
# an empty value.
proc jinglesdp::FmtpToParams {rest} {
    variable NS_RTP
    set rest [string trim $rest]
    if {$rest eq ""} { return {} }
    if {[string first = $rest] < 0 && [string first ";" $rest] < 0} {
        return {}
    }
    set params {}
    foreach pair [split $rest ";"] {
        set pair [string trim $pair]
        if {$pair eq ""} continue
        set eq [string first = $pair]
        if {$eq < 0} {
            lappend params [j parameter -ns $NS_RTP -name $pair -value ""]
            continue
        }
        set name [string trim [string range $pair 0 [expr {$eq - 1}]]]
        if {$name eq ""} continue
        lappend params [j parameter -ns $NS_RTP -name $name \
            -value [string trim [string range $pair [expr {$eq + 1}] end]]]
    }
    return $params
}

# One <rtp-hdrext/> (XEP-0294) as the value of an a=extmap line (RFC 8285
# §7): `id[/direction] uri[ attributes]`. The direction is the senders
# attribute seen from the SDP's author, as a content's is; the extension
# attributes are the <parameter/>s, a=b pairs or bare names.
proc jinglesdp::HdrextToSdp {ext initiator} {
    set extId [xsearch $ext -get @id]
    set uri [xsearch $ext -get @uri]
    if {$extId eq "" || $uri eq ""} {
        error "rtp-hdrext missing id or uri"
    }
    # 1-14 one-byte, up to 255 two-byte (RFC 8285 §4), and 4096-4351 for
    # the answerer to pick from (RFC 8285 §5).
    if {![IsUint $extId 4351] || $extId < 1 || ($extId > 255 && $extId < 4096)} {
        error "rtp-hdrext id is not an extension id"
    }
    # A space would add words; a line break is the control-character
    # net's to refuse, at the end of to_sdp.
    if {[regexp {[ \t]} $uri]} { error "rtp-hdrext uri is not one word" }
    set senders [xsearch $ext -get @senders]
    if {$senders ni {"" both initiator responder none}} {
        error "rtp-hdrext senders '$senders' is not known"
    }
    set head $extId
    if {$senders ni {"" both}} {
        append head / [senders_to_sdp $senders $initiator]
    }
    set words [list $head $uri]
    xsearch $ext parameter -script p {
        set pn [xsearch $p -get @name]
        set pv [xsearch $p -get @value]
        if {$pn eq "" || [regexp {[ \t=]} $pn] || [regexp {[ \t]} $pv]} {
            error "rtp-hdrext parameter is not one word"
        }
        lappend words [if {$pv eq ""} {string cat $pn} else {string cat "$pn=$pv"}]
    }
    return [join $words " "]
}

# The inverse, or "" for a line that is not one: the direction form
# becomes senders, and every word after the URI a <parameter/>.
proc jinglesdp::SdpToHdrext {value initiator} {
    variable NS_RTP_HDREXT
    set words [regexp -all -inline {\S+} $value]
    if {[llength $words] < 2} { return "" }
    lassign $words head uri
    set dir ""
    if {![regexp {^([0-9]+)(?:/(sendrecv|sendonly|recvonly|inactive))?$} $head -> extId dir]} {
        return ""
    }
    set opts [list -id $extId -uri $uri]
    if {$dir ne ""} {
        set senders [senders_from_mm [list $dir ""] $initiator]
        if {$senders ne "both"} { lappend opts -senders $senders }
    }
    set params {}
    foreach w [lrange $words 2 end] {
        set eq [string first = $w]
        if {$eq < 0} {
            lappend params [j parameter -ns $NS_RTP_HDREXT -name $w]
        } else {
            lappend params [j parameter -ns $NS_RTP_HDREXT \
                -name [string range $w 0 [expr {$eq - 1}]] \
                -value [string range $w [expr {$eq + 1}] end]]
        }
    }
    return [j rtp-hdrext -ns $NS_RTP_HDREXT {*}$opts {
        foreach p $params { j #as-is $p }
    }]
}

proc jinglesdp::CandidateToSdp {cand} {
    set foundation [xsearch $cand -get @foundation]
    set component [xsearch $cand -get @component]
    set protocol [string tolower [xsearch $cand -get @protocol]]
    set priority [xsearch $cand -get @priority]
    set ip [xsearch $cand -get @ip]
    set port [xsearch $cand -get @port]
    foreach var {foundation component protocol priority ip port} {
        if {[set $var] eq ""} { error "candidate missing $var" }
    }
    if {$protocol ne "udp"} {
        error "'$protocol' is not a supported protocol"
    }
    # Each field becomes a word of an SDP line, so each is held to the
    # grammar of that word (RFC 8839 §5.1): a value with a space or a
    # line break in it would add words or lines of the peer's choosing.
    if {![regexp {^[A-Za-z0-9+/]{1,32}$} $foundation]} { error "candidate foundation is not ice-chars" }
    if {![IsUint $component 256] || $component < 1} { error "candidate component is not 1-256" }
    if {![IsUint $priority 4294967295]} { error "candidate priority is not a 32-bit number" }
    if {![IsAddress $ip]} { error "candidate ip is not an address" }
    if {![IsUint $port 65535]} { error "candidate port is not a port" }
    set extra {}
    set type [xsearch $cand -get @type]
    if {$type ne ""} {
        if {$type ni {host srflx prflx relay}} { error "candidate type '$type' is not known" }
        lappend extra typ $type
    }
    set relAddr [xsearch $cand -get @rel-addr]
    if {$relAddr ne ""} {
        if {![IsAddress $relAddr]} { error "candidate rel-addr is not an address" }
        lappend extra raddr $relAddr
    }
    set relPort [xsearch $cand -get @rel-port]
    if {$relPort ne ""} {
        if {![IsUint $relPort 65535]} { error "candidate rel-port is not a port" }
        lappend extra rport $relPort
    }
    set generation [xsearch $cand -get @generation]
    if {$generation ne ""} {
        if {![IsUint $generation 4294967295]} { error "candidate generation is not a number" }
        lappend extra generation $generation
    }
    return "$foundation $component $protocol $priority $ip $port [join $extra { }]"
}

# A decimal number from 0 to $max, digits only (no sign, space or 0x).
# The value of an <rtcp-fb-trr-int/> (XEP-0293 Table 2: milliseconds,
# 0..MAXUINT), an error for anything else, so a word in it never reaches
# the a=rtcp-fb line.
proc jinglesdp::TrrIntValue {fb} {
    set v [xsearch $fb -get @value]
    if {![IsUint $v 4294967295]} { error "rtcp-fb-trr-int value is not a number" }
    return $v
}

proc jinglesdp::IsUint {v max} {
    expr {[regexp {^[0-9]{1,10}$} $v] && $v <= $max}
}

# An IPv4 or IPv6 literal, or an mDNS name (<label>.local): nothing that
# could end a word or a line, and no other host name, which the ICE agent
# would look up and so tell the resolver whom the call is with.
proc jinglesdp::IsAddress {v} {
    if {[regexp {^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$} $v -> a b c d]} {
        foreach x [list $a $b $c $d] { if {[scan $x %d] > 255} { return 0 } }
        return 1
    }
    if {[string first : $v] >= 0} {
        return [expr {[string length $v] <= 45 && [regexp {^[0-9A-Fa-f:.]+$} $v]}]
    }
    regexp -nocase {^[a-z0-9-]{1,63}\.local$} $v
}

# --- from_sdp: SDP string -> jingle stanza --------------------------------

proc jinglesdp::from_sdp {sdp args} {
    variable NS_JINGLE
    variable NS_GROUPING

    array set opts {-creator initiator -initiator 1}
    array set opts $args

    set parsed [ParseSdp $sdp]
    set sessionAttrs [dict get $parsed attrs]
    # A rejected m-section describes nothing to send or receive: no
    # content comes of it, nor a group word.
    set mediaList [Live $parsed]

    # Every a=group line (RFC 5888 allows several: BUNDLE beside LS),
    # each naming only the mids this SDP has.
    set mids {}
    foreach media $mediaList {
        lappend mids [mm_first [dict get $media attrs] mid [dict get $media media]]
    }
    set groupList {}
    foreach groupVal [mm_get_all $sessionAttrs group] {
        set parts [regexp -all -inline {\S+} $groupVal]
        if {[llength $parts] < 2} continue
        set tags {}
        foreach t [lrange $parts 1 end] {
            if {$t in $mids && $t ni $tags} { lappend tags $t }
        }
        if {[llength $tags]} { lappend groupList [lindex $parts 0] $tags }
    }

    j jingle -ns $NS_JINGLE {
        foreach {groupSem groupTags} $groupList {
            j group -ns $NS_GROUPING -semantics $groupSem {
                foreach name $groupTags {
                    j content -ns $NS_GROUPING -name $name
                }
            }
        }
        foreach media $mediaList {
            j #as-is [BuildContent $media $sessionAttrs \
                $opts(-creator) $opts(-initiator)]
        }
    }
}

# The m-sections of an SDP that are not rejected, as ParseSdp has them, in
# order ("Live").
proc jinglesdp::live_media {sdp} {
    return [Live [ParseSdp $sdp]]
}

# For each m-section of a parsed SDP, in order, 1 when it is rejected.
# Port zero says so (RFC 3264 §6), but not beside a=bundle-only (RFC 8843
# §6), which offers the section on the transport of its BUNDLE group and on
# no other: Firefox writes every section but the first so under max-bundle.
# Without a group that has a section with a port it has no transport, and
# is rejected after all.
proc jinglesdp::Rejected {parsed} {
    set tags [BundleTags $parsed]
    set out {}
    foreach media [dict get $parsed media] {
        set attrs [dict get $media attrs]
        lappend out [expr {[dict get $media port] eq "0" && !([mm_has $attrs bundle-only]
            && [dict exists $tags [mm_first $attrs mid [dict get $media media]]])}]
    }
    return $out
}

# mid -> the m-section whose transport it shares: the first of its BUNDLE
# group with a port. A group with none names nobody.
proc jinglesdp::BundleTags {parsed} {
    set byMid {}
    foreach media [dict get $parsed media] {
        dict set byMid [mm_first [dict get $media attrs] mid [dict get $media media]] $media
    }
    set out {}
    foreach group [mm_get_all [dict get $parsed attrs] group] {
        set mids [lassign [regexp -all -inline {\S+} $group] semantics]
        if {$semantics ne "BUNDLE"} continue
        foreach tag $mids {
            if {![dict exists $byMid $tag] || [dict get $byMid $tag port] eq "0"} continue
            foreach mid $mids { dict set out $mid [dict get $byMid $tag] }
            break
        }
    }
    return $out
}

# The m-sections that are not rejected. One in a BUNDLE group may leave
# the transport's attributes to the group's first (in an offer when it
# is bundle-only, in an answer always: RFC 8843); a content is read by itself, so it gets them here. The
# candidates stay with the first, whose transport it is.
proc jinglesdp::Live {parsed} {
    set tags [BundleTags $parsed]
    set out {}
    foreach media [dict get $parsed media] rejected [Rejected $parsed] {
        if {$rejected} continue
        set attrs [dict get $media attrs]
        set mid [mm_first $attrs mid [dict get $media media]]
        if {[dict exists $tags $mid] && ![mm_has $attrs ice-ufrag]} {
            set shared [dict get $tags $mid attrs]
            foreach key {ice-ufrag ice-pwd ice-options fingerprint setup rtcp-mux} {
                if {[mm_has $attrs $key] || ![mm_has $shared $key]} continue
                lappend attrs $key [mm_first $shared $key]
            }
            dict set media attrs $attrs
        }
        lappend out $media
    }
    return $out
}

# Parse a raw SDP string into {attrs {} media {{...} {...}}} with each media
# block carrying its own media/port/protocol/formats/connection/attrs.
proc jinglesdp::ParseSdp {sdp} {
    set sessionAttrs {}
    set media {}
    set curMedia ""
    set curAttrs {}

    foreach rawLine [split $sdp "\n"] {
        set line [string trimright $rawLine "\r"]
        if {[string length $line] < 2 || [string index $line 1] ne "="} continue
        set key [string index $line 0]
        set value [string range $line 2 end]
        switch -- $key {
            c {
                if {$curMedia eq ""} continue
                dict set curMedia connection $value
            }
            b {
                if {$curMedia eq ""} continue
                dict lappend curMedia bandwidth $value
            }
            a {
                set pair [split $value ":"]
                set k [lindex $pair 0]
                if {[llength $pair] >= 2} {
                    set v [join [lrange $pair 1 end] ":"]
                } else {
                    set v ""
                }
                if {$curMedia eq ""} {
                    lappend sessionAttrs $k $v
                } else {
                    lappend curAttrs $k $v
                }
            }
            m {
                if {$curMedia ne ""} {
                    dict set curMedia attrs $curAttrs
                    lappend media $curMedia
                }
                set parts [split $value " "]
                set curMedia [dict create \
                    media [lindex $parts 0] \
                    port [lindex $parts 1] \
                    protocol [lindex $parts 2] \
                    formats [lrange $parts 3 end] \
                    connection "" \
                    bandwidth {} \
                    attrs {}]
                set curAttrs {}
            }
        }
    }
    if {$curMedia ne ""} {
        dict set curMedia attrs $curAttrs
        lappend media $curMedia
    }
    return [dict create attrs $sessionAttrs media $media]
}

# Build a <content> node from one parsed media block.
proc jinglesdp::BuildContent {media sessionAttrs creator initiator} {
    variable NS_JINGLE

    set mediaAttrs [dict get $media attrs]
    set name [mm_first $mediaAttrs mid [dict get $media media]]

    # A data channel m-line: the wrapped transport and no description (the
    # caller's XEP-0234 description goes beside it); senders is the
    # caller's too, since the SDP does not say who sends a file.
    if {[dict get $media media] eq "application"} {
        set wrapped [wrap_transport [BuildTransport $media $sessionAttrs] \
            [mm_first $mediaAttrs sctp-port] [mm_first $mediaAttrs max-message-size]]
        return [j content -ns $NS_JINGLE -creator $creator -name $name {
            j #as-is $wrapped
        }]
    }

    set senders [senders_from_mm $mediaAttrs $initiator]

    set sendersOpts {}
    if {$senders ne "both"} { lappend sendersOpts -senders $senders }

    j content -ns $NS_JINGLE -creator $creator -name $name {*}$sendersOpts {
        j #as-is [BuildDescription $media $sessionAttrs $initiator]
        j #as-is [BuildTransport $media $sessionAttrs]
    }
}

# Build the <description xmlns='...rtp:1'> child. $initiator is the
# SDP's author being the initiator, as for the content's senders.
proc jinglesdp::BuildDescription {media sessionAttrs initiator} {
    variable NS_RTP
    variable NS_RTP_HDREXT
    variable NS_RTP_FEEDBACK
    variable NS_RTP_SSMA

    set mediaAttrs [dict get $media attrs]

    # Collect rtcp-fb by payload id (or "*" for description-level)
    set fbMap {}
    foreach val [mm_get_all $mediaAttrs rtcp-fb] {
        set parts [split $val " "]
        if {[llength $parts] < 2} continue
        set id [lindex $parts 0]
        set type [lindex $parts 1]
        set sub [if {[llength $parts] >= 3} {lindex $parts 2}]
        if {$type eq "trr-int" && $sub ne ""} {
            set fb [j rtcp-fb-trr-int -ns $NS_RTP_FEEDBACK -value $sub]
        } else {
            if {$sub eq ""} {
                set fb [j rtcp-fb -ns $NS_RTP_FEEDBACK -type $type]
            } else {
                set fb [j rtcp-fb -ns $NS_RTP_FEEDBACK -type $type -subtype $sub]
            }
        }
        dict lappend fbMap $id $fb
    }

    # Collect fmtp parameters per payload id
    set fmtpMap {}
    foreach val [mm_get_all $mediaAttrs fmtp] {
        set sp [split $val " "]
        if {[llength $sp] < 2} continue
        set id [lindex $sp 0]
        dict set fmtpMap $id [FmtpToParams [join [lrange $sp 1 end] " "]]
    }

    # XEP-0339 sources, built here for the same reason the fmtp parameters
    # are: `j` inside a body appends to that body and returns nothing, so a
    # node that is to be inserted with #as-is has to be made outside it.
    # Browsers put `a=ssrc:N msid:...` and `cname:...` in every offer, and
    # this is what made from_sdp fail on the first real one.
    set sourceMap {}
    set sourceOrder {}
    foreach val [mm_get_all $mediaAttrs ssrc] {
        set sp [split $val " "]
        if {[llength $sp] < 2} continue
        set sid [lindex $sp 0]
        # An ssrc is a 32-bit number (RFC 3550); a line that names
        # anything else describes no source.
        if {![IsUint $sid 4294967295]} continue
        set rest [join [lrange $sp 1 end] " "]
        set kv [split $rest ":"]
        set pn [lindex $kv 0]
        if {$pn eq ""} continue
        set pv [if {[llength $kv] >= 2} {join [lrange $kv 1 end] ":"}]
        if {![dict exists $sourceMap $sid]} {
            lappend sourceOrder $sid
            dict set sourceMap $sid {}
        }
        if {$pv eq ""} {
            set p [j parameter -ns $NS_RTP_SSMA -name $pn]
        } else {
            set p [j parameter -ns $NS_RTP_SSMA -name $pn -value $pv]
        }
        dict lappend sourceMap $sid $p
    }

    # The section's ptime and maxptime hold for each of its payload-types.
    set ptimeOpts {}
    foreach attr {ptime maxptime} {
        set v [mm_first $mediaAttrs $attr]
        if {[IsUint $v 65535] && $v > 0} { lappend ptimeOpts -$attr $v }
    }
    set bandwidth {}
    foreach b [dict get $media bandwidth] {
        if {[regexp {^([A-Za-z0-9-]+):([0-9]+)$} $b -> bwtype bwvalue]} {
            lappend bandwidth $bwtype $bwvalue
        }
    }

    set hdrexts {}
    foreach extval [mm_get_all $mediaAttrs extmap] {
        set ext [SdpToHdrext $extval $initiator]
        if {$ext ne ""} { lappend hdrexts $ext }
    }

    # RFC 4796's a=content: on a video section is XEP-0507's <category/>
    # (since 1.3.0): an SDP peer's slides land in CallRow.category as a
    # Jingle peer's do. Unknown names are left out.
    set categories {}
    if {[dict get $media media] eq "video"} {
        set names {}
        foreach v [mm_get_all $mediaAttrs content] {
            foreach n [::jinglecategory::parse_sdp_attr "a=content:$v"] {
                if {$n ni $names} { lappend names $n }
            }
        }
        set categories [::jinglecategory::nodes $names]
    }

    j description -ns $NS_RTP -media [dict get $media media] {
        foreach c $categories { j #as-is $c }
        foreach {bwtype bwvalue} $bandwidth {
            j bandwidth -ns $NS_RTP -type $bwtype -body $bwvalue
        }
        if {[dict exists $fbMap "*"]} {
            foreach fb [dict get $fbMap "*"] { j #as-is $fb }
        }

        foreach rtpmap [mm_get_all $mediaAttrs rtpmap] {
            set pair [split $rtpmap " "]
            if {[llength $pair] < 2} continue
            set id [lindex $pair 0]
            set sp [split [lindex $pair 1] "/"]
            if {[llength $sp] < 2} continue
            set ptName [lindex $sp 0]
            set clock [lindex $sp 1]
            set channels [expr {[llength $sp] >= 3 ? [lindex $sp 2] : 1}]
            set chanOpt {}
            if {$channels != 1} { set chanOpt [list -channels $channels] }
            j payload-type -id $id -name $ptName -clockrate $clock {*}$chanOpt {*}$ptimeOpts {
                if {[dict exists $fmtpMap $id]} {
                    foreach p [dict get $fmtpMap $id] { j #as-is $p }
                }
                if {[dict exists $fbMap $id]} {
                    foreach fb [dict get $fbMap $id] { j #as-is $fb }
                }
            }
        }

        foreach ext $hdrexts { j #as-is $ext }
        # RFC 8285 §6 lets extmap-allow-mixed stand at the session level,
        # where it holds for every m-section; XEP-0294 has it per
        # description only, so a session-level one lands in each.
        if {[mm_has $mediaAttrs extmap-allow-mixed]
                || [mm_has $sessionAttrs extmap-allow-mixed]} {
            j extmap-allow-mixed -ns $NS_RTP_HDREXT
        }

        foreach val [mm_get_all $mediaAttrs ssrc-group] {
            set sp [split $val " "]
            if {[llength $sp] < 2} continue
            set ssrcs [lrange $sp 1 end]
            if {[llength [lmap x $ssrcs { if {[IsUint $x 4294967295]} continue; set x }]]} continue
            j ssrc-group -ns $NS_RTP_SSMA -semantics [lindex $sp 0] {
                foreach ssrc $ssrcs {
                    j source -ns $NS_RTP_SSMA -ssrc $ssrc
                }
            }
        }

        foreach sid $sourceOrder {
            j source -ns $NS_RTP_SSMA -ssrc $sid {
                foreach p [dict get $sourceMap $sid] { j #as-is $p }
            }
        }

        if {[mm_has $mediaAttrs rtcp-mux]} {
            j rtcp-mux -ns $NS_RTP
        }
    }
}

# Build the <transport xmlns='...ice-udp:1'> child.
proc jinglesdp::BuildTransport {media sessionAttrs} {
    variable NS_ICE_UDP
    variable NS_DTLS
    variable NS_ICE_OPTION
    variable ICE_OPTION_WELL_KNOWN

    set mediaAttrs [dict get $media attrs]
    set ufrag [mm_first $mediaAttrs ice-ufrag]
    set pwd [mm_first $mediaAttrs ice-pwd]
    set fpRaw [mm_first $mediaAttrs fingerprint [mm_first $sessionAttrs fingerprint]]
    set setupVal [mm_first $mediaAttrs setup [mm_first $sessionAttrs setup]]
    set iceOptions [mm_first $mediaAttrs ice-options]

    set tOpts {}
    if {$ufrag ne ""} { lappend tOpts -ufrag $ufrag }
    if {$pwd ne ""}   { lappend tOpts -pwd $pwd }

    # XEP-0320: the fingerprint is what DTLS is verified against, and an
    # SDP without a=setup (RFC 8842 §5 lets the offerer's default to
    # actpass) still has one, so it goes out with no setup rather than
    # not at all.
    set setupOpts {}
    if {$setupVal ne ""} { set setupOpts [list -setup $setupVal] }
    j transport -ns $NS_ICE_UDP {*}$tOpts {
        if {$fpRaw ne ""} {
            set sp [split $fpRaw " "]
            if {[llength $sp] >= 2} {
                set hash [lindex $sp 0]
                set body [join [lrange $sp 1 end] " "]
                j fingerprint -ns $NS_DTLS -hash $hash {*}$setupOpts -body $body
            }
        }
        if {$iceOptions ne ""} {
            foreach opt [split $iceOptions " "] {
                if {[lsearch -exact $ICE_OPTION_WELL_KNOWN $opt] < 0} continue
                j $opt -ns $NS_ICE_OPTION
            }
        }
        foreach val [mm_get_all $mediaAttrs candidate] {
            set cand [BuildCandidate $val]
            if {$cand ne ""} { j #as-is $cand }
        }
    }
}

# One a=candidate value (without the "candidate:" prefix) as a XEP-0176
# <candidate/>, or "" for one that is not usable there. XEP-0176 defines
# only udp (§5.3, `protocol`), and an ICE-TCP candidate (RFC 6544) needs a
# tcptype that the Jingle element has no attribute for, so a tcp candidate
# the backend gathers is not sent: a peer could not use it. generation and
# network are required attributes; a backend that writes no generation or
# network-id extension gets 0 for each, the first generation and the
# first interface, as libwebrtc's own SDP would say.
proc jinglesdp::BuildCandidate {value} {
    variable NS_ICE_UDP
    variable _candidateCounter

    set parts [split $value " "]
    if {[llength $parts] < 6} { return "" }
    if {[string tolower [lindex $parts 2]] ne "udp"} { return "" }
    set extraOpts {}
    set generation 0
    set network 0
    set extra [lrange $parts 6 end]
    for {set i 0} {$i < [llength $extra] - 1} {incr i 2} {
        set k [lindex $extra $i]
        set v [lindex $extra [expr {$i+1}]]
        switch -- $k {
            typ        { lappend extraOpts -type $v }
            raddr      { lappend extraOpts -rel-addr $v }
            rport      { lappend extraOpts -rel-port $v }
            generation { set generation $v }
            network-id { set network $v }
        }
    }
    lappend extraOpts -generation $generation -network $network
    j candidate -ns $NS_ICE_UDP \
        -foundation [lindex $parts 0] \
        -component [lindex $parts 1] \
        -protocol [string tolower [lindex $parts 2]] \
        -priority [lindex $parts 3] \
        -ip [lindex $parts 4] \
        -port [lindex $parts 5] \
        -id "cand[incr _candidateCounter]" \
        {*}$extraOpts
}
