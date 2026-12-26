# tacky_jinglefile: two real clients -- juliet (c) and romeo
# (d) -- each on a mock conn, this file playing both servers by carrying
# every stanza one wrote for the other and answering the XEP-0215 fetch.
# The data channel is tacky::mockrtc: the SDP a real libdatachannel would
# produce for a data-only pc is fed as the local description, the bytes a
# sender hands `send-data` are read back and fired into the receiver's
# channel. The IBB path runs with nothing mocked at all.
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

namespace eval ::ftt {
    variable JBARE juliet@capulet.lit
    variable JFULL juliet@capulet.lit/balcony
    variable RBARE romeo@montague.lit
    variable RFULL romeo@montague.lit/garden
    variable NS_FT  urn:xmpp:jingle:apps:file-transfer:5
    variable NS_DC  urn:xmpp:jingle:transports:webrtc-datachannel:1
    variable NS_ICE urn:xmpp:jingle:transports:ice-udp:1
    variable NS_IBB urn:xmpp:jingle:transports:ibb:1
    variable NS_JINGLE urn:xmpp:jingle:1
    variable Wire   ;# who -> stanzas it wrote for the other, in order
    variable Dirs   ;# who -> {data cache}
}

set ::ftt::root [file join [temporaryDirectory] ftt]
foreach who {c d} {
    set ::ftt::Dirs($who) [list [file join $::ftt::root $who data] [file join $::ftt::root $who cache]]
}

set ::ftt::common [tacky_env -mock conn -capture-emit 1 \
    -backend-client [list -host capulet.lit -port 5222 -username juliet -password pass \
        -resource balcony -owner ::tacky \
        -data-dir [lindex $::ftt::Dirs(c) 0] -cache-dir [lindex $::ftt::Dirs(c) 1]] \
    -extra-setup {
        set ::tacky_tap_offers 1
        array unset ::ftt::Turn
        catch {tacky setting set -key ice_relay_only -value ""}
        file delete -force -- $::ftt::root
        foreach who {c d} { foreach dir $::ftt::Dirs($who) { file mkdir $dir } }
        tacky_client d -host montague.lit -port 5222 -username romeo -password pass \
            -resource garden -owner ::tacky \
            -data-dir [lindex $::ftt::Dirs(d) 0] -cache-dir [lindex $::ftt::Dirs(d) 1]
        foreach {cl full} [list c $::ftt::JFULL d $::ftt::RFULL] {
            $cl conn configure -bound-jid $full
            $cl conn fire_ready 0
            $cl conn clear
        }
        array unset ::ftt::Wire
        array set ::ftt::Wire {c {} d {}}
        mockrtc::reset
        catch {tacky setting set -key file_transfer_p2p -value 1}
        set ::tacky_message::UploadServicesForTest ""
        ::ftt::plain
    } -extra-cleanup {
        catch {d destroy}
        file delete -force -- $::ftt::root
    }]

mockrtc::install

# ---- the two servers ------------------------------------------------------

# Move what each client wrote to the other, stamping the sender's full JID;
# answer the XEP-0215 fetch a session makes before it stands up a pc; drop
# the rest of what goes to a server (presence, disco, carbons).
proc ::ftt::pump {{rounds 40}} {
    variable Wire
    set moved 1
    for {set i 0} {$i < $rounds && $moved} {incr i} {
        update
        set moved 0
        foreach {src dst dstBare} [list c d $::ftt::RBARE d c $::ftt::JBARE] {
            set stanzas [$src conn get_written]
            $src conn clear
            foreach s $stanzas {
                if {[dict get $s tag] ni {iq message}} continue
                set to ""
                if {[dict exists $s attrs to]} { set to [dict get $s attrs to] }
                if {$to eq "" || [string first @ $to] < 0} {
                    if {[::ftt::answer_server $src $s]} { set moved 1 }
                    continue
                }
                if {[jid bare $to] ne $dstBare} continue
                dict set s attrs from [$src cget -jid]
                lappend Wire($src) $s
                $dst conn feed $s
                set moved 1
            }
        }
        update
        tacky_tap_offers c
        tacky_tap_offers d
    }
}

proc ::ftt::answer_server {src st} {
    if {[dict get $st tag] ne "iq"} { return 0 }
    if {![llength [dict get $st children]]} { return 0 }
    set child [lindex [dict get $st children] 0]
    if {[dict get $child tag] ne "services"} { return 0 }
    set full [$src cget -jid]
    jid explode $full e
    set turn [expr {[info exists ::ftt::Turn($src)] && $::ftt::Turn($src)}]
    $src conn feed [j iq -type result -from $e(domain) -to $full \
        -id [dict get $st attrs id] {
        j services -ns urn:xmpp:extdisco:2 {
            if {$turn} {
                j service -type stun -host stun.$e(domain) -port 3478
                j service -type turn -host turn.$e(domain) -port 3478 \
                    -transport udp -username u -password p
            }
        }
    }]
    return 1
}

# Pump until $cond holds; 1 if it did, 0 after $rounds rounds.
proc ::ftt::until {cond {rounds 200}} {
    for {set i 0} {$i < $rounds} {incr i} {
        if {[uplevel 1 [list expr $cond]]} { return 1 }
        ::ftt::pump 5
    }
    return [uplevel 1 [list expr $cond]]
}

# ---- caps ----------------------------------------------------------------

# Give $who's view of $peerFull a resolved caps entry with $features: the
# presence with the hash, then the disco#info result to the query it wrote.
proc ::ftt::give_caps {who peerFull features {priority 0}} {
    set queryNode [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Other
        foreach f $features { j feature -var $f }
    }]
    set ver [$who caps HashDiscoQuery $queryNode]
    $who conn feed [j presence -from $peerFull {
        if {$priority != 0} { j priority -body $priority }
        j c -ns http://jabber.org/protocol/caps -hash sha-1 \
            -node http://other.example -ver $ver
    }]
    set written [$who conn get_written]
    set query ""
    foreach s $written {
        if {[dict get $s tag] eq "iq"
                && [llength [xsearch $s query -ns http://jabber.org/protocol/disco#info]] > 0
                && [xsearch $s -get @to] eq $peerFull} {
            set query $s
        }
    }
    if {$query ne ""} {
        $who conn feed [j iq -type result -from $peerFull -to [$who cget -jid] \
            -id [xsearch $query -get @id] {
            j #as-is $queryNode
        }]
    }
    $who conn clear
}

set ::ftt::FEATS_DC  [list $::ftt::NS_FT $::ftt::NS_DC $::ftt::NS_IBB]
set ::ftt::FEATS_IBB [list $::ftt::NS_FT $::ftt::NS_IBB]

proc ::ftt::contacts {} {
    c roster StoreItem [j item -jid $::ftt::RBARE -subscription both]
    d roster StoreItem [j item -jid $::ftt::JBARE -subscription both]
}

# A plaintext chat: no OMEMO account is set up here, so a JET send would
# find no key and go by upload instead (the OMEMO path is
# test_jinglefile_rtc.tcl's, with the fake PEP service).
proc ::ftt::plain {} {
    c omemo set_enabled -jid $::ftt::RBARE -value 0
    d omemo set_enabled -jid $::ftt::JBARE -value 0
}

# ---- files and events ----------------------------------------------------

proc ::ftt::bytes {n} {
    set l {}
    for {set i 0} {$i < $n} {incr i} { lappend l [expr {($i * 7 + $i / 251) % 256}] }
    return [binary format c* $l]
}

# {algo base64} of bytes, as a <hash/> carries it.
proc ::ftt::sha {algo bytes} { return [list $algo [binary encode base64 [hash_digest $algo $bytes]]] }

proc ::ftt::write_file {name n} {
    set path [file join $::ftt::root $name]
    set f [open $path wb]
    puts -nonewline $f [::ftt::bytes $n]
    close $f
    return $path
}

proc ::ftt::read_file {path} {
    set f [open $path rb]
    set b [read $f]
    close $f
    return $b
}

# `file <Update>` events one account emitted, oldest first, -acc removed.
proc ::ftt::updates {who} {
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

proc ::ftt::last_update {who} { return [lindex [::ftt::updates $who] end] }

# Events of one module and kind for one account.
proc ::ftt::events {who module event} {
    set acc [jid bare [$who cget -jid]]
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne $module || [lindex $e 1] ne $event} continue
        set args [lrange $e 2 end]
        if {[dict get $args -acc] ne $acc} continue
        lappend out [dict remove $args -acc]
    }
    return $out
}

proc ::ftt::rows {who chat} {
    return [$who message messagestore rows $chat]
}

proc ::ftt::sids {who} { return [dict keys [$who jinglefile sessions]] }

proc ::ftt::session {who sid} { return [dict get [$who jinglefile sessions] $sid] }

# The pc of a session on $who, as the mock binding records it.
proc ::ftt::pc {who sid} {
    return [dict get [::ftt::session $who $sid] pc]
}
# The binding addresses a data pc's one channel by the pc.
proc ::ftt::dc {who sid} { return [::ftt::pc $who $sid] }

# The channel of pc $pc opens, as libtackymedia reports it: dataChannel
# open, then the one dataLow that releases a sender that waited for it.
proc ::ftt::opened {pc} {
    mockrtc::fire $pc dataChannel state open label file
    mockrtc::fire $pc dataLow
}

# What libdatachannel writes for a data-only pc.
proc ::ftt::sdp {type} {
    set setup [expr {$type eq "offer" ? "actpass" : "active"}]
    return [join [list "v=0" "o=- 1 1 IN IP4 0.0.0.0" "s=-" "t=0 0" \
        "a=group:BUNDLE 0" \
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel" \
        "c=IN IP4 0.0.0.0" \
        "a=ice-ufrag:abcd" "a=ice-pwd:xyzxyzxyzxyzxyzxyzxyzx" "a=ice-options:trickle" \
        "a=fingerprint:sha-256 AA:BB:CC:DD" "a=setup:$setup" "a=mid:0" \
        "a=sctp-port:5000" "a=max-message-size:262144"] "\r\n"]\r\n
}

# The stanzas of one kind $who wrote for the other, by a child's tag/ns.
proc ::ftt::wrote {who tag {ns ""}} {
    set out {}
    foreach s $::ftt::Wire($who) {
        if {$ns eq ""} {
            if {[llength [xsearch $s $tag]] > 0} { lappend out $s }
        } elseif {[llength [xsearch $s $tag -ns $ns]] > 0} {
            lappend out $s
        }
    }
    return $out
}

# The jingle payloads $who wrote carrying a child of $tag in $ns.
proc ::ftt::wrote_jingle {who tag ns} {
    set out {}
    foreach s $::ftt::Wire($who) {
        if {[llength [xsearch $s jingle $tag -ns $ns]] > 0} { lappend out $s }
    }
    return $out
}

proc ::ftt::jingles {who action} {
    set out {}
    foreach s $::ftt::Wire($who) {
        set jg [xsearch $s jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq $action} { lappend out $jg }
    }
    return $out
}

# Start a send from c to romeo (the bare chat, or $chat) and drive it to
# the point where c's offer is written: answers the extdisco fetch, fires
# the local offer. Returns the sid; romeo's offer waits for its accept (no
# tap here: tacky_tap_offers).
proc ::ftt::start_send {path {chat ""}} {
    if {$chat eq ""} { set chat $::ftt::RBARE }
    set tap $::tacky_tap_offers
    set ::tacky_tap_offers 0
    c message send_file -chat $chat -path $path
    ::ftt::pump
    set sid [lindex [::ftt::sids c] 0]
    if {$sid eq ""} { set ::tacky_tap_offers $tap; error "no session started" }
    mockrtc::fire [::ftt::pc c $sid] localDescription sdp [::ftt::sdp offer] sdpType offer
    ::ftt::pump
    set ::tacky_tap_offers $tap
    return $sid
}

# Romeo accepts the offer start_send made, as the user would.
proc ::ftt::accept_offer {} {
    d file accept -id [dict get [::ftt::last_update d] -id]
    ::ftt::pump
}

# The receiver's half once its pc exists: fire the local answer, hand it a
# channel, open both channels, move the bytes across.
proc ::ftt::connect_and_stream {sid} {
    mockrtc::fire [::ftt::pc d $sid] localDescription sdp [::ftt::sdp answer] sdpType answer
    ::ftt::pump
    set ddc [::ftt::pc d $sid]
    ::ftt::opened $ddc
    set cdc [::ftt::dc c $sid]
    ::ftt::opened $cdc
    update
    foreach chunk [mockrtc::sent $cdc] {
        mockrtc::fire $ddc dataMessage bytes $chunk
        update
    }
    ::ftt::pump
}

# ---- the features ---------------------------------------------------------

test jinglefile-features {the client advertises XEP-0234, the data channel and IBB} \
    {*}$::ftt::common -body {
    set feats [xsearch [c caps BuildQueryNode] feature -gather @var]
    list [expr {$::ftt::NS_FT in $feats}] [expr {$::ftt::NS_DC in $feats}] \
        [expr {$::ftt::NS_IBB in $feats}]
} -result {1 1 1}

# ---- the policy -----------------------------------------------------------
#
# A file goes direct in a one-to-one chat with a contact, to the device
# that speaks XEP-0234 and a transport we share; in an OMEMO chat only
# under JET; never to a room, an occupant, oneself or a stranger; nowhere
# with file_transfer_p2p "0".

test jinglefile-target-needs-caps {a contact with no resolved caps is not a target} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    c message p2p_target -chat $::ftt::RBARE -size 1000
} -result {}

test jinglefile-target-datachannel {a contact's resource speaking XEP-0234 over the data channel is the target} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    list [c message p2p_target -chat $::ftt::RBARE -size 1000] \
        [c message p2p_target -chat $::ftt::RBARE -size 2000000]
} -result {romeo@montague.lit/garden romeo@montague.lit/garden}

test jinglefile-target-stranger-uploads {a capable device of someone not on the roster, or only asked to be, is no target} \
    {*}$::ftt::common -body {
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set none [c message p2p_target -chat $::ftt::RBARE -size 1000]
    c roster StoreItem [j item -jid $::ftt::RBARE -subscription none -ask subscribe]
    list $none [c message p2p_target -chat $::ftt::RBARE -size 1000]
} -result {{} {}}

test jinglefile-target-stranger-send-uploads {send_file to a stranger's capable device starts no session: it uploads} \
    {*}$::ftt::common -body {
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file s.bin 1000]
    set ts [c message send_file -chat $::ftt::RBARE -path $path]
    list [llength [::ftt::sids c]] [dict get [lindex [::ftt::rows c $::ftt::RBARE] 0] server_status]
} -result {0 uploading}

test jinglefile-target-rooms-and-self {a room, an occupant and oneself are never targets} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    c roster StoreItem [j item -jid room@conference.capulet.lit -subscription both]
    list [c message p2p_target -chat room@conference.capulet.lit?join -size 10] \
        [c message p2p_target -chat room@conference.capulet.lit/romeo -size 10] \
        [c message p2p_target -chat $::ftt::JBARE -size 10]
} -result {{} {} {}}

test jinglefile-target-master-switch {direct transfer is chosen: file_transfer_p2p "1" sends direct, "0" or unset (the default since 1.1.0-rc3) does not} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    tacky setting set -key file_transfer_p2p -value 0
    set off [c message p2p_target -chat $::ftt::RBARE -size 1000]
    tacky setting set -key file_transfer_p2p -value ""
    set unset [c message p2p_target -chat $::ftt::RBARE -size 1000]
    tacky setting set -key file_transfer_p2p -value 1
    list $off $unset [c message p2p_target -chat $::ftt::RBARE -size 1000]
} -result {{} {} romeo@montague.lit/garden}

test jinglefile-target-unset-uploads {with the switch unset, send_file to a capable contact starts no session: it uploads} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    tacky setting set -key file_transfer_p2p -value ""
    set path [::ftt::write_file u.bin 1000]
    c message send_file -chat $::ftt::RBARE -path $path
    list [llength [::ftt::sids c]] [dict get [lindex [::ftt::rows c $::ftt::RBARE] 0] server_status]
} -result {0 uploading}

test jinglefile-target-off-falls-back-where-no-upload {with the switch off a file still goes direct where the server takes no upload of it: no service, or over its limit; not where that is unknown} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    tacky setting set -key file_transfer_p2p -value 0
    set unknown [c message p2p_target -chat $::ftt::RBARE -size 1000]
    set ::tacky_message::UploadServicesForTest {upload "" upload_max 0 discovered 1}
    set none [c message p2p_target -chat $::ftt::RBARE -size 1000]
    set ::tacky_message::UploadServicesForTest {upload upload.capulet.lit upload_max 5000 discovered 1}
    list $unknown $none [c message p2p_target -chat $::ftt::RBARE -size 1000] \
        [c message p2p_target -chat $::ftt::RBARE -size 6000] \
        [c message p2p_target -chat room@conference.capulet.lit?join -size 6000]
} -result {{} romeo@montague.lit/garden {} romeo@montague.lit/garden {}}

test jinglefile-upload-fails-for-want-of-a-service-goes-direct {with the switch off, an upload that ends once the server is known to take none goes direct, once} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    tacky setting set -key file_transfer_p2p -value 0
    set path [::ftt::write_file f.bin 1000]
    set ts [c message send_file -chat $::ftt::RBARE -path $path]
    set before [llength [::ftt::sids c]]
    # The probe has answered: no upload service. The upload fails so.
    set ::tacky_message::UploadServicesForTest {upload "" upload_max 0 discovered 1}
    c file Abort $ts failed "no upload service advertised by server"
    update
    list $before [llength [::ftt::sids c]] [dict get [lindex [::ftt::rows c $::ftt::RBARE] 0] server_status]
} -result {0 1 uploading}

test jinglefile-cancelled-upload-is-not-sent-direct {an upload the user cancelled stays cancelled, whatever the server takes} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    tacky setting set -key file_transfer_p2p -value 0
    set path [::ftt::write_file g.bin 1000]
    set ts [c message send_file -chat $::ftt::RBARE -path $path]
    set ::tacky_message::UploadServicesForTest {upload "" upload_max 0 discovered 1}
    c file cancel -id $ts
    update
    list [llength [::ftt::sids c]] [dict get [lindex [::ftt::rows c $::ftt::RBARE] 0] server_status]
} -result {0 failed}

test jinglefile-upload-failure-keeps-its-words {an upload that fails keeps the file module's words: the row's error and the <Status>'s} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    tacky setting set -key file_transfer_p2p -value 0
    set path [::ftt::write_file big.bin 1000]
    set ts [c message send_file -chat $::ftt::RBARE -path $path]
    c file Abort $ts failed "file exceeds server limit (11534336 > 10485760)"
    update
    # As a host reads it: the row served, its fail_text as `error`.
    set row [lindex [c message messagestore get ids $::ftt::RBARE [list $ts]] 0]
    set status [lindex [::ftt::events c message <Status>] end]
    list [dict get $row server_status] [dict get $row fail_reason] [dict getdef $row error -] \
        [dict get $status -fail_reason] [dict getdef $status -error -]
} -result {failed upload {file exceeds server limit (11534336 > 10485760)} upload {file exceeds server limit (11534336 > 10485760)}}

# Issue #118: the user's Stop is no failure of the upload.
test jinglefile-cancelled-upload-says-cancelled {an upload the user stopped fails its row with fail_reason cancelled, told and stored, without a -direct; a fresh stream starts nothing, and retry_upload uploads it again} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    tacky setting set -key file_transfer_p2p -value 0
    set path [::ftt::write_file stop.bin 1000]
    set ts [c message send_file -chat $::ftt::RBARE -path $path]
    c file cancel -id $ts
    update
    set st [lindex [::ftt::events c message <Status>] end]
    set row [lindex [c message messagestore get ids $::ftt::RBARE [list $ts]] 0]
    set out [list [dict get $st -server_status] [dict get $st -fail_reason] [dict exists $st -direct] \
        [dict get $row server_status] [dict get $row fail_reason]]
    c conn fire_ready 0
    update
    lappend out [dict get [lindex [::ftt::rows c $::ftt::RBARE] 0] server_status]
    c message retry_upload -chat $::ftt::RBARE -id [row_id_of c $::ftt::RBARE $ts]
    set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
    lappend out [dict get $row server_status] [dict get $row fail_reason]
} -result {failed cancelled 0 failed cancelled failed uploading {}}

test jinglefile-cancelled-album-says-cancelled {an album whose upload the user stopped fails with fail_reason cancelled too} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    tacky setting set -key file_transfer_p2p -value 0
    set ts [c message send_album -chat $::ftt::RBARE -files [list \
        [dict create path [::ftt::write_file al1.bin 1000]] \
        [dict create path [::ftt::write_file al2.bin 1000]]]]
    c file cancel -id $ts
    update
    dict get [lindex [::ftt::events c message <Status>] end] -fail_reason
} -result cancelled

test jinglefile-stopped-upload-sent-direct-that-fails-is-a-failure {an upload the user stopped, then sent with send_direct, whose transfer fails is fail_reason upload, not the old cancel} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    tacky setting set -key file_transfer_p2p -value 0
    set ts [c message send_file -chat $::ftt::RBARE -path [::ftt::write_file sd.bin 1000]]
    c file cancel -id $ts
    update
    c message send_direct -chat $::ftt::RBARE -id [row_id_of c $::ftt::RBARE $ts]
    update
    c jinglefile Fail [lindex [::ftt::sids c] 0] "no route" failed-transport 1
    update
    set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
    list [dict get $row server_status] [dict get $row fail_reason]
} -result {failed upload}

# ---- a failed upload and the direct path (since 1.2.9) -------------------

proc ::ftt::slot_asked {who} {
    foreach s [$who conn get_written] {
        if {[llength [xsearch $s request -ns urn:xmpp:http:upload:0]] > 0} { return 1 }
    }
    return 0
}

test jinglefile-upload-any-failure-goes-direct {with file_direct_fallback unset (on), an upload that fails for any reason -- a full disk here -- goes direct to a capable contact, the same row} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    tacky setting set -key file_transfer_p2p -value 0
    set path [::ftt::write_file q.bin 1000]
    set ts [c message send_file -chat $::ftt::RBARE -path $path]
    set before [llength [::ftt::sids c]]
    c file Abort $ts failed "HTTP 507"
    update
    list $before [llength [::ftt::sids c]] [dict get [lindex [::ftt::rows c $::ftt::RBARE] 0] server_status] \
        [llength [::ftt::events c message <Status>]]
} -result {0 1 uploading 0}

test jinglefile-upload-failure-asks-with-the-fallback-off {with file_direct_fallback 0 a failed upload fails its row, the <Status> saying send_direct can send it; send_direct then sends the same row direct} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    tacky setting set -key file_transfer_p2p -value 0
    tacky setting set -key file_direct_fallback -value 0
    try {
        set path [::ftt::write_file r.bin 1000]
        set ts [c message send_file -chat $::ftt::RBARE -path $path]
        c file Abort $ts failed "HTTP 413"
        update
        set failed [lindex [::ftt::events c message <Status>] end]
        set sids [llength [::ftt::sids c]]
        set again [c message send_direct -chat $::ftt::RBARE -id [row_id_of c $::ftt::RBARE $ts]]
        update
        set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
        list [dict get $failed -server_status] [dict get $failed -error] [dict get $failed -direct] \
            $sids [expr {$again == $ts}] [dict get $row server_status] [llength [::ftt::sids c]]
    } finally {
        tacky setting set -key file_direct_fallback -value ""
    }
} -result {failed {HTTP 413} 1 0 1 uploading 1}

test jinglefile-upload-failure-no-device-says-so {a failed upload to a contact with no capable device online says -direct 0, and send_direct refuses it; whatever the fallback says} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    tacky setting set -key file_transfer_p2p -value 0
    set out {}
    foreach fb {"" 0} {
        tacky setting set -key file_direct_fallback -value $fb
        set path [::ftt::write_file s$fb.bin 1000]
        set ts [c message send_file -chat $::ftt::RBARE -path $path]
        c file Abort $ts failed "HTTP 500"
        update
        set st [lindex [::ftt::events c message <Status>] end]
        lappend out [dict get $st -direct] \
            [catch {c message send_direct -chat $::ftt::RBARE -id [row_id_of c $::ftt::RBARE $ts]} err] $err
    }
    tacky setting set -key file_direct_fallback -value ""
    set out
} -result {0 1 {send_direct: offline, no device of romeo@montague.lit is online} 0 1 {send_direct: offline, no device of romeo@montague.lit is online}}

# Issue #122. Each case: what the <Status> of an upload that failed says of
# the direct way, and send_direct's errorcode and first word.
proc ::ftt::direct_refusal {n} {
    set ts [c message send_file -chat $::ftt::RBARE -path [::ftt::write_file why.bin $n]]
    c file Abort $ts failed "HTTP 500"
    update
    set st [lindex [::ftt::events c message <Status>] end]
    set code [catch {c message send_direct -chat $::ftt::RBARE -id [row_id_of c $::ftt::RBARE $ts]} err opts]
    list [dict get $st -direct] [dict getdef $st -direct_reason -] [dict getdef $st -direct_limit -] \
        $code [dict getdef $opts -errorcode ""] [lindex [split [string map {{send_direct: } {}} $err] ,] 0]
}

