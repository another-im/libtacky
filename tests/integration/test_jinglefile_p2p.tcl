# Direct file transfer between two accounts on the real server: the policy
# picks the contact's device (XEP-0234 and a transport both speak, learnt
# from its caps over the wire), the session-initiate makes the receiver's
# row, the bytes cross (a data channel on loopback ICE with the build's
# media backend, else IBB through the server), and the announcement --
# XEP-0447 with a <jinglepub/> source, in the clear in a plain chat and
# inside OMEMO in an encrypted one -- reaches the receiver through the
# server and lands on that same row rather than beside it.
#
# The cases whose bytes cross a data channel need a real media backend
# (helpers.tcl `realMedia`: webrtc or datachannel). A build without one
# runs on the remote backend, which says it has data channels -- a host's
# -- but in the rig no host answers: the offer is never made and the case
# waits out its 60 s. Without one they are skipped, as the call suites are.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::p2p_int {

    variable HOST "example.local"
    variable TIMEOUT 30000
    variable ROMEO "ftpa@example.local"
    variable JULIET "ftpb@example.local"

    proc waitUntil {body {timeout 0}} {
        variable TIMEOUT
        if {$timeout == 0} { set timeout $TIMEOUT }
        set deadline [expr {[clock milliseconds] + $timeout}]
        while {![uplevel 1 [list expr $body]]} {
            if {[clock milliseconds] > $deadline} { error "waitUntil timeout: $body" }
            set ::test::p2p_int::_tick 0
            after 50 [list set ::test::p2p_int::_tick 1]
            vwait ::test::p2p_int::_tick
        }
    }

    proc setup {{omemo 0}} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        tacky account add -acc $ROMEO -password ftpapass -domain $HOST -username ftpa
        tacky account add -acc $JULIET -password ftpbpass -domain $HOST -username ftpb
        set seen [expect_events {
            {presence <Changed> -acc ftpa@example.local -jid ftpb@example.local}
            {presence <Changed> -acc ftpb@example.local -jid ftpa@example.local}
        }]
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events {
            {conn <State> -acc ftpa@example.local -state connected}
            {conn <State> -acc ftpb@example.local -state connected}
        }
        # Each approves once the other's request has arrived (helpers.tcl
        # server_befriend): MongooseIM drops an approval sent before it.
        server_befriend $ROMEO $JULIET
        wait_expected $seen
        # The policy's own inputs, as the suite expects them whatever ran
        # before: the switch on, the default transport order, and juliet's
        # one live device known to romeo by its caps (and romeo's to her).
        catch {tacky setting set -key file_transfer_p2p -value 1}
        [tacky client $ROMEO] jinglefile set_transports -transports {}
        await_sole_device $ROMEO $JULIET
        await_sole_device $JULIET $ROMEO
        # A data channel's DTLS fingerprint is sealed with OMEMO whatever
        # the chat's switch (jinglefile.tcl WithSealed), so each needs the
        # other's device on its lists: a device fresh on the server goes on
        # them only once its bundles are up (omemo.tcl ListHeld), a few
        # round trips more on MongooseIM, and a send before that found no
        # device to seal for and went by upload.
        foreach {c peer} [list [tacky client $ROMEO] $JULIET [tacky client $JULIET] $ROMEO] {
            set ::test::p2p_int::_prep 0
            $c omemo prepare_chat -jid $peer -command {apply {args { set ::test::p2p_int::_prep 1 }}}
            if {!$::test::p2p_int::_prep} { vwait ::test::p2p_int::_prep }
            # Both profiles' plans, not a XEP-0396 key transport: toward a
            # device on the peer's OMEMO 2 list keyTransport refuses by
            # design (omemo.tcl, AUDIT-2026-10-22 item 18).
            waitUntil {![catch {$c omemo PlanWith $peer legacy}] && ![catch {$c omemo PlanWith $peer v2}]} 20000
        }
        [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value $omemo
        [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value $omemo
    }

    proc cleanup {} {
        catch {tacky unlisten p2p_int}
        server_tacky_destroy
        catch {tacky setting set -key file_direct_fallback -value ""}
        foreach f {p2p-apart.bin p2p-plain.bin p2p-jet.bin p2p-big.bin p2p-big2.bin p2p-relay.bin p2p-twin.bin} { file delete -force [file join [temporaryDirectory] $f] }
    }

    proc file_of {name n} {
        set path [file join [temporaryDirectory] $name]
        set f [open $path wb]
        set x 4242
        set buf ""
        for {set i 0} {$i < $n} {incr i} {
            set x [expr {($x * 1103515245 + 12345) & 0x7fffffff}]
            append buf [binary format c [expr {($x >> 16) & 0xff}]]
        }
        puts -nonewline $f $buf
        close $f
        return $path
    }

    proc read_file {path} {
        set f [open $path rb]
        set b [read $f]
        close $f
        return $b
    }

    # The chat's message rows, without the OMEMO session notices.
    proc rows {acc chat} {
        lmap row [[tacky client $acc] message messagestore rows $chat] {
            if {[dict exists $row notice] && [dict get $row notice] ne ""} continue
            set row
        }
    }

    # The last `file <Update>` of $acc's transfers.
    proc last_update {acc} {
        set out ""
        foreach e $::_emitted {
            if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Update>"} continue
            set a [lrange $e 2 end]
            if {[dict get $a -acc] eq $acc} { set out $a }
        }
        return $out
    }

    # The rows of $chat at $acc that are this transfer's: the file's row
    # (its p2p: url ends in the file's name, which each test's file has
    # its own of) and any row carrying romeo's message id $oid. Never "the
    # first row": a fresh device catches up the server's archive (XEP-0313),
    # so the rows an earlier test or suite exchanged between the two come
    # back beside this one's, in no fixed order.
    proc file_rows {acc chat name {oid ""}} {
        lmap row [rows $acc $chat] {
            set url [dict getdef [lindex [dict getdef $row attachments {}] 0] url ""]
            if {![string match p2p:*/$name $url]
                    && ($oid eq "" || [dict get $row origin_id] ne $oid)} continue
            set row
        }
    }

    # Every offer waits for a tap (since 1.2.13; before, only one over the
    # receiver's automatic cap): juliet takes it as the user would (file
    # accept).
    proc accept_offer {} {
        variable JULIET
        waitUntil {[set ::test::p2p_int::_offer [offered $JULIET]] ne ""} 60000
        [tacky client $JULIET] file accept -id $::test::p2p_int::_offer
    }

    proc offered {acc} {
        foreach e $::_emitted {
            set a [lrange $e 2 end]
            if {[dict get $a -acc] eq $acc && [dict getdef $a -state ""] eq "offered"} { return [dict get $a -id] }
        }
        return ""
    }

    # Send $path from romeo to juliet once romeo's policy names juliet's
    # device, wait for juliet's row to hold the file and for the
    # announcement to land on it. Returns {target romeoRow julietRows}.
    proc transfer {path} {
        variable ROMEO
        variable JULIET
        set rc [tacky client $ROMEO]
        set size [file size $path]
        set name [file tail $path]
        waitUntil {[$rc message p2p_target -chat $JULIET -size $size] ne ""}
        set target [$rc message p2p_target -chat $JULIET -size $size]
        $rc message send_file -chat $JULIET -path $path
        # Since 1.2.13 no offer is accepted by itself: juliet's tap.
        accept_offer
        waitUntil {[llength [file_rows $JULIET $ROMEO $name]] > 0} 60000
        waitUntil {[llength [file_rows $ROMEO $JULIET $name]] > 0}
        set oid [dict get [lindex [file_rows $ROMEO $JULIET $name] 0] own_id]
        waitUntil {[dict get [lindex [file_rows $JULIET $ROMEO $name] 0] origin_id] eq $oid} 20000
        # The offer's row has its p2p: url from the session-initiate on, so
        # the bytes are there only once it is marked received.
        waitUntil {[dict getdef [lindex [dict get [lindex [file_rows $JULIET $ROMEO $name] 0] attachments] 0] p2p_state ""] eq "received"} 60000
        return [list $target [lindex [file_rows $ROMEO $JULIET $name] 0] [file_rows $JULIET $ROMEO $name $oid]]
    }

    proc capture {} {
        set ::_emitted {}
        tacky listen -tag p2p_int file <Update> {apply {{ev} { lappend ::_emitted [list file <Update> {*}$ev] }}}
    }

    set common {
        -constraints {withServer realMedia}
        -setup { ::test::p2p_int::setup 0; ::test::p2p_int::capture }
        -cleanup { ::test::p2p_int::cleanup }
    }
    set omemoCommon {
        -constraints {withServer realMedia}
        -setup { ::test::p2p_int::setup 1; ::test::p2p_int::capture }
        -cleanup { ::test::p2p_int::cleanup }
    }

    test p2p-int-plain-direct-and-announced \
        {a plain chat's file goes to the contact's device directly, both rows have it, the announcement merges on the receiver's one row} \
        {*}$common -body {
            set path [file_of p2p-plain.bin 300000]
            lassign [transfer $path] target rrow jrows
            set jrow [lindex $jrows 0]
            set jatt [lindex [dict get $jrow attachments] 0]
            set stored [[tacky client $JULIET] file describe -url [dict get $jatt url]]
            set u [last_update $ROMEO]
            list target=[string equal $target $JULIET/[jid resource [[tacky client $JULIET] cget -jid]]] \
                rows=[llength $jrows] \
                state=[dict get $jatt p2p_state] \
                same=[expr {[read_file [dict get $stored localpath]] eq [read_file $path]}] \
                sender=[string range [dict get [lindex [dict get $rrow attachments] 0] url] 0 3] \
                transport=[expr {[dict get $u -transport] in {p2p ibb}}] \
                body=[expr {[dict get $jrow body] eq "" || [string match p2p:* [dict get $jrow body]]}]
        } -result {target=1 rows=1 state=received same=1 sender=p2p: transport=1 body=1}

    # Since 1.2.9 (file_direct_fallback): a file over the server's limit
    # (10 MiB on both rigs: ejabberd's max_size, Prosody's
    # http_file_share_size_limit) is no upload, with "Send files
    # directly" off: unset (on) it goes direct by itself, the same row;
    # at "0" the row fails saying send_direct can send it, and that does.
    proc big_send {path} {
        variable ROMEO
        variable JULIET
        set rc [tacky client $ROMEO]
        tacky setting set -key file_transfer_p2p -value 0
        waitUntil {[$rc message p2p_target -chat $JULIET -size 1000] eq ""}
        set ::test::p2p_int::_status {}
        tacky listen -tag p2p_int message <Status> {apply {{ev} {
            if {[dict getdef $ev -server_status ""] eq "failed"} { lappend ::test::p2p_int::_status $ev }
        }}}
        return [$rc message send_file -chat $JULIET -path $path]
    }

    proc received {name} {
        variable ROMEO
        variable JULIET
        set rows [file_rows $JULIET $ROMEO $name]
        expr {[llength $rows] > 0
            && [dict getdef [lindex [dict get [lindex $rows 0] attachments] 0] p2p_state ""] eq "received"}
    }

    test p2p-int-over-the-limit-goes-direct \
        {with Send files directly off, a file over the server's limit is not uploaded: it goes to the contact's device by itself and arrives whole} \
        {*}$common -body {
            set path [file_of p2p-big.bin [expr {11 * 1048576}]]
            set ts [big_send $path]
            accept_offer
            waitUntil {[received p2p-big.bin]} 240000
            set jrow [lindex [file_rows $JULIET $ROMEO p2p-big.bin] 0]
            set stored [[tacky client $JULIET] file describe -url [dict get [lindex [dict get $jrow attachments] 0] url]]
            list failed=[llength $::test::p2p_int::_status] \
                same=[expr {[read_file [dict get $stored localpath]] eq [read_file $path]}]
        } -result {failed=0 same=1}

    test p2p-int-over-the-limit-asks-with-the-fallback-off \
        {with file_direct_fallback 0 the over-limit file's row fails at once, -direct 1, in the upload's words; send_direct then sends it and it arrives} \
        {*}$common -body {
            tacky setting set -key file_direct_fallback -value 0
            set path [file_of p2p-big2.bin [expr {11 * 1048576}]]
            set ts [big_send $path]
            waitUntil {[llength $::test::p2p_int::_status] > 0} 30000
            set st [lindex $::test::p2p_int::_status 0]
            [tacky client $ROMEO] message send_direct -chat $JULIET -id [row_id_of [tacky client $ROMEO] $JULIET $ts]
            accept_offer
            waitUntil {[received p2p-big2.bin]} 240000
            list direct=[dict get $st -direct] fail=[dict get $st -fail_reason] \
                why=[regexp {exceeds server limit|file-too-large} [dict get $st -error]]
        } -result {direct=1 fail=upload why=1}

    test p2p-int-omemo-goes-under-jet \
        {an OMEMO chat's file goes directly only under JET: the receiver's row is encrypted, the bytes at rest are ciphertext, and the encrypted announcement merges} \
        {*}$omemoCommon -body {
            set rc [tacky client $ROMEO]
            set jc [tacky client $JULIET]
            foreach {c peer} [list $rc $JULIET $jc $ROMEO] {
                set ::test::p2p_int::_prep 0
                $c omemo prepare_chat -jid $peer -command {apply {args { set ::test::p2p_int::_prep 1 }}}
                if {!$::test::p2p_int::_prep} { vwait ::test::p2p_int::_prep }
            }
            waitUntil {![catch {$rc omemo PlanWith $JULIET legacy}] && ![catch {$rc omemo PlanWith $JULIET v2}]} 20000
            set path [file_of p2p-jet.bin 120000]
            lassign [transfer $path] target rrow jrows
            set jrow [lindex $jrows 0]
            set jatt [lindex [dict get $jrow attachments] 0]
            set stored [$jc file describe -url [dict get $jatt url]]
            list rows=[llength $jrows] enc=[dict get $jrow encryption] \
                at-rest=[dict get $stored encrypted] \
                same=[expr {[$jc file read -url [dict get $jatt url]] eq [read_file $path]}] \
                sender=[string range [dict get [lindex [dict get $rrow attachments] 0] url] 0 3]
        } -result {rows=1 enc=omemo at-rest=1 same=1 sender=p2p:}

    # The url of the upload (https://, or aesgcm:// for one encrypted) $acc's chat $chat holds for romeo's message
    # $oid (its row, or the receiver's with that origin-id), or "".
    proc uploaded {acc chat oid} {
        foreach row [rows $acc $chat] {
            if {[dict get $row origin_id] ne $oid && [dict get $row own_id] ne $oid} continue
            set url [dict getdef [lindex [dict getdef $row attachments {}] 0] url ""]
            if {[regexp {^(https?|aesgcm)://} $url]} { return $url }
        }
        return ""
    }

    # The r14 review's M1: offer_timeout is each installation's own. With
    # romeo's longer than juliet's plus its slack, juliet's offer runs out
    # first; before 1.2.24 her expiry declined the session and romeo,
    # taking that for her no, never uploaded: the file was lost. Each
    # side's seam stands in for its installation's setting (one process
    # here): romeo waits two minutes, juliet's offer lasts three seconds.
    test p2p-int-receiver-expiry-first-goes-by-upload \
        {the receiver's offer runs out before the sender's wait (the two offer_timeouts apart): the receiver's row says expired and the file reaches it through the server's upload} \
        -constraints withServer \
        -setup {
            ::test::p2p_int::setup 0
            ::test::p2p_int::capture
            set ::tacky_jinglefile::OFFER_WAIT_MS 120000
            set ::tacky_jinglefile::OFFER_TTL_MS 3000
            # The upload's PUT trusts the rig's CA (as test_file does).
            tacky setting set -key tls_ca_file -value [server_tls_ca]
        } -cleanup {
            set ::tacky_jinglefile::OFFER_WAIT_MS ""
            set ::tacky_jinglefile::OFFER_TTL_MS ""
            catch {tacky setting set -key tls_ca_file -value ""}
            ::test::p2p_int::cleanup
        } -body {
            set rc [tacky client $ROMEO]
            set jc [tacky client $JULIET]
            set ::test::p2p_int::_needed {}
            tacky listen -tag p2p_int message <UploadNeeded> {apply {{ev} { lappend ::test::p2p_int::_needed $ev }}}
            # In-band: the case is the offer's clock, not the transport.
            $rc jinglefile set_transports -transports {ibb}
            set path [file_of p2p-apart.bin 20000]
            waitUntil {[$rc message p2p_target -chat $JULIET -size 20000] ne ""}
            set ts [$rc message send_file -chat $JULIET -path $path]
            set oid [dict get [$rc message messagestore rowAt $JULIET $ts] own_id]
            waitUntil {[offered $JULIET] ne ""} 60000
            # Nobody taps: juliet's offer expires, and romeo uploads.
            waitUntil {[dict getdef [last_update $JULIET] -state ""] eq "failed"} 30000
            set ju [last_update $JULIET]
            catch {waitUntil {[uploaded $ROMEO $JULIET $oid] ne "" && [uploaded $JULIET $ROMEO $oid] ne ""} 60000}
            catch {waitUntil {[dict get [$rc message messagestore rowAt $JULIET $ts] server_status] ni {pending uploading}} 20000}
            set rrow [$rc message messagestore rowAt $JULIET $ts]
            list juliet=[dict get $ju -error] \
                sent=[expr {[dict get $rrow server_status] ni {pending uploading failed}}]/[dict get $rrow fail_reason] \
                sender-url=[regexp {^(https?|aesgcm)://} [dict getdef [lindex [dict get $rrow attachments] 0] url ""]] \
                upload-needed=[llength $::test::p2p_int::_needed] \
                same-url=[expr {[uploaded $JULIET $ROMEO $oid] ne "" && [string equal [uploaded $ROMEO $JULIET $oid] [uploaded $JULIET $ROMEO $oid]]}]
        } -result {juliet=expired sent=1/ sender-url=1 upload-needed=0 same-url=1}

    # Lane DF of r14 (the user, 2026-11-18): juliet has a second device,
    # away, beside the one she is at. Romeo's direct file goes to the one
    # she is at (available before away), and on the away device, which
    # the session did not go to, the encrypted announcement is the file's
    # row alone: no "📎 NAME (file offered directly)" beside it (1.2.20
    # sealed it under OMEMO 2 without its XEP-0428 fallback).
    variable Twin ""

    proc twin {} {
        variable HOST
        variable Twin
        set Twin [tacky_client [namespace current]::devtwo -username ftpb \
            -password ftpbpass -host $HOST -resource devtwo -owner ::tacky \
            -core [tacky::xmpp::session::core_open] {*}[server_args]]
        $Twin connect
        waitUntil {[jid resource [$Twin cget -jid]] ne "" && [$Twin conn isReady]} 20000
        $Twin presence set -show away
        return $Twin
    }

    proc twin_gone {} {
        variable Twin
        if {$Twin eq ""} return
        # Its presence is kept in the account's settings: back as it was.
        catch {$Twin presence set -show available}
        catch {$Twin disconnect}
        catch {$Twin destroy}
        set Twin ""
    }

    test p2p-int-omemo-other-device-row-is-one-line \
        {with a second device of juliet's away, the file goes to the one she is at, and the away device shows the encrypted announcement as the file row without its fallback words} \
        -constraints withServer \
        -setup { ::test::p2p_int::setup 1; ::test::p2p_int::capture } \
        -cleanup { ::test::p2p_int::twin_gone; ::test::p2p_int::cleanup } \
        -body {
            set rc [tacky client $ROMEO]
            set jc [tacky client $JULIET]
            set tw [twin]
            set twres [jid resource [$tw cget -jid]]
            # The away device is known to romeo with its caps, and its key
            # is on his lists, so the announcement is sealed for it too.
            waitUntil {[dict exists [$rc presence resources -jid $JULIET] $twres]
                && [dict get [$rc presence resources -jid $JULIET] $twres show] eq "away"
                && [dict get [$rc presence resources -jid $JULIET] $twres client] ne ""} 30000
            waitUntil {[$tw omemo device_id] ni {"" 0}} 30000
            set twdev [$tw omemo device_id]
            waitUntil {$twdev in [$rc omemo device_list -jid $JULIET]} 30000
            foreach {c peer} [list $rc $JULIET $jc $ROMEO $tw $ROMEO] {
                set ::test::p2p_int::_prep 0
                $c omemo prepare_chat -jid $peer -command {apply {args { set ::test::p2p_int::_prep 1 }}}
                if {!$::test::p2p_int::_prep} { vwait ::test::p2p_int::_prep }
            }
            waitUntil {![catch {$rc omemo PlanWith $JULIET v2}]} 20000
            # In-band: what this case is about is the targeting and the
            # announcement, not the transport.
            $rc jinglefile set_transports -transports {ibb}
            set path [file_of p2p-twin.bin 30000]
            lassign [transfer $path] target rrow jrows
            set oid [dict get $rrow own_id]
            waitUntil {[llength [lmap r [$tw message messagestore rows $ROMEO] {
                if {[dict get $r origin_id] ne $oid} continue; set r }]] > 0} 30000
            set trow [lindex [lmap r [$tw message messagestore rows $ROMEO] {
                if {[dict get $r origin_id] ne $oid} continue; set r }] 0]
            set tatt [lindex [dict get $trow attachments] 0]
            list target=[string equal $target $JULIET/[jid resource [$jc cget -jid]]] \
                rows=[llength $jrows] enc=[dict get $trow encryption] \
                twin=[dict get $tatt p2p]/[dict get $tatt url]/[dict get $tatt name] \
                body=[dict get $trow body]
        } -result {target=1 rows=1 enc=omemo twin=1//p2p-twin.bin body=}

    # ice_relay_only (since 1.2.13) on a rig with TURN (ejabberd's
    # ejabberd_stun, listed by mod_stun_disco): the file still crosses the
    # data channel, its pcs relay-only, and neither side writes any
    # candidate but the relay's; the bytes arrive whole.
    test p2p-int-relay-only-crosses-the-turn-relay \
        {under ice_relay_only a plain chat's file crosses a data channel through the rig's TURN relay: only relay candidates on the wire, the file whole on the receiver's row} \
        -constraints {withServer realMedia turnRig} \
        -setup {
            ::test::p2p_int::setup 0
            ::test::p2p_int::capture
            tacky setting set -key ice_relay_only -value 1
            foreach a [list $::test::p2p_int::ROMEO $::test::p2p_int::JULIET] {
                [tacky client $a] conn console_backlog 4000
            }
        } -cleanup {
            catch {tacky setting set -key ice_relay_only -value ""}
            ::test::p2p_int::cleanup
        } -body {
            set path [file_of p2p-relay.bin 200000]
            lassign [transfer $path] target rrow jrows
            set jatt [lindex [dict get [lindex $jrows 0] attachments] 0]
            set stored [[tacky client $JULIET] file describe -url [dict get $jatt url]]
            waitUntil {[dict getdef [last_update $ROMEO] -state ""] eq "done"} 30000
            set r [server_written_candidates $ROMEO]
            set j [server_written_candidates $JULIET]
            list same=[expr {[read_file [dict get $stored localpath]] eq [read_file $path]}] \
                transport=[dict get [last_update $ROMEO] -transport] \
                romeo=[lsort -unique [dict keys $r]] juliet=[lsort -unique [dict keys $j]]
        } -result {same=1 transport=p2p romeo=relay juliet=relay}
}
