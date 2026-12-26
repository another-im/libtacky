# A real direct file transfer, end to end, inside one process: two
# tacky_clients -- juliet (c) and romeo (c2) -- each on a mock conn, this
# file playing both servers by carrying every stanza from one conn to the
# other (and answering the XEP-0215 fetch and PEP, as test_calls_video_rtc
# does). Nothing below the jinglefile module is mocked: XEP-0234 goes
# through jinglefile.tcl and jinglesdp.tcl on both ends, the media is the
# build's real native backend, so libdatachannel (datachannel) or libwebrtc
# (webrtc) negotiates ICE, DTLS and SCTP over the loopback and the bytes
# cross a real data channel. The JET case runs both accounts' OMEMO against
# the harness's fake PEP service.
#
# Skipped, not failed, under the `nativeMedia` constraint (tests/client/helpers.tcl)
# on a build with no native backend.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::media
package require tacky::media::native
package require tacky::omemoharness

# Loopback candidates only (media_native.tcl, BindAddress): this host's IPv6
# host candidates make libjuice fail a session now and then, which is the
# HTTP fallback's job in life but not this suite's.
set ::tacky::media::native::BindAddress 127.0.0.1
# The transport's own log, for frt_check: libdatachannel's at debug, or
# libwebrtc's at info (its debug is every packet).
lassign [expr {[tacky_native_backend] eq "webrtc" ? {webrtc info} : {libdatachannel debug}}] \
    ::frt_logsrc ::frt_loglevel

namespace eval ::frt {
    variable JBARE juliet@capulet.lit
    variable JFULL juliet@capulet.lit/balcony
    variable RBARE romeo@montague.lit
    variable RFULL romeo@montague.lit/garden
    variable NS_FT urn:xmpp:jingle:apps:file-transfer:5
    variable NS_JET urn:xmpp:jingle:jet:0
    variable NS_JINGLE urn:xmpp:jingle:1
}
set ::frt::root [file join [temporaryDirectory] frt]