test jinglefile-direct-refusal-names-its-reason {a failed upload's <Status> and send_direct say why no device can take the file directly: offline, unknown (its caps not resolved), unsupported (resolved without XEP-0234, or no caps at all) or too-large with the limit} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    tacky setting set -key file_transfer_p2p -value 0
    tacky setting set -key file_direct_fallback -value 0
    set max $::tacky_jinglefile::IBB_MAX
    set ::tacky_jinglefile::IBB_MAX 500
    try {
        set out [list [::ftt::direct_refusal 1000]]
        c conn feed [j presence -from $::ftt::RBARE/nocaps]
        lappend out [::ftt::direct_refusal 1000]
        ::ftt::give_caps c $::ftt::RBARE/plain {urn:xmpp:ping}
        lappend out [::ftt::direct_refusal 1000]
        ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_IBB
        lappend out [::ftt::direct_refusal 1000]
        c conn feed [j presence -from $::ftt::RBARE/new {
            j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://new.example -ver AAAAAAAAAAAAAAAAAAAAAAAAAAA=
        }]
        lappend out [::ftt::direct_refusal 1000]
        join $out \n
    } finally {
        set ::tacky_jinglefile::IBB_MAX $max
        tacky setting set -key file_direct_fallback -value ""
    }
} -result [join {
    {0 offline - 1 {TACKY MESSAGE SEND_DIRECT offline} offline}
    {0 unsupported - 1 {TACKY MESSAGE SEND_DIRECT unsupported} unsupported}
    {0 unsupported - 1 {TACKY MESSAGE SEND_DIRECT unsupported} unsupported}
    {0 too-large 500 1 {TACKY MESSAGE SEND_DIRECT too-large 500} too-large}
    {0 unknown - 1 {TACKY MESSAGE SEND_DIRECT unknown} unknown}
} \n]

test jinglefile-direct-refusal-under-omemo {in an OMEMO chat a file over JET_MAX is too-large whichever device, one offline or unknown too, and a device without JET is unsupported} -constraints omemoBuilt \
    {*}$::ftt::common -body {
    ::ftt::contacts
    c omemo set_enabled -jid $::ftt::RBARE -value 1
    set max $::tacky_jinglefile::JET_MAX
    set ::tacky_jinglefile::JET_MAX 2000
    try {
        set out [list [c message DirectRefusal $::ftt::RBARE 3000] [c message DirectRefusal $::ftt::RBARE 1000]]
        ::ftt::give_caps c $::ftt::RBARE/nojet $::ftt::FEATS_DC
        lappend out [c message DirectRefusal $::ftt::RBARE 3000]
        ::ftt::give_caps c $::ftt::RFULL [list {*}$::ftt::FEATS_DC \
            urn:xmpp:jingle:jet:0 urn:xmpp:jingle:jet-omemo:0]
        lappend out [c message DirectRefusal $::ftt::RBARE 3000]
    } finally {
        set ::tacky_jinglefile::JET_MAX $max
    }
} -result {{too-large 2000} offline unsupported {too-large 2000}}

test jinglefile-upload-failure-no-offer-in-a-room-or-to-a-gateway {a room's failed upload and a gateway user's carry no -direct: no direct path there is offered} \
    {*}$::ftt::common -body {
    tacky setting set -key file_transfer_p2p -value 0
    tacky setting set -key file_direct_fallback -value 0
    try {
        c roster StoreItem [j item -jid telegram.capulet.lit -subscription both]
        c roster StoreItem [j item -jid 12345@telegram.capulet.lit -subscription both]
        set out {}
        foreach chat {12345@telegram.capulet.lit} {
            set path [::ftt::write_file gw.bin 1000]
            set ts [c message send_file -chat $chat -path $path]
            c file Abort $ts failed "HTTP 500"
            update
            set st [lindex [::ftt::events c message <Status>] end]
            lappend out [dict get $st -server_status] [dict exists $st -direct] \
                [catch {c message send_direct -chat $chat -id [row_id_of c $chat $ts]}]
        }
        lappend out [c message DirectOffer room@conference.capulet.lit 1000] \
            [c message DirectOffer stranger@montague.lit 1000] \
            [c message DirectOffer $::ftt::JBARE 1000]
    } finally {
        tacky setting set -key file_direct_fallback -value ""
    }
} -result {failed 0 1 {} {} {}}

test jinglefile-known-over-the-limit-is-not-tried {a file over the server's known limit is not uploaded: with the fallback off it fails at once, -direct 1, in the file module's words; on, it goes direct} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    tacky setting set -key file_transfer_p2p -value 0
    set ::tacky_message::UploadServicesForTest {upload upload.capulet.lit upload_max 500 discovered 1}
    tacky setting set -key file_direct_fallback -value 0
    try {
        c conn clear
        set path [::ftt::write_file t.bin 1000]
        set ts [c message send_file -chat $::ftt::RBARE -path $path]
        update
        set st [lindex [::ftt::events c message <Status>] end]
        set off [list [::ftt::slot_asked c] [dict get $st -server_status] [dict get $st -direct] \
            [dict get $st -error] [llength [::ftt::sids c]]]
        tacky setting set -key file_direct_fallback -value ""
        set ts2 [c message send_file -chat $::ftt::RBARE -path $path]
        update
        set on [list [::ftt::slot_asked c] [dict get [lindex [c message messagestore get ids $::ftt::RBARE [list $ts2]] 0] server_status] \
            [llength [::ftt::sids c]]]
        list $off $on
    } finally {
        tacky setting set -key file_direct_fallback -value ""
        set ::tacky_message::UploadServicesForTest ""
    }
} -result {{0 failed 1 {file exceeds server limit (1000 > 500)} 0} {0 uploading 1}}

test jinglefile-target-omemo-needs-jet {an OMEMO chat goes direct only to a device with JET and JET-OMEMO, never in the clear} -constraints omemoBuilt \
    {*}$::ftt::common -body {
    ::ftt::contacts
    c omemo set_enabled -jid $::ftt::RBARE -value 1
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    ::ftt::give_caps c $::ftt::RBARE/jet [list {*}$::ftt::FEATS_DC \
        urn:xmpp:jingle:jet:0 urn:xmpp:jingle:jet-omemo:0] -5
    set omemo [c message p2p_target -chat $::ftt::RBARE -size 1000]
    c omemo set_enabled -jid $::ftt::RBARE -value 0
    list $omemo [c message p2p_target -chat $::ftt::RBARE -size 1000]
} -result {romeo@montague.lit/jet romeo@montague.lit/garden}

test jinglefile-target-omemo-without-jet-uploads {an OMEMO chat with no JET device sends nothing direct: send_file uploads} -constraints omemoBuilt \
    {*}$::ftt::common -body {
    ::ftt::contacts
    c omemo set_enabled -jid $::ftt::RBARE -value 1
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set target [c message p2p_target -chat $::ftt::RBARE -size 1000]
    set path [::ftt::write_file o.bin 1000]
    c message send_file -chat $::ftt::RBARE -path $path
    list $target [llength [::ftt::sids c]]
} -result {{} 0}

test jinglefile-target-ibb-only-small {an IBB-only peer takes a small file} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_IBB
    list [c message p2p_target -chat $::ftt::RBARE -size 1000] \
        [c message p2p_target -chat $::ftt::RBARE -size 2000000]
} -result {romeo@montague.lit/garden {}}

test jinglefile-target-priority {the highest-priority capable resource wins} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RBARE/phone $::ftt::FEATS_DC 5
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC 10
    ::ftt::give_caps c $::ftt::RBARE/tablet [list urn:xmpp:receipts] 50
    c message p2p_target -chat $::ftt::RBARE -size 1000
} -result romeo@montague.lit/garden

# $peerFull's presence again, its caps as give_caps gave them, with <show/>
# $show ("" for none) and, when $idle is given, a XEP-0319 <idle since/>.
proc ::ftt::show_as {who peerFull features show {idle ""}} {
    set queryNode [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Other
        foreach f $features { j feature -var $f }
    }]
    set ver [$who caps HashDiscoQuery $queryNode]
    $who conn feed [j presence -from $peerFull {
        if {$show ne ""} { j show -body $show }
        if {$idle ne ""} { j idle -ns urn:xmpp:idle:1 -since $idle }
        j c -ns http://jabber.org/protocol/caps -hash sha-1 \
            -node http://other.example -ver $ver
    }]
    $who conn clear
}

# Lane DF of r14: among capable devices of one priority, the one someone
# is at.
test jinglefile-target-prefers-an-available-device {of two capable devices of one priority, the available one is the target, not the away or xa one, whichever came first} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RBARE/phone $::ftt::FEATS_DC
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    ::ftt::show_as c $::ftt::RFULL $::ftt::FEATS_DC away
    set one [c message p2p_target -chat $::ftt::RBARE -size 1000]
    ::ftt::show_as c $::ftt::RFULL $::ftt::FEATS_DC ""
    ::ftt::show_as c $::ftt::RBARE/phone $::ftt::FEATS_DC xa
    list $one [c message p2p_target -chat $::ftt::RBARE -size 1000]
} -result {romeo@montague.lit/phone romeo@montague.lit/garden}

test jinglefile-target-prefers-the-device-not-idle {of two capable available devices of one priority, the one not idle is the target, else the one idle since later} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    ::ftt::give_caps c $::ftt::RBARE/phone $::ftt::FEATS_DC
    ::ftt::show_as c $::ftt::RBARE/phone $::ftt::FEATS_DC "" 2026-11-18T01:00:00Z
    set one [c message p2p_target -chat $::ftt::RBARE -size 1000]
    ::ftt::show_as c $::ftt::RFULL $::ftt::FEATS_DC "" 2026-11-17T01:00:00Z
    list $one [c message p2p_target -chat $::ftt::RBARE -size 1000]
} -result {romeo@montague.lit/garden romeo@montague.lit/phone}

test jinglefile-target-tie-goes-to-the-latest {of capable devices alike in all, the one that came online last is the target} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    ::ftt::give_caps c $::ftt::RBARE/phone $::ftt::FEATS_DC
    c message p2p_target -chat $::ftt::RBARE -size 1000
} -result romeo@montague.lit/phone

test jinglefile-target-priority-before-show {a higher priority wins over an available device of a lower one} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC 10
    ::ftt::give_caps c $::ftt::RBARE/phone $::ftt::FEATS_DC
    c message p2p_target -chat $::ftt::RBARE -size 1000
} -result romeo@montague.lit/garden

# ---- sending over the data channel ---------------------------------------

test jinglefile-initiate-shape {the session-initiate carries the description and the wrapped transport} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 50000]
    set sid [::ftt::start_send $path]
    set jg [lindex [::ftt::jingles c session-initiate] 0]
    set content [lindex [xsearch $jg content -gather node] 0]
    set desc [xsearch $content description -ns $::ftt::NS_FT -get node]
    set wrapped [xsearch $content transport -ns $::ftt::NS_DC -get node]
    set inner [xsearch $wrapped transport -ns $::ftt::NS_ICE -get node]
    list [xsearch $jg -get @sid] $sid \
        [xsearch $content -get @name] [xsearch $content -get @senders] \
        [xsearch $desc file name -get body] [xsearch $desc file size -get body] \
        [xsearch $desc file media-type -get body] \
        [xsearch $wrapped -get @sctp-port] [xsearch $inner -get @ufrag] \
        [xsearch $inner fingerprint -get @setup] \
        [llength [xsearch $content security]] \
        [xsearch $desc file hash -get @algo] \
        [expr {[xsearch $desc file hash -get body] eq [lindex [::ftt::sha sha-256 [::ftt::read_file $path]] 1]}]
} -match glob -result {ft-* ft-* 0 initiator pic.png 50000 image/png 5000 abcd actpass 0 sha-256 1}

# libtacky#39: a host keeps the bytes under a name of its own (the app's
# shell writes "______.png" for a Cyrillic name); the direct offer, the
# sender's row and the receiver's row carry the user's -name.
test jinglefile-offer-keeps-a-unicode-name {send_file -name "\u0424\u043e\u0442\u043e.png" of a file kept as ______.png offers that name in the session-initiate, and both rows show it} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file ______.png 20000]
    set tap $::tacky_tap_offers
    set ::tacky_tap_offers 0
    c message send_file -chat $::ftt::RBARE -path $path -name "\u0424\u043e\u0442\u043e.png"
    ::ftt::pump
    set sid [lindex [::ftt::sids c] 0]
    mockrtc::fire [::ftt::pc c $sid] localDescription sdp [::ftt::sdp offer] sdpType offer
    ::ftt::pump
    set ::tacky_tap_offers $tap
    ::ftt::accept_offer
    set jg [lindex [::ftt::jingles c session-initiate] 0]
    set offered [xsearch $jg content description file name -get body]
    set catt [lindex [dict get [lindex [::ftt::rows c $::ftt::RBARE] 0] attachments] 0]
    set datt [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    list [expr {$offered eq "\u0424\u043e\u0442\u043e.png"}] \
        [expr {[dict get $catt name] eq "\u0424\u043e\u0442\u043e.png"}] \
        [expr {[dict get $datt name] eq "\u0424\u043e\u0442\u043e.png"}] \
        [string first _ $offered]
} -result {1 1 1 -1}

test jinglefile-send-and-receive {a file crosses the data channel, both rows have it, the announcement goes out} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 200000]
    set sid [::ftt::start_send $path]
    ::ftt::accept_offer
    # romeo: the row is there, the offer accepted (the user's tap).
    set drow [lindex [::ftt::rows d $::ftt::JBARE] 0]
    set datt [lindex [dict get $drow attachments] 0]
    set offered [dict get $datt p2p]
    ::ftt::connect_and_stream $sid
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0}
    set crow [lindex [::ftt::rows c $::ftt::RBARE] 0]
    set drow [lindex [::ftt::rows d $::ftt::JBARE] 0]
    set catt [lindex [dict get $crow attachments] 0]
    set datt [lindex [dict get $drow attachments] 0]
    set stored [d file describe -url [dict get $datt url]]
    set same [expr {[::ftt::read_file [dict get $stored localpath]] eq [::ftt::read_file $path]}]
    set ann [lindex [::ftt::wrote c file-sharing urn:xmpp:sfs:0] 0]
    set cu [::ftt::last_update c]
    set du [::ftt::last_update d]
    list offered=$offered \
        crow=[dict get $crow server_status]/[string range [dict get $catt url] 0 3]/[dict get $catt p2p] \
        drow=[string range [dict get $datt url] 0 3]/[dict get $datt p2p_state]/[dict get $drow from_jid] \
        same=$same \
        ann=[llength [xsearch $ann file-sharing sources *]]/[xsearch $ann file-sharing sources jinglepub -ns urn:xmpp:jinglepub:1 -get @id]/[xsearch $ann file-sharing sources jinglepub -get @from]/[llength [xsearch $ann p2p]]/[string map {" " _} [xsearch $ann body -get body]]/[xsearch $ann fallback -get @for] \
        c=[dict get $cu -state]/[dict get $cu -transport]/[dict get $cu -message] \
        d=[dict get $du -state]/[dict get $du -transport]/[dict get $du -peer]/[dict get $du -message] \
        checks=[llength [::ftt::wrote_jingle c checksum $::ftt::NS_FT]]/[llength [::ftt::wrote_jingle d received $::ftt::NS_FT]]/[llength [::ftt::jingles d session-terminate]]
} -match glob -result "offered=1 crow=pending/p2p:/1 drow=p2p:/received/juliet@capulet.lit same=1 ann=1/ft-*/juliet@capulet.lit/balcony/0/📎_pic.png_(file_offered_directly)/urn:xmpp:sfs:0 c=done/p2p/* d=done/p2p/juliet@capulet.lit/* checks=0/1/1"

# Interop #9 (2026-11-09): the checksum session-info went out behind the
# last byte, after a receiver that had verified on the offer's hash may
# already have ended the session, and drew <unknown-session/>. The offer
# carries the hash, so no checksum follows (XEP-0234 §6.5: optional), and
# the receiver ends the session on what it has.
test jinglefile-no-checksum-behind-the-offers-hash {a send whose offer named the hash writes no checksum session-info, and the receiver, done on the offer's hash, answers no IQ with an error} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file late.png 30000]
    set sid [::ftt::start_send $path]
    ::ftt::accept_offer
    set offered [xsearch [lindex [::ftt::jingles c session-initiate] 0] content description file hash -get @algo]
    ::ftt::connect_and_stream $sid
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0}
    set errors 0
    foreach st $::ftt::Wire(d) {
        if {[xsearch $st -get tag] eq "iq" && [xsearch $st -get @type] eq "error"} { incr errors }
    }
    list offered=$offered checksums=[llength [::ftt::wrote_jingle c checksum $::ftt::NS_FT]] \
        received=[llength [::ftt::wrote_jingle d received $::ftt::NS_FT]] errors=$errors \
        c=[dict get [::ftt::last_update c] -state] d=[dict get [::ftt::last_update d] -state]
} -result {offered=sha-256 checksums=0 received=1 errors=0 c=done d=done}

test jinglefile-sender-row-patched-with-its-url {once a direct send is done the sender's host hears its row again, the attachment under the p2p: url with the path it was sent from, as an upload's row is (#47)} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 20000]
    set sid [::ftt::start_send $path]
    ::ftt::accept_offer
    set before [llength [::ftt::events c message <Edited>]]
    ::ftt::connect_and_stream $sid
    ::ftt::until {[llength [::ftt::sids c]] == 0}
    set edited [lrange [::ftt::events c message <Edited>] $before end]
    set att {}
    foreach e $edited {
        set m [dict get $e -message]
        foreach a [dict getdef $m content attachments {}] {
            if {[string match p2p:* [dict getdef $a url ""]]} { set att $a }
        }
    }
    list [expr {$att ne ""}] [string range [dict getdef $att url ""] 0 3] \
        [expr {[dict getdef $att path ""] eq $path}]
} -result {1 p2p: 1}

test jinglefile-a-direct-app-is-the-receivers-widget {a .xdc sent directly under an instance's thread (webxdc send_app's way, the file going over the data channel) carries its thread to the receiver's row by the announcement (the session-initiate has no place for one), so the row is the instance's widget there and AppSource serves its p2p: file} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file chess.xdc 20000]
    set tap $::tacky_tap_offers
    set ::tacky_tap_offers 0
    c message send_file -chat $::ftt::RBARE -path $path -name chess.xdc \
        -mime application/webxdc+zip -thread app-direct
    ::ftt::pump
    set sid [lindex [::ftt::sids c] 0]
    mockrtc::fire [::ftt::pc c $sid] localDescription sdp [::ftt::sdp offer] sdpType offer
    ::ftt::pump
    set ::tacky_tap_offers $tap
    set jg [lindex [::ftt::jingles c session-initiate] 0]
    ::ftt::accept_offer
    set before [dict getdef [lindex [::ftt::rows d $::ftt::JBARE] 0] thread ""]
    ::ftt::connect_and_stream $sid
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0}
    ::ftt::until {[dict getdef [lindex [::ftt::rows d $::ftt::JBARE] 0] thread ""] ne ""}
    set rows [::ftt::rows d $::ftt::JBARE]
    set ann [lindex [::ftt::wrote c file-sharing urn:xmpp:sfs:0] 0]
    list [llength [xsearch $jg thread]] [xsearch $ann thread -get body] $before \
        [llength $rows] [dict getdef [lindex $rows 0] thread ""] \
        [string range [lindex [d webxdc AppSource $::ftt::JBARE app-direct] 0] 0 3]
} -result {0 app-direct {} 1 app-direct p2p:}

test jinglefile-announcement-merges {the announcement lands on the receiver's row, not beside it} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 20000]
    set sid [::ftt::start_send $path]
    ::ftt::accept_offer
    ::ftt::connect_and_stream $sid
    ::ftt::until {[llength [::ftt::sids c]] == 0}
    # The announcement crossed with the pump above; romeo has one row with
    # juliet's id on it.
    set rows [::ftt::rows d $::ftt::JBARE]
    set crow [lindex [::ftt::rows c $::ftt::RBARE] 0]
    list [llength $rows] [expr {[dict get [lindex $rows 0] origin_id] eq [dict get $crow own_id]}] \
        [string range [dict get [lindex [dict get [lindex $rows 0] attachments] 0] url] 0 3]
} -result {1 1 p2p:}

# A transfer from c to d that ended done, for the announcement cases below:
# the sid, d's one row.
proc ::ftt::transferred {} {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 20000]
    set sid [::ftt::start_send $path]
    ::ftt::accept_offer
    ::ftt::connect_and_stream $sid
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0}
    return $sid
}

# An announcement as d reads it from $from: under the legacy OMEMO profile
# (the decrypted text and the bare <jinglepub/> beside it, -legacy 1) or
# as a share with the <jinglepub/> source and $thumb's bytes.
proc ::ftt::announcement {from sid oid args} {
    array set o [list -legacy 0 -pubfrom $from -thumb "" -body [p2p_fallback_body pic.png] -thread ""]
    array set o $args
    set pub [j jinglepub -ns urn:xmpp:jinglepub:1 -from $o(-pubfrom) -id $sid {
        j description -ns urn:xmpp:jingle:apps:file-transfer:5
    }]
    set cid ""
    if {$o(-thumb) ne ""} { set cid [::tacky::bob::cid $o(-thumb)] }
    return [j message -from $from -to $::ftt::RFULL -type chat -id $oid {
        j origin-id -ns urn:xmpp:sid:0 -id $oid
        j body -body $o(-body)
        if {$o(-thread) ne ""} { j thread -body $o(-thread) }
        if {$o(-legacy)} {
            j #as-is $pub
        } else {
            j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
                j file -ns urn:xmpp:file:metadata:0 {
                    j media-type -body image/png
                    j name -body pic.png
                    j size -body 20000
                    if {$cid ne ""} {
                        j thumbnail -ns urn:xmpp:thumbs:1 -uri cid:$cid -media-type image/png \
                            -width 8 -height 8
                    }
                }
                j sources { j #as-is $pub }
            }
            if {$cid ne ""} {
                j data -ns urn:xmpp:bob -cid $cid -type image/png -body [binary encode base64 $o(-thumb)]
            }
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
        }
    }]
}

set ::ftt::png8 [binary decode base64 iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR42mM4ISf3Hx9mGBkKAFNGgMEu7XQKAAAAAElFTkSuQmCC]

test jinglefile-announcement-legacy-form-merges {a legacy OMEMO announcement -- its text and the bare <jinglepub/> beside it -- lands on the row the session-initiate made} \
    {*}$::ftt::common -body {
    set sid [::ftt::transferred]
    d conn feed [::ftt::announcement $::ftt::JFULL $sid leg-1 -legacy 1 -body [p2p_fallback_body pic.png]]
    set rows [::ftt::rows d $::ftt::JBARE]
    list [llength $rows] [dict get [lindex $rows 0] origin_id] \
        [string range [dict get [lindex [dict get [lindex $rows 0] attachments] 0] url] 0 3]
} -result {1 leg-1 p2p:}

test jinglefile-announcement-from-elsewhere-does-not-merge {an announcement naming our session from another device of the sender, or naming another device as its source, is not merged into the row} \
    {*}$::ftt::common -body {
    set sid [::ftt::transferred]
    set before [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] origin_id]
    d conn feed [::ftt::announcement $::ftt::JBARE/other $sid x-1 -legacy 1]
    d conn feed [::ftt::announcement $::ftt::JFULL $sid x-2 -legacy 1 -pubfrom $::ftt::JBARE/other \
        -body "📎 pic.png, again"]
    set rows [::ftt::rows d $::ftt::JBARE]
    set p2pRow [lsearch -inline -index 1 [lmap r $rows {list [dict get $r origin_id] [llength [dict get $r attachments]]}] 1]
    list [llength $rows] [expr {[lindex $p2pRow 0] eq $before}]
} -result {3 1}

test jinglefile-announcement-from-another-device-naming-no-source-does-not-merge {an announcement from another device of the sender that names our session and not whose it was is not merged into the row} \
    {*}$::ftt::common -body {
    set sid [::ftt::transferred]
    set before [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] origin_id]
    d conn feed [::ftt::announcement $::ftt::JBARE/other $sid y-1 -pubfrom ""]
    set rows [::ftt::rows d $::ftt::JBARE]
    list [llength $rows] [expr {$before in [lmap r $rows { dict get $r origin_id }]}] \
        [expr {"y-1" in [lmap r $rows { if {![string match p2p:* [dict getdef [lindex [dict get $r attachments] 0] url ""]]} continue; dict get $r origin_id }]}]
} -result {2 1 0}

