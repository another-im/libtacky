# tacky_file's `upload`, the whole XEP-0363 transfer in order: the service
# found by disco, the slot asked for, the PUT handed to the transfer
# object, and what the host and the caller hear at each way out. The
# transfer object is the `host` backend, so the PUT is a `file <Transfer>`
# event this file answers with `file transfer_done`, as a host would; the
# server is the mock conn, answered here stanza by stanza.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set upf_env [tacky_env -mock conn -account $acc -capture-emit 1 \
    -backend-args {-transfer host} -extra-setup {
        set ::upf_dir [makeDirectory upf]
        set ::upf_res NONE
    } -extra-cleanup {
        removeDirectory upf
    }]

set UPF_SVC upload.test.example.com
set UPF_PUT https://up.test.example.com/put/abc/pic.png
set UPF_GET https://up.test.example.com/get/abc/pic.png

proc upf_file {name size} {
    set path [file join $::upf_dir $name]
    set f [open $path wb]
    puts -nonewline $f [string repeat x $size]
    close $f
    return $path
}

proc upf_upload {path args} {
    $::_client file upload -id 7700 -path $path \
        -command [list apply {{u} {set ::upf_res $u}}] {*}$args
}

# The last iq written whose first child is in $ns, or "".
proc upf_request {ns} {
    set out ""
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        if {[xsearch $w * -ns $ns -get node] ne ""} { set out $w }
    }
    if {$out eq ""} { error "no $ns request was written" }
    return $out
}

# Answer $iq as its addressee, with $script building the payload.
proc upf_answer {iq type {script ""}} {
    set to [xsearch $iq -get @to]
    set id [xsearch $iq -get @id]
    $::_client conn feed [uplevel 1 [list j iq -type $type -from $to \
        -to $::acc/res -id $id $script]]
}

# The server's disco: one component, or none, and the component's limit.
proc upf_serve_disco {{max 0} {component 1}} {
    upf_answer [upf_request http://jabber.org/protocol/disco#items] result [format {
        j query -ns http://jabber.org/protocol/disco#items {
            if {%d} { j item -jid $::UPF_SVC }
        }
    } $component]
    if {!$component} return
    upf_answer [upf_request http://jabber.org/protocol/disco#info] result [format {
        j query -ns http://jabber.org/protocol/disco#info {
            j feature -var urn:xmpp:http:upload:0
            if {%1$d > 0} {
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:http:upload:0 }
                    j field -var max-file-size { j value -body %1$d }
                }
            }
        }
    } $max]
}

proc upf_serve_slot {} {
    upf_answer [upf_request urn:xmpp:http:upload:0] result {
        j slot -ns urn:xmpp:http:upload:0 {
            j put -url $::UPF_PUT {
                j header -name Authorization -body "Bearer t0k"
            }
            j get -url $::UPF_GET
        }
    }
}

# Events of one kind from the file module, as their args dicts.
proc upf_events {name} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "file" && [lindex $e 1] eq $name} {
            lappend out [lrange $e 2 end]
        }
    }
    return $out
}

proc upf_last {} {
    set u [lindex [upf_events <Update>] end]
    return [list [dict get $u -state] [dict get $u -error]]
}

# -- before the PUT ---------------------------------------------------------------

test file-upload-without-a-service-fails \
    {a server that advertises no upload service fails the upload, and says why} \
    {*}$upf_env -body {
        upf_upload [upf_file a.png 64]
        upf_serve_disco 0 0
        list [upf_last] [expr {$::upf_res eq ""}]
    } -result {{failed {no upload service advertised by server}} 1}

test file-upload-over-the-limit-fails-before-the-slot \
    {a file larger than the service's max-file-size fails without asking for a slot} \
    {*}$upf_env -body {
        upf_upload [upf_file big.png 4096]
        upf_serve_disco 100
        list [upf_last] [catch {upf_request urn:xmpp:http:upload:0}]
    } -result {{failed {file exceeds server limit (4096 > 100)}} 1}