set frt_env [tacky_env -mock conn -capture-emit 1 -backend-client [list \
    -host capulet.lit -port 5222 -username juliet -password pass -resource balcony \
    -owner ::tacky -data-dir [file join $::frt::root c data] \
    -cache-dir [file join $::frt::root c cache]] \
    -bound-jid $::frt::JFULL -extra-setup {
        set ::tacky_tap_offers 1
    file delete -force -- $::frt::root
    foreach who {c c2} { foreach d {data cache} { file mkdir [file join $::frt::root $who $d] } }
    tacky_client c2 -host montague.lit -port 5222 \
        -username romeo -password pass -resource garden -owner ::tacky \
        -data-dir [file join $::frt::root c2 data] -cache-dir [file join $::frt::root c2 cache]
    c2.conn configure -bound-jid $::frt::RFULL
    c2.conn fire_ready 0
    omemo_fake_server ::frt_pep
    set ::frt_log {}
    set ::frt_wire {}
    # Both accounts finish coming up (device lists, bundles published)
    # before anything looks for the other's keys.
    frt_settle
    set ::frt_log {}
    set ::frt_wire {}
    # The transport's own log, kept in memory and written out by frt_check
    # under FRT_RTC_DUMP: the why of a transport failure.
    set ::frt_rtclog {}
    ::tacky::media::native::set-log-level $::frt_logsrc $::frt_loglevel {apply {{rc level msg} {
        lappend ::frt_rtclog "[clock format [clock seconds] -format %T] $level $msg"
    }}}
    catch {tacky setting set -key file_transfer_p2p -value 1}
    catch {tacky setting set -key attachment_autofetch_max -value ""}
    # Contacts of each other (the pump taps each offer: tacky_tap_offers).
    c roster StoreItem [j item -jid $::frt::RBARE -subscription both]
    c2 roster StoreItem [j item -jid $::frt::JBARE -subscription both]
    # Each learns the other's real caps: the presence carries the hash, the
    # disco#info goes over the relay and is answered by the real module.
    c.conn feed [j presence -from $::frt::RFULL { j #as-is [c2 caps cNode] }]
    c2.conn feed [j presence -from $::frt::JFULL { j #as-is [c caps cNode] }]
    frt_settle
    set ::frt_log {}
    set ::frt_wire {}
} -extra-cleanup {
    ::tacky::media::native::set-log-level $::frt_logsrc none
    c2 destroy
    ::frt_pep destroy
    file delete -force -- $::frt::root
}]

# When a test's transfer did not end `done` on $who, write libdatachannel's
# log and the relayed stanzas beside the build tree, named by the test.
# Written only when FRT_RTC_DUMP is in the environment: a diagnosis run
# wants every test's relay, updates and libdatachannel log; a suite run
# leaves nothing behind.
proc frt_check {test who} {
    if {![info exists ::env(FRT_RTC_DUMP)]} return
    set dir /src/build-linux
    if {![file isdirectory $dir]} { set dir [temporaryDirectory] }
    set path [file join $dir "frt-rtc-$test-[clock seconds].log"]
    set f [open $path w]
    puts $f "== relayed"
    foreach l $::frt_log { puts $f [join $l /] }
    puts $f "== updates c"
    foreach u [frt_updates c] { puts $f $u }
    puts $f "== updates c2"
    foreach u [frt_updates c2] { puts $f $u }
    puts $f "== $::frt_logsrc"
    foreach l $::frt_rtclog { puts $f $l }
    close $f
}

# -- The two servers -----------------------------------------------------

proc frt_relay {src srcFull dst dstBare} {
    set written [$src.conn get_written]
    if {![llength $written]} return
    $src.conn clear
    foreach st $written {
        set to ""
        if {[dict exists $st attrs to]} { set to [dict get $st attrs to] }
        set serverBound [expr {$to eq "" || [string first @ $to] < 0}]
        if {[dict get $st tag] eq "iq" && [llength [xsearch $st pubsub]]} {
            set owner [expr {$serverBound ? [jid bare $srcFull] : [jid bare $to]}]
            set reply [::frt_pep Reply $st $owner]
            if {$reply ne ""} {
                lappend ::frt_log [list $src pep]
                $src.conn feed $reply
                continue
            }
        }
        if {$serverBound} {
            frt_answer_server $src $srcFull $st
            continue
        }
        if {[jid bare $to] ne $dstBare} continue
        dict set st attrs from $srcFull
        set child ""
        if {[llength [dict get $st children]]} {
            set child [dict get [lindex [dict get $st children] 0] tag]
        }
        lappend ::frt_log [list $src [dict get $st tag] $child]
        lappend ::frt_wire [list $src $st]
        $dst.conn feed $st
    }
}

proc frt_answer_server {src srcFull st} {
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

proc frt_pump {} {
    frt_relay c  $::frt::JFULL c2 $::frt::RBARE
    frt_relay c2 $::frt::RFULL c  $::frt::JBARE
    after 20 {set ::frt_tick 1}
    vwait ::frt_tick
    tacky_tap_offers c
    tacky_tap_offers c2
}

proc frt_settle {} {
    set quiet 0
    for {set i 0} {$i < 200 && $quiet < 3} {incr i} {
        set before [llength $::frt_log]
        frt_pump
        if {[llength $::frt_log] == $before} { incr quiet } else { set quiet 0 }
    }
}

proc frt_wait {cond {timeout 60000}} {
    set deadline [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $cond]]} {
        if {[clock milliseconds] > $deadline} { return 0 }
        frt_pump
    }
    return 1
}

# -- Files, rows, events ---------------------------------------------------

proc frt_write_file {name n} {
    set path [file join $::frt::root $name]
    set f [open $path wb]
    # Pseudo-random, incompressible enough, deterministic.
    set x 12345
    set buf ""
    for {set i 0} {$i < $n} {incr i} {
        set x [expr {($x * 1103515245 + 12345) & 0x7fffffff}]
        append buf [binary format c [expr {($x >> 16) & 0xff}]]
    }
    puts -nonewline $f $buf
    close $f
    return $path
}

proc frt_read_file {path} {
    set f [open $path rb]
    set b [read $f]
    close $f
    return $b
}

proc frt_updates {who} {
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

proc frt_last_update {who} { return [lindex [frt_updates $who] end] }

proc frt_sids {who} { return [dict keys [$who jinglefile sessions]] }

# The chat's message rows, without the OMEMO 0.3 session notices a peer's
# first 0.3 message under mode auto leaves (omemo_session rows carry a
# notice and no message).
proc frt_rows {who chat} {
    lmap row [$who message messagestore rows $chat] {
        if {[dict exists $row notice] && [dict get $row notice] ne ""} continue
        set row
    }
}

# The stanzas $who wrote carrying a jingle of $action.
proc frt_jingles {who action} {
    set out {}
    foreach entry $::frt_wire {
        lassign $entry src st
        if {$src ne $who} continue
        set jg [xsearch $st jingle -ns $::frt::NS_JINGLE -get node]
        if {$jg ne "" && [xsearch $jg -get @action] eq $action} { lappend out $jg }
    }
    return $out
}

# The reason of the first session-terminate $who wrote, "" when none.
proc frt_reason {who} {
    set jg [lindex [frt_jingles $who session-terminate] 0]
    if {$jg eq ""} { return "" }
    return [lindex [xsearch $jg reason * -get tag] 0]
}

# Wait until juliet can seal a key for romeo: the first attempt starts the
# fetches, the relay carries them.
proc frt_warm_jet {} {
    return [frt_wait {![catch {c omemo keyTransport $::frt::RBARE 16}]} 20000]
}

proc frt_diag {} {
    set out {}
    lappend out "c: [lrange [frt_updates c] end-2 end]"
    lappend out "c2: [lrange [frt_updates c2] end-2 end]"
    lappend out "sessions: [frt_sids c] / [frt_sids c2]"
    set stanzas {}
    foreach l $::frt_log { lappend stanzas [join $l /] }
    lappend out "relayed: [lrange $stanzas end-30 end]"
    return $out
}

# Send $path from juliet to romeo and wait for both sessions to end.
proc frt_transfer {path} {
    c message send_file -chat $::frt::RBARE -path $path
    return [frt_wait {[llength [frt_sids c]] == 0 && [llength [frt_sids c2]] == 0
        && [dict getdef [frt_last_update c2] -state active] ne "active"}]
}

# -- Tests -----------------------------------------------------------------

test jinglefile-rtc-plain-3mib {3 MiB crosses a real data channel in a plaintext chat, byte for byte} \
    -constraints nativeMedia {*}$frt_env -body {
        c omemo set_enabled -jid $::frt::RBARE -value 0
        # Plaintext on both sides: a plain offer in a chat that writes OMEMO
        # waits for the user (AUDIT-2026-10-22 item 15).
        c2 omemo set_enabled -jid $::frt::JBARE -value 0
        set path [frt_write_file big.bin 3145728]
        set ok [frt_transfer $path]
        frt_check plain c2
        set r {}
        set datt [lindex [dict get [lindex [frt_rows c2 $::frt::JBARE] 0] attachments] 0]
        set url [dict get $datt url]
        set stored [c2 file describe -url $url]
        lappend r [list waited $ok]
        lappend r [list url [string range $url 0 3] [file tail $url]]
        lappend r [list same [expr {[dict get $stored localpath] ne ""
            && [frt_read_file [dict get $stored localpath]] eq [frt_read_file $path]}]]
        set cu [frt_last_update c]
        set du [frt_last_update c2]
        lappend r [list c [dict get $cu -state] [dict get $cu -transport] [string range [dict get $cu -url] 0 3]]
        lappend r [list c2 [dict get $du -state] [dict get $du -transport] [dict get $du -loaded]]
        lappend r [list initiate [llength [frt_jingles c session-initiate]] \
            security [llength [xsearch [lindex [frt_jingles c session-initiate] 0] content security]]]
        # Sealed all the same: both devices have OMEMO and advertise the seal.
        lappend r [list sealed [llength [xsearch [lindex [frt_jingles c session-initiate] 0] content \
            transport transport fingerprint -ns http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification]]]
        lappend r [list received [llength [frt_jingles c2 session-info]] \
            terminated [frt_reason c2]]
        set crow [lindex [frt_rows c $::frt::RBARE] 0]
        lappend r [list sender-row [dict get $crow server_status] [string range [dict get $crow body] 0 3]]
        if {!$ok} { lappend r [frt_diag] }
        set r
    } -result {{waited 1} {url p2p: big.bin} {same 1} {c done p2p p2p:} {c2 done p2p 3145728} {initiate 1 security 0} {sealed 1} {received 1 terminated success} {sender-row pending p2p:}}

test jinglefile-rtc-jet-at-rest {an OMEMO 0.3 chat's file is sealed with JET (XEP-0396) and stays ciphertext at rest with its key row} \
    -constraints nativeMedia {*}$frt_env -body {
        # A chat set to OMEMO 0.3: JET-OMEMO 2 is for a chat that writes
        # OMEMO 2 (jinglefile-rtc-jet2-sealed).
        c omemo set_mode -jid $::frt::RBARE -mode legacy
        set warm [frt_warm_jet]
        set path [frt_write_file secret.png 100000]
        set ok [frt_transfer $path]
        frt_check jet-otf c2
        set r {}
        set datt [lindex [dict get [lindex [frt_rows c2 $::frt::JBARE] 0] attachments] 0]
        set url [dict get $datt url]
        set stored [c2 file describe -url $url]
        lappend r [list waited $ok warm $warm \
            security [llength [xsearch [lindex [frt_jingles c session-initiate] 0] content security]]]
        set init [lindex [frt_jingles c session-initiate] 0]
        set sec [xsearch $init content security -ns $::frt::NS_JET -get node]
        # XEP-0396: the key transport is OMEMO 0.3's, whose header carries
        # the <iv/> (omemo.tcl keyTransport).
        lappend r [list cipher [xsearch $sec -get @cipher] \
            [llength [xsearch $sec encrypted -ns [::xmpp::client::omemo::ns legacy]]]]
        lappend r [list at-rest [dict get $stored encrypted] [dict get $stored localpath]]
        set full [c2 file AttachPath $url]
        lappend r [list on-disk-differs [expr {[frt_read_file $full] ne [frt_read_file $path]}]]
        lappend r [list key-row [expr {[c2 file AttachKeyRow [c2 file UrlHash $url]] ne {}}]]
        lappend r [list read-same [expr {[c2 file read -url $url] eq [frt_read_file $path]}]]
        lappend r [list c2 [dict get [frt_last_update c2] -state] [dict get [frt_last_update c2] -encrypted]]
        if {!$ok} { lappend r [frt_diag] }
        set r
    } -result {{waited 1 warm 1 security 1} {cipher urn:xmpp:ciphers:aes-128-gcm-nopadding 1} {at-rest 1 {}} {on-disk-differs 1} {key-row 1} {read-same 1} {c2 done 1}}

test jinglefile-rtc-jet-announcement-merges {an OMEMO chat's direct file is announced encrypted, nothing of the share in the clear, and the announcement lands on the receiver's one row} \
    -constraints nativeMedia {*}$frt_env -body {
        set warm [frt_warm_jet]
        set path [frt_write_file shot.png 50000]
        set ok [frt_transfer $path]
        set crow [lindex [frt_rows c $::frt::RBARE] 0]
        set merged [frt_wait {[llength [frt_rows c2 $::frt::JBARE]] == 1
            && [dict get [lindex [frt_rows c2 $::frt::JBARE] 0] origin_id] eq [dict get $crow own_id]} 20000]
        frt_check jet-ann c2
        set ann ""
        foreach entry $::frt_wire {
            lassign $entry src st
            if {$src eq "c" && [dict get $st tag] eq "message" && [llength [xsearch $st encrypted]]} {
                set ann $st
            }
        }
        set xml [::tacky::core::xml::write $ann]
        # The same announcement in the clear, with a picture, as a forger
        # would write it: not taken onto the encrypted row.
        set sid [xsearch [lindex [frt_jingles c session-initiate] 0] -get @sid]
        set png [binary decode base64 iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR42mM4ISf3Hx9mGBkKAFNGgMEu7XQKAAAAAElFTkSuQmCC]
        set cid [::tacky::bob::cid $png]
        c2.conn feed [j message -from $::frt::JFULL -to $::frt::RFULL -type chat -id forged-1 {
            j origin-id -ns urn:xmpp:sid:0 -id forged-1
            j body -body [p2p_fallback_body shot.png]
            j file-sharing -ns urn:xmpp:sfs:0 {
                j file -ns urn:xmpp:file:metadata:0 {
                    j name -body shot.png
                    j size -body 50000
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri cid:$cid -media-type image/png
                }
                j sources {
                    j jinglepub -ns urn:xmpp:jinglepub:1 -from $::frt::JFULL -id $sid {
                        j description -ns urn:xmpp:jingle:apps:file-transfer:5
                    }
                }
            }
            j data -ns urn:xmpp:bob -cid $cid -type image/png -body [binary encode base64 $png]
        }]
        frt_settle
        set drow [lindex [frt_rows c2 $::frt::JBARE] 0]
        set datt [lindex [dict get $drow attachments] 0]
        list waited $ok warm $warm merged $merged \
            clear [string first shot.png $xml] [llength [xsearch $ann file-sharing]] \
            row [string range [dict get $datt url] 0 3] [dict get $drow encryption] \
            forged [expr {[dict get $drow origin_id] eq [dict get $crow own_id]}] [dict getdef $datt thumb ""] \
            vouched [dict getdef $datt name_unauthenticated 1] [dict get $datt name] [dict get $datt mime]
    } -result {waited 1 warm 1 merged 1 clear -1 0 row p2p: omemo forged 1 {} vouched 0 shot.png image/png}

# Issue #132: the first file after a sign-in, the keys not fetched yet.
test jinglefile-rtc-jet-first-file-waits-for-the-keys {a file sent into an OMEMO chat before any of its keys are here waits for them and goes direct, nothing uploaded} \
    -constraints nativeMedia {*}$frt_env -body {
        set path [frt_write_file first.bin 20000]
        set ts [c message send_file -chat $::frt::RBARE -path $path]
        set state [lmap sid [frt_sids c] { dict get [dict get [c jinglefile sessions] $sid] state }]
        set ok [frt_wait {[llength [frt_sids c]] == 0 && [llength [frt_sids c2]] == 0
            && [dict getdef [frt_last_update c2] -state active] ne "active"} 20000]
        set r [list $state $ok [llength [frt_jingles c session-initiate]] \
            [dict get [frt_last_update c] -transport] [dict get [frt_last_update c2] -state]]
        if {!$ok} { lappend r [frt_diag] }
        set r
    } -result {keys 1 1 p2p done}

test jinglefile-rtc-jet2-sealed {an OMEMO 2 chat's file goes under JET-OMEMO 2 (AES-256-GCM) over a real data channel whose DTLS fingerprints crossed sealed} \
    -constraints nativeMedia {*}$frt_env -body {
        set warm [frt_wait {![catch {c omemo PlanWith $::frt::RBARE v2}]
            && ![catch {c2 omemo PlanWith $::frt::JBARE v2}]} 20000]
        set path [frt_write_file secret2.bin 200000]
        set ok [frt_transfer $path]
        frt_check jet2 c2
        set r {}
        set init [lindex [frt_jingles c session-initiate] 0]
        set acc [lindex [frt_jingles c2 session-accept] 0]
        set sec [xsearch $init content security -ns $::frt::NS_JET -get node]
        lappend r [list waited $ok warm $warm]
        lappend r [list jet [xsearch $sec -get @type] [xsearch $sec -get @cipher] \
            [llength [xsearch $sec encrypted -ns urn:xmpp:omemo:2]]]
        set sealed http://gultsch.de/xmpp/drafts/omemo/dlts-srtp-verification
        foreach {what jg} [list initiate $init accept $acc] {
            set ice [xsearch $jg content transport -ns urn:xmpp:jingle:transports:webrtc-datachannel:1 \
                transport -ns urn:xmpp:jingle:transports:ice-udp:1 -get node]
            lappend r [list $what plain [llength [xsearch $ice fingerprint -ns urn:xmpp:jingle:apps:dtls:0]] \
                sealed [llength [xsearch $ice fingerprint -ns $sealed encrypted]]]
        }
        set url [dict get [lindex [dict get [lindex [frt_rows c2 $::frt::JBARE] 0] attachments] 0] url]
        lappend r [list read-same [expr {[c2 file read -url $url] eq [frt_read_file $path]}]]
        lappend r [list c2 [dict get [frt_last_update c2] -state] [dict get [frt_last_update c2] -encrypted]]
        if {!$ok} { lappend r [frt_diag] }
        set r
    } -result {{waited 1 warm 1} {jet https://ns.another.im/jingle/jet-omemo/2 urn:xmpp:ciphers:aes-256-gcm-nopadding:0 1} {initiate plain 0 sealed 1} {accept plain 0 sealed 1} {read-same 1} {c2 done 1}}

test jinglefile-rtc-receiver-cancels {the receiver's cancel mid-way terminates and fails the sender's row} \
    -constraints nativeMedia {*}$frt_env -body {
        c omemo set_enabled -jid $::frt::RBARE -value 0
        # Plaintext on both sides: a plain offer in a chat that writes OMEMO
        # waits for the user (AUDIT-2026-10-22 item 15).
        c2 omemo set_enabled -jid $::frt::JBARE -value 0
        # Over the autofetch cap, so the cap is lifted: a contact's offer of
        # this size is then taken at once and the cancel lands mid-way.
        tacky setting set -key attachment_autofetch_max -value 100000000
        set path [frt_write_file huge.bin 33554432]
        c message send_file -chat $::frt::RBARE -path $path
        set r {}
        # The first bytes have landed on romeo's side.
        lappend r [list started [frt_wait {[dict getdef [frt_last_update c2] -loaded 0] > 0}]]
        set id [dict getdef [frt_last_update c2] -id 0]
        c2 file cancel -id $id
        lappend r [list ended [frt_wait {[llength [frt_sids c]] == 0 && [llength [frt_sids c2]] == 0}]]
        frt_settle
        frt_check cancel c2
        set crow [lindex [frt_rows c $::frt::RBARE] 0]
        set drow [lindex [frt_rows c2 $::frt::JBARE] 0]
        lappend r [list sender-row [dict get $crow server_status] [dict get $crow fail_reason]]
        lappend r [list receiver-row [dict get $drow fail_reason]]
        lappend r [list c [dict get [frt_last_update c] -state] [dict get [frt_last_update c] -error]]
        lappend r [list c2 [dict get [frt_last_update c2] -state]]
        lappend r [list terminate [frt_reason c2]]
        lappend r [list part-gone [llength [glob -nocomplain -directory [file join $::frt::root c2 cache attachments p2p] *]]]
        set r
    } -result {{started 1} {ended 1} {sender-row failed cancelled} {receiver-row cancelled} {c failed cancelled} {c2 idle} {terminate cancel} {part-gone 0}}

test jinglefile-rtc-decline {a stranger's offer waits and a decline ends both sides with the word} \
    -constraints nativeMedia {*}$frt_env -body {
        c omemo set_enabled -jid $::frt::RBARE -value 0
        # juliet is no contact of romeo's, and nobody taps: the offer waits.
        set ::tacky_tap_offers 0
        c2 roster StoreItem [j item -jid $::frt::JBARE -subscription none]
        set path [frt_write_file pic.png 5000]
        c message send_file -chat $::frt::RBARE -path $path
        set r {}
        lappend r [list offered [frt_wait {[dict getdef [frt_last_update c2] -state ""] eq "offered"}]]
        set up [frt_last_update c2]
        lappend r [list message-is-row [expr {[dict get $up -message] == [dict get [lindex [frt_rows c2 $::frt::JBARE] 0] timestamp]}]]
        c2 file decline -id [dict getdef $up -id 0]
        lappend r [list ended [frt_wait {[llength [frt_sids c]] == 0 && [llength [frt_sids c2]] == 0}]]
        frt_settle
        frt_check decline c2
        lappend r [list c [dict get [frt_last_update c] -state] [dict get [frt_last_update c] -error] \
            [dict get [lindex [frt_rows c $::frt::RBARE] 0] fail_reason]]
        lappend r [list c2 [dict get [frt_last_update c2] -state] [dict get [frt_last_update c2] -error] \
            [dict get [lindex [frt_rows c2 $::frt::JBARE] 0] fail_reason]]
        set r
    } -result {{offered 1} {message-is-row 1} {ended 1} {c failed declined declined} {c2 failed declined declined}}