test jinglefile-announcement-thread-taken-once {the announcement's <thread/> puts the session's row into that thread once: a second announcement naming another thread moves nothing (it would move an app between WebXDC instances)} \
    {*}$::ftt::common -body {
    set sid [::ftt::transferred]
    set had [dict getdef [lindex [::ftt::rows d $::ftt::JBARE] 0] thread ""]
    d conn feed [::ftt::announcement $::ftt::JFULL $sid tt-1 -thread first]
    set rows [::ftt::rows d $::ftt::JBARE]
    set after [list [llength $rows] [dict getdef [lindex $rows 0] thread ""]]
    d conn feed [::ftt::announcement $::ftt::JFULL $sid tt-2 -thread second]
    set p2p [lsearch -all -inline -index 1 [lmap r [::ftt::rows d $::ftt::JBARE] {
        list [dict getdef $r thread ""] [string match p2p:* [dict getdef [lindex [dict get $r attachments] 0] url ""]]
    }] 1]
    list $had $after $p2p
} -result {{} {1 first} {{first 1}}}

test jinglefile-announcement-thread-only-from-the-sessions-device {an announcement naming the session from another device of the sender puts no thread on its row} \
    {*}$::ftt::common -body {
    set sid [::ftt::transferred]
    d conn feed [::ftt::announcement $::ftt::JBARE/other $sid te-1 -thread elsewhere]
    set p2p [lsearch -all -inline -index 1 [lmap r [::ftt::rows d $::ftt::JBARE] {
        list [dict getdef $r thread ""] [string match p2p:* [dict getdef [lindex [dict get $r attachments] 0] url ""]]
    }] 1]
} -result {{{} 1}}

test jinglefile-a-clear-announcement-puts-no-thread-on-a-sealed-row {a sealed (JET) file's row takes no thread from an announcement in the clear, which anyone the peer's server lets speak as the peer could write} \
    {*}$::ftt::common -body {
    set sid [::ftt::transferred]
    set ts [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] timestamp]
    [[d store] db] eval {UPDATE chat_message SET encryption = 'omemo'
        WHERE chat_jid = $::ftt::JBARE AND timestamp = $ts}
    d conn feed [::ftt::announcement $::ftt::JFULL $sid tc-1 -thread clear]
    [[d store] db] onecolumn {SELECT thread FROM chat_message WHERE chat_jid = $::ftt::JBARE AND timestamp = $ts}
} -result {}

test jinglefile-announcement-brings-the-thumbnail {the announcement's thumbnail (inside the OMEMO 2 envelope for a JET file, whose offer names none) goes onto the row that has none} \
    {*}$::ftt::common -body {
    set sid [::ftt::transferred]
    set had [dict getdef [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0] thumb ""]
    d conn feed [::ftt::announcement $::ftt::JFULL $sid th-1 -thumb $::ftt::png8]
    set rows [::ftt::rows d $::ftt::JBARE]
    set att [lindex [dict get [lindex $rows 0] attachments] 0]
    list $had [llength $rows] [dict get [lindex $rows 0] origin_id] \
        [string match data:image/png* [dict get $att thumb]] [dict get $att thumb_width]
} -result {{} 1 th-1 1 8}

test jinglefile-announcement-from-the-archive-merges {an announcement read from the archive's catch-up rather than live lands on the session's row, as a live one does} \
    {*}$::ftt::common -body {
    set sid [::ftt::transferred]
    set ann [::ftt::announcement $::ftt::JFULL $sid arch-1]
    d message CatchupPage [dict create complete 1 messages [list [j result -ns urn:xmpp:mam:2 -id a-1 {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp [clock format [clock seconds] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
            j #as-is $ann
        }
    }]]] ""
    set rows [::ftt::rows d $::ftt::JBARE]
    list [llength $rows] [dict get [lindex $rows 0] origin_id] [dict get [lindex $rows 0] server_id] \
        [string range [dict get [lindex [dict get [lindex $rows 0] attachments] 0] url] 0 3]
} -result {1 arch-1 a-1 p2p:}

test jinglefile-initiate-replayed-is-refused {a session-initiate this device has read (its sid, from the same full JID) is refused conflict when it comes again, and makes no session and no row} \
    {*}$::ftt::common -body {
    set sid [::ftt::transferred]
    set init ""
    foreach st $::ftt::Wire(c) {
        if {[xsearch $st jingle -ns $::ftt::NS_JINGLE -get @action] eq "session-initiate"} { set init $st }
    }
    d conn clear
    dict set init attrs id replayed-1
    d conn feed $init
    set err ""
    foreach st [d conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @id] eq "replayed-1"} { set err $st }
    }
    list [xsearch $err -get @type] [llength [xsearch $err error conflict]] \
        [llength [::ftt::sids d]] [llength [::ftt::rows d $::ftt::JBARE]]
} -result {error 1 0 1}

# Files a crash left under attachments/p2p, as $who's cache holds them.
proc ::ftt::p2p_litter {who names} {
    set dir [file join [$who file Root -cache-dir] attachments p2p]
    file mkdir $dir
    foreach n $names {
        set f [open [file join $dir $n] wb]
        puts -nonewline $f litter
        close $f
    }
    return $dir
}

test jinglefile-crash-litter-swept-at-start {at the first <Ready> attachments/p2p loses the .part and .enc files no session holds; a start kept for a resume and anything else stay} \
    {*}$::ftt::common -body {
    set dir [::ftt::p2p_litter d {orphan.part staged.enc staged.enc.part kept.part other.bin}]
    # The process ends without a Teardown, and starts again; its store
    # names one start kept for a resume.
    d destroy
    tacky_client d -host montague.lit -port 5222 -username romeo -password pass \
        -resource garden -owner ::tacky \
        -data-dir [lindex $::ftt::Dirs(d) 0] -cache-dir [lindex $::ftt::Dirs(d) 1]
    d conn configure -bound-jid $::ftt::RFULL
    d jinglefile StatePut p2p_partial [jid norm $::ftt::JBARE]|sha-256|abc|100 [file join $dir kept.part]
    set before [lsort [glob -nocomplain -tails -directory $dir *]]
    d conn fire_ready 0
    list $before [lsort [glob -nocomplain -tails -directory $dir *]]
} -result {{kept.part orphan.part other.bin staged.enc staged.enc.part} {kept.part other.bin}}

test jinglefile-other-device-row-jinglepub {a XEP-0447 announcement with a Jingle source for a file sent to another device is a row with no bytes} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    c conn feed [j message -from $::ftt::RFULL -to $::ftt::JFULL -type chat -id m2 {
        j body -body [p2p_fallback_body notes.pdf]
        j file-sharing -ns urn:xmpp:sfs:0 -disposition attachment {
            j file -ns urn:xmpp:file:metadata:0 {
                j media-type -body application/pdf
                j name -body notes.pdf
                j size -body 4321
            }
            j sources {
                j jinglepub -ns urn:xmpp:jinglepub:1 -from $::ftt::RFULL -id ft-elsewhere2 {
                    j description -ns urn:xmpp:jingle:apps:file-transfer:5
                }
            }
        }
        j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
    }]
    set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
    set att [lindex [dict get $row attachments] 0]
    list [dict get $row body] [dict get $att url] [dict get $att p2p] [dict get $att p2p_sid] \
        [dict get $att name] [dict get $att size]
} -result {{} {} 1 ft-elsewhere2 notes.pdf 4321}

# Lane DF of r14: 1.1.0 to 1.2.20 sealed the announcement under OMEMO 2
# with no <fallback/>, and every device of the peer's but the one the
# session went to showed the file row and the words beside it.
test jinglefile-other-device-row-without-fallback-keeps-no-body {an announcement for a file sent to another device that carries no XEP-0428 fallback is the file row alone, its fallback body recognised} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    c conn feed [j message -from $::ftt::RFULL -to $::ftt::JFULL -type chat -id m3 {
        j body -body [p2p_fallback_body "Screenshot 2026-11-18 at 01.17.53.png"]
        j file-sharing -ns urn:xmpp:sfs:0 -disposition attachment {
            j file -ns urn:xmpp:file:metadata:0 {
                j media-type -body image/png
                j name -body "Screenshot 2026-11-18 at 01.17.53.png"
                j size -body 12000
            }
            j sources {
                j jinglepub -ns urn:xmpp:jinglepub:1 -from $::ftt::RFULL -id ft-elsewhere3 {
                    j description -ns urn:xmpp:jingle:apps:file-transfer:5
                }
            }
        }
    }]
    set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
    set att [lindex [dict get $row attachments] 0]
    list [dict get $row body] [dict get $att url] [dict get $att p2p] [dict get $att p2p_sid] \
        [dict get $att name]
} -result {{} {} 1 ft-elsewhere3 {Screenshot 2026-11-18 at 01.17.53.png}}

test jinglefile-other-device-row-keeps-other-words {words beside a direct file's share that are not its fallback body stay the row's caption} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    c conn feed [j message -from $::ftt::RFULL -to $::ftt::JFULL -type chat -id m4 {
        j body -body "📎 notes.pdf (file offered directly) -- the minutes"
        j file-sharing -ns urn:xmpp:sfs:0 -disposition attachment {
            j file -ns urn:xmpp:file:metadata:0 {
                j name -body notes.pdf
                j size -body 4321
            }
            j sources {
                j jinglepub -ns urn:xmpp:jinglepub:1 -from $::ftt::RFULL -id ft-elsewhere4 {
                    j description -ns urn:xmpp:jingle:apps:file-transfer:5
                }
            }
        }
    }]
    dict get [lindex [::ftt::rows c $::ftt::RBARE] 0] body
} -result "📎 notes.pdf (file offered directly) -- the minutes"

test jinglefile-an-old-p2p-announcement-is-plain-text {an older build's announcement (a sourceless share beside https://ns.another.im/p2p/0's <p2p/>, written until 1.0.8) is no longer read: the row is its body with no attachment, as for any unknown element} \
    {*}$::ftt::common -body {
    c conn feed [j message -from $::ftt::RFULL -to $::ftt::JFULL -type chat -id m1 {
        j body -body "📎 notes.pdf"
        j file-sharing -ns urn:xmpp:sfs:0 -disposition attachment {
            j file -ns urn:xmpp:file:metadata:0 {
                j media-type -body application/pdf
                j name -body notes.pdf
                j size -body 4321
            }
        }
        j p2p -ns https://ns.another.im/p2p/0 -sid ft-elsewhere -to romeo@montague.lit/tablet
    }]
    set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
    list [dict get $row body] [llength [dict get $row attachments]] [dict get $row fail_reason]
} -result {{📎 notes.pdf} 0 {}}