test file-upload-asks-for-a-slot-of-its-size \
    {under the limit, the slot request names the file, its size and type} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048]
        upf_serve_disco 1048576
        set iq [upf_request urn:xmpp:http:upload:0]
        list [xsearch $iq -get @to] [xsearch $iq request -get @filename] \
            [xsearch $iq request -get @size] [xsearch $iq request -get @content-type]
    } -result {upload.test.example.com pic.png 2048 image/png}

test file-upload-slot-refused-fails \
    {a slot request the service refuses fails the upload} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048]
        upf_serve_disco
        upf_answer [upf_request urn:xmpp:http:upload:0] error {
            j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        list [upf_last] [upf_events <Transfer>] [expr {$::upf_res eq ""}]
    } -result {{failed {slot refused: not-acceptable}} {} 1}

# -- the PUT --------------------------------------------------------------------------

test file-upload-puts-to-the-slot \
    {the PUT goes to the slot's put URL with the file, its type and the allowed header} \
    {*}$upf_env -body {
        set path [upf_file pic.png 2048]
        upf_upload $path
        upf_serve_disco
        upf_serve_slot
        set t [lindex [upf_events <Transfer>] 0]
        list [dict get $t -method] [dict get $t -url] [expr {[dict get $t -path] eq $path}] \
            [dict get $t -type] [dict get $t -headers]
    } -result [list PUT $UPF_PUT 1 image/png {Authorization {Bearer t0k}}]

test file-upload-accepted-put-is-done-with-the-get-url \
    {a 2xx PUT ends the upload done, and the caller gets the slot's get URL} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048]
        upf_serve_disco
        upf_serve_slot
        set tok [dict get [lindex [upf_events <Transfer>] 0] -id]
        tacky file transfer_done -id $tok -status 201 -error ""
        set u [lindex [upf_events <Update>] end]
        list [upf_last] [dict get $u -url] $::upf_res
    } -result [list {done {}} $UPF_GET $UPF_GET]

test file-upload-refused-put-fails-with-its-status \
    {a PUT answered outside 2xx fails the upload with the status in the reason} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048]
        upf_serve_disco
        upf_serve_slot
        set tok [dict get [lindex [upf_events <Transfer>] 0] -id]
        tacky file transfer_done -id $tok -status 413 -error ""
        list [upf_last] [expr {$::upf_res eq ""}]
    } -result {{failed {PUT status=ok code=413}} 1}

test file-upload-broken-put-fails-with-the-transport-error \
    {a PUT that never got an answer fails the upload with the transport's reason} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048]
        upf_serve_disco
        upf_serve_slot
        set tok [dict get [lindex [upf_events <Transfer>] 0] -id]
        tacky file transfer_done -id $tok -status 0 -error "TLS handshake failed"
        upf_last
    } -result {failed {PUT status=error code=0 (TLS handshake failed)}}

# The ciphertext goes up under the file's own type, as Gajim and
# Conversations upload theirs: a server serves the type it was told, and
# Gajim previews only a Content-Type it can show, so an octet-stream picture
# was offered as a download instead of drawn.
test file-upload-encrypted-share-is-an-aesgcm-url \
    {an encrypted upload PUTs the ciphertext under the file's type and ends with an aesgcm:// URL holding the key} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048] -encrypt 1
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        set slotSize [xsearch $req request -get @size]
        set slotType [xsearch $req request -get @content-type]
        upf_serve_slot
        set t [lindex [upf_events <Transfer>] 0]
        set tmp [dict get $t -path]
        tacky file transfer_done -id [dict get $t -id] -status 201 -error ""
        lassign [aesgcm_parse $::upf_res] http iv key
        list $slotSize $slotType [dict get $t -type] [upf_last] $http \
            [string length $iv] [string length $key] [file exists $tmp]
    } -result [list 2064 image/png image/png {done {}} $UPF_GET 12 32 0]

