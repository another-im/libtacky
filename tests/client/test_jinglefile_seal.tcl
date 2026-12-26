# The security of a direct file transfer (datachannel.tcl
# and jet.tcl): the data channel's DTLS fingerprint
# sealed with OMEMO both ways, and JET-OMEMO 2 (https://ns.another.im/jingle/jet-omemo/2,
# docs/proposals/jet-omemo-2.md), the file's key in an OMEMO 2 envelope.
# Two real tacky_clients -- juliet (c) and romeo (c2) -- each on a mock conn,
# with real ratchets on both ends over the harness's fake PEP service, so
# what one seals the other opens with its own keys and nothing else. This
# file plays both servers, carrying every stanza (and changing one in
# flight where a case says a server would). The media is tacky::mockrtc:
# the SDP a data-only pc would produce is fed as the local description,
# and the SDP the backend is given can be read back.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mockrtc
package require tacky::omemoharness

namespace eval ::fs {
    variable JBARE juliet@capulet.lit
    variable JFULL juliet@capulet.lit/balcony
    variable RBARE romeo@montague.lit
    variable RFULL romeo@montague.lit/garden
    variable NS_JINGLE urn:xmpp:jingle:1
    variable NS_DC  urn:xmpp:jingle:transports:webrtc-datachannel:1
    variable NS_ICE urn:xmpp:jingle:transports:ice-udp:1
    variable NS_DTLS urn:xmpp:jingle:apps:dtls:0
    variable NS_SEALED http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification
    variable NS_JET urn:xmpp:jingle:jet:0
    variable NS_JET2 https://ns.another.im/jingle/jet-omemo/2
    variable NS_SEAL https://ns.another.im/jingle/dtls-omemo/0
    variable NS_V2 urn:xmpp:omemo:2
    variable NS_LEGACY eu.siacs.conversations.axolotl
    variable AES128 urn:xmpp:ciphers:aes-128-gcm-nopadding:0
    variable AES256 urn:xmpp:ciphers:aes-256-gcm-nopadding:0
    variable OFFER_FP AA:BB:CC:DD
    variable ANSWER_FP 11:22:33:44
}
set ::fs::root [file join [temporaryDirectory] fs]

mockrtc::install