test jinglefile-offer-waits-then-declined {a stranger's offer waits, and a decline ends it on both sides} \
    {*}$::ftt::common -body {
    c roster StoreItem [j item -jid $::ftt::RBARE -subscription both]
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 3000]
    set sid [::ftt::start_send $path]
    set offered [::ftt::last_update d]
    set drow [lindex [::ftt::rows d $::ftt::JBARE] 0]
    d file decline -id [dict get $offered -id]
    ::ftt::pump
    set dfail [::ftt::last_update d]
    set cfail [::ftt::last_update c]
    set crow [lindex [::ftt::rows c $::ftt::RBARE] 0]
    set drow [lindex [::ftt::rows d $::ftt::JBARE] 0]
    set status [lindex [::ftt::events c message <Status>] end]
    list [dict get $offered -state]/[dict get $offered -message]/[dict get $drow timestamp] \
        [dict get $dfail -state]/[dict get $dfail -error] \
        [dict get $cfail -state]/[dict get $cfail -error] \
        [dict get $crow server_status]/[dict get $crow fail_reason] \
        [dict get $drow fail_reason]/[dict get [lindex [dict get $drow attachments] 0] p2p_state] \
        [dict get $status -server_status]/[dict get $status -fail_reason] \
        [llength [::ftt::sids c]][llength [::ftt::sids d]]
} -match glob -result {offered/*/* failed/declined failed/declined failed/declined declined/declined failed/declined 00}

test jinglefile-accept-after-offer {an accepted offer connects and completes} \
    {*}$::ftt::common -body {
    c roster StoreItem [j item -jid $::ftt::RBARE -subscription both]
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file doc.pdf 70000]
    set sid [::ftt::start_send $path]
    set offered [::ftt::last_update d]
    d file accept -id [dict get $offered -id]
    ::ftt::pump
    ::ftt::connect_and_stream $sid
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0}
    set datt [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    list [dict get $offered -state] [string range [dict get $datt url] 0 3] \
        [dict get [::ftt::last_update d] -state] [dict get [::ftt::last_update c] -state]
} -result {offered p2p: done done}

# Since 1.2.18 the accept moves the receiver's transfer to `active`: the
# host stops drawing Accept/Decline (anotherim-js #120). Before, every
# update of an accepted transfer said `offered` until it ended.
proc ::ftt::states_after_accept {feats} {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $feats
    set path [::ftt::write_file doc.pdf 70000]
    set sid [::ftt::start_send $path]
    set offered [::ftt::last_update d]
    set from [llength [::ftt::updates d]]
    d file accept -id [dict get $offered -id]
    set first [lindex [::ftt::updates d] $from]
    ::ftt::pump
    if {[dict exists [d jinglefile sessions] $sid]
            && [dict get [::ftt::session d $sid] transport] ne "ibb"} { ::ftt::connect_and_stream $sid }
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0} 400
    set after [lrange [::ftt::updates d] $from end]
    list [dict get $offered -state] [dict get $first -state]/[dict get $first -loaded] \
        [lsort -unique [lmap u [lrange $after 0 end-1] {dict get $u -state}]] \
        [dict get [lindex $after end] -state] [expr {[llength $after] > 2}]
}

test jinglefile-accept-makes-the-transfer-active \
    {an accepted data-channel offer is active from the accept on, loaded 0, and every progress update until done says active} \
    {*}$::ftt::common -body {
    ::ftt::states_after_accept $::ftt::FEATS_DC
} -result {offered active/0 active done 1}

test jinglefile-accept-makes-an-ibb-transfer-active \
    {an accepted IBB offer is active from the accept on, loaded 0, and every progress update until done says active} \
    {*}$::ftt::common -body {
    ::ftt::states_after_accept $::ftt::FEATS_IBB
} -result {offered active/0 active done 1}

test jinglefile-decline-after-accept-path-unchanged \
    {a declined offer never goes active: offered, then failed/declined} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set sid [::ftt::start_send [::ftt::write_file doc.pdf 7000]]
    set from [llength [::ftt::updates d]]
    d file decline -id [dict get [::ftt::last_update d] -id]
    ::ftt::pump
    lmap u [lrange [::ftt::updates d] [expr {$from - 1}] end] { string trimright [dict get $u -state]/[dict get $u -error] / }
} -result {offered failed/declined}

# Since 1.2.13 no offer is accepted by itself (the accept tells the sender
# this device's addresses): a mutual contact's offer under the cap waits
# for the user's tap like a stranger's, with no pc made and no accept sent.
test jinglefile-contacts-offer-waits-for-the-tap \
    {a mutual contact's offer under the autofetch cap waits, state offered, with no pc of the receiver's and no session-accept, until the user accepts it} \
    {*}$::ftt::common -body {
    set ::tacky_tap_offers 0
    ::ftt::contacts
    tacky setting set -key attachment_autofetch -value contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file small.png 2000]
    set sid [::ftt::start_send $path]
    ::ftt::pump
    set waiting [dict get [::ftt::session d $sid] state]
    set accepts [llength [::ftt::jingles d session-accept]]
    d file accept -id [dict get [::ftt::last_update d] -id]
    ::ftt::pump
    list $waiting $accepts [dict get [::ftt::session d $sid] state] \
        [llength [::ftt::jingles d session-accept]][expr {[dict get [::ftt::session d $sid] pc] ne ""}]
} -result {offered 0 connecting 01}

# Every <candidate/> anywhere in a stanza, each its attributes.
proc ::ftt::candidates_in {node} {
    set out {}
    if {[dict get $node tag] eq "candidate"} { lappend out [dict get $node attrs] }
    foreach k [dict get $node children] {
        if {[dict exists $k tag]} { lappend out {*}[::ftt::candidates_in $k] }
    }
    return $out
}

# ice_relay_only (since 1.2.13): a data channel goes over TURN alone, its
# pc relay-only; whatever the backend gathers beside the relays is dropped.
set ::ftt::HOSTC "candidate:1 1 UDP 2122317823 192.168.1.20 50001 typ host"
set ::ftt::SRFLX "candidate:2 1 UDP 1686110207 198.51.100.4 50001 typ srflx raddr 192.168.1.20 rport 50001"
set ::ftt::RELAYC "candidate:3 1 UDP 41885439 203.0.113.9 3479 typ relay raddr 198.51.100.4 rport 50001"

test jinglefile-relay-only-data-channel-over-turn \
    {under ice_relay_only the sender's data pc is relay-only over the TURN service alone, and neither its offer nor its trickle names a host or server-reflexive candidate} \
    {*}$::ftt::common -body {
    tacky setting set -key ice_relay_only -value 1
    set ::ftt::Turn(c) 1
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file r.png 2000]
    c message send_file -chat $::ftt::RBARE -path $path
    ::ftt::pump
    set sid [lindex [::ftt::sids c] 0]
    set pc [::ftt::pc c $sid]
    set create [lsearch -inline -index 0 [mockrtc::calls create-peer] $pc]
    set opts [lrange $create 1 end]
    set offer [string map [list "a=mid:0\r\n" "a=mid:0\r\na=$::ftt::HOSTC\r\na=$::ftt::RELAYC\r\n"] [::ftt::sdp offer]]
    mockrtc::fire $pc localDescription sdp $offer sdpType offer
    ::ftt::pump
    set init [lindex [::ftt::jingles c session-initiate] 0]
    set inCands [xsearch $init content transport transport candidate -gather @type]
    if {$inCands eq ""} { set inCands [xsearch $init content transport candidate -gather @type] }
    foreach cand [list $::ftt::HOSTC $::ftt::SRFLX $::ftt::RELAYC] {
        mockrtc::fire $pc iceCandidate candidate $cand mid 0
    }
    # Romeo answers, so whatever was held for the accept goes out too.
    ::ftt::pump
    set dsid [lindex [::ftt::sids d] 0]
    if {$dsid ne ""} {
        catch {mockrtc::fire [::ftt::pc d $dsid] localDescription sdp [::ftt::sdp answer] sdpType answer}
        ::ftt::pump
    }
    set seen {}
    foreach st [concat $::ftt::Wire(c) [c conn get_written]] {
        foreach cand [::ftt::candidates_in $st] {
            lappend seen [dict get $cand type]/[dict get $cand ip]/[dict getdef $cand rel-addr -]
        }
    }
    list [dict get $opts -relay-only] [dict get $opts -ice-servers] $inCands [lsort -unique $seen]
} -result {1 turn:u:p@turn.capulet.lit:3478?transport=udp relay relay/203.0.113.9/0.0.0.0}

test jinglefile-relay-only-without-turn-sender-goes-ibb \
    {under ice_relay_only with no TURN service the sender stands up no pc and offers its next transport, IBB, from the start; the file crosses} \
    {*}$::ftt::common -body {
    tacky setting set -key ice_relay_only -value 1
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file r.png 2000]
    c message send_file -chat $::ftt::RBARE -path $path
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0}
    set init [lindex [::ftt::jingles c session-initiate] 0]
    set datt [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    list [llength [mockrtc::calls create-peer]] \
        [expr {[xsearch $init content transport -ns $::ftt::NS_IBB -get @sid] ne ""}] \
        [llength [xsearch $init content transport -ns $::ftt::NS_DC]] \
        [dict get [::ftt::last_update c] -state] [dict get [::ftt::last_update c] -transport] \
        [expr {[d file read -url [dict get $datt url]] eq [::ftt::read_file $path]}]
} -result {0 1 0 done ibb 1}

test jinglefile-relay-only-without-turn-receiver-asks-for-ibb \
    {a data-channel offer accepted under ice_relay_only with no TURN service of ours stands up no pc: it asks for IBB with a transport-replace, and the file crosses over IBB} \
    {*}$::ftt::common -body {
    set ::ftt::Turn(c) 1
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file doc.pdf 7000]
    set sid [::ftt::start_send $path]
    tacky setting set -key ice_relay_only -value 1
    d file accept -id [dict get [::ftt::last_update d] -id]
    set actions {}
    foreach st [d conn get_written] {
        set jn [xsearch $st jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jn ne ""} { lappend actions [xsearch $jn -get @action] }
    }
    ::ftt::pump
    foreach st $::ftt::Wire(d) {
        set jn [xsearch $st jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jn ne ""} { lappend actions [xsearch $jn -get @action] }
    }
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0}
    # The sender's pc alone; none of the receiver's.
    set dpcs [llength [mockrtc::calls create-peer]]
    set datt [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    list [lindex [lsearch -all -inline $actions transport-replace] 0] $dpcs \
        [dict get [::ftt::last_update d] -transport] [dict get [::ftt::last_update d] -state] \
        [expr {[d file read -url [dict get $datt url]] eq [::ftt::read_file $path]}]
} -result {transport-replace 1 ibb done 1}

set ::ftt::PROXIED {host 127.0.0.1 port 9050 username {} password {}}

test jinglefile-accept-through-a-proxy-asks-for-ibb \
    {an offer over a data channel that waits while the receiver's connections move to a proxy is not failed by the move, and its accept asks for IBB with a transport-replace instead of standing up a pc; the sender takes it and the file crosses over IBB} \
    {*}$::ftt::common -body {
    c roster StoreItem [j item -jid $::ftt::RBARE -subscription both]
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file doc.pdf 70000]
    set sid [::ftt::start_send $path]
    set offered [::ftt::last_update d]
    d configure -proxy $::ftt::PROXIED
    d jinglefile EndDataChannels "through a proxy"
    set waiting [dict get [::ftt::session d $sid] state]
    set actions {}
    d file accept -id [dict get $offered -id]
    foreach st [d conn get_written] {
        set jn [xsearch $st jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jn ne ""} { lappend actions [xsearch $jn -get @action] }
    }
    set dpc [dict get [::ftt::session d $sid] pc]
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0}
    set datt [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    set got [d file read -url [dict get $datt url]]
    list $waiting $actions $dpc [dict get [::ftt::last_update d] -transport] \
        [dict get [::ftt::last_update d] -state] [dict get [::ftt::last_update c] -state] \
        [expr {$got eq [::ftt::read_file $path]}]
} -result {offered transport-replace {} ibb done done 1}

test jinglefile-accept-through-a-proxy-refused-ibb-falls-back \
    {a sender that cannot take IBB in place of its data channel rejects the replace: the receiver ends the session unsupported-transports and the sender's row goes by upload} \
    {*}$::ftt::common -body {
    c roster StoreItem [j item -jid $::ftt::RBARE -subscription both]
    ::ftt::give_caps c $::ftt::RFULL [list $::ftt::NS_FT $::ftt::NS_DC]
    set path [::ftt::write_file pic.png 3000]
    set sid [::ftt::start_send $path]
    set offered [::ftt::last_update d]
    d configure -proxy $::ftt::PROXIED
    d file accept -id [dict get $offered -id]
    ::ftt::pump
    set crow [lindex [::ftt::rows c $::ftt::RBARE] 0]
    list [dict get [::ftt::last_update d] -state] [dict get $crow server_status] \
        [dict get [::ftt::last_update c] -transport] [llength [::ftt::sids c]][llength [::ftt::sids d]]
} -result {failed uploading http 00}

test jinglefile-proxy-ends-a-data-channel-under-way \
    {once the receiver's connections move to a proxy, a data-channel transfer under way ends connectivity-error on both sides, and the sender's row goes by upload} \
    {*}$::ftt::common -body {
    c roster StoreItem [j item -jid $::ftt::RBARE -subscription both]
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file doc.pdf 70000]
    set sid [::ftt::start_send $path]
    d file accept -id [dict get [::ftt::last_update d] -id]
    ::ftt::pump
    set before [dict get [::ftt::session d $sid] state]
    d configure -proxy $::ftt::PROXIED
    d jinglefile EndDataChannels "through a proxy"
    ::ftt::pump
    set crow [lindex [::ftt::rows c $::ftt::RBARE] 0]
    list $before [dict get [::ftt::last_update d] -state] [dict get $crow server_status] \
        [dict get [::ftt::last_update c] -transport] [llength [::ftt::sids c]][llength [::ftt::sids d]]
} -result {connecting failed uploading http 00}

test jinglefile-peer-error-falls-back-to-http {a transport failure the peer reports sends the same row by upload} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL [list $::ftt::NS_FT $::ftt::NS_DC]
    set path [::ftt::write_file pic.png 3000]
    set sid [::ftt::start_send $path]
    c conn clear
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id t1 {
        j jingle -ns $::ftt::NS_JINGLE -action session-terminate -sid $sid {
            j reason { j connectivity-error }
        }
    }]
    update
    set crow [lindex [::ftt::rows c $::ftt::RBARE] 0]
    # The upload began: the slot service discovery went to the server.
    set disco 0
    foreach s [c conn get_written] {
        if {[llength [xsearch $s query -ns http://jabber.org/protocol/disco#items]] > 0} { set disco 1 }
    }
    set up [::ftt::last_update c]
    list [dict get $crow server_status] $disco [dict get $up -transport] [dict get $up -state] \
        [llength [::ftt::sids c]]
} -result {uploading 1 http active 0}

test jinglefile-ice-failure-replaces-with-ibb {ICE failing as the initiator asks for IBB at once, never for a second data channel (interop#88 bug 14)} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 3000]
    set sid [::ftt::start_send $path]
    # romeo taps Accept; his answer is still on its way when ours fails.
    ::ftt::pump
    set firstPc [::ftt::pc c $sid]
    mockrtc::fire $firstPc connectionState state failed
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0} 400
    # One transport-replace, to IBB: none names the data channel again
    # (Conversations 2.21.2 and Monocles 2.3.1 crash on that), and no
    # second pc was asked for.
    set replaces [::ftt::jingles c transport-replace]
    set dcReplaces 0
    foreach r $replaces {
        incr dcReplaces [llength [xsearch $r content transport -ns $::ftt::NS_DC]]
    }
    set replace [lindex $replaces 0]
    set ibb [xsearch $replace content transport -ns $::ftt::NS_IBB -get node]
    # romeo took it: transport-accept came back, the stream opened and the
    # whole file crossed over IBB.
    set accept [lindex [::ftt::jingles d transport-accept] 0]
    set datt [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    set stored [d file describe -url [dict get $datt url]]
    set same [expr {[::ftt::read_file [dict get $stored localpath]] eq [::ftt::read_file $path]}]
    set creates [llength [lmap e [mockrtc::log] {
        if {[lindex $e 0] ne "create-peer" || [lindex $e 1] ne $firstPc} continue
        set e
    }]]
    list replaces=[llength $replaces] dc=$dcReplaces pcs=$creates \
        initiates=[llength [::ftt::jingles c session-initiate]] \
        [xsearch $ibb -get @block-size] [expr {[xsearch $ibb -get @sid] ne ""}] \
        [expr {$accept ne ""}] same=$same \
        [dict get [::ftt::last_update c] -transport]/[dict get [::ftt::last_update c] -state] \
        [dict get [::ftt::last_update d] -transport]/[dict get [::ftt::last_update d] -state]
} -result {replaces=1 dc=0 pcs=1 initiates=1 4096 1 1 same=1 ibb/done ibb/done}

test jinglefile-ibb-after-some-bytes-starts-the-file-over {a transfer replaced by IBB after some bytes crossed starts the file over and completes} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    # A window a fraction of the file, so the sender still holds bytes
    # when the channel dies (the mock never drains, so no dataLow of its
    # own refills it past the one the open hands out).
    set window $::tacky::media::DATA_WINDOW
    set ::tacky::media::DATA_WINDOW 32768
    try {
        set path [::ftt::write_file pic.png 100000]
        set sid [::ftt::start_send $path]
        ::ftt::accept_offer
        mockrtc::fire [::ftt::pc d $sid] localDescription sdp [::ftt::sdp answer] sdpType answer
        ::ftt::pump
        set ddc [::ftt::pc d $sid]
        ::ftt::opened $ddc
        set cdc [::ftt::dc c $sid]
        ::ftt::opened $cdc
        update
        # The first chunks land on romeo, then the peer connection dies
        # under the channel: juliet moves the session to IBB and sends the
        # whole file again from its start.
        foreach chunk [lrange [mockrtc::sent $cdc] 0 1] {
            mockrtc::fire $ddc dataMessage bytes $chunk
            update
        }
        ::ftt::pump
        set crossed [dict get [::ftt::session d $sid] received]
        set held [expr {[dict get [::ftt::session c $sid] sent] < 100000}]
        mockrtc::fire [::ftt::pc c $sid] connectionState state failed
        ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0} 400
    } finally {
        set ::tacky::media::DATA_WINDOW $window
    }
    set replace [lindex [::ftt::jingles c transport-replace] 0]
    set datt [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    set same 0
    if {[dict get $datt url] ne ""} {
        set stored [d file describe -url [dict get $datt url]]
        set same [expr {[dict get $stored localpath] ne ""
            && [::ftt::read_file [dict get $stored localpath]] eq [::ftt::read_file $path]}]
    }
    list crossed=[expr {$crossed > 0 && $crossed < 100000}] held=$held \
        ibb=[llength [xsearch $replace content transport -ns $::ftt::NS_IBB]] \
        accepts=[llength [::ftt::jingles d transport-accept]] same=$same \
        [dict get [::ftt::last_update c] -transport]/[dict get [::ftt::last_update c] -state] \
        [dict get [::ftt::last_update d] -transport]/[dict get [::ftt::last_update d] -state] \
        parts=[glob -nocomplain -directory [file join [lindex $::ftt::Dirs(d) 1] attachments p2p] *.part]
} -result {crossed=1 held=1 ibb=1 accepts=1 same=1 ibb/done ibb/done parts=}

test jinglefile-ibb-end-to-end {an IBB-only peer gets the file over the real IBB module} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_IBB
    set path [::ftt::write_file notes.txt 30000]
    c message send_file -chat $::ftt::RBARE -path $path
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0} 400
    set drow [lindex [::ftt::rows d $::ftt::JBARE] 0]
    set datt [lindex [dict get $drow attachments] 0]
    set stored [d file describe -url [dict get $datt url]]
    set same [expr {[::ftt::read_file [dict get $stored localpath]] eq [::ftt::read_file $path]}]
    set du [::ftt::last_update d]
    set cu [::ftt::last_update c]
    # No checksum here: over IBB the receiver has the last block, and says
    # so, before the sender has been acked for it, and the session is over
    # by the time the sender would hash.
    list same=$same [dict get $du -state]/[dict get $du -transport] [dict get $cu -state]/[dict get $cu -transport] \
        [llength [::ftt::wrote_jingle d received $::ftt::NS_FT]] \
        [dict get [lindex [::ftt::rows c $::ftt::RBARE] 0] server_status]
} -result {same=1 done/ibb done/ibb 1 pending}

test jinglefile-ibb-honours-the-answered-block-size {an IBB session-accept with a smaller block-size is what the stream opens with and every block keeps to} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_IBB
    set path [::ftt::write_file notes.txt 3000]
    c message send_file -chat $::ftt::RBARE -path $path
    update
    set sid [lindex [::ftt::sids c] 0]
    set offered [dict get [::ftt::session c $sid] ibb_sid]
    set offerBs ""
    foreach s [c conn get_written] {
        set t [xsearch $s jingle content transport -ns $::ftt::NS_IBB -get node]
        if {$t ne ""} { set offerBs [xsearch $t -get @block-size] }
    }
    c conn clear
    # romeo answers with 1024.
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id acc1 {
        j jingle -ns $::ftt::NS_JINGLE -action session-accept -sid $sid -responder $::ftt::RFULL {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::ftt::NS_FT {
                    j file { j name -body notes.txt; j size -body 3000 }
                }
                j transport -ns $::ftt::NS_IBB -block-size 1024 -sid $offered
            }
        }
    }]
    update
    set open ""
    foreach s [c conn get_written] {
        set o [xsearch $s open -ns http://jabber.org/protocol/ibb -get node]
        if {$o ne ""} { set open $o; set openId [xsearch $s -get @id] }
    }
    set sizes {}
    c conn clear
    c conn feed [j iq -type result -from $::ftt::RFULL -to $::ftt::JFULL -id $openId]
    for {set i 0} {$i < 5} {incr i} {
        update
        set data ""
        foreach s [c conn get_written] {
            if {[xsearch $s data -ns http://jabber.org/protocol/ibb -get node] ne ""} { set data $s }
        }
        c conn clear
        if {$data eq ""} break
        lappend sizes [string length [binary decode base64 [xsearch $data data -get body]]]
        c conn feed [j iq -type result -from $::ftt::RFULL -to $::ftt::JFULL -id [xsearch $data -get @id]]
    }
    list $offerBs [xsearch $open -get @block-size] $sizes
} -result {4096 1024 {1024 1024 952}}

test jinglefile-ibb-peer-close-mid-send-fails-the-transport {the receiver closing the IBB stream before the last block ends the session as a transport that died} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_IBB
    set path [::ftt::write_file notes.txt 30000]
    c message send_file -chat $::ftt::RBARE -path $path
    update
    set sid [lindex [::ftt::sids c] 0]
    set ibbSid [dict get [::ftt::session c $sid] ibb_sid]
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id acc1 {
        j jingle -ns $::ftt::NS_JINGLE -action session-accept -sid $sid -responder $::ftt::RFULL {
            j content -creator initiator -senders initiator -name file {
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid $ibbSid
            }
        }
    }]
    update
    foreach s [c conn get_written] {
        if {[xsearch $s open -ns http://jabber.org/protocol/ibb -get node] ne ""} { set openId [xsearch $s -get @id] }
    }
    c conn clear
    c conn feed [j iq -type result -from $::ftt::RFULL -to $::ftt::JFULL -id $openId]
    update
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id cl1 {
        j close -ns http://jabber.org/protocol/ibb -sid $ibbSid
    }]
    update
    set reason ""
    foreach s [c conn get_written] {
        set jg [xsearch $s jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq "session-terminate"} {
            set reason [xsearch $jg reason * -get tag]
        }
    }
    list [llength [::ftt::sids c]] $reason [dict get [::ftt::last_update c] -transport]
} -result {0 connectivity-error http}

test jinglefile-ibb-block-refused-closes-and-ends-the-session {a block the receiver refuses closes the IBB stream and ends the session at once (connectivity-error), not at the stall timer} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_IBB
    set path [::ftt::write_file notes.txt 30000]
    c message send_file -chat $::ftt::RBARE -path $path
    update
    set sid [lindex [::ftt::sids c] 0]
    set ibbSid [dict get [::ftt::session c $sid] ibb_sid]
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id acc1 {
        j jingle -ns $::ftt::NS_JINGLE -action session-accept -sid $sid -responder $::ftt::RFULL {
            j content -creator initiator -senders initiator -name file {
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid $ibbSid
            }
        }
    }]
    update
    foreach s [c conn get_written] {
        if {[xsearch $s open -ns http://jabber.org/protocol/ibb -get node] ne ""} { set openId [xsearch $s -get @id] }
    }
    c conn clear
    c conn feed [j iq -type result -from $::ftt::RFULL -to $::ftt::JFULL -id $openId]
    update
    foreach s [c conn get_written] {
        if {[xsearch $s data -ns http://jabber.org/protocol/ibb -get node] ne ""} { set dataId [xsearch $s -get @id] }
    }
    c conn clear
    c conn feed [j iq -type error -from $::ftt::RFULL -to $::ftt::JFULL -id $dataId {
        j error -type cancel { j unexpected-request -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    update
    set reason ""
    set closed ""
    foreach s [c conn get_written] {
        set jg [xsearch $s jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq "session-terminate"} {
            set reason [xsearch $jg reason * -get tag]
        }
        if {[xsearch $s close -ns http://jabber.org/protocol/ibb -get @sid] eq $ibbSid} { set closed 1 }
    }
    list [llength [::ftt::sids c]] $closed $reason
} -result {0 1 connectivity-error}

test jinglefile-ibb-open-refused-ends-the-session {an IBB open the receiver refuses ends the session (failed-transport) at once} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_IBB
    set path [::ftt::write_file notes.txt 30000]
    c message send_file -chat $::ftt::RBARE -path $path
    update
    set sid [lindex [::ftt::sids c] 0]
    set ibbSid [dict get [::ftt::session c $sid] ibb_sid]
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id acc1 {
        j jingle -ns $::ftt::NS_JINGLE -action session-accept -sid $sid -responder $::ftt::RFULL {
            j content -creator initiator -senders initiator -name file {
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid $ibbSid
            }
        }
    }]
    update
    foreach s [c conn get_written] {
        if {[xsearch $s open -ns http://jabber.org/protocol/ibb -get node] ne ""} { set openId [xsearch $s -get @id] }
    }
    c conn clear
    c conn feed [j iq -type error -from $::ftt::RFULL -to $::ftt::JFULL -id $openId {
        j error -type cancel { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    update
    set reason ""
    foreach s [c conn get_written] {
        set jg [xsearch $s jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq "session-terminate"} {
            set reason [xsearch $jg reason * -get tag]
        }
    }
    list [llength [::ftt::sids c]] $reason
} -result {0 failed-transport}

test jinglefile-ibb-responder-caps-the-block-size {an offered block-size above XEP-0047's 65535 is answered with 65535} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id big1 {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid ft-big -initiator $::ftt::JFULL {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::ftt::NS_FT {
                    j file { j name -body notes.txt; j size -body 10 }
                }
                j transport -ns $::ftt::NS_IBB -block-size 100000 -sid ibb-big
            }
        }
    }]
    update
    tacky_tap_offers d
    update
    set bs ""
    foreach s [d conn get_written] {
        set jg [xsearch $s jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq "session-accept"} {
            set bs [xsearch $jg content transport -ns $::ftt::NS_IBB -get @block-size]
        }
    }
    set bs
} -result 65535

# ---- the receiver's checks: the hash, the sender, the size -------------------
#
# juliet's side is played by hand here: the offer, the IBB stream and its
# blocks are fed to romeo as juliet's server would carry them, so each can
# say what a real sender would not.

set ::ftt::NS_IBB_XEP http://jabber.org/protocol/ibb

# Offer romeo $name of $size bytes over IBB as juliet, with $hashes as the
# <file/>'s {algo base64} pairs, and accept it as the user would. Returns
# the IBB sid.
proc ::ftt::hand_offer {sid name size hashes} {
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id i-$sid {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid $sid -initiator $::ftt::JFULL {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::ftt::NS_FT {
                    j file {
                        j name -body $name
                        j size -body $size
                        foreach h $hashes {
                            j hash -ns urn:xmpp:hashes:2 -algo [lindex $h 0] -body [lindex $h 1]
                        }
                    }
                }
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-$sid
            }
        }
    }]
    update
    # The user's tap (since 1.2.13 nothing is accepted by itself).
    tacky_tap_offers d
    update
    return ibb-$sid
}

# The IBB stream of that offer, as juliet: the open, then $bytes in blocks.
proc ::ftt::hand_stream {ibbSid bytes {from ""}} {
    if {$from eq ""} { set from $::ftt::JFULL }
    d conn feed [j iq -type set -from $from -to $::ftt::RFULL -id o-$ibbSid {
        j open -ns $::ftt::NS_IBB_XEP -block-size 4096 -sid $ibbSid -stanza iq
    }]
    update
    set seq 0
    for {set off 0} {$off < [string length $bytes]} {incr off 4096} {
        set block [string range $bytes $off [expr {$off + 4095}]]
        d conn feed [j iq -type set -from $from -to $::ftt::RFULL -id b-$ibbSid-$seq {
            j data -ns $::ftt::NS_IBB_XEP -sid $ibbSid -seq $seq -body [binary encode base64 $block]
        }]
        incr seq
        update
    }
}

proc ::ftt::hand_checksum {sid hashes {from ""}} {
    if {$from eq ""} { set from $::ftt::JFULL }
    d conn feed [j iq -type set -from $from -to $::ftt::RFULL -id c-$sid {
        j jingle -ns $::ftt::NS_JINGLE -action session-info -sid $sid {
            j checksum -ns $::ftt::NS_FT -creator initiator -name file {
                j file -ns $::ftt::NS_FT {
                    foreach h $hashes {
                        j hash -ns urn:xmpp:hashes:2 -algo [lindex $h 0] -body [lindex $h 1]
                    }
                }
            }
        }
    }]
    update
}


# What romeo wrote to juliet: the actions of its jingles, and the reasons of
# its terminates.
proc ::ftt::romeo_said {} {
    set out {}
    foreach s [d conn get_written] {
        set jg [xsearch $s jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg eq ""} continue
        set a [xsearch $jg -get @action]
        if {$a eq "session-terminate"} { append a /[xsearch $jg reason * -get tag] }
        if {$a eq "session-info" && [llength [xsearch $jg received]]} { set a received }
        lappend out $a
    }
    return $out
}

test jinglefile-hash-verified-before-the-file-is-taken {a file whose offered hash matches is received, and only then confirmed} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 10000]
    set ibb [::ftt::hand_offer ft-good good.bin 10000 [list [::ftt::sha sha-256 $payload]]]
    ::ftt::hand_stream $ibb $payload
    set row [lindex [::ftt::rows d $::ftt::JBARE] 0]
    set att [lindex [dict get $row attachments] 0]
    set u [::ftt::last_update d]
    list [::ftt::romeo_said] [dict get $att p2p_state] [dict get $u -state] \
        [expr {[d file read -url [dict get $att url]] eq $payload}] [::ftt::sids d] \
        [dict get $att verified] [dict get $u -verified] \
        [dict get [d file describe -url [dict get $att url]] verified]
} -result {{session-accept received session-terminate/success} received done 1 {} 1 1 1}

# S30 (the audit of 2026-10-08): the offers kept for asking again are trimmed
# past OFFER_MAX, the oldest rows' first, as the sent side's are.
test jinglefile-kept-offers-are-trimmed \
    {past OFFER_MAX kept offers, a new one pushes out the oldest rows'} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set saved $::tacky_jinglefile::OFFER_MAX
    set ::tacky_jinglefile::OFFER_MAX 2
    try {
        foreach {k ts} {old1 100 old2 200 old3 300} {
            d jinglefile StatePut p2p_offer "$::ftt::JBARE|$ts" [dict create peer $::ftt::JFULL \
                name $k size 1 mime "" hashes {} ts $ts]
        }
        set payload [::ftt::bytes 6000]
        ::ftt::hand_offer ft-trim trim.bin 6000 [list [::ftt::sha sha-256 $payload]]
        set kept [dict keys [d jinglefile StateList p2p_offer]]
        set ts [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] timestamp]
        list [llength $kept] [expr {"$::ftt::JBARE|$ts" in $kept}] [expr {"$::ftt::JBARE|300" in $kept}]
    } finally {
        set ::tacky_jinglefile::OFFER_MAX $saved
    }
} -result {2 1 1}

# One offer per test: two id-less offer rows from one sender in the same
# second are taken for one by the store's content fallback (messagestore
# IsDuplicate), which is the messaging module's to fix.
test jinglefile-hash-in-another-function-is-checked {an offer hashed in sha3-256 alone is checked in sha3-256} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 6000]
    set ibb [::ftt::hand_offer ft-sha3 good.bin 6000 [list [::ftt::sha sha3-256 $payload]]]
    ::ftt::hand_stream $ibb $payload
    ::ftt::romeo_said
} -result {session-accept received session-terminate/success}

test jinglefile-hash-mismatch-in-another-function-is-refused {an offer whose sha3-256 does not match is refused though no sha-256 was given} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 6000]
    set bad [::ftt::hand_offer ft-sha3b bad.bin 6000 [list [::ftt::sha sha3-256 other]]]
    ::ftt::hand_stream $bad $payload
    ::ftt::romeo_said
} -result {session-accept session-terminate/media-error}

test jinglefile-checksum-mismatch-refuses-the-file {bytes that do not match the offered hash are refused: media-error, no receipt, the row failed, nothing kept} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 10000]
    set ibb [::ftt::hand_offer ft-bad bad.bin 10000 [list [::ftt::sha sha-256 "some other file"]]]
    set part [dict get [::ftt::session d ft-bad] part]
    ::ftt::hand_stream $ibb $payload
    set row [lindex [::ftt::rows d $::ftt::JBARE] 0]
    set att [lindex [dict get $row attachments] 0]
    set kept [glob -nocomplain -directory [file join [lindex $::ftt::Dirs(d) 0] attachments] *]
    set u [::ftt::last_update d]
    list [::ftt::romeo_said] [dict get $att url] [dict get $row fail_reason] \
        [dict get $u -state]/[dict get $u -error] [file exists $part] $kept [::ftt::sids d]
} -result {{session-accept session-terminate/media-error} {} failed {failed/checksum mismatch} 0 {} {}}

test jinglefile-late-checksum-decides {an offer with no hash waits after its last byte for the checksum, which lets it in} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 5000]
    set ibb [::ftt::hand_offer ft-late late.bin 5000 {}]
    ::ftt::hand_stream $ibb $payload
    set waiting [dict get [::ftt::session d ft-late] state]
    set before [::ftt::romeo_said]
    d conn clear
    ::ftt::hand_checksum ft-late [list [::ftt::sha sha-256 $payload]]
    set att [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    list $waiting $before [::ftt::romeo_said] [::ftt::sids d] \
        [dict get $att verified] [dict get [::ftt::last_update d] -verified]
} -result {verifying session-accept {received session-terminate/success} {} 1 1}

test jinglefile-late-checksum-mismatch-refuses {a checksum after the last byte that does not match refuses the file} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 5000]
    set ibb [::ftt::hand_offer ft-late2 late2.bin 5000 {}]
    ::ftt::hand_stream $ibb $payload
    ::ftt::hand_checksum ft-late2 [list [::ftt::sha sha-512 "not it"]]
    list [::ftt::romeo_said] [::ftt::sids d]
} -result {{session-accept session-terminate/media-error} {}}

test jinglefile-no-hash-at-all-is-kept-unverified {a plain file whose sender never gives a hash is kept, marked unverified, once the wait runs out} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set saved $::tacky_jinglefile::CHECKSUM_WAIT_MS
    set ::tacky_jinglefile::CHECKSUM_WAIT_MS 20
    try {
        set payload [::ftt::bytes 3000]
        set ibb [::ftt::hand_offer ft-none none.bin 3000 {}]
        ::ftt::hand_stream $ibb $payload
        set waiting [dict get [::ftt::session d ft-none] state]
        after 60 {set ::ftt::tick 1}; vwait ::ftt::tick
        set row [lindex [::ftt::rows d $::ftt::JBARE] 0]
        set att [lindex [dict get $row attachments] 0]
        set u [::ftt::last_update d]
        list $waiting [::ftt::romeo_said] [dict get $u -state]/[dict get $u -error]/[dict get $u -verified] \
            [dict get $att p2p_state] [dict get $att verified] \
            [expr {[d file read -url [dict get $att url]] eq $payload}] \
            [dict get [d file describe -url [dict get $att url]] verified] [::ftt::sids d]
    } finally {
        set ::tacky_jinglefile::CHECKSUM_WAIT_MS $saved
    }
} -result {verifying {session-accept received session-terminate/success} done//0 received 0 1 0 {}}

test jinglefile-no-hash-at-all-is-kept-at-the-senders-end {a plain file with no hash whose sender ends the session is kept unverified at once, with no receipt sent back} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 3000]
    set ibb [::ftt::hand_offer ft-none3 none3.bin 3000 {}]
    ::ftt::hand_stream $ibb $payload
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id t-none3 {
        j jingle -ns $::ftt::NS_JINGLE -action session-terminate -sid ft-none3 {
            j reason { j success }
        }
    }]
    update
    set att [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    set u [::ftt::last_update d]
    list [::ftt::romeo_said] [dict get $u -state]/[dict get $u -verified] \
        [dict get $att p2p_state] [dict get $att verified] [::ftt::sids d]
} -result {session-accept done/0 received 0 {}}

test jinglefile-checksum-wait-is-short-of-the-senders-grace {the wait for a checksum ends well before a sender like ours gives up on its receipt} -body {
    expr {$::tacky_jinglefile::CHECKSUM_WAIT_MS > 0
        && 2 * $::tacky_jinglefile::CHECKSUM_WAIT_MS <= $::tacky_jinglefile::DONE_GRACE_MS}
} -result 1

test jinglefile-uncheckable-hash-kept-unverified-at-the-senders-end {a file hashed only in a function we lack is kept unverified when the sender ends the session, no checksum having come} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 3000]
    set ibb [::ftt::hand_offer ft-none2 none2.bin 3000 {{md5 AAAA}}]
    ::ftt::hand_stream $ibb $payload
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id t-none2 {
        j jingle -ns $::ftt::NS_JINGLE -action session-terminate -sid ft-none2 {
            j reason { j success }
        }
    }]
    update
    set att [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    set u [::ftt::last_update d]
    list [::ftt::romeo_said] [dict get $u -state]/[dict get $u -error]/[dict get $u -verified] \
        [dict get $att p2p_state] [dict get $att verified] \
        [expr {[d file read -url [dict get $att url]] eq $payload}] [::ftt::sids d]
} -result {session-accept done//0 received 0 1 {}}

test jinglefile-more-bytes-than-announced-are-refused {a sender that streams past the announced size fails the transfer before anything is filed} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 5000]
    set ibb [::ftt::hand_offer ft-long long.bin 4000 [list [::ftt::sha sha-256 [string range $payload 0 3999]]]]
    ::ftt::hand_stream $ibb $payload
    set u [::ftt::last_update d]
    list [::ftt::romeo_said] [dict get $u -state]/[dict get $u -error] \
        [glob -nocomplain -directory [file join [lindex $::ftt::Dirs(d) 0] attachments] *] [::ftt::sids d]
} -result {{session-accept session-terminate/failed-application} {failed/more bytes than announced} {} {}}

test jinglefile-empty-offer-is-refused {a peer's offer of an empty file is refused} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    d conn clear
    ::ftt::hand_offer ft-empty empty.bin 0 {}
    set answer ""
    foreach st [d conn get_written] {
        if {[xsearch $st -get @id] eq "i-ft-empty"} {
            set answer [xsearch $st -get @type]/[xsearch $st error -get @type]/[xsearch $st error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag]
        }
    }
    list $answer [::ftt::romeo_said] [::ftt::sids d] rows=[llength [::ftt::rows d $::ftt::JBARE]] \
        updates=[llength [::ftt::updates d]]
} -result {error/cancel/not-acceptable {} {} rows=0 updates=0}

test jinglefile-actions-from-a-spoofed-jid-are-refused {jingle actions for a live sid from anyone but its peer are item-not-found and change nothing} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 5000]
    set ibb [::ftt::hand_offer ft-live live.bin 5000 {}]
    d conn clear
    set answers {}
    foreach {from action} [list juliet@capulet.lit/other session-terminate \
            mallory@evil.example/x session-info $::ftt::JBARE session-terminate] {
        d conn feed [j iq -type set -from $from -to $::ftt::RFULL -id s-$action {
            j jingle -ns $::ftt::NS_JINGLE -action $action -sid ft-live {
                if {$action eq "session-terminate"} {
                    j reason { j success }
                } else {
                    j checksum -ns $::ftt::NS_FT -creator initiator -name file {
                        j file -ns $::ftt::NS_FT {
                            j hash -ns urn:xmpp:hashes:2 -algo sha-256 \
                                -body [lindex [::ftt::sha sha-256 $payload] 1]
                        }
                    }
                }
            }
        }]
        update
        set iq [lindex [d conn get_written] end]
        lappend answers [xsearch $iq -get @to]/[xsearch $iq error * -get tag]/[xsearch $iq error unknown-session -ns urn:xmpp:jingle:errors:1 -get tag]
    }
    set live [dict get [::ftt::session d ft-live] state]/[dict get [::ftt::session d ft-live] remote_hashes]
    # The IBB stream from the stranger is refused too; the real peer's goes on.
    ::ftt::hand_stream $ibb $payload mallory@evil.example/x
    set afterStranger [dict get [::ftt::session d ft-live] received]
    list $answers $live $afterStranger
} -result {{juliet@capulet.lit/other/item-not-found/unknown-session mallory@evil.example/x/item-not-found/unknown-session juliet@capulet.lit/item-not-found/unknown-session} connecting/ 0}

test jinglefile-out-of-order-is-a-jingle-error {a session-accept to the session's responder is unexpected-request with the Jingle out-of-order condition} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::hand_offer ft-ooo x.bin 10 {}
    d conn clear
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id acc-ooo {
        j jingle -ns $::ftt::NS_JINGLE -action session-accept -sid ft-ooo -responder $::ftt::JFULL {
            j content -creator initiator -name file {
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-ft-ooo
            }
        }
    }]
    set iq [lindex [d conn get_written] end]
    list [xsearch $iq -get @type] [xsearch $iq error -get @type] \
        [xsearch $iq error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag] \
        [xsearch $iq error * -ns urn:xmpp:jingle:errors:1 -get tag]
} -result {error wait unexpected-request out-of-order}

test jinglefile-second-session-accept-is-out-of-order {a second session-accept on a direct transfer is out-of-order} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_IBB
    set path [::ftt::write_file notes.txt 3000]
    c message send_file -chat $::ftt::RBARE -path $path
    update
    set sid [lindex [::ftt::sids c] 0]
    set ibbSid [dict get [::ftt::session c $sid] ibb_sid]
    set answers {}
    set opens 0
    foreach id {acc1 acc2} {
        c conn clear
        c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id $id {
            j jingle -ns $::ftt::NS_JINGLE -action session-accept -sid $sid -responder $::ftt::RFULL {
                j content -creator initiator -senders initiator -name file {
                    j description -ns $::ftt::NS_FT {
                        j file { j name -body notes.txt; j size -body 3000; j range -offset 1000 }
                    }
                    j transport -ns $::ftt::NS_IBB -block-size 4096 -sid $ibbSid
                }
            }
        }]
        update
        foreach st [c conn get_written] {
            if {[xsearch $st -get @id] eq $id} {
                lappend answers [xsearch $st -get @type]/[xsearch $st error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag]/[xsearch $st error * -ns urn:xmpp:jingle:errors:1 -get tag]
            }
            if {[xsearch $st open -ns $::ftt::NS_IBB_XEP -get node] ne ""} { incr opens }
        }
    }
    set s [::ftt::session c $sid]
    list $answers opens=$opens [dict get $s state] [dict get $s range_offset] [dict get $s sent]
} -result {{result// error/unexpected-request/out-of-order} opens=1 connecting 1000 1000}

test jinglefile-accept-crossing-the-replace-is-taken-for-its-range {a session-accept that crosses the initiator's own transport-replace is acked and its range kept, the transport left to the transport-accept} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 3000]
    set sid [::ftt::start_send $path]
    # The initiate's pc fails before romeo's answer: the replace to IBB
    # goes out, and the answer to the first pc arrives while it is in
    # flight.
    set firstPc [::ftt::pc c $sid]
    mockrtc::fire $firstPc connectionState state failed
    update
    set state [dict get [::ftt::session c $sid] state]
    set applied [llength [mockrtc::calls set-remote-description]]
    c conn clear
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id acc-x {
        j jingle -ns $::ftt::NS_JINGLE -action session-accept -sid $sid -responder $::ftt::RFULL {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::ftt::NS_FT {
                    j file { j name -body pic.png; j size -body 3000; j range -offset 2000 }
                }
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-x
            }
        }
    }]
    update
    set answer ""
    foreach st [c conn get_written] {
        if {[xsearch $st -get @id] eq "acc-x"} { set answer [xsearch $st -get @type] }
    }
    set s [::ftt::session c $sid]
    list $state $answer [dict get $s state] [dict get $s range_offset] \
        [dict get $s transport] pc=[dict get $s pc] \
        applied=[expr {[llength [mockrtc::calls set-remote-description]] - $applied}]
} -result {replacing result replacing 2000 ibb pc= applied=0}

test jinglefile-crossing-transport-replaces-tie-break {a responder's transport-replace crossing the initiator's own is refused conflict with the Jingle tie-break condition, and the initiator's replace stays in charge} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 3000]
    set sid [::ftt::start_send $path]
    # The initiate's pc fails: the replace to IBB goes out, and romeo's own
    # request for IBB crosses it.
    mockrtc::fire [::ftt::pc c $sid] connectionState state failed
    update
    set before [dict get [::ftt::session c $sid] state]
    c conn clear
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id rep-x {
        j jingle -ns $::ftt::NS_JINGLE -action transport-replace -sid $sid -initiator $::ftt::JFULL {
            j content -creator initiator -name file {
                j transport -ns $::ftt::NS_IBB -sid ibb-r -block-size 4096
            }
        }
    }]
    update
    set answer ""
    foreach st [c conn get_written] {
        if {[xsearch $st -get @id] eq "rep-x"} {
            set answer [xsearch $st -get @type]/[xsearch $st error -get @type]/[xsearch $st error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag]/[xsearch $st error * -ns urn:xmpp:jingle:errors:1 -get tag]
        }
    }
    set s [::ftt::session c $sid]
    list $before $answer [dict get $s state] [dict get $s transport]
} -result {replacing error/cancel/conflict/tie-break replacing ibb}

test jinglefile-transport-reject-of-the-last-transport-ends-the-transfer {romeo refusing the initiator's transport-replace to IBB, the last transport of its order, is acked and ends the transfer with failed-transport; a transport-reject with no replace pending is out of order} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 3000]
    set sid [::ftt::start_send $path]
    set reject [list j jingle -ns $::ftt::NS_JINGLE -action transport-reject -sid $sid {
        j content -creator initiator -name file
    }]
    # Before any replace: refused as out of order, the transfer untouched.
    c conn clear
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id rej-early $reject]
    update
    set early ""
    foreach st [c conn get_written] {
        if {[xsearch $st -get @id] eq "rej-early"} {
            set early [xsearch $st -get @type]/[xsearch $st error * -ns urn:xmpp:jingle:errors:1 -get tag]
        }
    }
    set before [dict get [::ftt::session c $sid] state]
    # The pc fails: the replace to IBB goes out, which romeo refuses.
    mockrtc::fire [::ftt::pc c $sid] connectionState state failed
    update
    set replacing [dict get [::ftt::session c $sid] state]
    c conn clear
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id rej-x $reject]
    update
    set answer ""
    set terminate ""
    foreach st [c conn get_written] {
        if {[xsearch $st -get @id] eq "rej-x"} { set answer [xsearch $st -get @type] }
        set jg [xsearch $st jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq "session-terminate"} {
            set terminate [xsearch $jg reason * -get tag]
        }
    }
    list $early $before $replacing $answer $terminate [::ftt::sids c]
} -result {error/out-of-order offering replacing result failed-transport {}}

test jinglefile-mid-session-actions-are-answered-as-the-xep-says {the actions a transfer does not drive are answered as XEP-0166 has it: content-add rejected, content-modify answered with the senders as they are, infos and stray answers refused, an empty session-info (a ping) acked and one with a payload a transfer does not know refused, an unknown action bad-request, and content-remove ends the session} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::hand_offer ft-mid x.bin 10 {}
    set answers {}
    foreach {action body} [list \
            content-add {j content -creator initiator -name extra {
                j description -ns $::ftt::NS_FT { j file { j name -body y.bin; j size -body 5 } }
            }} \
            content-modify {j content -creator initiator -name file -senders responder} \
            description-info {j content -creator initiator -name file {
                j description -ns $::ftt::NS_FT { j file { j name -body z.bin } }
            }} \
            security-info {j content -creator initiator -name file} \
            session-info {} \
            session-info {j ringing -ns urn:xmpp:jingle:apps:rtp:info:1} \
            content-accept {j content -creator initiator -name extra} \
            transport-accept {j content -creator initiator -name file {
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-ft-mid
            }} \
            frobnicate {j content -creator initiator -name file} \
            content-remove {j content -creator initiator -name file}] {
        d conn clear
        d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id a-$action {
            j jingle -ns $::ftt::NS_JINGLE -action $action -sid ft-mid { eval $body }
        }]
        update
        set said [::ftt::romeo_said]
        foreach st [d conn get_written] {
            set jg [xsearch $st jingle -ns $::ftt::NS_JINGLE -get node]
            if {$jg ne "" && [xsearch $jg -get @action] in {content-reject content-modify}} {
                set [string map {content- ""} [xsearch $jg -get @action]] $jg
            }
            if {[xsearch $st -get @id] ne "a-$action"} continue
            set a [xsearch $st -get @type]
            if {$a eq "error"} {
                append a /[xsearch $st error -get @type]/[xsearch $st error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag]/[xsearch $st error * -ns urn:xmpp:jingle:errors:1 -get tag]
            }
            lappend answers $action=$a[expr {[llength $said] ? "+[join $said +]" : ""}]
        }
        if {$action eq "content-remove"} break
        lappend answers [dict get [::ftt::session d ft-mid] state]
    }
    # What the content-reject and the content-modify named.
    list $answers \
        reject=[xsearch $reject content -get @name]/[xsearch $reject reason * -get tag] \
        modify=[xsearch $modify content -get @name]/[xsearch $modify content -get @senders] \
        sids=[::ftt::sids d] row=[dict get [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0] p2p_state]
} -result {{content-add=result+content-reject connecting content-modify=result+content-modify connecting description-info=error/modify/feature-not-implemented/unsupported-info connecting security-info=error/modify/feature-not-implemented/unsupported-info connecting session-info=result connecting session-info=error/modify/feature-not-implemented/unsupported-info connecting content-accept=error/wait/unexpected-request/out-of-order connecting transport-accept=error/wait/unexpected-request/out-of-order connecting frobnicate=error/cancel/bad-request/ connecting content-remove=result+session-terminate/cancel} reject=extra/failed-application modify=file/initiator sids= row=cancelled}

# ---- JET (XEP-0391): the peer's feature, the offer's key, the tag ------------
#
# The OMEMO key transport is stood in for: keyTransport and openKeyTransport
# answer what a ratchet would, so each case can say what a peer or its
# device would. The cipher is the real one (tackyomemo's media_encrypt_with).

set ::ftt::NS_JET urn:xmpp:jingle:jet:0
set ::ftt::NS_JET_OMEMO urn:xmpp:jingle:jet-omemo:0
set ::ftt::JET_KEY [binary decode hex 00112233445566778899aabbccddeeff]
set ::ftt::JET_IV  [binary decode hex 0102030405060708090a0b0c]

# Run $body with openKeyTransport (and keyTransport) answering $kt.
proc ::ftt::with_kt {kt body} {
    mock_rename ::tacky_omemo openKeyTransport openKeyTransport.real
    mock_rename ::tacky_omemo keyTransport keyTransport.real
    mock_proc ::tacky_omemo openKeyTransport {encNode peer} \
        [list return $kt]
    mock_proc ::tacky_omemo keyTransport {peer {len 16}} {
        return [dict create key $::ftt::JET_KEY iv $::ftt::JET_IV \
            enc [j encrypted -ns eu.siacs.conversations.axolotl]]
    }
    try {
        uplevel 1 $body
    } finally {
        mock_rename ::tacky_omemo openKeyTransport {}
        mock_rename ::tacky_omemo keyTransport {}
        mock_rename ::tacky_omemo openKeyTransport.real openKeyTransport
        mock_rename ::tacky_omemo keyTransport.real keyTransport
    }
}

# A JET offer of $size plaintext bytes, as juliet, over IBB; the <security/>
# names $secName (the content is `file`).
proc ::ftt::hand_jet_offer {sid size hashes {secName file}
        {cipher urn:xmpp:ciphers:aes-128-gcm-nopadding:0} {type eu.siacs.conversations.axolotl}} {
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id i-$sid {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid $sid -initiator $::ftt::JFULL {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::ftt::NS_FT {
                    j file {
                        j name -body secret.bin
                        j size -body $size
                        foreach h $hashes {
                            j hash -ns urn:xmpp:hashes:2 -algo [lindex $h 0] -body [lindex $h 1]
                        }
                    }
                }
                j security -ns $::ftt::NS_JET -name $secName -cipher $cipher -type $type {
                    j encrypted -ns eu.siacs.conversations.axolotl
                }
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-$sid
            }
        }
    }]
    update
    # The user's tap (since 1.2.13 nothing is accepted by itself).
    tacky_tap_offers d
    update
    return ibb-$sid
}

set ::ftt::KT_OK [dict create status ok key $::ftt::JET_KEY iv $::ftt::JET_IV device 7 trust trusted]

test jinglefile-jet-needs-the-peers-feature {an encrypted chat's file goes direct only to a device advertising JET and its OMEMO envelope} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set path [::ftt::write_file secret.png 3000]
    ::ftt::with_kt $::ftt::KT_OK {
        ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
        set without [c jinglefile send -id 11 -chat $::ftt::RBARE -to $::ftt::RFULL \
            -path $path -encrypt 1]
        ::ftt::give_caps c $::ftt::RFULL [concat $::ftt::FEATS_DC $::ftt::NS_JET]
        set halfway [c jinglefile send -id 12 -chat $::ftt::RBARE -to $::ftt::RFULL \
            -path $path -encrypt 1]
        ::ftt::give_caps c $::ftt::RFULL [concat $::ftt::FEATS_DC $::ftt::NS_JET $::ftt::NS_JET_OMEMO]
        set with [c jinglefile send -id 13 -chat $::ftt::RBARE -to $::ftt::RFULL \
            -path $path -encrypt 1]
    }
    set sid [lindex [::ftt::sids c] 0]
    list $without $halfway $with [llength [::ftt::sids c]] [dict get [::ftt::session c $sid] jet]
} -result {0 0 1 1 1}

# Issue #132. $body with juliet's OMEMO keys for romeo as ::ftt::keys says:
# `wait` (being fetched), `none` (no fetch would help), else there.
proc ::ftt::with_keys {body} {
    ::ftt::contacts
    c omemo set_enabled -jid $::ftt::RBARE -value 1
    ::ftt::give_caps c $::ftt::RFULL [concat $::ftt::FEATS_DC $::ftt::NS_JET $::ftt::NS_JET_OMEMO]
    set ::ftt::keys wait
    ::ftt::with_kt $::ftt::KT_OK {
        mock_rename ::tacky_omemo keyTransport keyTransport.there
        mock_proc ::tacky_omemo keyTransport {peer {len 16}} {
            switch -- $::ftt::keys {
                wait { return -code error -errorcode TACKY_OMEMO_NOT_READY "fetching keys for $peer" }
                none { return -code error -errorcode TACKY_OMEMO_TERMINAL "no usable recipients for $peer" }
            }
            $self keyTransport.there $peer $len
        }
        try { uplevel 1 $body } finally {
            mock_rename ::tacky_omemo keyTransport {}
            mock_rename ::tacky_omemo keyTransport.there keyTransport
        }
    }
}
# {sessions, their state, jingle stanzas written, whether a slot was asked,
# the row's status and fail_reason}.
proc ::ftt::keys_state {} {
    ::ftt::pump 3
    set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
    set sid [lindex [::ftt::sids c] 0]
    list [llength [::ftt::sids c]] [if {$sid ne ""} {dict get [::ftt::session c $sid] state}] \
        [llength [::ftt::wrote c jingle $::ftt::NS_JINGLE]] \
        [dict get $row server_status] [dict get $row fail_reason]
}

test jinglefile-jet-send-waits-for-the-keys {a file for an OMEMO chat whose keys are being fetched waits, shown as a transfer, and is offered directly once they are there, whatever another contact's keys do; a contact's file with no key to come goes by upload} \
    -constraints omemoBuilt {*}$::ftt::common -body {
    ::ftt::with_keys {
        set ts [c message send_file -chat $::ftt::RBARE -path [::ftt::write_file k1.bin 1000]]
        set out [list [::ftt::keys_state] [dict get [::ftt::last_update c] -state] [dict get [::ftt::last_update c] -id]]
        c bus publish omemo:<DevicelistResolved> -jid $::ftt::RBARE
        lappend out [::ftt::keys_state]
        set ::ftt::keys there
        c bus publish omemo:<SessionReady> -jid mercutio@montague.lit
        lappend out [::ftt::keys_state]
        c bus publish omemo:<SessionReady> -jid $::ftt::RBARE
        set sid [lindex [::ftt::sids c] 0]
        ::ftt::pump 3
        mockrtc::fire [::ftt::pc c $sid] localDescription sdp [::ftt::sdp offer] sdpType offer
        lappend out [::ftt::keys_state] [llength [::ftt::jingles c session-initiate]] \
            [expr {[lindex $out 2] == $ts}]
        lreplace $out 2 2
    }
} -result {{1 keys 0 uploading {}} active {1 keys 0 uploading {}} {1 keys 0 uploading {}} {1 offering 1 uploading {}} 1 1}

test jinglefile-jet-send-keys-that-never-come-upload {a file waiting for keys goes by upload when none come within KEYS_WAIT_MS, when OMEMO says none will, and when a fresh stream ends the wait; the contact's device hears nothing} \
    -constraints omemoBuilt {*}$::ftt::common -body {
    set wait $::tacky_jinglefile::KEYS_WAIT_MS
    try {
        ::ftt::with_keys {
            set out {}
            foreach end {time none stream} {
                set ::ftt::keys wait
                set ::tacky_jinglefile::KEYS_WAIT_MS [expr {$end eq "time" ? 50 : 60000}]
                set before [llength [::ftt::events c file <Update>]]
                set ts [c message send_file -chat $::ftt::RBARE -path [::ftt::write_file $end.bin 1000]]
                lappend out [llength [::ftt::sids c]]
                switch -- $end {
                    time   { after 80; update }
                    none   { set ::ftt::keys none; c bus publish omemo:<SelfReady> }
                    stream { c conn fire_ready 0 }
                }
                set last [lindex [lsearch -all -inline -index [expr {1 + [lsearch [::ftt::last_update c] -id]}] \
                    [::ftt::updates c] $ts] end]
                lappend out [llength [::ftt::sids c]] [dict getdef $last -transport ""] [dict get $last -state] \
                    [dict get [lindex [c message messagestore get ids $::ftt::RBARE [list $ts]] 0] server_status]
            }
            ::ftt::pump 3
            lappend out [llength [::ftt::wrote c jingle $::ftt::NS_JINGLE]]
        }
    } finally {
        set ::tacky_jinglefile::KEYS_WAIT_MS $wait
    }
    set out
} -result {1 0 http active uploading 1 0 http active uploading 1 0 http active uploading 0}

test jinglefile-jet-send-cancelled-while-waiting-for-keys {the user's cancel, the message's deletion and the account's end stop a file that waits for keys: no terminate for a session never offered, no upload, and keys that come later or the wait's end do nothing} \
    -constraints omemoBuilt {*}$::ftt::common -body {
    set wait $::tacky_jinglefile::KEYS_WAIT_MS
    set ::tacky_jinglefile::KEYS_WAIT_MS 60
    try {
        ::ftt::with_keys {
            set ts [c message send_file -chat $::ftt::RBARE -path [::ftt::write_file w1.bin 1000]]
            c file cancel -id $ts
            set ::ftt::keys there
            c bus publish omemo:<SessionReady> -jid $::ftt::RBARE
            after 80
            set out [list [::ftt::keys_state]]
            set ::ftt::keys wait
            set ts [c message send_file -chat $::ftt::RBARE -path [::ftt::write_file w2.bin 1000]]
            c message delete -chat $::ftt::RBARE -ids [list [row_id_of c $::ftt::RBARE $ts]]
            after 80
            lappend out [::ftt::keys_state] [llength [::ftt::rows c $::ftt::RBARE]]
            c message send_file -chat $::ftt::RBARE -path [::ftt::write_file w3.bin 1000]
            set errors {}
            set saved [interp bgerror {}]
            interp bgerror {} {apply {{msg opts} { lappend ::ftt::bg $msg }}}
            set ::ftt::bg {}
            c jinglefile destroy
            after 80
            update
            interp bgerror {} $saved
            lappend out $::ftt::bg
        }
    } finally {
        set ::tacky_jinglefile::KEYS_WAIT_MS $wait
    }
    set out
} -result {{0 {} 0 failed cancelled} {0 {} 0 failed cancelled} 1 {}}

test jinglefile-jet-offer-naming-another-content-is-refused {a <security/> whose name is not the content's is refused security-error before any row} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::with_kt $::ftt::KT_OK {
        ::ftt::hand_jet_offer ft-jname 100 {} other-content
    }
    list [::ftt::romeo_said] [llength [::ftt::rows d $::ftt::JBARE]] [::ftt::sids d]
} -result {session-terminate/security-error 0 {}}

test jinglefile-jet-offer-from-an-untrusted-device-is-refused {a key transport the ratchet refuses as untrusted, or opens from a device marked untrusted, is refused security-error} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::with_kt {status untrusted reason untrusted device 7} {
        ::ftt::hand_jet_offer ft-unt 100 {}
    }
    set first [::ftt::romeo_said]
    d conn clear
    ::ftt::with_kt [dict replace $::ftt::KT_OK trust untrusted] {
        ::ftt::hand_jet_offer ft-unt2 100 {}
    }
    list $first [::ftt::romeo_said] [llength [::ftt::rows d $::ftt::JBARE]] [::ftt::sids d]
} -result {session-terminate/security-error session-terminate/security-error 0 {}}

test jinglefile-jet-xep0396-is-aes128-only {an OMEMO 0.3 key transport under AES-256-GCM, or under the JET-OMEMO 2 type, is refused security-error before any row} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set out {}
    ::ftt::with_kt $::ftt::KT_OK {
        ::ftt::hand_jet_offer ft-256 100 {} file urn:xmpp:ciphers:aes-256-gcm-nopadding:0
        lappend out [::ftt::romeo_said]
        d conn clear
        ::ftt::hand_jet_offer ft-t2 100 {} file urn:xmpp:ciphers:aes-128-gcm-nopadding:0 \
            https://ns.another.im/jingle/jet-omemo/2
        lappend out [::ftt::romeo_said]
    }
    list {*}$out [llength [::ftt::rows d $::ftt::JBARE]] [::ftt::sids d]
} -result {session-terminate/security-error session-terminate/security-error 0 {}}

# Interop #9 P4: XEP-0396's example, Dino and Conversations spell the
# cipher without ":0"; its text names XEP-0391's URN with it. Either is
# taken (the sending side: test_jinglefile_seal.tcl).
test jinglefile-jet-xep0396-cipher-without-the-0 {a XEP-0396 offer naming urn:xmpp:ciphers:aes-128-gcm-nopadding, as Dino and Conversations write it, lands as its plaintext} -constraints omemoBuilt \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set plain [::ftt::bytes 3000]
    set wire [::tacky::omemo::media_encrypt_with $::ftt::JET_KEY $::ftt::JET_IV $plain]
    ::ftt::with_kt $::ftt::KT_OK {
        set ibb [::ftt::hand_jet_offer ft-dino 3000 [list [::ftt::sha sha-256 $wire]] file \
            urn:xmpp:ciphers:aes-128-gcm-nopadding]
        ::ftt::hand_stream $ibb $wire
    }
    set att [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    list [::ftt::romeo_said] [expr {[d file read -url [dict get $att url]] eq $plain}]
} -result {{session-accept received session-terminate/success} 1}

test jinglefile-jet-offer-received {a JET file whose tag verifies lands as its plaintext} -constraints omemoBuilt \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set plain [::ftt::bytes 5000]
    set wire [::tacky::omemo::media_encrypt_with $::ftt::JET_KEY $::ftt::JET_IV $plain]
    ::ftt::with_kt $::ftt::KT_OK {
        set ibb [::ftt::hand_jet_offer ft-jet 5000 [list [::ftt::sha sha-256 $wire]]]
        ::ftt::hand_stream $ibb $wire
    }
    set att [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    list [::ftt::romeo_said] [expr {[d file read -url [dict get $att url]] eq $plain}]
} -result {{session-accept received session-terminate/success} 1}

test jinglefile-jet-tampered-bytes-are-refused "a JET file whose GCM tag fails is refused media-error and nothing is kept" -constraints omemoBuilt \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set plain [::ftt::bytes 5000]
    set wire [::tacky::omemo::media_encrypt_with $::ftt::JET_KEY $::ftt::JET_IV $plain]
    binary scan $wire c* vals
    lset vals 100 [expr {([lindex $vals 100] ^ 0x01) & 0xff}]
    set wire [binary format c* $vals]
    # The hash is of the tampered bytes: what a sender in the middle
    # would announce. Only the tag can tell.
    ::ftt::with_kt $::ftt::KT_OK {
        set ibb [::ftt::hand_jet_offer ft-tamper 5000 [list [::ftt::sha sha-256 $wire]]]
        ::ftt::hand_stream $ibb $wire
    }
    set row [lindex [::ftt::rows d $::ftt::JBARE] 0]
    set att [lindex [dict get $row attachments] 0]
    list [::ftt::romeo_said] [dict get $att url] [dict get $att p2p_state] \
        [dict get [::ftt::last_update d] -state] \
        [glob -nocomplain -directory [file join [lindex $::ftt::Dirs(d) 0] attachments] *]
} -result {{session-accept session-terminate/media-error} {} failed failed {}}

# The type and the error condition of romeo's answer to the IQ $id.
proc ::ftt::answer_to {id} {
    foreach st [d conn get_written] {
        if {[xsearch $st -get @id] eq $id} {
            return [xsearch $st -get @type]/[xsearch $st error -get @type]/[xsearch $st error * -ns urn:ietf:params:xml:ns:xmpp-stanzas -get tag]
        }
    }
    return ""
}

# An offer from $from of $name ($size bytes, <media-type/> $mime when not
# ""), over IBB; with $jet the file is keyed under XEP-0396.
proc ::ftt::offer_from {from sid name size {mime ""} {jet 0}} {
    d conn feed [j iq -type set -from $from -to $::ftt::RFULL -id i-$sid {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid $sid -initiator $from {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::ftt::NS_FT {
                    j file {
                        j name -body $name
                        j size -body $size
                        if {$mime ne ""} { j media-type -body $mime }
                    }
                }
                if {$jet} {
                    j security -ns $::ftt::NS_JET -name file \
                            -cipher urn:xmpp:ciphers:aes-128-gcm-nopadding:0 \
                            -type eu.siacs.conversations.axolotl {
                        j encrypted -ns eu.siacs.conversations.axolotl
                    }
                }
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-$sid
            }
        }
    }]
    update
}

# AUDIT-2026-10-22 item 16: a JET offer's <file/> crosses the server in
# clear, so the row shown as encrypted does not take its media type and
# says its name is unauthenticated.
test jinglefile-jet-offer-type-is-not-taken {a JET offer's media type is not taken (the name's own mapping stands) and its row's name is marked unauthenticated; a plain offer's type is taken} -constraints omemoBuilt \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::with_kt $::ftt::KT_OK {
        ::ftt::offer_from $::ftt::JFULL ft-jtype report.pdf 100 text/html 1
    }
    ::ftt::offer_from $::ftt::JFULL ft-ptype page.pdf 100 text/html 0
    set out {}
    foreach row [::ftt::rows d $::ftt::JBARE] {
        set att [lindex [dict get $row attachments] 0]
        lappend out [list [dict get $att name] [dict get $att mime] \
            [dict getdef $att name_unauthenticated 0] [dict get $row encryption]]
    }
    lsort $out
} -result {{page.pdf text/html 0 {}} {report.pdf application/pdf 1 omemo}}

# AUDIT-2026-10-22 item 19: JET is sealed and checked whole in memory.
test jinglefile-jet-size-cap {a JET file past JET_MAX is not sent direct, and a JET offer past it is refused not-acceptable before its key is opened} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set max $::tacky_jinglefile::JET_MAX
    set ::tacky_jinglefile::JET_MAX 2000
    set opened 0
    try {
        ::ftt::give_caps c $::ftt::RFULL [concat $::ftt::FEATS_DC $::ftt::NS_JET $::ftt::NS_JET_OMEMO]
        ::ftt::with_kt $::ftt::KT_OK {
            set big [c jinglefile send -id 31 -chat $::ftt::RBARE -to $::ftt::RFULL \
                -path [::ftt::write_file big.bin 3000] -encrypt 1]
            set target [c jinglefile target $::ftt::RBARE 3000 1]
            set small [c jinglefile send -id 32 -chat $::ftt::RBARE -to $::ftt::RFULL \
                -path [::ftt::write_file small.bin 1000] -encrypt 1]
            mock_rename ::tacky_omemo openKeyTransport openKeyTransport.counted
            mock_proc ::tacky_omemo openKeyTransport {args} {
                incr ::ftt::opened
                $self openKeyTransport.counted {*}$args
            }
            set ::ftt::opened 0
            d conn clear
            ::ftt::offer_from $::ftt::JFULL ft-jbig big.bin 3000 "" 1
            set refused [::ftt::answer_to i-ft-jbig]
            set opened $::ftt::opened
            mock_rename ::tacky_omemo openKeyTransport {}
            mock_rename ::tacky_omemo openKeyTransport.counted openKeyTransport
        }
    } finally {
        set ::tacky_jinglefile::JET_MAX $max
    }
    list $big $target $small $refused opened=$opened [::ftt::sids d] rows=[llength [::ftt::rows d $::ftt::JBARE]]
} -result [list 0 {} 1 error/cancel/not-acceptable opened=0 {} rows=0]

# AUDIT-2026-10-22 item 15: a plain offer in a chat that writes OMEMO is
# the sender's (or a server's) choice to send it in clear: it waits for
# the user. Since 1.2.13 every offer does, a mutual contact's in a
# plaintext chat too.
test jinglefile-plain-offer-in-an-omemo-chat-waits {a plain offer waits for the user's accept whether the chat's outgoing mode is plaintext or OMEMO} -constraints omemoBuilt \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::offer_from $::ftt::JFULL ft-pl1 a.bin 100
    set plain [dict get [::ftt::session d ft-pl1] state]
    d omemo set_enabled -jid $::ftt::JBARE -value 1
    ::ftt::offer_from $::ftt::JFULL ft-pl2 b.bin 100
    set omemo [dict get [::ftt::session d ft-pl2] state]
    set row [lindex [lsearch -all -inline -index 0 [lmap r [::ftt::rows d $::ftt::JBARE] {
        list [dict get [lindex [dict get $r attachments] 0] name] [dict get $r encryption]
    }] b.bin] 0]
    list $plain $omemo $row
} -result {offered offered {b.bin {}}}

# AUDIT-2026-10-22 item 20: incoming sessions held at once are capped per
# peer and in all.
test jinglefile-incoming-sessions-capped {past INCOMING_PER_PEER from one account, or INCOMING_MAX in all, an offer is refused resource-constraint} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set nurse nurse@capulet.lit
    d roster StoreItem [j item -jid $nurse -subscription both]
    set per $::tacky_jinglefile::INCOMING_PER_PEER
    set all $::tacky_jinglefile::INCOMING_MAX
    set ::tacky_jinglefile::INCOMING_PER_PEER 2
    set ::tacky_jinglefile::INCOMING_MAX 3
    try {
        d conn clear
        foreach n {1 2 3} { ::ftt::offer_from $::ftt::JFULL ft-cap$n f$n.bin 100 }
        ::ftt::offer_from $::ftt::JBARE/phone ft-cap4 f4.bin 100
        ::ftt::offer_from $nurse/kitchen ft-cap5 f5.bin 100
        ::ftt::offer_from $nurse/kitchen ft-cap6 f6.bin 100
        set out [lmap n {1 2 3 4 5 6} { ::ftt::answer_to i-ft-cap$n }]
        # One refused resource-constraint (type wait) and sent again with
        # its sid once there is room is no replay (the audit of 2026-10-26
        # #47): taken, not conflict.
        set ::tacky_jinglefile::INCOMING_MAX 4
        d conn clear
        ::ftt::offer_from $nurse/kitchen ft-cap6 f6.bin 100
        lappend out [::ftt::answer_to i-ft-cap6]
    } finally {
        set ::tacky_jinglefile::INCOMING_PER_PEER $per
        set ::tacky_jinglefile::INCOMING_MAX $all
    }
    list $out [lsort [::ftt::sids d]]
} -result {{result// result// error/wait/resource-constraint error/wait/resource-constraint result// error/wait/resource-constraint result//} {ft-cap1 ft-cap2 ft-cap5 ft-cap6}}

# ---- XEP-0264: the offer's thumbnail -----------------------------------------

set ::ftt::THUMB_B64 UklGRiQAAABXRUJQVlA4
set ::ftt::THUMB_URI "data:image/jpeg;base64,$::ftt::THUMB_B64"

test jinglefile-offer-carries-the-thumbnail {the host's thumbnail rides in the offer by cid, and the receiver fetches it from the sender onto its row} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 3000]
    c message send_file -chat $::ftt::RBARE -path $path -thumb $::ftt::THUMB_URI \
        -thumb-width 160 -thumb-height 90
    ::ftt::pump
    set sid [lindex [::ftt::sids c] 0]
    mockrtc::fire [::ftt::pc c $sid] localDescription sdp [::ftt::sdp offer] sdpType offer
    ::ftt::pump
    set jg [lindex [::ftt::jingles c session-initiate] 0]
    set t [xsearch $jg content description file thumbnail -ns urn:xmpp:thumbs:1 -get node]
    set asked 0
    foreach st $::ftt::Wire(d) {
        if {[xsearch $st data -ns urn:xmpp:bob -get @cid] ne ""} { incr asked }
    }
    set att [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    list [xsearch $t -get @uri] [xsearch $t -get @media-type] [xsearch $t -get @width] \
        $asked [dict get $att thumb] [dict get $att thumb_width]
} -result [list cid:[::tacky::bob::cid [binary decode base64 $::ftt::THUMB_B64]] image/jpeg 160 1 $::ftt::THUMB_URI 160]

test jinglefile-offered-thumbnail-must-be-its-cid {a thumbnail whose fetched bytes do not hash to its cid is not drawn} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set cid [::tacky::bob::cid "some other picture"]
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id i-th {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid ft-th -initiator $::ftt::JFULL {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::ftt::NS_FT {
                    j file {
                        j name -body pic.png
                        j size -body 10
                        j thumbnail -ns urn:xmpp:thumbs:1 -uri cid:$cid -media-type image/webp
                    }
                }
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-th
            }
        }
    }]
    update
    set q ""
    foreach st [d conn get_written] {
        if {[xsearch $st data -ns urn:xmpp:bob -get @cid] eq $cid} { set q $st }
    }
    d conn feed [j iq -type result -id [xsearch $q -get @id] -from $::ftt::JFULL -to $::ftt::RFULL {
        j data -ns urn:xmpp:bob -cid $cid -type image/webp -body $::ftt::THUMB_B64
    }]
    update
    list [expr {$q ne ""}] [dict get [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0] thumb]
} -result {1 {}}

test jinglefile-jet-offer-has-no-thumbnail {under JET the offer names no thumbnail, and one a JET offer names is not fetched} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL [concat $::ftt::FEATS_DC $::ftt::NS_JET $::ftt::NS_JET_OMEMO]
    set path [::ftt::write_file secret.png 3000]
    ::ftt::with_kt $::ftt::KT_OK {
        c jinglefile send -id 21 -chat $::ftt::RBARE -to $::ftt::RFULL -path $path -encrypt 1 \
            -att [dict create name secret.png mime image/png thumb $::ftt::THUMB_URI]
    }
    set sid [lindex [::ftt::sids c] 0]
    set sent [dict get [::ftt::session c $sid] thumb]
    ::ftt::with_kt $::ftt::KT_OK {
        d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id i-jt {
            j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid ft-jt -initiator $::ftt::JFULL {
                j content -creator initiator -senders initiator -name file {
                    j description -ns $::ftt::NS_FT {
                        j file {
                            j name -body s.png
                            j size -body 10
                            j thumbnail -ns urn:xmpp:thumbs:1 -uri cid:[::tacky::bob::cid x] -media-type image/webp
                        }
                    }
                    j security -ns $::ftt::NS_JET -name file \
                            -cipher urn:xmpp:ciphers:aes-128-gcm-nopadding:0 \
                            -type eu.siacs.conversations.axolotl {
                        j encrypted -ns eu.siacs.conversations.axolotl
                    }
                    j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-jt
                }
            }
        }]
        update
    }
    set asked 0
    foreach st [d conn get_written] {
        if {[xsearch $st data -ns urn:xmpp:bob -get node] ne ""} { incr asked }
    }
    list $sent $asked
} -result {{} 0}

# The audit of 2026-10-02: an offer's thumbnail was asked of the offerer
# as soon as the offer came, whoever it was from, telling a stranger this
# device was online and looking. It waits for the acceptance now unless
# the autofetch policy admits the offerer.
proc ::ftt::thumb_offer {sid {picture ""}} {
    if {$picture eq ""} { set picture [binary decode base64 $::ftt::THUMB_B64] }
    set cid [::tacky::bob::cid $picture]
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id i-$sid {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid $sid -initiator $::ftt::JFULL {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::ftt::NS_FT {
                    j file {
                        j name -body pic.png
                        j size -body 10
                        j thumbnail -ns urn:xmpp:thumbs:1 -uri cid:$cid -media-type image/webp
                    }
                }
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-$sid
            }
        }
    }]
    update
    return $cid
}
proc ::ftt::bob_asked {cid} {
    set n 0
    foreach st [d conn get_written] {
        if {[xsearch $st data -ns urn:xmpp:bob -get @cid] eq $cid} { incr n }
    }
    return $n
}

test jinglefile-offered-thumbnail-waits-for-the-accept-outside-the-autofetch-policy \
    {a stranger's offer under the contacts policy asks for its thumbnail only once accepted, and a contact's at once} \
    {*}$::ftt::common -body {
    tacky setting set -key attachment_autofetch -value contacts
    set cid [::ftt::thumb_offer ft-thw]
    set before [::ftt::bob_asked $cid]
    d file accept -id [dict get [::ftt::last_update d] -id]
    update
    set after [::ftt::bob_asked $cid]
    d conn clear
    ::ftt::contacts
    set cid2 [::ftt::thumb_offer ft-thc "another picture"]
    list $before $after [::ftt::bob_asked $cid2]
} -result {0 1 1}

# Since 1.2.5 the contacts policy means a mutual contact (subscription
# both; the user, 2026-11-09): an offer from someone at to or from waits
# for the user's accept, its thumbnail unasked, as a stranger's does.
test jinglefile-half-subscribed-offer-waits-under-contacts \
    {under the contacts policy an offer from a sender at subscription to or from is neither accepted nor its thumbnail asked by itself; at both it is} \
    {*}$::ftt::common -body {
    tacky setting set -key attachment_autofetch -value contacts
    set out {}
    foreach sub {to from both} {
        d roster StoreItem [j item -jid $::ftt::JBARE -subscription $sub]
        d conn clear
        set cid [::ftt::thumb_offer ft-half-$sub "picture $sub"]
        lappend out $sub=[::ftt::bob_asked $cid]/[dict get [::ftt::last_update d] -state]
    }
    set out
} -match glob -result {to=0/offered from=0/offered both=1/*}

test jinglefile-strangers-offer-is-refused-when-strangers-are-off \
    {with messages_from_strangers off a stranger's offer is refused as unhandled, with no row, no session and no thumbnail asked, and a contact's is not} \
    {*}$::ftt::common -body {
    tacky setting set -key messages_from_strangers -value 0
    set cid [::ftt::thumb_offer ft-st]
    set err ""
    foreach st [d conn get_written] {
        if {[xsearch $st -get @id] eq "i-ft-st"} {
            set err [xsearch $st -get @type]/[xsearch $st error service-unavailable -get tag]
        }
    }
    set res [list $err [llength [::ftt::rows d $::ftt::JBARE]] [llength [::ftt::sids d]] \
        [::ftt::bob_asked $cid] [lindex [::ftt::events d message <Blocked>] 0]]
    d conn clear
    ::ftt::contacts
    ::ftt::thumb_offer ft-ct
    lappend res [llength [::ftt::rows d $::ftt::JBARE]] [llength [::ftt::sids d]]
} -result [list error/service-unavailable 0 0 0 {-from juliet@capulet.lit -reason stranger} 1 1]

test jinglefile-offer-from-a-room-occupant-is-refused \
    {an offer from room/nick of a room we are in is refused as unhandled, as a call from one is, with no row, no session and no thumbnail asked, even with autofetch always; the room's bare JID being admitted by the stranger rule changes nothing} \
    {*}$::ftt::common -body {
    unchecked {tacky setting set -key attachment_autofetch -value always}
    set room chat@conference.capulet.lit
    d muc join -jid $room -nick romeo
    d conn feed [j presence -from $room/romeo {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation none
            j status -code 110
        }
    }]
    d conn clear
    set cid [::tacky::bob::cid [binary decode base64 $::ftt::THUMB_B64]]
    d conn feed [j iq -type set -from $room/mallory -to $::ftt::RFULL -id i-occ {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid ft-occ -initiator $room/mallory {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::ftt::NS_FT {
                    j file {
                        j name -body pic.png
                        j size -body 10
                        j thumbnail -ns urn:xmpp:thumbs:1 -uri cid:$cid -media-type image/webp
                    }
                }
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-ft-occ
            }
        }
    }]
    update
    set err ""
    foreach st [d conn get_written] {
        if {[xsearch $st -get @id] eq "i-occ"} {
            set err [xsearch $st -get @type]/[xsearch $st error service-unavailable -get tag]
        }
    }
    list $err [llength [::ftt::rows d $room]] [llength [::ftt::rows d $room?join]] \
        [llength [::ftt::sids d]] [::ftt::bob_asked $cid]
} -result {error/service-unavailable 0 0 0 0}

# ---- asking again (XEP-0234 §5) and resuming (§6) ------------------------------

# juliet offers romeo a file over IBB and romeo declines it: the row a
# request can ask again for. Returns {path ts}.
proc ::ftt::declined_offer {{n 9000}} {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_IBB
    ::ftt::give_caps d $::ftt::JFULL $::ftt::FEATS_IBB
    # Untapped, so the offer waits and can be declined.
    set ::tacky_tap_offers 0
    set path [::ftt::write_file notes.txt $n]
    c message send_file -chat $::ftt::RBARE -path $path
    ::ftt::pump
    set offered [::ftt::last_update d]
    d file decline -id [dict get $offered -id]
    ::ftt::pump
    set ::tacky_tap_offers 1
    return [list $path [dict get $offered -message]]
}

test jinglefile-request-direct-asks-again {a declined offer's file is asked for again with senders=responder, and the offering device sends it} \
    {*}$::ftt::common -body {
    lassign [::ftt::declined_offer] path ts
    set before [dict get [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0] p2p_state]
    set ::ftt::Wire(d) {}
    set id [d file request_direct -chat $::ftt::JBARE -id [row_id_of d $::ftt::JBARE $ts]]
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0} 400
    set init [lindex [::ftt::jingles d session-initiate] 0]
    set row [lindex [::ftt::rows d $::ftt::JBARE] 0]
    set att [lindex [dict get $row attachments] 0]
    set du [::ftt::last_update d]
    set cu [::ftt::last_update c]
    list $before [xsearch $init content -get @senders] \
        [expr {[xsearch $init content description file hash -get body] ne ""}] \
        [expr {[dict get $du -id] == $id}] [dict get $du -state] [expr {[dict get $du -message] == $ts}] \
        [dict get $att p2p_state] [dict get $row fail_reason] \
        [expr {[d file read -url [dict get $att url]] eq [::ftt::read_file $path]}] \
        [dict get $cu -direction]/[dict get $cu -state] [llength [::ftt::rows d $::ftt::JBARE]]
} -result {declined responder 1 1 done 1 received {} 1 upload/done 1}

# Whether $who has written anything of an upload not yet pumped away: the
# service's discovery (disco#items of the server) or a slot request.
proc ::ftt::upload_asked {who} {
    foreach st [$who conn get_written] {
        if {[llength [xsearch $st request -ns urn:xmpp:http:upload:0]] > 0
                || [llength [xsearch $st query -ns http://jabber.org/protocol/disco#items]] > 0} {
            return 1
        }
    }
    return 0
}

# Forge #38 (since 1.2.14): the sender's Retry on a file the contact
# declined offers it to their device again and waits for their Accept; it
# never uploads it, and a second decline leaves the row declined again.
test jinglefile-retry-of-a-declined-file-offers-it-again {retry_upload on a declined direct file starts a new offer, asks for no slot, and a second decline leaves it declined} \
    {*}$::ftt::common -body {
    lassign [::ftt::declined_offer] path ts
    set crow [lindex [::ftt::rows c $::ftt::RBARE] 0]
    set cts [dict get $crow timestamp]
    set before [dict get $crow server_status]/[dict get $crow fail_reason]
    c conn clear
    set ::ftt::Wire(c) {}
    set ::tacky_tap_offers 0
    set back [c message retry_upload -chat $::ftt::RBARE -id [row_id_of c $::ftt::RBARE $cts]]
    set asked [::ftt::upload_asked c]
    ::ftt::pump
    set during [dict get [lindex [::ftt::rows c $::ftt::RBARE] 0] server_status]
    set sessions [llength [::ftt::sids c]]
    set offered [::ftt::last_update d]
    set inits [llength [::ftt::jingles c session-initiate]]
    d file decline -id [dict get $offered -id]
    ::ftt::pump
    set ::tacky_tap_offers 1
    set crow [lindex [::ftt::rows c $::ftt::RBARE] 0]
    list $before [expr {$back == $cts}] $during $sessions $inits [dict get $offered -state] \
        [dict get $crow server_status]/[dict get $crow fail_reason] $asked \
        [llength [::ftt::rows c $::ftt::RBARE]]
} -result {failed/declined 1 uploading 1 1 offered failed/declined 0 1}

test jinglefile-retry-of-a-declined-file-with-no-device-is-refused {retry_upload on a declined file no device of the contact can take now is refused, the row left declined and nothing uploaded} \
    {*}$::ftt::common -body {
    lassign [::ftt::declined_offer] path ts
    set cts [dict get [lindex [::ftt::rows c $::ftt::RBARE] 0] timestamp]
    c conn feed [j presence -from $::ftt::RFULL -type unavailable]
    c conn clear
    set rc [catch {c message retry_upload -chat $::ftt::RBARE -id [row_id_of c $::ftt::RBARE $cts]} err]
    set asked [::ftt::upload_asked c]
    ::ftt::pump
    set crow [lindex [::ftt::rows c $::ftt::RBARE] 0]
    list $rc [string match "*declined*" $err] \
        [dict get $crow server_status]/[dict get $crow fail_reason] $asked \
        [llength [::ftt::sids c]]
} -result {1 1 failed/declined 0 0}

test jinglefile-request-for-a-file-no-longer-held {a request for a file its sender no longer has is refused with file-not-available, and the row fails again} \
    {*}$::ftt::common -body {
    lassign [::ftt::declined_offer] path ts
    file delete -- $path
    set ::ftt::Wire(c) {}
    d file request_direct -chat $::ftt::JBARE -id [row_id_of d $::ftt::JBARE $ts]
    ::ftt::until {[llength [::ftt::sids d]] == 0} 200
    set term [lindex [::ftt::jingles c session-terminate] 0]
    set row [lindex [::ftt::rows d $::ftt::JBARE] 0]
    list [xsearch $term reason * -get tag] \
        [llength [xsearch $term reason file-not-available -ns urn:xmpp:jingle:apps:file-transfer:errors:0]] \
        [dict get [::ftt::last_update d] -state] [dict get $row fail_reason] [llength [::ftt::sids c]]
} -result {cancel 1 failed cancelled 0}

test jinglefile-request-from-another-account-is-refused {a request naming the hash of a file we sent to someone else is file-not-available} \
    {*}$::ftt::common -body {
    lassign [::ftt::declined_offer] path ts
    set hash [lindex [::ftt::sha sha-256 [::ftt::read_file $path]] 1]
    c conn clear
    c conn feed [j iq -type set -from mallory@evil.example/x -to $::ftt::JFULL -id rq1 {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid ft-steal -initiator mallory@evil.example/x {
            j content -creator initiator -senders responder -name file {
                j description -ns $::ftt::NS_FT {
                    j file { j name -body notes.txt; j size -body 9000
                        j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body $hash }
                }
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-steal
            }
        }
    }]
    update
    set reason ""
    foreach st [c conn get_written] {
        set jg [xsearch $st jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq "session-terminate"} {
            set reason [xsearch $jg reason * -get tag]/[xsearch $jg reason file-not-available -get tag]
        }
    }
    list $reason [llength [::ftt::sids c]]
} -result {cancel/file-not-available 0}

# Someone asking for a file over IBB as $from: what c writes back, the
# action of each Jingle and the target of any IBB open, after acking c's sets.
proc ::ftt::ask_over_ibb {from hash name size {sid ft-ask}} {
    c conn clear
    c conn feed [j iq -type set -from $from -to $::ftt::JFULL -id rq9 {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid $sid -initiator $from {
            j content -creator initiator -senders responder -name file {
                j description -ns $::ftt::NS_FT {
                    j file { j name -body $name; j size -body $size
                        j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body $hash }
                }
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-$sid
            }
        }
    }]
    update
    foreach st [c conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @type] eq "set"} {
            c conn feed [j iq -type result -from [xsearch $st -get @to] -to $::ftt::JFULL -id [xsearch $st -get @id]]
        }
    }
    update
    set out {}
    foreach st [c conn get_written] {
        set jg [xsearch $st jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne ""} { lappend out [xsearch $jg -get @action]/[xsearch $jg reason * -get tag] }
        if {[llength [xsearch $st open -ns http://jabber.org/protocol/ibb]]} { lappend out ibb-open }
    }
    return $out
}

test jinglefile-request-from-another-resource-is-refused {a request from another resource of the account a file was sent to is file-not-available: only the full JID it was offered to may ask} \
    {*}$::ftt::common -body {
    lassign [::ftt::declined_offer] path ts
    set hash [lindex [::ftt::sha sha-256 [::ftt::read_file $path]] 1]
    list [::ftt::ask_over_ibb $::ftt::RBARE/evil $hash notes.txt 9000] [llength [::ftt::sids c]]
} -result {session-terminate/cancel 0}

test jinglefile-a-request-repeated-does-not-read-the-file-each-time {a file asked for again and again is hashed only once it was written to since it was sent: served with no reading while it is as it was, once more after a touch, and once in all when its bytes are others} \
    {*}$::ftt::common -body {
    lassign [::ftt::declined_offer] path ts
    set hash [lindex [::ftt::sha sha-256 [::ftt::read_file $path]] 1]
    set ::ftt::hashed 0
    set proc [namespace eval ::tacky_jinglefile { namespace which sha256_file_b64 }]
    set count {apply {args {incr ::ftt::hashed}}}
    trace add execution $proc enter $count
    set out {}
    try {
        foreach what {none touch other} {
            switch -- $what {
                touch { file mtime $path [expr {[file mtime $path] + 100}] }
                other {
                    set f [open $path wb]
                    puts -nonewline $f [string repeat x 9000]
                    close $f
                    file mtime $path [expr {[file mtime $path] + 300}]
                }
            }
            set ::ftt::hashed 0
            set served {}
            foreach n {1 2 3} {
                set said [::ftt::ask_over_ibb $::ftt::RFULL $hash notes.txt 9000 ft-$what$n]
                lappend served [expr {"session-accept/" in $said}]
                foreach sid [::ftt::sids c] { c jinglefile cancel -sid $sid }
            }
            lappend out $what $served $::ftt::hashed
        }
    } finally { trace remove execution $proc enter $count }
    set out
} -result {none {1 1 1} 0 touch {1 1 1} 1 other {0 0 0} 1}

test jinglefile-request-direct-refusals {request_direct refuses a row that is no direct offer, one that has its file, and one already in flight} \
    {*}$::ftt::common -body {
    lassign [::ftt::declined_offer] path ts
    set out {}
    lappend out [catch {d file request_direct -chat $::ftt::JBARE -id no-such-row} e] \
        [expr {$e eq "no message no-such-row in $::ftt::JBARE" ? "no such message" : $e}]
    d file request_direct -chat $::ftt::JBARE -id [row_id_of d $::ftt::JBARE $ts]
    lappend out [catch {d file request_direct -chat $::ftt::JBARE -id [row_id_of d $::ftt::JBARE $ts]} e] $e
    ::ftt::until {[llength [::ftt::sids d]] == 0} 400
    lappend out [catch {d file request_direct -chat $::ftt::JBARE -id [row_id_of d $::ftt::JBARE $ts]} e] $e
} -result {1 {no such message} 1 {a transfer of it is in progress} 1 {not a direct offer still without its file}}

test jinglefile-request-direct-over-the-data-channel {a request over the data channel: the requester offers the channel, the device holding the file answers and sends on it} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    ::ftt::give_caps d $::ftt::JFULL $::ftt::FEATS_DC
    tacky setting set -key attachment_autofetch_max -value 100
    set path [::ftt::write_file pic.png 20000]
    set sid0 [::ftt::start_send $path]
    set offered [::ftt::last_update d]
    d file decline -id [dict get $offered -id]
    ::ftt::pump
    tacky setting set -key attachment_autofetch_max -value ""
    set ts [dict get $offered -message]
    d file request_direct -chat $::ftt::JBARE -id [row_id_of d $::ftt::JBARE $ts]
    ::ftt::pump
    set sid [lindex [::ftt::sids d] 0]
    mockrtc::fire [::ftt::pc d $sid] localDescription sdp [::ftt::sdp offer] sdpType offer
    ::ftt::pump
    mockrtc::fire [::ftt::pc c $sid] localDescription sdp [::ftt::sdp answer] sdpType answer
    ::ftt::pump
    set cdc [::ftt::pc c $sid]
    set ddc [::ftt::dc d $sid]
    ::ftt::opened $ddc
    ::ftt::opened $cdc
    update
    foreach chunk [mockrtc::sent $cdc] {
        mockrtc::fire $ddc dataMessage bytes $chunk
        update
    }
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0}
    set att [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    list [expr {$sid in [::ftt::sids c]}] [dict get [::ftt::last_update d] -state] \
        [expr {[d file read -url [dict get $att url]] eq [::ftt::read_file $path]}]
} -result {0 done 1}

test jinglefile-failed-receive-resumes-with-a-range {a receive that fails after its first bytes keeps them, and the next offer of the same file is accepted with a <range/> for the rest} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 12000]
    set hashes [list [::ftt::sha sha-256 $payload]]
    set ibb [::ftt::hand_offer ft-r1 resume.bin 12000 $hashes]
    ::ftt::hand_stream $ibb [string range $payload 0 8191]
    # The stream closes early: a transport that died, not an end.
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id cl-r1 {
        j close -ns $::ftt::NS_IBB_XEP -sid $ibb
    }]
    update
    set first [dict get [::ftt::last_update d] -state]
    # One offer row a second (the store's content fallback).
    after 1100
    d conn clear
    set ibb2 [::ftt::hand_offer ft-r2 resume.bin 12000 $hashes]
    set range ""
    foreach st [d conn get_written] {
        set jg [xsearch $st jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq "session-accept"} {
            set range [xsearch $jg content description file range -get @offset]
        }
    }
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id o-$ibb2 {
        j open -ns $::ftt::NS_IBB_XEP -block-size 4096 -sid $ibb2 -stanza iq
    }]
    set rest [string range $payload 8192 end]
    set seq 0
    for {set off 0} {$off < [string length $rest]} {incr off 4096} {
        d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id b2-$seq {
            j data -ns $::ftt::NS_IBB_XEP -sid $ibb2 -seq $seq \
                -body [binary encode base64 [string range $rest $off [expr {$off + 4095}]]]
        }]
        incr seq
        update
    }
    set att [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] end] attachments] 0]
    list $first $range [dict get [::ftt::last_update d] -state] \
        [expr {[d file read -url [dict get $att url]] eq $payload}] \
        [glob -nocomplain -directory [file join [lindex $::ftt::Dirs(d) 1] attachments p2p] *.part]
} -result {failed 8192 done 1 {}}

test jinglefile-declined-or-mismatched-receive-keeps-nothing {a receive the user cancels, or whose bytes do not verify, keeps no bytes for a resume} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set payload [::ftt::bytes 9000]
    set ibb [::ftt::hand_offer ft-k1 keep.bin 9000 [list [::ftt::sha sha-256 $payload]]]
    ::ftt::hand_stream $ibb [string range $payload 0 4095]
    d file cancel -id [dict get [::ftt::last_update d] -id]
    update
    after 1100
    set ibb [::ftt::hand_offer ft-k2 keep2.bin 9000 [list [::ftt::sha sha-256 other]]]
    ::ftt::hand_stream $ibb $payload
    list [dict size [d jinglefile StateList p2p_partial]] \
        [glob -nocomplain -directory [file join [lindex $::ftt::Dirs(d) 1] attachments p2p] *.part]
} -result {0 {}}

test jinglefile-sender-honours-the-range {a session-accept with a <range/> makes the sender start its bytes there} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_IBB
    set path [::ftt::write_file range.bin 10000]
    c message send_file -chat $::ftt::RBARE -path $path
    update
    set sid [lindex [::ftt::sids c] 0]
    set ibbSid [dict get [::ftt::session c $sid] ibb_sid]
    c conn clear
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id acc-rg {
        j jingle -ns $::ftt::NS_JINGLE -action session-accept -sid $sid -responder $::ftt::RFULL {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::ftt::NS_FT {
                    j file { j name -body range.bin; j size -body 10000; j range -offset 6000 }
                }
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid $ibbSid
            }
        }
    }]
    update
    foreach st [c conn get_written] {
        if {[xsearch $st open -ns $::ftt::NS_IBB_XEP -get node] ne ""} { set openId [xsearch $st -get @id] }
    }
    c conn clear
    c conn feed [j iq -type result -from $::ftt::RFULL -to $::ftt::JFULL -id $openId]
    set got ""
    for {set i 0} {$i < 5} {incr i} {
        update
        set data ""
        foreach st [c conn get_written] {
            if {[xsearch $st data -ns $::ftt::NS_IBB_XEP -get node] ne ""} { set data $st }
        }
        c conn clear
        if {$data eq ""} break
        append got [binary decode base64 [xsearch $data data -get body]]
        c conn feed [j iq -type result -from $::ftt::RFULL -to $::ftt::JFULL -id [xsearch $data -get @id]]
    }
    list [string length $got] [expr {$got eq [string range [::ftt::read_file $path] 6000 end]}]
} -result {4000 1}

test jinglefile-request-carries-the-range {a request for a file whose start is kept asks for the rest} \
    {*}$::ftt::common -body {
    lassign [::ftt::declined_offer 12000] path ts
    # romeo holds the first 5000 bytes of that file from before.
    set key "[jid norm $::ftt::JBARE]|sha-256|[lindex [::ftt::sha sha-256 [::ftt::read_file $path]] 1]|12000"
    set part [file join [lindex $::ftt::Dirs(d) 1] attachments p2p kept.part]
    file mkdir [file dirname $part]
    set f [open $part wb]; puts -nonewline $f [string range [::ftt::read_file $path] 0 4999]; close $f
    d jinglefile StatePut p2p_partial $key $part
    set ::ftt::Wire(d) {}
    d file request_direct -chat $::ftt::JBARE -id [row_id_of d $::ftt::JBARE $ts]
    ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0} 400
    set init [lindex [::ftt::jingles d session-initiate] 0]
    set att [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0]
    list [xsearch $init content description file range -get @offset] \
        [dict get [::ftt::last_update d] -state] \
        [expr {[d file read -url [dict get $att url]] eq [::ftt::read_file $path]}]
} -result {5000 done 1}

test jinglefile-part-path-ignores-the-peers-sid {an offer whose sid climbs out of the cache dir still lands its .part inside it} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set sid ../../../escaped
    set outside [file join [lindex $::ftt::Dirs(d) 1] attachments p2p $sid.part]
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id evil1 {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid $sid -initiator $::ftt::JFULL {
            j content -creator initiator -name a-file {
                j description -ns $::ftt::NS_FT {
                    j file -ns $::ftt::NS_FT {
                        j name -ns $::ftt::NS_FT -body notes.txt
                        j size -ns $::ftt::NS_FT -body 10
                    }
                }
                j transport -ns $::ftt::NS_IBB -sid ibb1 -block-size 4096
            }
        }
    }]
    update
    set id [dict get [::ftt::last_update d] -id]
    catch {d file accept -id $id}
    update
    set part [dict get [::ftt::session d $sid] part]
    set dir [file normalize [file join [lindex $::ftt::Dirs(d) 1] attachments p2p]]
    list [file exists $outside] [expr {[file dirname [file normalize $part]] eq $dir}] [file exists $part]
} -result {0 1 1}

test jinglefile-cancel-by-sender {the sender's cancel terminates and fails its row} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 3000]
    set sid [::ftt::start_send $path]
    set ts [dict get [::ftt::last_update c] -id]
    c file cancel -id $ts
    ::ftt::pump
    set term [lindex [::ftt::jingles c session-terminate] 0]
    set crow [lindex [::ftt::rows c $::ftt::RBARE] 0]
    set drow [lindex [::ftt::rows d $::ftt::JBARE] 0]
    list [xsearch $term reason * -get tag] [dict get $crow server_status]/[dict get $crow fail_reason] \
        [dict get $drow fail_reason] [dict get [::ftt::last_update d] -state]/[dict get [::ftt::last_update d] -error] \
        [llength [::ftt::sids c]][llength [::ftt::sids d]]
} -result {cancel failed/cancelled cancelled failed/cancelled 00}

test jinglefile-fresh-stream-ends-sessions {a fresh stream ends every session; the row fails} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 3000]
    set sid [::ftt::start_send $path]
    c conn fire_ready 0
    update
    set crow [lindex [::ftt::rows c $::ftt::RBARE] 0]
    list [llength [::ftt::sids c]] [dict get $crow server_status] [dict get [::ftt::last_update c] -state]
} -result {0 failed failed}

test jinglefile-p2p-url-serves-from-disk {a p2p url is read, described and served like a cached download} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 5000]
    set sid [::ftt::start_send $path]
    ::ftt::accept_offer
    ::ftt::connect_and_stream $sid
    ::ftt::until {[llength [::ftt::sids d]] == 0}
    set url [dict get [lindex [dict get [lindex [::ftt::rows d $::ftt::JBARE] 0] attachments] 0] url]
    set got ""
    d file download -url $url -command [list apply {{v p} {set $v $p}} ::ftt::got]
    update
    set bytes [d file read -url $url]
    set desc [d file describe -url $url]
    list [expr {$bytes eq [::ftt::read_file $path]}] [dict get $desc downloaded] \
        [expr {$::ftt::got eq [dict get $desc localpath]}] \
        [dict get [d file describe -url p2p:0000/nothing.png] downloaded]
} -result {1 1 1 0}

test jinglefile-stale-offer-expires-at-start {an offer row from a previous run is marked expired when the module starts} \
    {*}$::ftt::common -body {
    set att [ShareAttachment -name old.png -size 10 -mime image/png]
    dict set att url ""
    dict set att p2p 1
    dict set att p2p_sid ft-old
    set ts [c message insert_p2p_offer -chat $::ftt::RBARE -from $::ftt::RFULL -att $att]
    c message messagestore failStaleP2pOffers
    set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
    # A row of a file another device received (an announcement: it has an
    # origin id) is left alone.
    c conn feed [j message -from $::ftt::RFULL -to $::ftt::JFULL -type chat -id m2 {
        j body -body "📎 other.png"
        j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
            j file -ns urn:xmpp:file:metadata:0 { j name -body other.png }
            j sources {
                j jinglepub -ns urn:xmpp:jinglepub:1 -from romeo@montague.lit/tablet -id ft-x {
                    j description -ns urn:xmpp:jingle:apps:file-transfer:5
                }
            }
        }
    }]
    c message messagestore failStaleP2pOffers
    set rows [::ftt::rows c $::ftt::RBARE]
    list [dict get $row fail_reason] [dict get [lindex $rows 1] fail_reason]
} -result {expired {}}

test jinglefile-upload-needed-for-a-host-without-http {a host that cannot upload is asked, and `uploaded` finishes the same row} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL [list $::ftt::NS_FT $::ftt::NS_DC]
    set path [::ftt::write_file pic.png 3000]
    set sid [::ftt::start_send $path]
    # The browser's shape: no transfer backend, so the fallback is the host's.
    set ::tacky_message::HostUploadsForTest 0
    try {
        c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id t2 {
            j jingle -ns $::ftt::NS_JINGLE -action session-terminate -sid $sid {
                j reason { j connectivity-error }
            }
        }]
        update
    } finally {
        set ::tacky_message::HostUploadsForTest ""
    }
    set needed [lindex [::ftt::events c message <UploadNeeded>] end]
    set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
    c conn clear
    c message uploaded -chat $::ftt::RBARE -id [row_id_of c $::ftt::RBARE [dict get $row timestamp]] \
        -url https://files.capulet.lit/pic.png
    update
    set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
    set wire [lindex [c conn get_written] end]
    list [expr {[dict get $needed -timestamp] == [dict get $row timestamp]}] [dict get $needed -path] \
        [dict get $row server_status] [dict get $row body] \
        [xsearch $wire x -ns jabber:x:oob url -get body] \
        [llength [::ftt::sids c]]
} -match glob -result {1 */pic.png pending https://files.capulet.lit/pic.png https://files.capulet.lit/pic.png 0}

# ---- the remote backend: the page owns the pc ----------------------------

set ::ftt::remote [tacky_env -mock conn -capture-emit 1 \
    -backend-client [list -host capulet.lit -port 5222 -username juliet -password pass \
        -resource balcony -owner ::tacky \
        -data-dir [lindex $::ftt::Dirs(c) 0] -cache-dir [lindex $::ftt::Dirs(c) 1]] \
    -bound-jid $::ftt::JFULL -backend-args {-media remote} -extra-setup {
        set ::tacky_tap_offers 1
        file delete -force -- $::ftt::root
        foreach dir $::ftt::Dirs(c) { file mkdir $dir }
        c conn clear
        c roster StoreItem [j item -jid $::ftt::RBARE -subscription both]
        c omemo set_enabled -jid $::ftt::RBARE -value 0
        catch {tacky setting set -key file_transfer_p2p -value 1}
    } -extra-cleanup {
        file delete -force -- $::ftt::root
    }]

# Answer c's XEP-0215 fetch, the way the relay does with two clients.
proc ::ftt::answer_own_server {} {
    foreach s [c conn get_written] {
        if {[dict get $s tag] eq "iq" && [llength [xsearch $s services]] > 0} {
            ::ftt::answer_server c $s
        }
    }
}

proc ::ftt::calls_events {name} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "calls" && [lindex $e 1] eq $name} {
            lappend out [dict remove [lrange $e 2 end] -acc]
        }
    }
    return $out
}