test file-upload-cancelled-put-ends-idle-once \
    {cancelling during the PUT ends the upload idle, and the PUT's own end adds nothing} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048]
        upf_serve_disco
        upf_serve_slot
        set tok [dict get [lindex [upf_events <Transfer>] 0] -id]
        $::_client file cancel -id 7700
        set n [llength [upf_events <Update>]]
        tacky file transfer_done -id $tok -status 201 -error ""
        list [upf_last] [expr {[llength [upf_events <Update>]] == $n}] \
            [llength [upf_events <TransferCancel>]] [expr {$::upf_res eq ""}]
    } -result {{idle {}} 1 1 1}

# The upload's own deadline ends it the way a cancel does (review 2026-09-29
# tcl L7): the PUT in flight is cancelled, not left streaming beside a row
# already failed.
test file-upload-timeout-cancels-the-put \
    {when the upload's timer fires during the PUT, the transfer is cancelled and the upload fails timeout once} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048]
        upf_serve_disco
        upf_serve_slot
        set tok [dict get [lindex [upf_events <Transfer>] 0] -id]
        set fired 0
        foreach a [after info] {
            set script [lindex [after info $a] 0]
            if {[string match "* 7700 failed timeout" $script]} {
                after cancel $a
                uplevel #0 $script
                incr fired
            }
        }
        set n [llength [upf_events <Update>]]
        tacky file transfer_done -id $tok -status 0 -error cancelled
        list $fired [upf_last] [llength [upf_events <TransferCancel>]] \
            [expr {[llength [upf_events <Update>]] == $n}] [expr {$::upf_res eq ""}]
    } -result {1 {failed timeout} 1 1 1}

# -- the stall watch ------------------------------------------------------------

# Let the event loop run for about $ms.
proc upf_wait {ms} {
    set ::upf_tick 0
    after $ms {set ::upf_tick 1}
    vwait ::upf_tick
}

# Run $script with the stall timeout at 80 ms.
proc upf_short_watch {script} {
    set saved $::tacky_file::TIMEOUT_MS
    set ::tacky_file::TIMEOUT_MS 80
    try { uplevel 1 $script } finally { set ::tacky_file::TIMEOUT_MS $saved }
}

test file-upload-that-keeps-moving-outlives-the-timeout \
    {a PUT that reports progress runs past the stall timeout, and the backend's deadline is only the backstop} \
    {*}$upf_env -body {
        upf_short_watch {
            upf_upload [upf_file pic.png 2048]
            upf_serve_disco
            upf_serve_slot
            set t [lindex [upf_events <Transfer>] 0]
            set tok [dict get $t -id]
            for {set i 1} {$i <= 8} {incr i} {
                upf_wait 30
                tacky file transfer_progress -id $tok -received [expr {$i * 200}] -total 2048
            }
            set mid [upf_last]
            tacky file transfer_done -id $tok -status 201 -error ""
            list $mid [upf_last] [expr {[dict get $t -timeout_ms] > $::tacky_file::TIMEOUT_MS}]
        }
    } -result {{active {}} {done {}} 1}

test file-upload-that-stalls-fails-and-stops-the-put \
    {a PUT with no progress for the stall timeout fails with timeout, and the PUT is cancelled rather than left running} \
    {*}$upf_env -body {
        upf_short_watch {
            upf_upload [upf_file pic.png 2048]
            upf_serve_disco
            upf_serve_slot
            set tok [dict get [lindex [upf_events <Transfer>] 0] -id]
            tacky file transfer_progress -id $tok -received 200 -total 2048
            upf_wait 200
            list [upf_last] [llength [upf_events <TransferCancel>]] [expr {$::upf_res eq ""}]
        }
    } -result {{failed timeout} 1 1}

# -- the transfer id and the redirect rule (the audit of 2026-10-08) -----------

