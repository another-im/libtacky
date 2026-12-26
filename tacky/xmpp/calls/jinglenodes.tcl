# Jingle nodes and SDP, taken apart and put together: what calls.tcl and the
# other users of Jingle (jinglefile.tcl, the drivers of Matrix and mail calls,
# s5b.tcl, webxdc.tcl, muxvoice.tcl) share. Procs with no state of their own,
# not methods, so that any type can call them; the namespaces they need are
# ::tacky_jingle's. calls.tcl sources this file, before its type.

namespace eval ::tacky_jingle {
    variable NS_JINGLE        urn:xmpp:jingle:1
    variable NS_JINGLE_ERRORS urn:xmpp:jingle:errors:1
    variable NS_JMI           urn:xmpp:jingle-message:0
    variable NS_RTP           urn:xmpp:jingle:apps:rtp:1
    variable NS_RTP_INFO      urn:xmpp:jingle:apps:rtp:info:1
    variable NS_ICE_UDP       urn:xmpp:jingle:transports:ice-udp:1
    variable NS_DTLS          urn:xmpp:jingle:apps:dtls:0
    variable NS_MUJI          urn:xmpp:jingle:muji:0
    # The draft's namespace, typo included: it is what is on the wire.
    variable NS_OMEMO_DTLS    http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification
    # Ours: the SAS commitment, a gateway's SAS, a shared screen beside the
    # camera (calls.tcl's header, "The SAS commitment", "A gateway's SAS";
    # "Two videos").
    variable NS_SAS_COMMIT    https://ns.another.im/jingle/sas-commit/0
    variable NS_GW_SAS        https://ns.another.im/jingle/gateway-sas/0
    variable NS_TWO_VIDEOS    https://ns.another.im/jingle/two-videos/0
    variable ERRORS {
        out-of-order     {unexpected-request wait}
        tie-break        {conflict cancel}
        unknown-session  {item-not-found cancel}
        unsupported-info {feature-not-implemented modify}
    }
}

# The <content/>s of a jingle node in their order: name node name node ...,
# a name "" where one has none.
proc jingle_contents {jingle} {
    set out {}
    foreach c [dict getdef $jingle children {}] {
        if {[dict get $c tag] eq "content"} { lappend out [dict getdef $c attrs name ""] $c }
    }
    return $out
}

# $jingle with SCRIPT run in the caller for each of its <content/>s, in the
# variable VAR: what the script leaves there is the content now, `continue`
# takes it out. The other children stay as they are.
proc jingle_map_contents {jingle var script} {
    upvar 1 $var content
    set out {}
    foreach child [dict get $jingle children] {
        if {[dict get $child tag] eq "content"} {
            set content $child
            switch -- [catch {uplevel 1 $script} result opts] {
                0 {}
                4 continue
                default {
                    dict incr opts -level
                    return -options $opts $result
                }
            }
            set child $content
        }
        lappend out $child
    }
    dict set jingle children $out
    return $jingle
}

# An error for $verb when no media backend is open: the one asked for would
# not open at startup (tacky/xmpp/calls/media.tcl), and a call started or
# answered now could only fail later, at its first peer connection.
proc calls_require_media {verb} {
    if {[::tacky::media backend] ne ""} return
    set st [::tacky::media status]
    set why [dict get $st reason]
    if {[dict get $st requested] ne ""} {
        set why "[dict get $st requested]: $why"
    }
    error "$verb: calls are unavailable, no media backend is open ($why)"
}

# The type of the first gateway identity among a disco#info's (dicts with
# category and type): `telegram` for tackygram, `gateway` for one that names
# no type; "" when none is a gateway.
proc calls_gateway_type {identities} {
    foreach id $identities {
        if {[dict getdef $id category ""] ne "gateway"} continue
        set type [dict getdef $id type ""]
        return [if {$type eq ""} {string cat gateway} else {string cat $type}]
    }
    return ""
}