proc ::ftt::written_jingles {action} {
    set out {}
    foreach s [c conn get_written] {
        set jg [xsearch $s jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq $action} { lappend out $jg }
    }
    return $out
}

# A session-accept for $sid from romeo, built from the answer SDP the way
# our own side would build it.
proc ::ftt::remote_accept {sid} {
    set jg [::jinglesdp::from_sdp [::ftt::sdp answer] -creator initiator -initiator 0]
    set content [lindex [xsearch $jg content -gather node] 0]
    dict set content attrs senders initiator
    dict set jg children [list $content]
    dict set jg attrs action session-accept
    dict set jg attrs sid $sid
    dict set jg attrs responder $::ftt::RFULL
    return [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id acc1 { j #as-is $jg }]
}

test jinglefile-remote-send {with the page's pc, the offer, the bytes and the receipt cross as calls events} \
    {*}$::ftt::remote -body {
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file pic.png 40000]
    c message send_file -chat $::ftt::RBARE -path $path
    ::ftt::answer_own_server
    update
    set sid [lindex [::ftt::sids c] 0]
    set open [lindex [::ftt::calls_events <MediaOpen>] 0]
    # The page made the pc and its channel, and reports the offer.
    c calls local_description -sid $sid -sdp [::ftt::sdp offer] -type offer
    update
    set initiates [llength [::ftt::written_jingles session-initiate]]
    c conn feed [::ftt::remote_accept $sid]
    update
    set remote [lindex [::ftt::calls_events <MediaRemote>] 0]
    c calls data_state -sid $sid -state open
    update
    c calls data_low -sid $sid
    update
    set data [::ftt::calls_events <MediaData>]
    set bytes ""
    foreach d $data { append bytes [binary decode base64 [dict get $d -b64]] }
    set checks [llength [::ftt::written_jingles session-info]]
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id r1 {
        j jingle -ns $::ftt::NS_JINGLE -action session-info -sid $sid {
            j received -ns $::ftt::NS_FT -creator initiator -name 0
        }
    }]
    update
    # Done at the receipt; the session itself waits for romeo's terminate
    # (XEP-0166 6.7), so it is still listed.
    set closes [llength [::ftt::calls_events <MediaDataClose>]]
    list [dict get $open -role] [dict get $open -data] [dict exists $open -video] \
        $initiates [dict get $remote -type] \
        [llength $data] [expr {$bytes eq [::ftt::read_file $path]}] $checks \
        [dict get [::ftt::last_update c] -state] [string range [dict get [::ftt::last_update c] -url] 0 3] \
        [llength [::ftt::sids c]]
} -result {offer 1 0 1 answer 3 1 0 done p2p: 1}