set fs_env [tacky_env -mock conn -capture-emit 1 -backend-client [list \
    -host capulet.lit -port 5222 -username juliet -password pass -resource balcony \
    -owner ::tacky -data-dir [file join $::fs::root c data] \
    -cache-dir [file join $::fs::root c cache]] \
    -bound-jid $::fs::JFULL -extra-setup {
        set ::tacky_tap_offers 1
    file delete -force -- $::fs::root
    foreach who {c c2} { foreach d {data cache} { file mkdir [file join $::fs::root $who $d] } }
    mockrtc::reset
    tacky_client c2 -host montague.lit -port 5222 \
        -username romeo -password pass -resource garden -owner ::tacky \
        -data-dir [file join $::fs::root c2 data] -cache-dir [file join $::fs::root c2 cache]
    c2.conn configure -bound-jid $::fs::RFULL
    c2.conn fire_ready 0
    omemo_fake_server ::fs_pep
    set ::fs_wire {}
    set ::fs_tamper ""
    set ::fs_done {}
    fs_settle
    catch {tacky setting set -key file_transfer_p2p -value 1}
    catch {tacky setting set -key attachment_autofetch_max -value ""}
    c roster StoreItem [j item -jid $::fs::RBARE -subscription both]
    c2 roster StoreItem [j item -jid $::fs::JBARE -subscription both]
    # Each learns the other's real caps over the relay.
    c.conn feed [j presence -from $::fs::RFULL { j #as-is [c2 caps cNode] }]
    c2.conn feed [j presence -from $::fs::JFULL { j #as-is [c caps cNode] }]
    fs_settle
    # Both have each other's keys under both profiles.
    foreach ps {v2 legacy} {
        fs_wait {![catch {c omemo PlanWith $::fs::RBARE $ps}]
            && ![catch {c2 omemo PlanWith $::fs::JBARE $ps}]}
    }
    # Romeo's chat with juliet is plaintext on his side: a plain offer in
    # a chat that writes OMEMO waits for the user (AUDIT-2026-10-22 item
    # 15), and the cases here have the offers taken.
    c2 omemo set_enabled -jid $::fs::JBARE -value 0
    set ::fs_wire {}
    # A seal waiting for keys retries every step; the relay answers within
    # the millisecond, so the step is shortened rather than slept through.
    set ::fs_step $::tacky_jinglefile::SEAL_WAIT_STEP_MS
    set ::tacky_jinglefile::SEAL_WAIT_STEP_MS 1
} -extra-cleanup {
    set ::tacky_jinglefile::SEAL_WAIT_STEP_MS $::fs_step
    c2 destroy
    ::fs_pep destroy
    file delete -force -- $::fs::root
}]

# -- The two servers -----------------------------------------------------

# $::fs_tamper, when set, is a command prefix given {src stanza} that
# returns the stanza to deliver ("" drops it): a server in the middle.
proc fs_relay {src srcFull dst dstBare} {
    set written [$src.conn get_written]
    if {![llength $written]} return
    $src.conn clear
    foreach st $written {
        set to ""
        if {[dict exists $st attrs to]} { set to [dict get $st attrs to] }
        set serverBound [expr {$to eq "" || [string first @ $to] < 0}]
        if {[dict get $st tag] eq "iq" && [llength [xsearch $st pubsub]]} {
            set owner [expr {$serverBound ? [jid bare $srcFull] : [jid bare $to]}]
            set reply [::fs_pep Reply $st $owner]
            if {$reply ne ""} {
                $src.conn feed $reply
                continue
            }
        }
        if {$serverBound} {
            fs_answer_server $src $srcFull $st
            continue
        }
        if {[jid bare $to] ne $dstBare} continue
        dict set st attrs from $srcFull
        if {$::fs_tamper ne ""} {
            set st [{*}$::fs_tamper $src $st]
            if {$st eq ""} continue
        }
        lappend ::fs_wire [list $src $st]
        $dst.conn feed $st
    }
}

proc fs_answer_server {src srcFull st} {
    if {[dict get $st tag] ne "iq"} return
    if {![llength [dict get $st children]]} return
    set child [lindex [dict get $st children] 0]
    if {[dict get $child tag] ne "services"} return
    jid explode $srcFull e
    $src.conn feed [j iq -type result -from $e(domain) -to $srcFull \
        -id [dict get $st attrs id] {
        j services -ns urn:xmpp:extdisco:2
    }]
}

proc fs_pump {} {
    fs_relay c  $::fs::JFULL c2 $::fs::RBARE
    fs_relay c2 $::fs::RFULL c  $::fs::JBARE
    update
    tacky_tap_offers c
    tacky_tap_offers c2
}

proc fs_settle {} {
    set quiet 0
    for {set i 0} {$i < 200 && $quiet < 3} {incr i} {
        set before [llength $::fs_wire]
        set w [concat [c.conn get_written] [c2.conn get_written]]
        fs_pump
        if {[llength $::fs_wire] == $before && ![llength $w]} { incr quiet } else { set quiet 0 }
    }
}

proc fs_wait {cond {rounds 400}} {
    for {set i 0} {$i < $rounds} {incr i} {
        if {[uplevel 1 [list expr $cond]]} { return 1 }
        fs_pump
        after 1
    }
    return [uplevel 1 [list expr $cond]]
}

# -- Files, sessions, the wire ---------------------------------------------

proc fs_bytes {n} {
    set l {}
    for {set i 0} {$i < $n} {incr i} { lappend l [expr {($i * 13 + $i / 7) % 256}] }
    return [binary format c* $l]
}

proc fs_write_file {name n} {
    set path [file join $::fs::root $name]
    set f [open $path wb]
    puts -nonewline $f [fs_bytes $n]
    close $f
    return $path
}

proc fs_sids {who} { return [dict keys [$who jinglefile sessions]] }
proc fs_session {who sid} { return [dict get [$who jinglefile sessions] $sid] }
proc fs_pc {who sid} { return [dict get [fs_session $who $sid] pc] }

# What libdatachannel writes for a data-only pc, with $fp as its
# fingerprint.
proc fs_sdp {type fp} {
    set setup [expr {$type eq "offer" ? "actpass" : "active"}]
    return [join [list "v=0" "o=- 1 1 IN IP4 0.0.0.0" "s=-" "t=0 0" \
        "a=group:BUNDLE 0" \
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel" \
        "c=IN IP4 0.0.0.0" \
        "a=ice-ufrag:abcd" "a=ice-pwd:xyzxyzxyzxyzxyzxyzxyzx" "a=ice-options:trickle" \
        "a=fingerprint:sha-256 $fp" "a=setup:$setup" "a=mid:0" \
        "a=sctp-port:5000" "a=max-message-size:262144"] "\r\n"]\r\n
}

# The jingle payloads $who sent with $action, as the peer received them.
proc fs_jingles {who action} {
    set out {}
    foreach entry $::fs_wire {
        lassign $entry src st
        if {$src ne $who} continue
        set jg [xsearch $st jingle -ns $::fs::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq $action} { lappend out $jg }
    }
    return $out
}

proc fs_reason {who} {
    set jg [lindex [fs_jingles $who session-terminate] 0]
    if {$jg eq ""} { return "" }
    return [lindex [xsearch $jg reason * -get tag] 0]
}

# The fingerprints in a jingle's data-channel transport: {plain sealed},
# each the count of <fingerprint/> in that form.
proc fs_fingerprints {jg} {
    set ice [xsearch $jg content transport -ns $::fs::NS_DC transport -ns $::fs::NS_ICE -get node]
    list [llength [xsearch $ice fingerprint -ns $::fs::NS_DTLS]] \
        [llength [xsearch $ice fingerprint -ns $::fs::NS_SEALED encrypted]]
}

# The SDPs the backend was given as the remote description, in order.
proc fs_remote_sdps {} {
    lmap call [mockrtc::calls set-remote-description] { join $call " " }
}

# Whether one of the remote SDPs carries fingerprint $fp in the clear.
proc fs_backend_got {fp} {
    foreach sdp [fs_remote_sdps] {
        if {[string first "a=fingerprint:sha-256 $fp" $sdp] >= 0} { return 1 }
    }
    return 0
}

# juliet sends $path to romeo's device directly (-encrypt as given), up to
# her offer on the wire. Returns the sid.
proc fs_offer {path {encrypt 0}} {
    set ok [c jinglefile send -id [clock microseconds] -chat $::fs::RBARE -to $::fs::RFULL \
        -path $path -encrypt $encrypt -command {apply {{args} { lappend ::fs_done $args }}}]
    if {!$ok} { return "" }
    fs_pump
    set sid [lindex [fs_sids c] 0]
    mockrtc::fire [fs_pc c $sid] localDescription sdp [fs_sdp offer $::fs::OFFER_FP] sdpType offer
    fs_wait {[llength [fs_jingles c session-initiate]] > 0 || [llength $::fs_done] > 0} 100
    return $sid
}

# romeo's answer, once his pc exists; then both channels open and the bytes
# cross.
proc fs_answer_and_stream {sid} {
    fs_wait {[dict exists [c2 jinglefile sessions] $sid] && [fs_pc c2 $sid] ne ""} 100
    mockrtc::fire [fs_pc c2 $sid] localDescription sdp [fs_sdp answer $::fs::ANSWER_FP] sdpType answer
    fs_wait {[llength [fs_jingles c2 session-accept]] > 0 || ![dict exists [c2 jinglefile sessions] $sid]} 100
    if {![dict exists [c jinglefile sessions] $sid] || ![dict exists [c2 jinglefile sessions] $sid]} return
    set dpc [fs_pc c2 $sid]
    set cpc [fs_pc c $sid]
    foreach pc [list $dpc $cpc] {
        mockrtc::fire $pc dataChannel state open label file
        mockrtc::fire $pc dataLow
    }
    update
    foreach chunk [mockrtc::sent $cpc] {
        mockrtc::fire $dpc dataMessage bytes $chunk
        update
    }
    fs_wait {[llength [fs_sids c]] == 0 && [llength [fs_sids c2]] == 0} 200
}

# Rewrite every jingle of $action from $who with $script, which sees the
# jingle node as `jg` and leaves it changed in `jg`.
proc fs_tamper_with {who action script} {
    set ::fs_tamper [list apply {{who action script src st} {
        if {$src ne $who} { return $st }
        set jg [xsearch $st jingle -ns $::fs::NS_JINGLE -get node]
        if {$jg eq "" || [xsearch $jg -get @action] ne $action} { return $st }
        set jg [apply [list {jg} "$script\nreturn \$jg"] $jg]
        # The jingle is the iq's only child.
        dict set st children [list $jg]
        return $st
    }} $who $action $script]
}

# Run $body with jinglefile's PeerFeatures, for both clients, filtered:
# $filter, given {full features}, returns the features to see.
proc fs_with_features {filter body} {
    mock_rename ::tacky_jinglefile_peers PeerFeatures PeerFeatures.real
    mock_proc ::tacky_jinglefile_peers PeerFeatures {full} [format {
        set f [$self PeerFeatures.real $full]
        return [{*}%s $full $f]
    } [list $filter]]
    try {
        uplevel 1 $body
    } finally {
        mock_rename ::tacky_jinglefile_peers PeerFeatures {}
        mock_rename ::tacky_jinglefile_peers PeerFeatures.real PeerFeatures
    }
}

# A node's children with each <transport xmlns=dc> mapped through $cmd.
proc fs_map_ice {jg cmd} {
    set contents {}
    foreach c [dict get $jg children] {
        if {[dict get $c tag] eq "content"} {
            set kids {}
            foreach w [dict get $c children] {
                if {[dict get $w tag] eq "transport" && [dict get $w ns] eq $::fs::NS_DC} {
                    set wk {}
                    foreach k [dict get $w children] {
                        if {[dict get $k ns] eq $::fs::NS_ICE} { set k [{*}$cmd $k] }
                        lappend wk $k
                    }
                    dict set w children $wk
                }
                lappend kids $w
            }
            dict set c children $kids
        }
        lappend contents $c
    }
    dict set jg children $contents
    return $jg
}

# -- The features -----------------------------------------------------------

test jinglefile-seal-features {JET-OMEMO 2, both ciphers and the DTLS seal are advertised beside XEP-0396} \
    {*}$fs_env -body {
    set feats [xsearch [c caps BuildQueryNode] feature -gather @var]
    lmap f [list $::fs::NS_JET urn:xmpp:jingle:jet-omemo:0 $::fs::NS_JET2 \
            $::fs::AES128 $::fs::AES256 $::fs::NS_SEAL] {
        expr {$f in $feats}
    }
} -result {1 1 1 1 1 1}

test jinglefile-seal-jet2-needs-omemo2 {JET-OMEMO 2 is had only while the omemo module speaks OMEMO 2} \
    {*}$fs_env -body {
    set with [c jinglefile HaveJet2]
    set saved $::xmpp::client::omemo::PROFILES
    set ::xmpp::client::omemo::PROFILES {legacy}
    try {
        set without [c jinglefile HaveJet2]
        set prof [c jinglefile JetProfile $::fs::RFULL]
    } finally {
        set ::xmpp::client::omemo::PROFILES $saved
    }
    list $with $without $prof
} -result [list 1 0 [list legacy urn:xmpp:ciphers:aes-128-gcm-nopadding]]

# -- Sealed DTLS fingerprints ----------------------------------------------

test jinglefile-seal-both-ways {in a plaintext chat with OMEMO devices, both fingerprints cross sealed and reach the backend in the clear} \
    {*}$fs_env -body {
    c omemo set_enabled -jid $::fs::RBARE -value 0
    c2 omemo set_enabled -jid $::fs::JBARE -value 0
    set path [fs_write_file plain.bin 3000]
    set sid [fs_offer $path]
    fs_answer_and_stream $sid
    set init [lindex [fs_jingles c session-initiate] 0]
    set acc [lindex [fs_jingles c2 session-accept] 0]
    set att [lindex [dict get [lindex [c2 message messagestore rows $::fs::JBARE] 0] attachments] 0]
    list initiate [fs_fingerprints $init] accept [fs_fingerprints $acc] \
        backend [fs_backend_got $::fs::OFFER_FP] [fs_backend_got $::fs::ANSWER_FP] \
        security [llength [xsearch $init content security]] \
        done [lmap d $::fs_done { lindex $d 0 }] [expr {[dict get $att url] ne ""}]
} -result [list initiate {0 1} accept {0 1} backend 1 1 security 0 done ok 1]

test jinglefile-seal-records-the-device {the session names the device that sealed the peer's fingerprint} \
    {*}$fs_env -body {
    set sid [fs_offer [fs_write_file f.bin 2000]]
    fs_wait {[dict exists [c2 jinglefile sessions] $sid] && [fs_pc c2 $sid] ne ""} 100
    set s [fs_session c2 $sid]
    list [dict get $s seal] [expr {[dict get $s dtls_device] == [c omemo device_id]}] \
        [expr {[dict get $s dtls_trust] ne ""}]
} -result {1 1 1}

test jinglefile-seal-unopenable-fails-closed {a sealed fingerprint that will not open ends the offer security-error before any row, and the sender uploads} \
    {*}$fs_env -body {
    # A server that swaps the sealed fingerprint's ciphertext.
    fs_tamper_with c session-initiate {
        set jg [fs_map_ice $jg {apply {{ice} {
            set kids {}
            foreach k [dict get $ice children] {
                if {[dict get $k tag] eq "fingerprint"} {
                    set enc [xsearch $k encrypted -get node]
                    set p [xsearch $enc payload -get node]
                    set bytes [binary decode base64 [dict get $p body]]
                    set bytes [string reverse $bytes]
                    set kids2 {}
                    foreach e [dict get $enc children] {
                        if {[dict get $e tag] eq "payload"} { dict set e body [binary encode base64 $bytes] }
                        lappend kids2 $e
                    }
                    dict set enc children $kids2
                    dict set k children [list $enc]
                }
                lappend kids $k
            }
            dict set ice children $kids
            return $ice
        }}}]
    }
    set sid [fs_offer [fs_write_file f.bin 2000]]
    fs_wait {[llength $::fs_done] > 0} 100
    list [fs_reason c2] [llength [c2 message messagestore rows $::fs::JBARE]] [fs_sids c2] $::fs_done
} -result {security-error 0 {} {{failed security-error 1}}}

test jinglefile-seal-plain-from-a-sealing-device-fails-closed {a plain fingerprint from a device that advertises sealing ends the offer security-error} \
    {*}$fs_env -body {
    # A server that puts the plain fingerprint back in place of the seal.
    fs_tamper_with c session-initiate {
        set jg [fs_map_ice $jg {apply {{ice} {
            set kids {}
            foreach k [dict get $ice children] {
                if {[dict get $k tag] eq "fingerprint"} {
                    set k [j fingerprint -ns $::fs::NS_DTLS -hash sha-256 -setup actpass -body 66:66:66:66]
                }
                lappend kids $k
            }
            dict set ice children $kids
            return $ice
        }}}]
    }
    set sid [fs_offer [fs_write_file f.bin 2000]]
    fs_wait {[llength $::fs_done] > 0} 100
    list [fs_reason c2] [llength [c2 message messagestore rows $::fs::JBARE]] \
        [fs_backend_got 66:66:66:66] $::fs_done
} -result {security-error 0 0 {{failed security-error 1}}}

test jinglefile-seal-doubled-fails-closed {a fingerprint both plain and sealed from a sealing device ends the offer security-error} \
    {*}$fs_env -body {
    fs_tamper_with c session-initiate {
        set jg [fs_map_ice $jg {apply {{ice} {
            dict lappend ice children [j fingerprint -ns $::fs::NS_DTLS -hash sha-256 -setup actpass -body 66:66:66:66]
            return $ice
        }}}]
    }
    set sid [fs_offer [fs_write_file f.bin 2000]]
    fs_wait {[llength $::fs_done] > 0} 100
    list [fs_reason c2] [fs_backend_got 66:66:66:66] $::fs_done
} -result {security-error 0 {{failed security-error 1}}}

test jinglefile-seal-unsealed-accept-fails-closed {the sender refuses an accept whose fingerprint came plain from a sealing device, and uploads} \
    {*}$fs_env -body {
    fs_tamper_with c2 session-accept {
        set jg [fs_map_ice $jg {apply {{ice} {
            set kids {}
            foreach k [dict get $ice children] {
                if {[dict get $k tag] eq "fingerprint"} {
                    set k [j fingerprint -ns $::fs::NS_DTLS -hash sha-256 -setup active -body 77:77:77:77]
                }
                lappend kids $k
            }
            dict set ice children $kids
            return $ice
        }}}]
    }
    set sid [fs_offer [fs_write_file f.bin 2000]]
    fs_answer_and_stream $sid
    fs_wait {[llength $::fs_done] > 0} 100
    fs_pump
    list [fs_reason c] [fs_backend_got 77:77:77:77] \
        [lmap d $::fs_done { list [lindex $d 0] [lindex $d end] }]
} -result {security-error 0 {{failed 1}}}

test jinglefile-seal-untrusted-device-fails-closed {a fingerprint sealed by a device the user declined ends the offer security-error} \
    {*}$fs_env -body {
    c2 omemo trust -jid $::fs::JBARE -device [c omemo device_id] -state untrusted
    set sid [fs_offer [fs_write_file f.bin 2000]]
    fs_wait {[llength $::fs_done] > 0} 100
    list [fs_reason c2] [llength [c2 message messagestore rows $::fs::JBARE]] $::fs_done
} -result {security-error 0 {{failed security-error 1}}}

test jinglefile-seal-not-to-a-device-without-it {a device that does not advertise the seal gets a plain fingerprint, and its plain answer is taken} \
    {*}$fs_env -body {
    # Neither sees the other advertise NS_SEAL (an older libtacky, Conversations).
    fs_with_features {apply {{full f} { lsearch -all -inline -not -exact $f $::fs::NS_SEAL }}} {
        set sid [fs_offer [fs_write_file f.bin 2000]]
        fs_answer_and_stream $sid
    }
    list [fs_fingerprints [lindex [fs_jingles c session-initiate] 0]] \
        [fs_fingerprints [lindex [fs_jingles c2 session-accept] 0]] \
        [lmap d $::fs_done { lindex $d 0 }]
} -result {{1 0} {1 0} ok}

test jinglefile-seal-sealed-from-anyone-is-opened {a sealed offer from a device we would not have sealed for is opened, and the answer to it is sealed} \
    {*}$fs_env -body {
    # romeo's view of juliet's caps lacks NS_SEAL; juliet still seals.
    fs_with_features {apply {{full f} {
        if {[jid bare $full] eq $::fs::JBARE} { return [lsearch -all -inline -not -exact $f $::fs::NS_SEAL] }
        return $f
    }}} {
        set sid [fs_offer [fs_write_file f.bin 2000]]
        fs_answer_and_stream $sid
    }
    list [fs_fingerprints [lindex [fs_jingles c session-initiate] 0]] \
        [fs_fingerprints [lindex [fs_jingles c2 session-accept] 0]] \
        [lmap d $::fs_done { lindex $d 0 }]
} -result {{0 1} {0 1} ok}

test jinglefile-seal-under-omemo2 {to a device speaking JET-OMEMO 2 the seal is an OMEMO 2 element} \
    {*}$fs_env -body {
    set sid [fs_offer [fs_write_file f.bin 2000]]
    set init [lindex [fs_jingles c session-initiate] 0]
    set enc [xsearch $init content transport -ns $::fs::NS_DC transport -ns $::fs::NS_ICE \
        fingerprint -ns $::fs::NS_SEALED encrypted -get node]
    fs_answer_and_stream $sid
    list [dict get $enc ns] [lmap d $::fs_done { lindex $d 0 }]
} -result [list $::fs::NS_V2 {ok}]

test jinglefile-seal-under-omemo03-in-a-legacy-chat {a chat set to OMEMO 0.3 seals under OMEMO 0.3} \
    {*}$fs_env -body {
    c omemo set_mode -jid $::fs::RBARE -mode legacy
    set sid [fs_offer [fs_write_file f.bin 2000]]
    set init [lindex [fs_jingles c session-initiate] 0]
    set enc [xsearch $init content transport -ns $::fs::NS_DC transport -ns $::fs::NS_ICE \
        fingerprint -ns $::fs::NS_SEALED encrypted -get node]
    fs_answer_and_stream $sid
    list [dict get $enc ns] [lmap d $::fs_done { lindex $d 0 }]
} -result [list $::fs::NS_LEGACY {ok}]

# -- JET-OMEMO 2 -----------------------------------------------------------

test jinglefile-jet2-end-to-end {an OMEMO chat's file goes under JET-OMEMO 2 with AES-256-GCM and lands as its plaintext} \
    {*}$fs_env -body {
    set path [fs_write_file secret.bin 5000]
    set sid [fs_offer $path 1]
    fs_answer_and_stream $sid
    set init [lindex [fs_jingles c session-initiate] 0]
    set sec [xsearch $init content security -ns $::fs::NS_JET -get node]
    set att [lindex [dict get [lindex [c2 message messagestore rows $::fs::JBARE] 0] attachments] 0]
    set f [open $path rb]; set plain [read $f]; close $f
    list type [xsearch $sec -get @type] cipher [xsearch $sec -get @cipher] \
        enc [lmap e [xsearch $sec encrypted -gather node] { dict get $e ns }] \
        name [expr {[xsearch $sec -get @name] eq [xsearch $init content -get @name]}] \
        sealed [fs_fingerprints $init] done [lmap d $::fs_done { lindex $d 0 }] \
        same [expr {[c2 file read -url [dict get $att url]] eq $plain}] \
        enc-row [dict get [lindex [c2 message messagestore rows $::fs::JBARE] 0] encryption]
} -result [list type $::fs::NS_JET2 cipher $::fs::AES256 enc [list $::fs::NS_V2] name 1 \
    sealed {0 1} done {ok} same 1 enc-row omemo]

# juliet's client as after a sign-in, before romeo's list of $profile is in.
proc fs_forget_list {profile} {
    foreach v [c.omemo.listing info vars] {
        if {[string match *::Lists $v]} { dict unset $v [list $::fs::RBARE $profile] }
    }
}

test jinglefile-jet2-waits-for-the-omemo-2-list {a file sent while the peer's OMEMO 2 list is still on its way, its 0.3 list known (or neither), waits for it and goes under JET-OMEMO 2, never under OMEMO 0.3 to a device that has both; with no answer in time it goes by upload} \
    {*}$fs_env -body {
    set out {}
    foreach forget {v2 {v2 legacy}} {
        set ::fs_wire {}
        foreach p $forget { fs_forget_list $p }
        c jinglefile send -id [clock microseconds] -chat $::fs::RBARE -to $::fs::RFULL \
            -path [fs_write_file secret.bin 3000] -encrypt 1 -command {apply {{args} { lappend ::fs_done $args }}}
        set sid [lindex [fs_sids c] 0]
        lappend out [dict get [fs_session c $sid] state]
        fs_wait {[dict get [fs_session c $sid] state] ne "keys" && [fs_pc c $sid] ne ""} 100
        mockrtc::fire [fs_pc c $sid] localDescription sdp [fs_sdp offer $::fs::OFFER_FP] sdpType offer
        fs_wait {[llength [fs_jingles c session-initiate]] > 0} 100
        lappend out [xsearch [lindex [fs_jingles c session-initiate] 0] content security -ns $::fs::NS_JET -get @type]
        c jinglefile cancel -sid $sid
        fs_settle
    }
    set wait $::tacky_jinglefile::KEYS_WAIT_MS
    set ::tacky_jinglefile::KEYS_WAIT_MS 30
    set ::fs_wire {}
    set ::fs_done {}
    try {
        fs_forget_list v2
        c jinglefile send -id [clock microseconds] -chat $::fs::RBARE -to $::fs::RFULL \
            -path [fs_write_file secret.bin 3000] -encrypt 1 -command {apply {{args} { lappend ::fs_done $args }}}
        # Nobody answers: nothing is pumped.
        after 60
        update
    } finally { set ::tacky_jinglefile::KEYS_WAIT_MS $wait }
    lappend out [lmap d $::fs_done { list [lindex $d 0] [lindex $d end] }] [llength [fs_sids c]] \
        [llength [fs_jingles c session-initiate]]
} -result [list keys $::fs::NS_JET2 keys $::fs::NS_JET2 {{failed 1}} 0 0]

test jinglefile-jet2-aes128-without-the-peers-aes256 {a device that does not advertise AES-256-GCM gets AES-128-GCM under JET-OMEMO 2} \
    {*}$fs_env -body {
    fs_with_features {apply {{full f} { lsearch -all -inline -not -exact $f $::fs::AES256 }}} {
        set path [fs_write_file secret.bin 3000]
        set sid [fs_offer $path 1]
        fs_answer_and_stream $sid
    }
    set sec [xsearch [lindex [fs_jingles c session-initiate] 0] content security -ns $::fs::NS_JET -get node]
    list [xsearch $sec -get @type] [xsearch $sec -get @cipher] [lmap d $::fs_done { lindex $d 0 }]
} -result [list $::fs::NS_JET2 $::fs::AES128 {ok}]

# Interop #9 P4: a XEP-0396 offer spells AES-128-GCM as the XEP's example,
# Dino and Conversations do (no ":0"), and the receiver here takes it.
test jinglefile-jet2-xep0396-in-a-legacy-chat {a chat set to OMEMO 0.3 keys the file under XEP-0396, its cipher spelt without ":0"} \
    {*}$fs_env -body {
    c omemo set_mode -jid $::fs::RBARE -mode legacy
    set path [fs_write_file secret.bin 3000]
    set sid [fs_offer $path 1]
    fs_answer_and_stream $sid
    set sec [xsearch [lindex [fs_jingles c session-initiate] 0] content security -ns $::fs::NS_JET -get node]
    list [xsearch $sec -get @type] [xsearch $sec -get @cipher] \
        [lmap e [xsearch $sec encrypted -gather node] { dict get $e ns }] [lmap d $::fs_done { lindex $d 0 }]
} -result [list $::fs::NS_LEGACY urn:xmpp:ciphers:aes-128-gcm-nopadding [list $::fs::NS_LEGACY] {ok}]

# Lane DF of r14: the announcement's body is the share's XEP-0428
# fallback inside the OMEMO 2 envelope too, so a device of the peer's that
# the session did not go to shows the file row alone.
test jinglefile-jet2-announcement-marks-its-body-as-the-fallback {an OMEMO 2 announcement seals a <fallback for=urn:xmpp:sfs:0/> beside its share} \
    {*}$fs_env -body {
    c message send_file -chat $::fs::RBARE -path [fs_write_file shot.png 3000]
    fs_pump
    set sid [lindex [fs_sids c] 0]
    mockrtc::fire [fs_pc c $sid] localDescription sdp [fs_sdp offer $::fs::OFFER_FP] sdpType offer
    fs_wait {[llength [fs_jingles c session-initiate]] > 0} 100
    fs_answer_and_stream $sid
    fs_settle
    set crow [lindex [c message messagestore rows $::fs::RBARE] 0]
    set node [RawNode [c message raw_xml -chat $::fs::RBARE -id [dict get $crow id]]]
    list [dict get $crow encryption] [dict get $crow omemo_profiles] \
        [llength [xsearch $node file-sharing -ns urn:xmpp:sfs:0 sources jinglepub]] \
        [sfs_fallback_is_whole_body $node] [xsearch $node body -get body]
} -result [list omemo v2 1 1 [p2p_fallback_body shot.png]]

# Graft onto every message $who writes the children $kids (a server
# adding them beside the OMEMO 0.3 ciphertext, where nothing covers them).
proc fs_graft {who kids} {
    set ::fs_tamper [list apply {{who kids src st} {
        if {$src ne $who || [dict get $st tag] ne "message"} { return $st }
        dict set st children [concat [dict get $st children] $kids]
        return $st
    }} $who $kids]
}

test jinglefile-legacy-announcement-merges-only-its-fallback-body {under OMEMO 0.3 an announcement (its fallback body, the bare <jinglepub/> beside the ciphertext) lands on the session's row; any other message of the peer's with the marker grafted beside it is stored as itself, the marker dropped} \
    {*}$fs_env -body {
    c omemo set_mode -jid $::fs::RBARE -mode legacy
    set sid [fs_offer [fs_write_file pic.bin 3000] 1]
    fs_answer_and_stream $sid
    fs_settle
    set pub [j jinglepub -ns urn:xmpp:jinglepub:1 -from $::fs::JFULL -id $sid {
        j description -ns urn:xmpp:jingle:apps:file-transfer:5
    }]
    fs_graft c [list $pub]
    c message send -chat $::fs::RBARE -body "hello"
    fs_settle
    c message send -chat $::fs::RBARE -body [p2p_fallback_body pic.bin]
    fs_settle
    fs_graft c [list [j p2p -ns https://ns.another.im/p2p/0 -sid $sid] \
        [j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
            j file -ns urn:xmpp:file:metadata:0 { j name -body pic.bin; j size -body 3000 }
        }] \
        [j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }]]
    c message send -chat $::fs::RBARE -body "again"
    fs_settle
    set ::fs_tamper ""
    # Without the OMEMO 0.3 session notice juliet's first message leaves in
    # a session romeo's send started.
    lmap r [c2 message messagestore rows $::fs::JBARE] {
        if {[dict getdef $r notice ""] ne ""} continue
        list [expr {[string match p2p:* [dict get $r body]] ? "file" : [dict get $r body]}] \
            [expr {[dict get $r origin_id] ne ""}] [llength [dict get $r attachments]] \
            [dict get $r encryption]
    }
} -result {{file 1 1 omemo} {hello 1 0 omemo} {again 1 0 omemo}}

test jinglefile-jet2-secret-bound-to-the-session {a JET-OMEMO 2 secret moved into another session is refused security-error} \
    {*}$fs_env -body {
    fs_tamper_with c session-initiate {
        dict set jg attrs sid ft-elsewhere
    }
    set sid [fs_offer [fs_write_file secret.bin 2000] 1]
    fs_pump
    set term [lindex [fs_jingles c2 session-terminate] 0]
    list [xsearch $term -get @sid] [fs_reason c2] [llength [c2 message messagestore rows $::fs::JBARE]]
} -result {ft-elsewhere security-error 0}

test jinglefile-jet2-cipher-bound {a cipher attribute changed on the way is refused security-error} \
    {*}$fs_env -body {
    fs_tamper_with c session-initiate {
        set contents {}
        foreach ct [dict get $jg children] {
            set kids {}
            foreach k [dict get $ct children] {
                if {[dict get $k tag] eq "security"} { dict set k attrs cipher $::fs::AES128 }
                lappend kids $k
            }
            dict set ct children $kids
            lappend contents $ct
        }
        dict set jg children $contents
    }
    set sid [fs_offer [fs_write_file secret.bin 2000] 1]
    fs_wait {[llength $::fs_done] > 0} 100
    list [fs_reason c2] [llength [c2 message messagestore rows $::fs::JBARE]] $::fs_done
} -result {security-error 0 {{failed security-error 1}}}

test jinglefile-jet2-type-names-the-profile {an OMEMO 0.3 element under the JET-OMEMO 2 type, or an OMEMO 2 one under XEP-0396's, is refused} \
    {*}$fs_env -body {
    fs_tamper_with c session-initiate {
        set contents {}
        foreach ct [dict get $jg children] {
            set kids {}
            foreach k [dict get $ct children] {
                if {[dict get $k tag] eq "security"} { dict set k attrs type $::fs::NS_LEGACY }
                lappend kids $k
            }
            dict set ct children $kids
            lappend contents $ct
        }
        dict set jg children $contents
    }
    set sid [fs_offer [fs_write_file secret.bin 2000] 1]
    fs_wait {[llength $::fs_done] > 0} 100
    list [fs_reason c2] $::fs_done
} -result {security-error {{failed security-error 1}}}

# Run $body with every JET-OMEMO 2 envelope (one whose <content/> holds a
# <secret/>) rewritten by $script before it is sealed: the script sees the
# envelope node as `env` and leaves it changed in `env`. What a sender gets
# wrong, or a sender of the server's making would write.
proc fs_with_envelope {script body} {
    set ::fs_env_script $script
    mock_rename ::tacky_omemo_sealer SceSeal SceSeal.real
    mock_proc ::tacky_omemo_sealer SceSeal {content to} {
        set bytes [$self SceSeal.real $content $to]
        if {$::fs::NS_JET2 ni [lmap n $content { dict get $n ns }]} { return $bytes }
        set env [::tacky::xmpp::sce::parse $bytes]
        set env [apply [list {env} "$::fs_env_script\nreturn \$env"] $env]
        return [::tacky::xmpp::sce::serialize $env]
    }
    try {
        uplevel 1 $body
    } finally {
        mock_rename ::tacky_omemo_sealer SceSeal {}
        mock_rename ::tacky_omemo_sealer SceSeal.real SceSeal
    }
}

# The envelope's <time/> set to $offset seconds from now.
proc fs_env_time {env offset} {
    set kids {}
    foreach k [dict get $env children] {
        if {[dict get $k tag] eq "time"} {
            dict set k attrs stamp [clock format [expr {[clock seconds] + $offset}] \
                -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        }
        lappend kids $k
    }
    dict set env children $kids
    return $env
}

# An offer under JET-OMEMO 2 with its envelope rewritten by $script: what
# romeo answered, whether a row landed, and how the send ended.
proc fs_jet2_tampered {script} {
    fs_with_envelope $script {
        set sid [fs_offer [fs_write_file secret.bin 2000] 1]
        fs_wait {[llength $::fs_done] > 0} 100
    }
    list [fs_reason c2] [llength [c2 message messagestore rows $::fs::JBARE]] $::fs_done
}

test jinglefile-jet2-envelope-without-to-is-refused {a JET-OMEMO 2 envelope that names no recipient (<to/> left out, as a 1:1 message may) is refused security-error before any row} \
    {*}$fs_env -body {
    fs_jet2_tampered {
        dict set env children [lmap k [dict get $env children] {
            if {[dict get $k tag] eq "to"} continue
            set k
        }]
    }
} -result {security-error 0 {{failed security-error 1}}}

test jinglefile-jet2-envelope-with-a-body-is-refused {a JET-OMEMO 2 envelope whose <content/> carries a <body/> beside the secret is refused security-error before any row} \
    {*}$fs_env -body {
    fs_jet2_tampered {
        set kids {}
        foreach k [dict get $env children] {
            if {[dict get $k tag] eq "content"} {
                dict lappend k children [dict create tag body ns jabber:client attrs {} \
                    body "look at this" tail {} children {}]
            }
            lappend kids $k
        }
        dict set env children $kids
    }
} -result {security-error 0 {{failed security-error 1}}}

test jinglefile-jet2-envelope-stamped-before-the-window-is-refused {a JET-OMEMO 2 envelope stamped six minutes ago (the window is five either way) is refused security-error before any row} \
    {*}$fs_env -body {
    fs_jet2_tampered { set env [fs_env_time $env -360] }
} -result {security-error 0 {{failed security-error 1}}}

test jinglefile-jet2-envelope-stamped-after-the-window-is-refused {a JET-OMEMO 2 envelope stamped six minutes ahead is refused security-error before any row} \
    {*}$fs_env -body {
    fs_jet2_tampered { set env [fs_env_time $env 360] }
} -result {security-error 0 {{failed security-error 1}}}

test jinglefile-jet2-envelope-without-time-is-refused {a JET-OMEMO 2 envelope with no <time/> is refused security-error before any row} \
    {*}$fs_env -body {
    fs_jet2_tampered {
        dict set env children [lmap k [dict get $env children] {
            if {[dict get $k tag] eq "time"} continue
            set k
        }]
    }
} -result {security-error 0 {{failed security-error 1}}}

test jinglefile-jet2-envelope-within-the-window-is-taken {a JET-OMEMO 2 envelope stamped four minutes ago is inside the window: the file lands} \
    {*}$fs_env -body {
    fs_with_envelope { set env [fs_env_time $env -240] } {
        set sid [fs_offer [fs_write_file near.bin 2000] 1]
        fs_answer_and_stream $sid
    }
    list [lmap d $::fs_done { lindex $d 0 }] [llength [c2 message messagestore rows $::fs::JBARE]]
} -result {ok 1}

test jinglefile-jet2-never-falls-back-to-xep0396 {in a chat that writes OMEMO 2, a device advertising JET-OMEMO 2 is never sent XEP-0396: when JET-OMEMO 2 cannot be had here the file is not sent direct} \
    {*}$fs_env -body {
    mock_rename ::tacky_jinglefile_peers HaveJet2 HaveJet2.real
    mock_proc ::tacky_jinglefile_peers HaveJet2 {} { return 0 }
    try {
        set target [c jinglefile CanJet $::fs::RFULL]
        set sid [fs_offer [fs_write_file secret.bin 2000] 1]
    } finally {
        mock_rename ::tacky_jinglefile_peers HaveJet2 {}
        mock_rename ::tacky_jinglefile_peers HaveJet2.real HaveJet2
    }
    list $target $sid [llength [fs_jingles c session-initiate]]
} -result {0 {} 0}

# AUDIT-2026-10-22 item 18: a device on the peer's OMEMO 2 list (romeo's
# one device here) is never sent XEP-0396 in a chat that writes OMEMO 2,
# however its advertisement reads: JET-OMEMO 2 or an upload.
test jinglefile-jet2-no-xep0396-to-a-device-on-the-v2-list {in a chat that writes OMEMO 2, a device on the peer's OMEMO 2 list whose JET-OMEMO 2 feature is stripped gets no XEP-0396 key, listed or proven} \
    {*}$fs_env -body {
    fs_with_features {apply {{full f} { lsearch -all -inline -not -exact $f $::fs::NS_JET2 }}} {
        set canJet [c jinglefile CanJet $::fs::RFULL]
        set sid [fs_offer [fs_write_file secret.bin 3000] 1]
    }
    catch {c omemo keyTransport $::fs::RBARE} - listed
    # Off its :2 list now, as a server withholding it would have it: the
    # device has proven it speaks OMEMO 2.
    c omemo ApplyDevicelist $::fs::RBARE v2 {}
    catch {c omemo keyTransport $::fs::RBARE} - proven
    list $canJet $sid [llength [fs_jingles c session-initiate]] \
        [dict get $listed -errorcode] [dict get $proven -errorcode]
} -result {0 {} 0 {TACKY_OMEMO_TERMINAL DOWNGRADE} {TACKY_OMEMO_TERMINAL DOWNGRADE}}

# AUDIT-2026-10-22 item 3: a JET file is a message from the device that
# sealed its key, and is flagged and held as one.
test jinglefile-jet2-from-an-undecided-device-is-flagged-and-waits {a JET-OMEMO 2 offer from an undecided device that is not usable (blind trust off) makes a row flagged untrusted_sender and is not accepted unasked} \
    {*}$fs_env -body {
    set ::tacky_tap_offers 0
    c2 omemo set_blind_trust -value 0
    set sid [fs_offer [fs_write_file secret.bin 3000] 1]
    fs_wait {[dict exists [c2 jinglefile sessions] $sid]} 100
    set row [lindex [c2 message messagestore rows $::fs::JBARE] 0]
    set m [lindex [c2 message messagestore get ids $::fs::JBARE [list [dict get $row timestamp]]] 0]
    set flagged [list [dict get $m encryption] [dict getdef $m untrusted_sender 0] \
        [dict get [fs_session c2 $sid] state] [llength [fs_jingles c2 session-accept]]]
    c2 omemo set_blind_trust -value 1
    set m [lindex [c2 message messagestore get ids $::fs::JBARE [list [dict get $row timestamp]]] 0]
    list $flagged [dict getdef $m untrusted_sender 0]
} -result {{omemo 1 offered 0} 0}

test jinglefile-jet2-content-roundtrip {omemo encrypt_content and decrypt_content: the envelope's content back, an OMEMO 0.3 element refused} \
    {*}$fs_env -body {
    set enc [c omemo encrypt_content $::fs::RBARE [list [j secret -ns $::fs::NS_JET2 -sid s1 -body QUJD]]]
    set d [c2 omemo decrypt_content $enc $::fs::JBARE]
    set legacy [c omemo encrypt $::fs::RBARE hello]
    set l [c2 omemo decrypt_content $legacy $::fs::JBARE]
    list [dict get $enc ns] [dict get $d status] \
        [lmap n [dict get $d content] { list [dict get $n tag] [dict get $n attrs sid] [dict get $n body] }] \
        [expr {[dict get $d device] == [c omemo device_id]}] [dict get $l status]
} -result [list $::fs::NS_V2 ok {{secret s1 QUJD}} 1 refused]