# Whether the error $stanza is a domain's own word that it answers no
# disco#info, not another's that it could not be asked.
proc calls_domain_refused {stanza} {
    foreach condition {service-unavailable feature-not-implemented item-not-found not-allowed} {
        if {[llength [xsearch $stanza error $condition]]} {
            return [expr {[xsearch $stanza error -get @type] eq "cancel"}]
        }
    }
    return 0
}

# The restart transports $more (content name -> ice-udp transport) over
# those held, $held: new credentials replace a content's, more candidates
# under the same ones join them.
proc calls_join_restarts {held more} {
    dict for {name t} $more {
        if {[dict exists $held $name]
                && [xsearch [dict get $held $name] -get @ufrag] eq [xsearch $t -get @ufrag]} {
            set old [dict get $held $name]
            dict set old children [concat [dict get $old children] [dict get $t children]]
            dict set held $name $old
        } else {
            dict set held $name $t
        }
    }
    return $held
}

# The disco features calls may claim on a backend with capabilities $caps
# (tacky::media capabilities), the way jinglefile claims its data channel
# only when the backend has one: Jingle itself always (a file goes over
# IBB with no media at all); RTP, audio, JMI, DTLS-SRTP and ICE-UDP only
# when the backend carries an audio call;
# video only when it carries a video one too. DTLS and ICE-UDP are also
# what a data channel runs on.
proc calls_features {caps} {
    set has [list apply {{caps flag} {
        expr {[dict exists $caps $flag] && [dict get $caps $flag]}
    }} $caps]
    set out [list urn:xmpp:jingle:1]
    if {[{*}$has audioCalls]} {
        lappend out urn:xmpp:jingle:apps:rtp:1 urn:xmpp:jingle:apps:rtp:audio \
            urn:xmpp:jingle-message:0
        if {[{*}$has videoCalls]} { lappend out urn:xmpp:jingle:apps:rtp:video }
        if {[{*}$has twoVideos]} { lappend out https://ns.another.im/jingle/two-videos/0 }
        # What jinglesdp maps both ways on every RTP description, each a
        # MUST to advertise when supported: rtcp-fb and trr-int (XEP-0293
        # §4), rtp-hdrext (XEP-0294 §4), ssrc and ssrc-group (XEP-0339 §3).
        lappend out urn:xmpp:jingle:apps:rtp:rtcp-fb:0 \
            urn:xmpp:jingle:apps:rtp:rtp-hdrext:0 urn:ietf:rfc:5576
    }
    if {[{*}$has audioCalls] || [{*}$has dataChannel]} {
        # <group/> (XEP-0338 §3) rides on a data channel's session as well.
        lappend out urn:xmpp:jingle:apps:dtls:0 urn:xmpp:jingle:transports:ice-udp:1 \
            urn:ietf:rfc:5888
    }
    return $out
}

# Whether a content's senders $new asks for no direction beyond $negotiated
# (XEP-0166 senders: both, initiator, responder, none).
proc calls_senders_within {new negotiated} {
    set roles {both {initiator responder} initiator initiator responder responder none {}}
    foreach r [dict get $roles $new] {
        if {$r ni [dict get $roles $negotiated]} { return 0 }
    }
    return 1
}

# content name -> {ufrag pwd} of every ice-udp transport in a jingle node
# (inside a data-channel wrapper too) that has both.
proc calls_ice_credentials {jingle} {
    set out {}
    foreach {name c} [jingle_contents $jingle] {
        set t [xsearch $c transport -ns $::tacky_jingle::NS_ICE_UDP -get node]
        if {$t eq ""} continue
        lassign [xsearch $t -get {@ufrag @pwd}] ufrag pwd
        if {$ufrag eq "" || $pwd eq ""} continue
        dict set out $name [list $ufrag $pwd]
    }
    return $out
}

# $jingle with the ice-udp transport of each content named in $byName
# replaced: the new ufrag, pwd and candidates, the old fingerprint and
# options kept (an ICE restart does not touch DTLS).
proc calls_replace_transports {jingle byName} {
    jingle_map_contents $jingle c {
        set name [xsearch $c -get @name]
        if {[dict exists $byName $name]} {
            set fresh [dict get $byName $name]
            set kids {}
            foreach k [dict get $c children] {
                if {[dict get $k tag] eq "transport" && [dict get $k ns] eq $::tacky_jingle::NS_ICE_UDP} {
                    foreach a {ufrag pwd} {
                        dict set k attrs $a [xsearch $fresh -get @$a]
                    }
                    set tk {}
                    foreach t [dict get $k children] {
                        if {[dict get $t tag] ne "candidate"} { lappend tk $t }
                    }
                    foreach t [dict get $fresh children] {
                        if {[dict get $t tag] eq "candidate"} { lappend tk $t }
                    }
                    dict set k children $tk
                }
                lappend kids $k
            }
            dict set c children $kids
        }
    }
}

# $jingle with a DTLS fingerprint put in each ice-udp transport that has
# none: the one $byName (content name -> fingerprint node) has for that
# content, or the first it has (BUNDLE: one DTLS association for all).
proc calls_merge_fingerprints {jingle byName} {
    if {[dict size $byName] == 0} { return $jingle }
    set first [lindex [dict values $byName] 0]
    jingle_map_contents $jingle c {
        set name [xsearch $c -get @name]
        set fp [if {[dict exists $byName $name]} {dict get $byName $name} else {string cat $first}]
        set kids {}
        foreach k [dict get $c children] {
            if {[dict get $k tag] eq "transport" && [dict get $k ns] eq $::tacky_jingle::NS_ICE_UDP
                    && [xsearch $k fingerprint -ns $::tacky_jingle::NS_DTLS -get node] eq ""} {
                dict lappend k children $fp
            }
            lappend kids $k
        }
        dict set c children $kids
    }
}

# Every DTLS fingerprint of a jingle node, one per content that carries
# one, in content order, the same digits twice once (calls_fp_normalise):
# the SAS's input.
proc calls_fingerprints {jingle} {
    set out {}
    set seen {}
    foreach {name content} [jingle_contents $jingle] {
        foreach t [dict get $content children] {
            if {[dict get $t tag] ne "transport"} continue
            set fp [string trim [xsearch $t fingerprint -ns $::tacky_jingle::NS_DTLS -get body]]
            if {$fp eq ""} continue
            set n [calls_fp_normalise $fp]
            if {[dict exists $seen $n]} continue
            dict set seen $n 1
            lappend out $fp
        }
    }
    return $out
}

# The first DTLS fingerprint of a (plaintext) jingle node, as "HASH DIGITS"
# is read by jinglesdp: the digits alone, or "" when there is none.
proc calls_first_fingerprint {jingle} {
    foreach {name content} [jingle_contents $jingle] {
        foreach t [dict get $content children] {
            if {[dict get $t tag] ne "transport"} continue
            set fp [xsearch $t fingerprint -ns $::tacky_jingle::NS_DTLS -get body]
            if {$fp ne ""} { return [string trim $fp] }
        }
    }
    return ""
}

# Cancel every `after` whose script is a mymethod of the instance whose
# namespace is $selfns (`${selfns}::my METHOD ...`): for a destructor, which
# leaves the instance command gone and any timer still pointing at it a
# background error in waiting.
proc cancel_instance_timers {selfns} {
    foreach id [tacky::clock after info] {
        if {[catch {lindex [tacky::clock after info $id] 0} script]} continue
        if {[catch {lindex $script 0} head] || $head ne "${selfns}::my"} continue
        tacky::clock after cancel $id
    }
}

# Walk a session-initiate's Jingle tree and drop, from each rtp
# <description>, every <payload-type> the backend cannot decode. Mirrors
# gajim's codec filter: keep the negotiation honest about what we can
# actually play. Otherwise a backend that auto-answers accepts everything
# the peer offered and is then free to be sent RTP in any of it -- rtc-ma's
# opus_decode -4 on every packet. A backend with no opinion for a kind (an
# empty list) has everything left in.
proc jingle_filter_codecs {jingle} {
    set codecs [::tacky::media codecs]
    jingle_map_contents $jingle c {
        set cc {}
        foreach d [dict get $c children] {
            if {[dict get $d tag] eq "description"
                    && [dict get $d ns] eq $::tacky_jingle::NS_RTP} {
                set media ""
                if {[dict exists $d attrs media]} {
                    set media [dict get $d attrs media]
                }
                set keep {}
                if {[dict exists $codecs $media]} {
                    set keep [dict get $codecs $media]
                }
                if {[llength $keep]} {
                    dict set d children \
                        [jingle_keep_payload_types [dict get $d children] $keep]
                }
            }
            lappend cc $d
        }
        dict set c children $cc
    }
}

# $jingle without its webrtc-datachannel contents, which to_sdp would turn
# into an m=application section. A call's pc takes no data channel (it is
# created without -data, so nobody reads one): were SCTP negotiated on it,
# a channel the peer opened would sit unread, and under the datachannel
# backend its full receive queue blocks one of libdatachannel's pool
# threads for good, and the pc's teardown behind it.
proc calls_without_datachannels {jingle} {
    jingle_map_contents $jingle c {
        if {[xsearch $c transport -ns $::jinglesdp::NS_DATACHANNEL -get node] ne ""} continue
    }
}

# The media of the first RTP description that offered payload-types and
# has none left once filtered, or "" when every one kept a codec.
proc calls_codecless {jingle filtered} {
    foreach c [dict get $jingle children] fc [dict get $filtered children] {
        if {[dict get $c tag] ne "content"} continue
        foreach d [dict get $c children] fd [dict get $fc children] {
            if {[dict get $d tag] ne "description"
                    || [dict get $d ns] ne $::tacky_jingle::NS_RTP} continue
            set before [llength [lsearch -all -index 1 \
                [lmap e [dict get $d children] { list x [dict get $e tag] }] payload-type]]
            set after [llength [lsearch -all -index 1 \
                [lmap e [dict get $fd children] { list x [dict get $e tag] }] payload-type]]
            if {$before > 0 && $after == 0} {
                set media [if {[dict exists $d attrs media]} {dict get $d attrs media} else {string cat rtp}]
                return $media
            }
        }
    }
    return ""
}

proc jingle_keep_payload_types {children keep} {
    set out {}
    foreach e $children {
        if {[dict get $e tag] eq "payload-type"} {
            set name ""
            if {[dict exists $e attrs name]} {
                set name [dict get $e attrs name]
            }
            if {[lsearch -exact -nocase $keep $name] < 0} continue
        }
        lappend out $e
    }
    return $out
}

# The jingle node $jingle as the ACTION of session $sid; ROLE (initiator or
# responder) names the JID that is it, where the action says so.
proc jingle_action {jingle action sid {role ""} {jid ""}} {
    dict set jingle attrs action $action
    dict set jingle attrs sid $sid
    if {$role ne ""} { dict set jingle attrs $role $jid }
    return $jingle
}

# The <jingle action='session-terminate'> for $sid with $reason (XEP-0166
# 7.4), ready for `iq request -type set`.
proc jingle_terminate_payload {sid reason {text ""}} {
    set jingle [j jingle -ns $::tacky_jingle::NS_JINGLE {
        j reason {
            j $reason
            if {$text ne ""} { j text -body $text }
        }
    }]
    jingle_action $jingle session-terminate $sid
}

# An IQ error answering $stanza: $condition either a stanza condition (RFC
# 6120 §8.3.3), of error type $type, or one of XEP-0166's Jingle conditions
# (§10), which travels beside the stanza condition and type
# ::tacky_jingle::ERRORS pairs it with, in its own namespace.
proc jingle_iq_error {client stanza condition {type cancel}} {
    set jcond ""
    if {[dict exists $::tacky_jingle::ERRORS $condition]} {
        set jcond $condition
        lassign [dict get $::tacky_jingle::ERRORS $condition] condition type
    }
    set payload [j error -type $type {
        j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
        if {$jcond ne ""} {
            j $jcond -ns $::tacky_jingle::NS_JINGLE_ERRORS
        }
    }]
    $client iq respond -type error -for $stanza -payload $payload
}

# XEP-0298's partial merge (RFC 4575 section 4.6): $cur's users (or a
# user's endpoints, $kind endpoint) updated by $upd's, matched by entity: a
# deleted one goes, a partial user keeps its endpoints merged the same way,
# anything else replaces or joins the list.
proc coin_merge_list {cur upd kind} {
    # The bounds of one document (coin::parse_info) hold for the merge
    # too: a new entity past them is not taken.
    set max [expr {$kind eq "user" ? $::coin::MaxUsers : $::coin::MaxEndpoints}]
    foreach u $upd {
        set e [dict get $u entity]
        set i -1
        set n 0
        foreach c $cur {
            if {[dict get $c entity] eq $e} { set i $n; break }
            incr n
        }
        set st [dict getdef $u state ""]
        if {$st eq "deleted"} {
            if {$i >= 0} { set cur [lreplace $cur $i $i] }
            continue
        }
        if {$i >= 0 && $kind eq "user" && $st eq "partial"} {
            set old [lindex $cur $i]
            set m $old
            if {[dict get $u display] ne ""} { dict set m display [dict get $u display] }
            dict set m endpoints [coin_merge_list [dict get $old endpoints] \
                [dict get $u endpoints] endpoint]
            lset cur $i $m
        } elseif {$i >= 0} {
            lset cur $i $u
        } elseif {[llength $cur] < $max} {
            lappend cur $u
        }
    }
    return $cur
}

# -- Renegotiation helpers (tacky_calls, "Renegotiation") -------------------

# The words of $a that are not in $b, in $a's order.
proc calls_lsubtract {a b} {
    set out {}
    foreach x $a { if {$x ni $b} { lappend out $x } }
    return $out
}

# What a new local offer changes against a session's contents (name ->
# dict as NoteContents keeps them): {added removed}, the names of its live
# m-sections (port not zero) the session has not got live, and the live
# contents it rejects or leaves out.
proc calls_offer_changes {contents sdp} {
    set live {}
    foreach s [dict get [calls_sdp_split $sdp] sections] {
        if {![dict get $s rejected]} { lappend live [dict get $s mid] }
    }
    set added {}
    foreach mid $live {
        if {![dict exists $contents $mid] || [dict get $contents $mid removed]} {
            lappend added $mid
        }
    }
    set removed {}
    dict for {name c} $contents {
        if {![dict get $c removed] && $name ni $live} { lappend removed $name }
    }
    list $added $removed
}

# $jingle with only the contents named in $names; its groups as they are.
proc calls_jingle_only {jingle names} {
    jingle_map_contents $jingle c { if {[xsearch $c -get @name] ni $names} continue }
}

# $jingle without the contents named in $names, nor those names in its
# groups (a group left naming none goes).
proc calls_jingle_without {jingle names} {
    set out {}
    foreach c [dict get $jingle children] {
        set tag [dict get $c tag]
        if {$tag eq "content" && [xsearch $c -get @name] in $names} continue
        if {$tag eq "group"} {
            set kids {}
            foreach k [dict get $c children] {
                if {[xsearch $k -get @name] in $names} continue
                lappend kids $k
            }
            if {![llength $kids]} continue
            dict set c children $kids
        }
        lappend out $c
    }
    dict set jingle children $out
    return $jingle
}

# $jingle with the content nodes $contents after its own (one of a name it
# has replacing it), each new name added to every BUNDLE group it has.
proc calls_jingle_with {jingle contents} {
    set names [lmap c $contents {xsearch $c -get @name}]
    set jingle [calls_jingle_without $jingle $names]
    set out {}
    foreach c [dict get $jingle children] {
        if {[dict get $c tag] eq "group" && [xsearch $c -get @semantics] eq "BUNDLE"} {
            foreach name $names {
                dict lappend c children [j content -ns urn:xmpp:jingle:apps:grouping:0 -name $name]
            }
        }
        lappend out $c
    }
    dict set jingle children [concat $out $contents]
    return $jingle
}

# The ice-udp transport of the first content in $jingle that has one,
# without its candidates: the session's own, which BUNDLE puts every
# content on. "" when there is none.
proc calls_session_transport {jingle} {
    foreach {name c} [jingle_contents $jingle] {
        set t [xsearch $c transport -ns $::tacky_jingle::NS_ICE_UDP -get node]
        if {$t eq ""} continue
        set kids {}
        foreach k [dict get $t children] {
            if {[dict get $k tag] ne "candidate"} { lappend kids $k }
        }
        dict set t children $kids
        return $t
    }
    return ""
}

# The content nodes $contents on the session's transport $session: every
# DTLS fingerprint they carry (plain or sealed) replaced by the session's,
# and the session's ICE credentials where a content has none or no
# ice-udp transport at all. A pc has one certificate, verified when the
# session was set up; a content-add naming another is no way to swap it.
proc calls_on_session_transport {contents session} {
    if {$session eq ""} { return $contents }
    set fps {}
    foreach k [dict get $session children] {
        if {[dict get $k tag] eq "fingerprint"} { lappend fps $k }
    }
    set out {}
    foreach c $contents {
        set t [xsearch $c transport -ns $::tacky_jingle::NS_ICE_UDP -get node]
        if {$t eq "" || [xsearch $t -get @ufrag] eq ""} {
            set fresh $session
            if {$t ne ""} {
                foreach k [dict get $t children] {
                    if {[dict get $k tag] eq "candidate"} { dict lappend fresh children $k }
                }
            }
        } else {
            set fresh $t
            set kids {}
            foreach k [dict get $t children] {
                if {[dict get $k tag] ne "fingerprint"} { lappend kids $k }
            }
            dict set fresh children [concat $kids $fps]
        }
        set kids {}
        foreach k [dict get $c children] {
            if {[dict get $k tag] eq "transport"} continue
            lappend kids $k
        }
        lappend kids $fresh
        dict set c children $kids
        lappend out $c
    }
    return $out
}

# An SDP split at its m-lines: {head LINES sections {{media M port P mid
# MID lines LINES rejected R} ...}}, a section's mid its a=mid or, as jinglesdp reads
# it, its media kind, and rejected as jinglesdp reads that too (port zero,
# but not a=bundle-only's).
proc calls_sdp_split {sdp} {
    set head {}
    set sections {}
    set cur ""
    foreach raw [split $sdp "\n"] {
        set line [string trimright $raw "\r"]
        if {$line eq ""} continue
        if {[string match "m=*" $line]} {
            if {$cur ne ""} { lappend sections $cur }
            set parts [split [string range $line 2 end] " "]
            set cur [dict create media [lindex $parts 0] port [lindex $parts 1] \
                mid "" lines [list $line]]
            continue
        }
        if {$cur eq ""} {
            lappend head $line
            continue
        }
        if {[regexp {^a=mid:(\S+)} $line -> mid]} { dict set cur mid $mid }
        dict lappend cur lines $line
    }
    if {$cur ne ""} { lappend sections $cur }
    set out {}
    foreach s $sections rejected [::jinglesdp::Rejected [::jinglesdp::ParseSdp $sdp]] {
        if {[dict get $s mid] eq ""} { dict set s mid [dict get $s media] }
        dict set s rejected $rejected
        lappend out $s
    }
    dict create head $head sections $out
}

# $sdp with the attribute $line in the section $mid, unless it has one of
# that name.
proc calls_sdp_mark {sdp mid line} {
    set name [lindex [split $line :] 0]:
    set split [calls_sdp_split $sdp]
    set lines [dict get $split head]
    foreach s [dict get $split sections] {
        lappend lines {*}[dict get $s lines]
        if {[dict get $s mid] eq $mid && [lsearch [dict get $s lines] $name*] < 0} { lappend lines $line }
    }
    return "[join $lines "\r\n"]\r\n"
}

# A section rejected (RFC 3264 6: port zero), its mid kept.
proc calls_sdp_rejected {section} {
    set parts [split [string range [lindex [dict get $section lines] 0] 2 end] " "]
    set formats [lrange $parts 3 end]
    if {![llength $formats]} { set formats 0 }
    dict set section port 0
    dict set section rejected 1
    dict set section lines [list \
        "m=[lindex $parts 0] 0 [lindex $parts 2] [join $formats { }]" \
        "c=IN IP4 0.0.0.0" "a=mid:[dict get $section mid]" "a=inactive"]
    return $section
}

# The answer the peer's description $sdp makes to our offer $offer: aligned to
# it (calls_sdp_align), and no line sending or receiving where the offer does
# not (RFC 3264 6.1). The description is the peer's own word on a line, which
# our answer to it may have narrowed, and a pc refuses the whole answer for
# one such line.
proc calls_sdp_answer {sdp offer reject version} {
    set offered {}
    foreach s [dict get [calls_sdp_split $offer] sections] { dict set offered [dict get $s mid] [calls_sdp_direction $s] }
    set split [calls_sdp_split [calls_sdp_align $sdp $offer $reject $version]]
    set lines [dict get $split head]
    foreach s [dict get $split sections] {
        set dir [calls_sdp_direction $s]
        set may [dict getdef $offered [dict get $s mid] sendrecv]
        set send [expr {$dir in {sendrecv sendonly} && $may in {sendrecv recvonly}}]
        set recv [expr {$dir in {sendrecv recvonly} && $may in {sendrecv sendonly}}]
        set to [lindex {inactive recvonly sendonly sendrecv} [expr {2 * $send + $recv}]]
        if {$to eq $dir} {
            lappend lines {*}[dict get $s lines]
            continue
        }
        foreach line [dict get $s lines] { if {$line ne "a=$dir"} { lappend lines $line } }
        lappend lines a=$to
    }
    return "[join $lines "\r\n"]\r\n"
}

# The direction of a section, sendrecv where it says none (RFC 8866 6.7).
proc calls_sdp_direction {section} {
    foreach dir {sendonly recvonly inactive} {
        if {"a=$dir" in [dict get $section lines]} { return $dir }
    }
    return sendrecv
}

# $sdp with its m-sections in the order of $template's (RFC 3264 8: a
# description keeps every m-line of the last, in place), its own the
# template lacks after them; a mid of the template's $sdp has not, or one
# named in $reject, rejected; a=group:BUNDLE without those; and the
# origin's version $version when one is given.
proc calls_sdp_align {sdp template {reject {}} {version ""}} {
    set ours [calls_sdp_split $sdp]
    set byMid {}
    foreach s [dict get $ours sections] { dict set byMid [dict get $s mid] $s }
    set sections {}
    set seen {}
    foreach s [dict get [calls_sdp_split $template] sections] {
        set mid [dict get $s mid]
        lappend seen $mid
        if {[dict exists $byMid $mid] && $mid ni $reject} {
            lappend sections [dict get $byMid $mid]
        } elseif {[dict exists $byMid $mid]} {
            lappend sections [calls_sdp_rejected [dict get $byMid $mid]]
        } else {
            lappend sections [calls_sdp_rejected $s]
        }
    }
    foreach s [dict get $ours sections] {
        if {[dict get $s mid] in $seen} continue
        if {[dict get $s mid] in $reject} { set s [calls_sdp_rejected $s] }
        lappend sections $s
    }
    set live {}
    foreach s $sections {
        if {![dict get $s rejected]} { lappend live [dict get $s mid] }
    }
    set lines {}
    foreach line [dict get $ours head] {
        if {[string match "a=group:BUNDLE*" $line]} {
            set named [lrange [split $line " "] 1 end]
            set bundled [lmap mid $live { if {$mid ni $named} continue; set mid }]
            if {![llength $bundled]} continue
            set line "a=group:BUNDLE [join $bundled { }]"
        } elseif {$version ne "" && [string match "o=*" $line]} {
            set o [split [string range $line 2 end] " "]
            set line "o=[join [lreplace $o 2 2 $version] { }]"
        }
        lappend lines $line
    }
    foreach s $sections { lappend lines {*}[dict get $s lines] }
    return "[join $lines "\r\n"]\r\n"
}