test jinglefile-remote-receive {with the page's pc, an offer is accepted and the page's bytes land} \
    {*}$::ftt::remote -body {
    set sid ft-remote-in
    set jg [::jinglesdp::from_sdp [::ftt::sdp offer] -creator initiator -initiator 1]
    set content [lindex [xsearch $jg content -gather node] 0]
    dict set content attrs senders initiator
    set payload [::ftt::bytes 5000]
    set desc [j description -ns $::ftt::NS_FT {
        j file -ns $::ftt::NS_FT {
            j media-type -ns $::ftt::NS_FT -body image/png
            j name -ns $::ftt::NS_FT -body in.png
            j size -ns $::ftt::NS_FT -body 5000
            j hash -ns urn:xmpp:hashes:2 -algo sha-256 \
                -body [binary encode base64 [hash_digest sha-256 $payload]]
        }
    }]
    dict set content children [linsert [dict get $content children] 0 $desc]
    dict set jg children [list $content]
    dict set jg attrs action session-initiate
    dict set jg attrs sid $sid
    dict set jg attrs initiator $::ftt::RFULL
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id in1 { j #as-is $jg }]
    # The user's tap (since 1.2.13 nothing is accepted by itself).
    tacky_tap_offers c
    ::ftt::answer_own_server
    update
    set open [lindex [::ftt::calls_events <MediaOpen>] 0]
    set remote [lindex [::ftt::calls_events <MediaRemote>] 0]
    c calls local_description -sid $sid -sdp [::ftt::sdp answer] -type answer
    update
    set accepts [::ftt::written_jingles session-accept]
    c calls data_state -sid $sid -state open
    c calls data_message -sid $sid -b64 [binary encode base64 [string range $payload 0 2999]]
    c calls data_message -sid $sid -b64 [binary encode base64 [string range $payload 3000 end]]
    update
    set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
    set att [lindex [dict get $row attachments] 0]
    set up [::ftt::last_update c]
    list [dict get $open -role] [dict get $open -data] [dict get $remote -type] \
        [llength $accepts] [llength [xsearch [lindex $accepts 0] content description -ns $::ftt::NS_FT]] \
        [dict get $up -state] [dict get $up -transport] [expr {[dict get $up -message] == [dict get $row timestamp]}] \
        [string range [dict get $att url] 0 3] \
        [expr {[c file read -url [dict get $att url]] eq $payload}] \
        [llength [::ftt::written_jingles session-terminate]]
} -result {answer 1 offer 1 1 done p2p 1 p2p: 1 1}

# ---- branches no suite entered (the coverage of 2026-12-25) ---------------

# The transport-infos $who wrote: {the side it names itself by, the
# content's name, its candidates' ports} each.
proc ::ftt::trickled {who} {
    lmap jg [::ftt::jingles $who transport-info] {
        list [lindex [lmap r {initiator responder} {
            if {![dict exists $jg attrs $r]} continue
            set r
        }] 0] [xsearch $jg content -get @name] [lmap c [::ftt::candidates_in $jg] { dict get $c port }]
    }
}
proc ::ftt::host_candidate {n} {
    return "candidate:$n 1 UDP 2122317823 192.168.1.20 [expr {50000 + $n}] typ host"
}
proc ::ftt::given_ports {pc} {
    lmap call [mockrtc::calls add-remote-candidate] {
        if {[lindex $call 0] ne $pc} continue
        lindex [split [dict get [lrange $call 1 end] -candidate]] 5
    }
}

test jinglefile-candidates-trickle-both-ways {a candidate gathered after the offer or the answer goes in a transport-info naming its side; one that comes before the Accept waits for the peer connection and is given to it then, one after it at once} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set sid [::ftt::start_send [::ftt::write_file pic.png 3000]]
    set ::tacky_tap_offers 0
    set cpc [::ftt::pc c $sid]
    mockrtc::fire $cpc iceCandidate candidate [::ftt::host_candidate 1] mid 0
    ::ftt::pump
    set waiting [llength [dict getdef [::ftt::session d $sid] pending_candidates {}]]
    ::ftt::accept_offer
    set dpc [::ftt::pc d $sid]
    set drained [::ftt::given_ports $dpc]
    mockrtc::fire $dpc localDescription sdp [::ftt::sdp answer] sdpType answer
    mockrtc::fire $dpc iceCandidate candidate [::ftt::host_candidate 2] mid 0
    mockrtc::fire $cpc iceCandidate candidate [::ftt::host_candidate 3] mid 0
    ::ftt::pump
    list $waiting $drained [::ftt::given_ports $dpc] [::ftt::given_ports $cpc] \
        [::ftt::trickled c] [::ftt::trickled d]
} -result {1 50001 {50001 50003} 50002 {{initiator 0 50001} {initiator 0 50003}} {{responder 0 50002}}}