# S5: the completion callback is where an album starts its next file under the
# same id; the finished transfer's entry is gone by then, so the next one's
# slot answer still finds it and its PUT goes out.
test file-upload-next-upload-from-the-callback-under-the-same-id \
    {an upload started from the completion callback under the same id is not dropped with the finished one} \
    {*}$upf_env -body {
        set p2 [upf_file second.png 512]
        $::_client file upload -id 7700 -path [upf_file pic.png 2048] \
            -command [list apply {{p2 u} {
                lappend ::upf_got $u
                $::_client file upload -id 7700 -path $p2 \
                    -command [list apply {{u} {lappend ::upf_got $u}}]
            }} $p2]
        set ::upf_got {}
        upf_serve_disco
        upf_serve_slot
        tacky file transfer_done -id [dict get [lindex [upf_events <Transfer>] 0] -id] \
            -status 201 -error ""
        upf_serve_slot
        set puts [upf_events <Transfer>]
        set ok [expr {[llength $puts] == 2}]
        if {$ok} {
            tacky file transfer_done -id [dict get [lindex $puts 1] -id] -status 201 -error ""
        }
        list $ok $::upf_got [upf_last]
    } -result [list 1 [list $UPF_GET $UPF_GET] {done {}}]

# S6: a second upload under an id still in flight is refused; the first goes
# on and reports as it would have.
test file-upload-under-a-live-id-is-refused \
    {an upload under the id of one still in flight is refused, and the first ends done with its url} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048]
        upf_serve_disco
        upf_serve_slot
        set r [catch {upf_upload [upf_file other.png 64]} err]
        tacky file transfer_done -id [dict get [lindex [upf_events <Transfer>] 0] -id] \
            -status 201 -error ""
        list $r $err [upf_last] $::upf_res
    } -result [list 1 {transfer 7700 is already in progress} {done {}} $UPF_GET]

# S7: the PUT carries the upload's same-origin redirect rule.
test file-upload-put-follows-only-same-origin-redirects \
    {the PUT is handed the same-origin rule: a redirect within the slot's origin is allowed, another origin is not} \
    {*}$upf_env -body {
        set ::upf_reqs {}
        set spy [list apply {{cmd op} {
            if {[lindex $cmd 1] eq "request"} { lappend ::upf_reqs [lrange $cmd 2 end] }
        }}]
        set xfers [tacky_transfer info instances]
        foreach x $xfers { trace add execution $x enter $spy }
        try {
            upf_upload [upf_file pic.png 2048]
            upf_serve_disco
            upf_serve_slot
        } finally {
            foreach x $xfers { trace remove execution $x enter $spy }
        }
        set req [lindex $::upf_reqs end]
        set rule [dict get $req -redirect-allowed]
        list [{*}$rule https://up.test.example.com/elsewhere/pic.png] \
            [{*}$rule https://other.example/x] [{*}$rule http://up.test.example.com/put/abc/pic.png]
    } -result {1 0 0}

# S7, the host backend's backstop: a PUT the host followed to another origin
# did not fill the slot.
test file-upload-put-answered-by-another-origin-fails \
    {a PUT whose answering url is on another origin fails, though it was 2xx} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048]
        upf_serve_disco
        upf_serve_slot
        tacky file transfer_done -id [dict get [lindex [upf_events <Transfer>] 0] -id] \
            -status 201 -error "" -url https://other.example/x
        list [upf_last] [expr {$::upf_res eq ""}]
    } -result {{failed {PUT redirected to another origin}} 1}

# N13: the user's own download of a url an automatic fetch is getting lifts the
# autofetch gates: the capped request is withdrawn and made again uncapped,
# under the same transfer id.
test file-download-user-join-lifts-the-autofetch-cap \
    {a user download joining an automatic one restarts it with no size cap under the same id} \
    {*}$upf_env -body {
        set url https://up.test.example.com/get/abc/big.png
        $::_client roster StoreItem [j item -jid friend@test.example.com -subscription both]
        $::_client file download -url $url -auto 1 -from friend@test.example.com
        set first [lindex [upf_events <Transfer>] 0]
        $::_client file download -url $url \
            -command [list apply {{p} {set ::upf_res $p}}]
        set gets [upf_events <Transfer>]
        set second [lindex $gets end]
        set ids [lsort -unique [lmap u [upf_events <Update>] {dict get $u -id}]]
        list [llength $gets] [expr {[dict get $first -max_bytes] > 0}] \
            [dict get $second -max_bytes] \
            [lmap c [upf_events <TransferCancel>] {expr {[dict get $c -id] eq [dict get $first -id]}}] \
            [llength $ids]
    } -result {2 1 0 1 1}