test jinglefile-candidates-before-the-accept-are-bounded {past MAX_PENDING_CANDIDATES an unanswered offer's candidates are dropped} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set saved $::tacky_jinglefile::MAX_PENDING_CANDIDATES
    set ::tacky_jinglefile::MAX_PENDING_CANDIDATES 3
    set ::tacky_tap_offers 0
    try {
        set sid [::ftt::start_send [::ftt::write_file pic.png 3000]]
        set ::tacky_tap_offers 0
        foreach n {1 2 3 4 5} {
            mockrtc::fire [::ftt::pc c $sid] iceCandidate candidate [::ftt::host_candidate $n] mid 0
        }
        ::ftt::pump
        ::ftt::accept_offer
        ::ftt::given_ports [::ftt::pc d $sid]
    } finally { set ::tacky_jinglefile::MAX_PENDING_CANDIDATES $saved }
} -result {50001 50002 50003}

# A send whose bytes have all been handed to the channel, the receiver
# silent yet: -> its sid.
proc ::ftt::all_sent {n} {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set sid [::ftt::start_send [::ftt::write_file pic.png $n]]
    ::ftt::accept_offer
    mockrtc::fire [::ftt::pc d $sid] localDescription sdp [::ftt::sdp answer] sdpType answer
    ::ftt::pump
    ::ftt::opened [::ftt::pc d $sid]
    ::ftt::opened [::ftt::pc c $sid]
    update
    return $sid
}

test jinglefile-a-channel-gone-after-the-last-byte-waits-for-the-word {the channel closed and the connection failed and closed once every byte is out: no failure, the receiver's receipt ends the transfer done} \
    {*}$::ftt::common -body {
    set sid [::ftt::all_sent 3000]
    set cpc [::ftt::pc c $sid]
    set out [list [dict get [::ftt::session c $sid] state]]
    set chunks [mockrtc::sent $cpc]
    mockrtc::fire $cpc dataChannel state closed label file
    mockrtc::fire $cpc connectionState state failed
    mockrtc::fire $cpc connectionState state closed
    lappend out [dict get [::ftt::session c $sid] state]
    foreach chunk $chunks { mockrtc::fire [::ftt::pc d $sid] dataMessage bytes $chunk }
    ::ftt::until {[llength [::ftt::sids c]] == 0}
    lappend out [dict get [::ftt::last_update c] -state] [llength [::ftt::jingles c transport-replace]]
} -result {flushing flushing done 0}

test jinglefile-a-success-with-no-receipt-is-a-delivery {a receiver that ends the session <success/> without a <received/> has the file: done, once, no upload} \
    {*}$::ftt::common -body {
    set sid [::ftt::all_sent 3000]
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id t1 {
        j jingle -ns $::ftt::NS_JINGLE -action session-terminate -sid $sid { j reason { j success } }
    }]
    update
    set row [lindex [::ftt::rows c $::ftt::RBARE] 0]
    list [dict get [::ftt::last_update c] -state] [::ftt::sids c] \
        [llength [lsearch -all -inline -glob [lmap u [::ftt::updates c] { dict get $u -state }] done]] \
        [string match p2p:* [dict get [lindex [dict get $row attachments] 0] url]]
} -result {done {} 1 1}

test jinglefile-a-channel-closed-early-goes-over-ibb {the data channel closing, or the peer connection, with bytes still to go is a transport that died: IBB is asked for} \
    {*}$::ftt::common -body {
    set window $::tacky::media::DATA_WINDOW
    set ::tacky::media::DATA_WINDOW 32768
    set out {}
    try {
        foreach how {{dataChannel state closed label file} {connectionState state closed} {error fatal 1 reason gone}} {
            set sid [::ftt::all_sent 100000]
            mockrtc::fire [::ftt::pc c $sid] {*}$how
            lappend out [dict get [::ftt::session c $sid] state]/[dict get [::ftt::session c $sid] transport]
            ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0} 400
            lappend out [dict get [::ftt::last_update c] -state]
        }
    } finally { set ::tacky::media::DATA_WINDOW $window }
    set out
} -result {replacing/ibb done replacing/ibb done replacing/ibb done}

test jinglefile-a-media-warning-changes-nothing {an error the media backend calls not fatal leaves the transfer as it is} \
    {*}$::ftt::common -body {
    set sid [::ftt::all_sent 3000]
    set before [::ftt::session c $sid]
    mockrtc::fire [::ftt::pc c $sid] error fatal 0 reason "a late packet"
    expr {[::ftt::session c $sid] eq $before}
} -result 1

test jinglefile-no-peer-connection-here-sends-by-upload {a media backend that makes no peer connection: no offer goes, the row is sent by upload} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    mockrtc::fail create-peer "no sockets left"
    c message send_file -chat $::ftt::RBARE -path [::ftt::write_file pic.png 3000]
    # The fetch of the ICE servers answered: the peer connection is asked for.
    foreach st [c conn get_written] {
        if {[dict get $st tag] eq "iq" && [llength [xsearch $st services]]} { ::ftt::answer_server c $st }
    }
    update
    list [::ftt::sids c] [::ftt::upload_asked c] [llength [::ftt::jingles c session-initiate]]
} -result {{} 1 0}

test jinglefile-request-with-no-transport-we-have {a request for a file we hold over a transport we do not speak ends unsupported-transports, nothing opened} \
    {*}$::ftt::common -body {
    lassign [::ftt::declined_offer] path ts
    set hash [lindex [::ftt::sha sha-256 [::ftt::read_file $path]] 1]
    c conn clear
    c conn feed [j iq -type set -from $::ftt::RFULL -to $::ftt::JFULL -id rq2 {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid ft-odd -initiator $::ftt::RFULL {
            j content -creator initiator -senders responder -name file {
                j description -ns $::ftt::NS_FT {
                    j file { j name -body notes.txt; j size -body 9000
                        j hash -ns urn:xmpp:hashes:2 -algo sha-1 -body x
                        j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body $hash }
                }
                j transport -ns urn:xmpp:jingle:transports:odd:9
            }
        }
    }]
    update
    list [lmap st [c conn get_written] {
        set jg [xsearch $st jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg eq ""} continue
        string cat [xsearch $jg -get @action]/ [xsearch $jg reason * -get tag]
    }] [::ftt::sids c]
} -result {session-terminate/unsupported-transports {}}

test jinglefile-kept-starts-are-bounded {past PARTIALS_MAX starts kept for a resume the file written longest ago goes, with its record} \
    {*}$::ftt::common -body {
    set dir [file join [lindex $::ftt::Dirs(c) 1] attachments p2p]
    file mkdir $dir
    set var [c.jinglefile.sessions info vars Sessions]
    set saved $::tacky_jinglefile::PARTIALS_MAX
    set ::tacky_jinglefile::PARTIALS_MAX 2
    try {
        foreach {n age} {old 300 mid 200 new 100} {
            set part [file join $dir $n.part]
            set fh [open $part wb]; puts -nonewline $fh abc; close $fh
            file mtime $part [expr {[clock seconds] - $age}]
            set s [c jinglefile NewSession sid-$n $::ftt::RFULL 0 recv]
            dict set s part $part
            dict set s resume_key key-$n
            dict set $var sid-$n $s
            c jinglefile MaybeKeepPartial sid-$n "stream lost"
        }
        list [lsort [dict keys [c jinglefile StateList p2p_partial]]] \
            [lsort [lmap f [glob -nocomplain -directory $dir *.part] { file tail $f }]]
    } finally {
        set ::tacky_jinglefile::PARTIALS_MAX $saved
        set $var [dict create]
    }
} -result {{key-mid key-new} {mid.part new.part}}

# Which candidate XEP-0260 §2.4 nominates, read off what the session then
# waits for: a proxy of the peer's (`remote`) has it wait for that proxy's
# <activated/>; a direct one of ours nobody connected to, nothing.
test jinglefile-s5b-nomination {both reports in: the candidate of the higher priority, of equal ones that of the initiator, and the only one used where the other side reports an error} \
    {*}$::ftt::common -body {
    set var [c.jinglefile.sessions info vars Sessions]
    set out {}
    foreach {ours theirs remotePrio localPrio initiator} {
        r1 l1 200 100 1   r1 l1 100 200 0   r1 l1 100 100 1   r1 l1 100 100 0
        r1 error 1 900 0  error l1 900 1 0  r1 "" 200 100 0
    } {
        set s [c jinglefile NewSession nom $::ftt::RFULL $initiator recv]
        dict set s transport socks5
        dict set s s5b_used $ours
        dict set s s5b_peer_used $theirs
        dict set s s5b_remote [list [dict create cid r1 type proxy priority $remotePrio host h port 1 jid p@x]]
        dict set s s5b_local [list [dict create cid l1 type direct priority $localPrio host h port 1 jid j@x]]
        dict set $var nom $s
        ::c.jinglefile.socks5 S5bDecide nom
        set s [dict get [set $var] nom]
        lappend out [dict get $s s5b_decided]/[expr {[dict get $s s5b_wait] eq "r1" ? "remote" : "local"}]
        dict unset $var nom
    }
    set out
} -result {1/remote 1/local 1/remote 1/local 1/remote 1/local 0/local}

# ---- a build without IBB -----------------------------------------------------------

# An IBB offer of 9 bytes from juliet, straight into romeo's conn.
proc ::ftt::ibb_offer_in {sid} {
    d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id i-$sid {
        j jingle -ns $::ftt::NS_JINGLE -action session-initiate -sid $sid -initiator $::ftt::JFULL {
            j content -creator initiator -senders initiator -name file {
                j description -ns $::ftt::NS_FT { j file { j name -body n.txt; j size -body 9 } }
                j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-$sid
            }
        }
    }]
    update
}
# What $who wrote since the last clear: each jingle's action and reason,
# each other answer's type and error.
proc ::ftt::said {who} {
    set out {}
    foreach st [$who conn get_written] {
        set jg [xsearch $st jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne ""} {
            lappend out [string trimright [xsearch $jg -get @action]/[xsearch $jg reason * -get tag] /]
        } elseif {[dict get $st tag] eq "iq" && [xsearch $st -get @type] in {result error}} {
            lappend out [string trimright [xsearch $st -get @type]/[xsearch $st error * -get tag] /]
        }
    }
    $who conn clear
    return $out
}

# The block-size $who answers a transport-replace of $sid with, IBB blocks of
# $size, sent by $from.
proc ::ftt::replaced_block {who from to sid size} {
    $who conn clear
    $who conn feed [j iq -type set -from $from -to $to -id rep-$sid {
        j jingle -ns $::ftt::NS_JINGLE -action transport-replace -sid $sid {
            j content -creator initiator -name file {
                j transport -ns $::ftt::NS_IBB -block-size $size -sid ibb-$sid-new
            }
        }
    }]
    update
    foreach s [$who conn get_written] {
        set jg [xsearch $s jingle -ns $::ftt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq "transport-accept"} {
            return [xsearch $jg content transport -ns $::ftt::NS_IBB -get @block-size]
        }
    }
    return none
}

test jinglefile-a-transport-accept-names-no-larger-block {the block-size a transport-accept of ours names is the one asked for, or XEP-0047's 65535 when that is smaller, never a larger one (XEP-0261 section 2): as the side that was offered the file and as the one that offers it} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    set out {}
    foreach size {1 1024 4096 4097 65535 65536 100000} {
        ::ftt::hand_offer ft-blk$size blk$size.bin 10 {}
        lappend out $size=[::ftt::replaced_block d $::ftt::JFULL $::ftt::RFULL ft-blk$size $size]
    }
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    foreach size {1024 100000} {
        c conn clear
        c message send_file -chat $::ftt::RBARE -path [::ftt::write_file ours$size.bin 3000]
        update
        set sid [lindex [::ftt::sids c] end]
        lappend out ours,$size=[::ftt::replaced_block c $::ftt::RFULL $::ftt::JFULL $sid $size]
    }
    set out
} -result {1=1 1024=1024 4096=4096 4097=4097 65535=65535 65536=65535 100000=65535 ours,1024=1024 ours,100000=65535}

test jinglefile-a-piece-goes-out-as-bytes {no piece of a file is made a text of on its way to the data channel: it cost more than all the rest a piece goes through} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set sid [::ftt::start_send [::ftt::write_file bytes.bin 40000]]
    ::ftt::accept_offer
    mockrtc::fire [::ftt::pc d $sid] localDescription sdp [::ftt::sdp answer] sdpType answer
    ::ftt::pump
    ::ftt::opened [::ftt::pc d $sid]
    set cdc [::ftt::dc c $sid]
    ::ftt::opened $cdc
    lmap piece [mockrtc::sent $cdc] {
        list [string match "*no string representation*" [::tcl::unsupported::representation $piece]] [string length $piece]
    }
} -result {{1 16384} {1 16384} {1 7232}}

test jinglefile-an-ibb-offer-in-a-build-without-ibb {with no IBB module, an offer over IBB alone ends unsupported-transports at once, the sender's cue to upload: no offer is shown that could only fail} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    mock_rename ::tacky_jinglefile_inband here here.real
    mock_proc ::tacky_jinglefile_inband here {} { return 0 }
    try {
        set ::tacky_tap_offers 0
        d conn clear
        ::ftt::ibb_offer_in ft-noibb
        update
        list [::ftt::said d] [::ftt::sids d] [llength [::ftt::updates d]]
    } finally {
        set ::tacky_tap_offers 1
        mock_rename ::tacky_jinglefile_inband here {}
        mock_rename ::tacky_jinglefile_inband here.real here
    }
} -result {{result session-terminate/unsupported-transports} {} 0}

# ---- which clock ends each phase -------------------------------------------------

test jinglefile-a-requests-offer-has-the-connect-minute {a file asked for again waits for its sender by the connect timer, not by the wait for a person's Accept} \
    {*}$::ftt::common -body {
    lassign [::ftt::declined_offer] path ts
    d file request_direct -chat $::ftt::JBARE -id [row_id_of d $::ftt::JBARE $ts]
    set s [::ftt::session d [lindex [::ftt::sids d] 0]]
    list [dict get $s state] [regexp -inline {OnConnectTimeout|OnOfferUnanswered|OnStall} \
        [lindex [tacky::clock after info [dict get $s timer]] 0]]
} -result {offering OnConnectTimeout}

test jinglefile-a-replace-to-an-ibb-stream-another-session-holds {a transport-replace naming the IBB sid of another session's stream ends its own session, told to the peer once, and leaves the other} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    foreach sid {ft-one ft-two} { ::ftt::ibb_offer_in $sid; tacky_tap_offers d; update }
    set held [llength [::ftt::sids d]]
    d conn clear
    set rc [catch {
        d conn feed [j iq -type set -from $::ftt::JFULL -to $::ftt::RFULL -id rep1 {
            j jingle -ns $::ftt::NS_JINGLE -action transport-replace -sid ft-two -initiator $::ftt::JFULL {
                j content -creator initiator -name file {
                    j transport -ns $::ftt::NS_IBB -block-size 4096 -sid ibb-ft-one
                }
            }
        }]
        update
    } err]
    list $held [if {$rc} {string cat $err}] [::ftt::said d] [::ftt::sids d]
} -result {2 {} {result session-terminate/failed-transport} ft-one}

test jinglefile-a-stalled-channel-goes-over-ibb {a data channel on which no byte moves any more is given up by the sender at the stall timer and moved to IBB, which carries the file: the receiver, whose own wait started with the same byte, is still there, and neither side's watch of the transfer ends it} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set wait $::tacky_jinglefile::STALL_TIMEOUT_MS
    set window $::tacky::media::DATA_WINDOW
    # A window short of the file, so the sender still holds bytes.
    set ::tacky::media::DATA_WINDOW 32768
    set ::tacky_jinglefile::STALL_TIMEOUT_MS 300
    set watch $::tacky_file::TIMEOUT_MS
    set ::tacky_file::TIMEOUT_MS 300
    try {
        set path [::ftt::write_file pic.png 100000]
        set sid [::ftt::start_send $path]
        ::ftt::accept_offer
        mockrtc::fire [::ftt::pc d $sid] localDescription sdp [::ftt::sdp answer] sdpType answer
        ::ftt::pump
        ::ftt::opened [::ftt::pc d $sid]
        ::ftt::opened [::ftt::dc c $sid]
        update
        # One chunk crosses: both sides' clocks run from it.
        mockrtc::fire [::ftt::pc d $sid] dataMessage bytes [lindex [mockrtc::sent [::ftt::dc c $sid]] 0]
        update
        set state [dict get [::ftt::session c $sid] state]
        after 400 {set ::ftt::waited 1}
        vwait ::ftt::waited
        ::ftt::until {[llength [::ftt::sids c]] == 0 && [llength [::ftt::sids d]] == 0} 400
    } finally {
        set ::tacky_jinglefile::STALL_TIMEOUT_MS $wait
        set ::tacky_file::TIMEOUT_MS $watch
        set ::tacky::media::DATA_WINDOW $window
    }
    list $state [llength [::ftt::jingles c transport-replace]] \
        [lmap w {c d} { string cat [dict get [::ftt::last_update $w] -transport]/[dict get [::ftt::last_update $w] -state] }]
} -result {active 1 {ibb/done ibb/done}}

mockrtc::uninstall

test jinglefile-upload-file-is-refused-where-the-file-goes-direct {upload_file for a chat whose files go straight to the contact's device: {MESSAGE UPLOAD_FILE ROUTE}, nothing asked of any server} \
    {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file up.bin 1000]
    catch {c message upload_file -chat $::ftt::RBARE -path $path -id -3 -command list -onerror list} err opts
    list [dict get $opts -errorcode] [::ftt::upload_asked c]
} -result {{MESSAGE UPLOAD_FILE ROUTE} 0}

# The -encrypt of each direct send SCRIPT starts, in a chat that was in the clear
# when its file was sent and is under OMEMO since.
proc ::ftt::sentSince {script} {
    contacts
    give_caps c $::ftt::RFULL [list {*}$::ftt::FEATS_DC urn:xmpp:jingle:jet:0 urn:xmpp:jingle:jet-omemo:0]
    tacky setting set -key file_transfer_p2p -value 0
    mock_rename ::tacky_jinglefile send send.real
    set ::sent {}
    mock_proc ::tacky_jinglefile send {args} { lappend ::sent [dict get $args -encrypt]; return 1 }
    try { uplevel 1 $script } finally {
        mock_rename ::tacky_jinglefile send {}
        mock_rename ::tacky_jinglefile send.real send
        tacky setting set -key file_direct_fallback -value ""
    }
    return $::sent
}

foreach {what script} {
    declined {
        set ts [c message send_file -chat $::ftt::RBARE -path $path]
        c file Abort $ts failed "HTTP 500"
        update
        c message messagestore setP2pRow $::ftt::RBARE $ts -fail_reason declined
        c omemo set_enabled -jid $::ftt::RBARE -value 1
        c message retry_upload -chat $::ftt::RBARE -id [row_id_of c $::ftt::RBARE $ts]
    }
    upload-failed-after-the-switch {
        tacky setting set -key file_direct_fallback -value 1
        set ts [c message send_file -chat $::ftt::RBARE -path $path]
        c omemo set_enabled -jid $::ftt::RBARE -value 1
        c file Abort $ts failed "HTTP 500"
        update
    }
} {
    test jinglefile-direct-in-a-chat-encrypted-since-$what "a file of a chat in the clear that goes direct once the chat is under OMEMO ($what): the transfer is encrypted, its row says so" \
        -constraints omemoBuilt {*}$::ftt::common -body [string map [list %S $script] {
            tacky setting set -key file_direct_fallback -value 0
            set path [::ftt::write_file f.bin 1000]
            set out [::ftt::sentSince {%S}]
            list [lsort -unique $out] [dict get [lindex [c message messagestore rows $::ftt::RBARE] end] encryption]
        }] -result {1 omemo}
}

test jinglefile-send-direct-in-a-chat-encrypted-since {a failed upload of a chat in the clear sent direct once the chat is under OMEMO: the transfer is encrypted} \
    -constraints omemoBuilt {*}$::ftt::common -body {
    ::ftt::contacts
    ::ftt::give_caps c $::ftt::RFULL [list {*}$::ftt::FEATS_DC urn:xmpp:jingle:jet:0 urn:xmpp:jingle:jet-omemo:0]
    tacky setting set -key file_transfer_p2p -value 0
    tacky setting set -key file_direct_fallback -value 0
    set path [::ftt::write_file f.bin 1000]
    set ts [c message send_file -chat $::ftt::RBARE -path $path]
    c file Abort $ts failed "HTTP 500"
    update
    c omemo set_enabled -jid $::ftt::RBARE -value 1
    mock_rename ::tacky_jinglefile send send.real
    set ::sent {}
    mock_proc ::tacky_jinglefile send {args} { lappend ::sent [dict get $args -encrypt]; return 1 }
    try { catch {c message send_direct -chat $::ftt::RBARE -id [row_id_of c $::ftt::RBARE $ts]} } finally {
        mock_rename ::tacky_jinglefile send {}
        mock_rename ::tacky_jinglefile send.real send
        tacky setting set -key file_direct_fallback -value ""
    }
    set ::sent
} -result 1


test jinglefile-caption-of-a-direct-file-goes-with-it {a file with a caption that goes straight to the contact's device, in a chat in the clear: its caption leaves as its message does} {*}$::ftt::common -body {
    ::ftt::contacts
    c omemo set_enabled -jid $::ftt::RBARE -value 0
    ::ftt::give_caps c $::ftt::RFULL $::ftt::FEATS_DC
    set path [::ftt::write_file cap.bin 1000]
    mock_rename ::tacky_jinglefile send send.real
    mock_proc ::tacky_jinglefile send {args} { set ::sentCmd [dict get $args -command]; return 1 }
    try { c message send_file -chat $::ftt::RBARE -path $path -caption "the words" } finally {
        mock_rename ::tacky_jinglefile send {}
        mock_rename ::tacky_jinglefile send.real send }
    c conn clear
    {*}$::sentCmd ok p2p:s1 s1 $::ftt::RFULL
    update
    lmap m [c conn get_written] { if {[dict get $m tag] ne "message"} continue; xsearch $m body -get body }
} -result [list "\U0001F4CE cap.bin (file offered directly)" "the words"]
