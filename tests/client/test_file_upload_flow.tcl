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
    # The account's domain, probed first, serves no uploads itself.
    upf_answer [upf_request http://jabber.org/protocol/disco#info] result {
        j query -ns http://jabber.org/protocol/disco#info { j identity -category server -type im }
    }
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

test file-upload-put-refused-over-an-escaped-name-goes-under-a-plain-one \
    {a 403 to the PUT of a file whose name its url had to escape (letters outside ASCII, a space: MongooseIM's slots) asks for one more slot, 16 random digits and the extension, and the file goes there; a second 403 fails it, as the first does under a name with nothing to escape} \
    {*}$upf_env -body {
        set out {}
        foreach {name codes} [list "\u0444\u043e\u0442\u043e 1.png" {403 201} "a b.png" {403 403} pic.png 403] {
            set n [llength [upf_events <Transfer>]]
            set ::upf_res NONE
            upf_upload [upf_file pic.png 2048] -name $name
            catch {upf_serve_disco}
            set asked {}
            foreach code $codes {
                lappend asked [regsub {^[0-9a-f]{16}\.png$} [xsearch [upf_request urn:xmpp:http:upload:0] request -get @filename] RANDOM.png]
                upf_serve_slot
                tacky file transfer_done -id [dict get [lindex [upf_events <Transfer>] end] -id] -status $code -error ""
            }
            lappend out $asked [expr {[llength [upf_events <Transfer>]] - $n}] [lindex [upf_last] 0]
        }
        set out
    } -result [list [list "\u0444\u043e\u0442\u043e 1.png" RANDOM.png] 2 done [list "a b.png" RANDOM.png] 2 failed pic.png 1 failed]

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

# The ciphertext's slot names neither the file's name nor its type (since
# 1.3.0, the user's ruling of 2026-11-27): 16 random hex digits with no
# extension, and application/octet-stream, which the PUT states too. The
# name and type ride only inside the encrypted message.
test file-upload-encrypted-share-is-an-aesgcm-url \
    {an encrypted upload asks a slot of a random name and application/octet-stream, PUTs the ciphertext under that type and ends with an aesgcm:// URL holding the key} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048] -encrypt 1
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        set slotSize [xsearch $req request -get @size]
        set slotType [xsearch $req request -get @content-type]
        set slotName [xsearch $req request -get @filename]
        upf_serve_slot
        set t [lindex [upf_events <Transfer>] 0]
        set tmp [dict get $t -path]
        tacky file transfer_done -id [dict get $t -id] -status 201 -error ""
        lassign [aesgcm_parse $::upf_res] http iv key
        list $slotSize $slotType [regexp {^[0-9a-f]{16}$} $slotName] \
            [string match *pic* [$::_client conn get_written]] [dict get $t -type] \
            [upf_last] $http [string length $iv] [string length $key] [file exists $tmp]
    } -result [list 2064 application/octet-stream 1 0 application/octet-stream {done {}} $UPF_GET 12 32 0]

test file-upload-encrypted-hide-0-keeps-the-name \
    {-hide 0: the encrypted upload's slot keeps the file's name and type} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 2048] -encrypt 1 -hide 0
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        list [xsearch $req request -get @size] [xsearch $req request -get @filename] \
            [xsearch $req request -get @content-type]
    } -result {2064 pic.png image/png}

test file-upload-encrypted-hide-name-keeps-the-kind \
    {-hide name (a message a device reads under OMEMO 0.3): the slot names a random name with the file's extension, and the file's type, which the PUT states} \
    {*}$upf_env -body {
        upf_upload [upf_file Pic.JPG 2048] -encrypt 1 -hide name
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        upf_serve_slot
        set t [lindex [upf_events <Transfer>] 0]
        list [xsearch $req request -get @size] [regexp {^[0-9a-f]{16}\.jpg$} [xsearch $req request -get @filename]] \
            [xsearch $req request -get @content-type] [dict get $t -type]
    } -result {2064 1 image/jpeg image/jpeg}

test file-upload-hidden-slot-name-takes-a-plain-extension-only \
    {upload_hidden_slot name: the extension lowercased when it is 1 to 10 letters or digits, none otherwise; the type given or the name's} \
    -body {
        lmap {n m} {a.tar.GZ "" "x.jpeg" "" notes "" "a.b c" "" v.mp4 video/x-custom "a.verylongextension" ""} {
            lassign [upload_hidden_slot name $n $m] fn type
            list [regsub {^[0-9a-f]{16}} $fn H] $type
        }
    } -result {{H.gz application/octet-stream} {H.jpeg image/jpeg} {H application/octet-stream} {H application/octet-stream} {H.mp4 video/x-custom} {H application/octet-stream}}

test file-upload-encrypted-names-differ \
    {two encrypted uploads of the same file ask for two different random names} \
    {*}$upf_env -body {
        lassign [upload_hidden_slot] a ta
        lassign [upload_hidden_slot] b tb
        list [expr {$a ne $b}] [regexp {^[0-9a-f]{16}$} $a] $ta $tb
    } -result {1 1 application/octet-stream application/octet-stream}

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
        foreach a [tacky::clock after info] {
            set script [lindex [tacky::clock after info $a] 0]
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

test file-upload-the-watch-does-not-read-the-time-of-day \
    {the wall clock set an hour on under a PUT that moves does not stop it, and set two hours back does not keep one that stands still} \
    {*}$upf_env -body {
        upf_short_watch {
            upf_upload [upf_file pic.png 2048]
            upf_serve_disco
            upf_serve_slot
            set tok [dict get [lindex [upf_events <Transfer>] 0] -id]
            tacky file transfer_progress -id $tok -received 200 -total 2048
            tacky::clock shift 3600000
            set out {}
            for {set i 2} {$i <= 5} {incr i} {
                upf_wait 30
                tacky file transfer_progress -id $tok -received [expr {$i * 200}] -total 2048
                lappend out [lindex [upf_last] 0]
            }
            tacky::clock shift -7200000
            upf_wait 200
            list $out [upf_last] [llength [upf_events <TransferCancel>]]
        }
    } -result {{active active active active} {failed timeout} 1}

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

# -- the user's flaky upload (2026-10-29) ------------------------------------------
#
# "Sometimes it says that it is reconnecting to the server, and the file is
# stuck. When I cancel and press Retry it was an error 'file is not
# readable: /data/user/.../upload...'". The slot answer of the cancelled
# upload, held across the reconnect, reached the Retry's transfer under the
# same id and PUT the cancelled one's ciphertext, deleted with it.

# Every slot request written so far, oldest first.
proc upf_slot_requests {} {
    set out {}
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "iq" && [xsearch $w * -ns urn:xmpp:http:upload:0 -get node] ne ""} {
            lappend out $w
        }
    }
    return $out
}

proc upf_answer_slot {iq} {
    upf_answer $iq result {
        j slot -ns urn:xmpp:http:upload:0 {
            j put -url $::UPF_PUT
            j get -url $::UPF_GET
        }
    }
}

test file-upload-retry-ignores-the-cancelled-upload-s-slot-answer \
    {after a cancel and a Retry under the same id, the slot answer of the cancelled upload is dropped and the Retry PUTs its own staged ciphertext} \
    {*}$upf_env -body {
        set path [upf_file pic.png 2048]
        upf_upload $path -encrypt 1
        upf_serve_disco
        set first [lindex [upf_slot_requests] 0]
        $::_client file cancel -id 7700
        upf_upload $path -encrypt 1
        set second [lindex [upf_slot_requests] end]
        upf_answer_slot $first
        set afterStale [list [llength [upf_events <Transfer>]] [upf_last]]
        upf_answer_slot $second
        set t [lindex [upf_events <Transfer>] 0]
        set staged [file exists [dict get $t -path]]
        tacky file transfer_done -id [dict get $t -id] -status 201 -error ""
        list [expr {$first ne $second}] $afterStale [llength [upf_events <Transfer>]] $staged [upf_last]
    } -result {1 {0 {active {}}} 1 1 {done {}}}

test file-upload-a-lost-staged-copy-is-staged-again \
    {a staged ciphertext gone before the slot answer (the cache cleared) is made again from the file, and the url's key opens what was PUT} \
    {*}$upf_env -body {
        set path [upf_file pic.png 2048]
        upf_upload $path -encrypt 1
        upf_serve_disco
        foreach f [glob -nocomplain -directory [file join [$::_client cget -cache-dir] attachments upload] *.enc] {
            file delete -- $f
        }
        upf_serve_slot
        set t [lindex [upf_events <Transfer>] 0]
        set fh [open [dict get $t -path] rb]; set ct [read $fh]; close $fh
        tacky file transfer_done -id [dict get $t -id] -status 201 -error ""
        lassign [aesgcm_parse $::upf_res] http iv key
        set fh [open $path rb]; set plain [read $fh]; close $fh
        list [upf_last] [expr {[::tacky::omemo::media_decrypt $key $iv $ct] eq $plain}]
    } -result {{done {}} 1}

test file-upload-a-file-gone-before-its-put-fails-plainly \
    {a plain upload whose file is gone by the slot answer fails "file not readable", names the file on its update, and PUTs nothing} \
    {*}$upf_env -body {
        set path [upf_file pic.png 2048]
        upf_upload $path
        upf_serve_disco
        file delete -- $path
        upf_serve_slot
        set u [lindex [upf_events <Update>] end]
        list [upf_last] [expr {[dict get $u -localpath] eq $path}] [llength [upf_events <Transfer>]]
    } -result {{failed {file not readable}} 1 0}

test file-upload-of-a-missing-file-names-it \
    {an upload whose file is not there fails at once, its <Update> naming the path, which a host marks gone by} \
    {*}$upf_env -body {
        set path [file join $::upf_dir never.png]
        upf_upload $path
        set u [lindex [upf_events <Update>] end]
        list [upf_last] [expr {[dict get $u -localpath] eq $path}]
    } -result {{failed {file not readable}} 1}

test file-upload-waits-out-an-interruption-before-its-slot \
    {the stall watch of an upload still asking for its slot stops while the stream is interrupted and starts again when it is back} \
    {*}$upf_env -body {
        $::_client iq live 1
        upf_short_watch {
            upf_upload [upf_file pic.png 2048]
            $::_client iq live 0
            $::_client bus publish <Interrupted>
            upf_wait 200
            set during [upf_last]
            $::_client iq live 1
            $::_client file OnStreamBack
            upf_wait 200
            list $during [upf_last]
        }
    } -result {{active {}} {failed timeout}}

test file-upload-started-with-no-stream-is-not-timed-until-it-is-back \
    {an upload started while the stream is down is not failed by the stall watch before there is a stream to ask on} \
    {*}$upf_env -body {
        $::_client iq live 0
        upf_short_watch {
            upf_upload [upf_file pic.png 2048]
            upf_wait 200
            set during [upf_last]
            $::_client iq live 1
            $::_client file OnStreamBack
            upf_serve_disco
            upf_serve_slot
            set t [lindex [upf_events <Transfer>] 0]
            tacky file transfer_done -id [dict get $t -id] -status 201 -error ""
            list $during [upf_last]
        }
    } -result {{active {}} {done {}}}

test file-upload-unanswered-discovery-is-not-kept \
    {a disco#items that gets an error (the IQ's own timeout) and a domain without uploads fail the upload saying so, and the next upload asks again} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 64]
        upf_answer [upf_request http://jabber.org/protocol/disco#items] error {
            j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        # The domain itself is still asked (RV26 L11), and has none.
        upf_answer [upf_request http://jabber.org/protocol/disco#info] result {
            j query -ns http://jabber.org/protocol/disco#info {}
        }
        set first [upf_last]
        $::_client conn clear
        upf_upload [upf_file b.png 64]
        upf_serve_disco
        upf_serve_slot
        list $first [llength [upf_events <Transfer>]]
    } -result {{failed {upload service discovery failed: remote-server-timeout}} 1}

# -- a gateway's own upload service (since 1.2.11) ---------------------------------
#
# A file for a user or room behind a gateway the account is registered
# with (its domain a roster item subscribed to) goes to the gateway's own
# XEP-0363 service when the peer's bare JID lists it in its disco#info (the
# gateway advertises uploads on its users' and rooms' JIDs, never on its
# domain), in the clear: the gateway is the recipient's side.

set UPF_GW tg.example.org
set UPF_GWUSER 12345@tg.example.org
set UPF_GWPUT https://up.test.example.com/tg/u/tok/pic.png
set UPF_GWGET https://up.test.example.com/tg/u/tok/pic.png

proc upf_gw_roster {{sub both}} {
    $::_client roster StoreItem [j item -jid $::UPF_GW -subscription $sub]
}

# The disco#info of the peer $who (by default the gateway's user) behind
# the gateway: the upload feature when $upload, and $max as its
# max-file-size.
#
# The gateway's domain is asked first whether it is one (an identity of
# category gateway): answered here as a gateway answers, the identity and
# no upload feature, when that question is the last one out.
proc upf_gw_info {{upload 1} {max 0} {who ""}} {
    if {$who eq ""} { set who $::UPF_GWUSER }
    upf_gw_domain
    set iq [upf_request http://jabber.org/protocol/disco#info]
    if {[xsearch $iq -get @to] ne $who} { error "disco#info went to [xsearch $iq -get @to]" }
    upf_answer $iq result [format {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category %1$s -type registered
            if {%2$d} { j feature -var urn:xmpp:http:upload:0 }
            if {%3$d > 0} {
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:http:upload:0 }
                    j field -var max-file-size { j value -body %3$d }
                }
            }
        }
    } account $upload $max]
}

# The gateway domain's disco#info, when it is the last one asked: an
# identity of category $category.
proc upf_gw_domain {{category gateway}} {
    set iq [upf_request http://jabber.org/protocol/disco#info]
    if {[xsearch $iq -get @to] ne $::UPF_GW} return
    upf_answer $iq result [format {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category %s -type sms
        }
    } $category]
}

proc upf_gw_slot {} {
    upf_answer [upf_request urn:xmpp:http:upload:0] result {
        j slot -ns urn:xmpp:http:upload:0 {
            j put -url $::UPF_GWPUT
            j get -url $::UPF_GWGET
        }
    }
}

test file-upload-to-a-gateway-user-uses-the-gateways-service-in-the-clear \
    {a file for a registered gateway's user asks the user's JID at the gateway for the slot, of the file's own size, and PUTs the file itself even with -encrypt 1} \
    {*}$upf_env -body {
        upf_gw_roster
        set path [upf_file pic.png 2048]
        upf_upload $path -encrypt 1 -peer $UPF_GWUSER
        upf_gw_info
        set req [upf_request urn:xmpp:http:upload:0]
        upf_gw_slot
        set t [lindex [upf_events <Transfer>] 0]
        tacky file transfer_done -id [dict get $t -id] -status 201 -error ""
        list [xsearch $req -get @to] [xsearch $req request -get @size] \
            [expr {[dict get $t -path] eq $path}] [dict get $t -url] [upf_last] $::upf_res \
            [catch {upf_request http://jabber.org/protocol/disco#items}]
    } -result [list 12345@tg.example.org 2048 1 $UPF_GWPUT {done {}} $UPF_GWGET 1]

test file-upload-to-a-gateway-room-uses-the-gateways-service \
    {a room at the gateway's domain is asked by its JID, as a user is; an occupant's chat by the room's} \
    {*}$upf_env -body {
        upf_gw_roster to
        upf_upload [upf_file pic.png 64] -peer -1001234@tg.example.org/Ann
        upf_gw_info 1 0 -1001234@tg.example.org
        xsearch [upf_request urn:xmpp:http:upload:0] -get @to
    } -result -1001234@tg.example.org

test file-upload-over-the-gateways-limit-fails \
    {a file larger than the gateway's max-file-size fails before any slot is asked} \
    {*}$upf_env -body {
        upf_gw_roster
        upf_upload [upf_file big.png 4096] -peer $UPF_GWUSER
        upf_gw_info 1 100
        list [upf_last] [catch {upf_request urn:xmpp:http:upload:0}]
    } -result {{failed {file exceeds gateway limit (4096 > 100)}} 1}

test file-upload-gateway-without-uploads-uses-our-service-encrypted \
    {a peer whose JID lists no uploads leaves the file to the account's own service, encrypted as -encrypt says} \
    {*}$upf_env -body {
        upf_gw_roster
        upf_upload [upf_file pic.png 2048] -encrypt 1 -peer $UPF_GWUSER
        upf_gw_info 0
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        list [xsearch $req -get @to] [xsearch $req request -get @size]
    } -result {upload.test.example.com 2064}

test file-upload-the-gateway-domain-itself-is-never-asked \
    {the gateway's domain is asked only whether it is one, never for a slot; the peer's JID is asked for uploads, and an error answer from it leaves the file to the account's own service} \
    {*}$upf_env -body {
        upf_gw_roster
        upf_upload [upf_file pic.png 2048] -peer $UPF_GWUSER
        set first [upf_request http://jabber.org/protocol/disco#info]
        upf_gw_domain
        set iq [upf_request http://jabber.org/protocol/disco#info]
        upf_answer $iq error {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        upf_serve_disco
        set toDomain 0
        foreach w [$::_client conn get_written] {
            if {[xsearch $w -get @to] eq $UPF_GW} { incr toDomain }
        }
        list [xsearch $first -get @to] [xsearch $iq -get @to] $toDomain \
            [xsearch [upf_request urn:xmpp:http:upload:0] -get @to]
    } -result {tg.example.org 12345@tg.example.org 1 upload.test.example.com}

# R1-24 of the gateway review: a subscribed bare domain that does
# not say it is a gateway is no gateway, whatever its users' JIDs list.
foreach {upf_how upf_what} {component {names no identity of category gateway} error {answers an error}} {
    test file-upload-a-domain-without-the-gateway-identity-is-no-gateway-$upf_how \
        "a registered domain whose disco#info $upf_what leaves the file to the account's own service, encrypted, its users never asked" \
        {*}$upf_env -body {
            upf_gw_roster
            upf_upload [upf_file pic.png 2048] -encrypt 1 -peer $UPF_GWUSER
            set iq [upf_request http://jabber.org/protocol/disco#info]
            if {$upf_how eq "error"} {
                upf_answer $iq error {
                    j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }
            } else {
                upf_gw_domain $upf_how
            }
            upf_serve_disco
            set toUser 0
            foreach w [$::_client conn get_written] {
                if {[xsearch $w -get @to] eq $UPF_GWUSER} { incr toUser }
            }
            set req [upf_request urn:xmpp:http:upload:0]
            list [xsearch $iq -get @to] $toUser [xsearch $req -get @to] \
                [xsearch $req request -get @size]
        } -result {tg.example.org 0 upload.test.example.com 2064}
}

test file-upload-gateway-refusing-the-slot-falls-back-to-our-service \
    {a gateway that refuses the slot leaves the file to the account's own service} \
    {*}$upf_env -body {
        upf_gw_roster
        upf_upload [upf_file pic.png 2048] -encrypt 1 -peer $UPF_GWUSER
        upf_gw_info
        upf_answer [upf_request urn:xmpp:http:upload:0] error {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        upf_serve_slot
        set t [lindex [upf_events <Transfer>] 0]
        tacky file transfer_done -id [dict get $t -id] -status 201 -error ""
        list [xsearch $req -get @to] [xsearch $req request -get @size] \
            [string match aesgcm://* $::upf_res] [upf_last]
    } -result {upload.test.example.com 2064 1 {done {}}}

# R1-24 of the gateway review: the gateway's own <file-too-large/>
# ends the upload, with or without the limit it names; the account's own
# service is never asked (the file would bounce at the gateway).
foreach {upf_max upf_words} {100 {file exceeds gateway limit (2048 > 100)} "" {file exceeds gateway limit}} {
    test file-upload-gateway-file-too-large-is-terminal-[expr {$upf_max eq "" ? "nolimit" : "limit"}] \
        "a gateway refusing the slot as file-too-large fails the upload \"$upf_words\", the own service never asked" \
        {*}$upf_env -body {
            upf_gw_roster
            upf_upload [upf_file pic.png 2048] -encrypt 1 -peer $UPF_GWUSER
            upf_gw_info
            upf_answer [upf_request urn:xmpp:http:upload:0] error [format {
                j error -type modify {
                    j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    j file-too-large -ns urn:xmpp:http:upload:0 {
                        if {"%s" ne ""} { j max-file-size -body %s }
                    }
                }
            } $upf_max $upf_max]
            list [upf_last] [catch {upf_request http://jabber.org/protocol/disco#items}]
        } -result [list [list failed $upf_words] 1]
}

# M18 of the gateway review: a PUT to the gateway's slot that fails
# (a front refusing the body, 413) is tried once more through the
# account's own service, encrypted as -encrypt says; a second failure there
# is the end.
test file-upload-gateway-put-failure-falls-back-once-encrypted \
    {a failed PUT to the gateway's slot uploads the file again through the account's own service, encrypted under -encrypt 1, once} \
    {*}$upf_env -body {
        upf_gw_roster
        upf_upload [upf_file pic.png 2048] -encrypt 1 -peer $UPF_GWUSER
        upf_gw_info
        upf_gw_slot
        set t1 [lindex [upf_events <Transfer>] 0]
        tacky file transfer_done -id [dict get $t1 -id] -status 413 -error ""
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        upf_serve_slot
        set ts [upf_events <Transfer>]
        set t2 [lindex $ts end]
        tacky file transfer_done -id [dict get $t2 -id] -status 201 -error ""
        list [dict get $t1 -url] [xsearch $req -get @to] [xsearch $req request -get @size] \
            [llength $ts] [dict get $t2 -url] [string match aesgcm://* $::upf_res] [upf_last]
    } -result [list $UPF_GWPUT upload.test.example.com 2064 2 $UPF_PUT 1 {done {}}]

test file-upload-gateway-put-failure-then-own-failure-fails \
    {a PUT failing at the gateway and again at the account's own service fails the upload with the second's words, plain when -encrypt 0} \
    {*}$upf_env -body {
        upf_gw_roster
        upf_upload [upf_file pic.png 2048] -peer $UPF_GWUSER
        upf_gw_info
        upf_gw_slot
        tacky file transfer_done -id [dict get [lindex [upf_events <Transfer>] 0] -id] -status 502 -error ""
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        upf_serve_slot
        tacky file transfer_done -id [dict get [lindex [upf_events <Transfer>] end] -id] -status 500 -error ""
        list [xsearch $req request -get @size] [llength [upf_events <Transfer>]] [upf_last] $::upf_res
    } -result {2048 2 {failed {PUT status=ok code=500}} {}}

test file-upload-a-backend-that-throws-at-the-put \
    {a transfer backend that raises at the PUT fails the upload with its words, its timer gone; at a gateway's slot the file goes to the account's own service first} \
    {*}$upf_env -body {
        set out {}
        mock_rename ::tacky_file_transfers Transfer Transfer.real
        mock_proc ::tacky_file_transfers Transfer {args} {
            if {[lindex $args 0] ne "request"} return
            lappend ::upf_puts [dict get [lrange $args 1 end] -url]
            error "no such backend"
        }
        try {
            set ::upf_puts {}
            upf_gw_roster
            upf_upload [upf_file pic.png 2048] -peer $UPF_GWUSER
            upf_gw_info
            upf_gw_slot
            lappend out $::upf_puts [lindex [upf_last] 0]
            upf_serve_disco
            upf_serve_slot
            lappend out [lindex $::upf_puts end] [upf_last] $::upf_res [$::_client file live_count]
        } finally {
            mock_rename ::tacky_file_transfers Transfer {}
            mock_rename ::tacky_file_transfers Transfer.real Transfer
        }
        set out
    } -result [list [list $UPF_GWPUT] active $UPF_PUT {failed {PUT: no such backend}} {} 0]

# A1-L17 of the tackygram 0.5 audit: a gateway's slot on a host of neither
# the gateway (its domain, the one above it) nor the server: the PUT is
# held to the public internet, which only the builtin backend keeps; with
# the host's backend the file goes to the account's own service instead.
test file-upload-gateway-slot-host-rule \
    {the gateway's domain, the one above it and the server's are its hosts; a LAN name, an address, a lookalike and a TLD's are not} \
    {*}$upf_env -body {
        lmap u {https://tg.example.org/x https://media.tg.example.org/x https://example.org:5444/tg/u/x
                https://up.test.example.com/x https://intranet.corp/x https://10.0.0.5/x
                https://tg.example.org.evil.net/x https://notexample.org/x} {
            $::_client file GatewayPutHostOk 12345@tg.example.org $u
        }
    } -result {1 1 1 1 0 0 0 0}

# The TG5B review of 1.2.14, L2: the domain above the gateway's is its
# registrable one, so a gateway under a common second-level suffix gets no
# other registrant's hosts, and an IP literal is no one's domain.
test file-upload-gateway-slot-host-rule-suffixes-and-addresses \
    {a gateway under co.uk or com.au has its own name, not the suffix's; an address literal is never the gateway's} \
    {*}$upf_env -body {
        lmap {gw u} {
            1@tg.co.uk https://media.tg.co.uk/x   1@tg.co.uk https://other.co.uk/x
            1@tg.shop.com.au https://shop.com.au/x   1@tg.shop.com.au https://evil.com.au/x
            1@a.0.0.5 https://10.0.0.5/x   1@10.0.0.5 https://10.0.0.5/x
            1@tg.example.org {https://[::1]/x}   1@tg.example.org https://127.0.0.1/x
            1@tg.a.example.org https://up.example.org/x   1@tg.example https://other.example/x
        } {
            $::_client file GatewayPutHostOk $gw $u
        }
    } -result {1 0 1 0 0 0 0 0 1 0}

test file-upload-gateway-slot-on-a-foreign-host-goes-to-our-service \
    {with the host's transfer backend a gateway's slot on a host of neither is not PUT to: the file goes to the account's own service, encrypted under -encrypt} \
    {*}$upf_env -body {
        upf_gw_roster
        upf_upload [upf_file pic.png 2048] -encrypt 1 -peer $UPF_GWUSER
        upf_gw_info
        upf_answer [upf_request urn:xmpp:http:upload:0] result {
            j slot -ns urn:xmpp:http:upload:0 {
                j put -url https://intranet.corp/upload/pic.png { j header -name Authorization -body "Basic x" }
                j get -url https://intranet.corp/pic.png
            }
        }
        set before [llength [upf_events <Transfer>]]
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        upf_serve_slot
        set t [lindex [upf_events <Transfer>] end]
        list $before [xsearch $req -get @to] [xsearch $req request -get @size] [dict get $t -url]
    } -result [list 0 upload.test.example.com 2064 $UPF_PUT]

# The builtin backend, as the file module sees it: its requests recorded,
# anything else the real owner's.
proc upf_builtin_owner {args} {
    if {[lrange $args 0 2] eq {transfer cget -backend}} { return builtin }
    if {[lrange $args 0 1] eq {transfer request}} {
        lappend ::upf_reqs [lrange $args 2 end]
        return tok-[llength $::upf_reqs]
    }
    uplevel #0 [list $::upf_owner {*}$args]
}

# The TG5B review of 1.2.14, M1: a name of the gateway's is no trust (its
# DNS can lead it to this machine or the LAN), so the builtin backend PUTs
# every gateway slot public-only but one on the account's own server.
test file-upload-gateway-slot-on-a-foreign-host-is-public-only-on-the-builtin-backend \
    {with the builtin backend the PUT to a gateway's slot is -public 1 on any host but the server's, the gateway's own and the one above it too} \
    {*}$upf_env -body {
        upf_gw_roster
        set ::upf_owner [$::_client cget -owner]
        set ::upf_reqs {}
        $::_client configure -owner upf_builtin_owner
        try {
            foreach put {https://files.cdn.example.net/up/pic.png https://example.org:5444/tg/u/pic.png
                         https://tg.example.org/u/pic.png https://up.test.example.com/tg/pic.png} {
                $::_client conn clear
                upf_upload [upf_file pic.png 2048] -peer $UPF_GWUSER
                # the gateway's disco answers are the session's: asked once
                if {![llength $::upf_reqs]} { upf_gw_info }
                upf_answer [upf_request urn:xmpp:http:upload:0] result [format {
                    j slot -ns urn:xmpp:http:upload:0 {
                        j put -url %s
                        j get -url https://dl.example.org/pic.png
                    }
                } $put]
                $::_client file cancel -id 7700
            }
        } finally {
            $::_client configure -owner $::upf_owner
        }
        lmap r $::upf_reqs { list [dict get $r -url] [dict get $r -public] }
    } -result {{https://files.cdn.example.net/up/pic.png 1} {https://example.org:5444/tg/u/pic.png 1} {https://tg.example.org/u/pic.png 1} {https://up.test.example.com/tg/pic.png 0}}

# H-3 of the tackygram 0.5 audit: the way from a gateway to the account's
# own service checks that service's limit, with the 16 bytes of AES-GCM's
# tag, before the file is encrypted; message's pre-check is skipped for a
# gateway's chat, so a file of gigabytes was encrypted to a temp copy only
# for the limit to refuse it. upf_count_encrypts counts the encryptions
# while its body runs.
proc upf_count_encrypts {body} {
    set ::upf_encrypts 0
    # renamed within its namespace, where its body resolves its own calls
    rename ::tacky::omemo::media_encrypt_file ::tacky::omemo::upf_media_encrypt_file
    proc ::tacky::omemo::media_encrypt_file {args} {
        incr ::upf_encrypts
        upf_media_encrypt_file {*}$args
    }
    try {
        uplevel 1 $body
    } finally {
        rename ::tacky::omemo::media_encrypt_file ""
        rename ::tacky::omemo::upf_media_encrypt_file ::tacky::omemo::media_encrypt_file
    }
    return $::upf_encrypts
}

test file-upload-gateway-without-uploads-over-our-limit-fails-before-encrypting \
    {a gateway's chat whose JID lists no uploads, sent to the account's own service, fails on that service's limit with the tag counted, nothing encrypted} \
    {*}$upf_env -body {
        upf_gw_roster
        set n [upf_count_encrypts {
            upf_upload [upf_file pic.png 2048] -encrypt 1 -peer $UPF_GWUSER
            upf_gw_info 0
            upf_serve_disco 2050
        }]
        list $n [upf_last] [catch {upf_request urn:xmpp:http:upload:0}]
    } -result {0 {failed {file exceeds server limit (2064 > 2050)}} 1}

test file-upload-gateway-put-failure-over-our-limit-fails-before-encrypting \
    {a failed PUT to the gateway's slot whose file the account's own service would not take fails on that limit, nothing encrypted} \
    {*}$upf_env -body {
        upf_gw_roster
        set n [upf_count_encrypts {
            upf_upload [upf_file pic.png 2048] -encrypt 1 -peer $UPF_GWUSER
            upf_gw_info
            upf_gw_slot
            tacky file transfer_done -id [dict get [lindex [upf_events <Transfer>] 0] -id] -status 413 -error ""
            upf_serve_disco 1000
        }]
        list $n [upf_last] [llength [upf_events <Transfer>]]
    } -result {0 {failed {file exceeds server limit (2064 > 1000)}} 1}

test file-upload-gateway-fallback-within-our-limit-encrypts-once \
    {the same way within the limit encrypts the file once, after the limit was read, and asks the slot for the encrypted size} \
    {*}$upf_env -body {
        upf_gw_roster
        set n [upf_count_encrypts {
            upf_upload [upf_file pic.png 2048] -encrypt 1 -peer $UPF_GWUSER
            upf_gw_info 0
            set before $::upf_encrypts
            upf_serve_disco 2064
        }]
        list $before $n [xsearch [upf_request urn:xmpp:http:upload:0] request -get @size]
    } -result {0 1 2064}

# The TG5B review of 1.2.14, L1: the file is encrypted after discovery,
# under the watch armed before it; an encryption that took longer than the
# watch's time left it due the moment the slot was asked for, and the
# upload failed "timeout" with the slot's answer on its way.
test file-upload-a-long-encryption-is-not-the-watch-s-timeout \
    {an encryption longer than the watch's time re-arms it: the upload is live after it and its slot answer is taken} \
    {*}$upf_env -body {
        set keep $::tacky_file::TIMEOUT_MS
        set ::tacky_file::TIMEOUT_MS 150
        # a stream up: the watch runs while the slot IQ waits
        $::_client iq live 1
        rename ::tacky::omemo::media_encrypt_file ::tacky::omemo::upf_media_encrypt_file
        proc ::tacky::omemo::media_encrypt_file {args} {
            after 300
            upf_media_encrypt_file {*}$args
        }
        try {
            upf_upload [upf_file pic.png 2048] -encrypt 1
            upf_serve_disco
            set req [upf_request urn:xmpp:http:upload:0]
            after 50 {set ::upf_tick 1}
            vwait ::upf_tick
            set mid [upf_last]
            upf_serve_slot
            list $mid [xsearch $req request -get @size] [llength [upf_events <Transfer>]]
        } finally {
            rename ::tacky::omemo::media_encrypt_file ""
            rename ::tacky::omemo::upf_media_encrypt_file ::tacky::omemo::media_encrypt_file
            set ::tacky_file::TIMEOUT_MS $keep
            catch {$::_client file cancel -id 7700}
            $::_client iq live 0
        }
    } -result {{active {}} 2064 1}

# M-2 of the tackygram 0.5 audit: a cancel during the PUT to the gateway's
# slot cancels the upload, and nothing goes to the account's own service
# (it ran inside the cancel and was killed by it, after encrypting the
# file); a PUT that stalls is a failed PUT, and falls back as one.
test file-upload-gateway-put-cancelled-does-not-fall-back \
    {a cancel while the file goes to the gateway's slot ends the upload cancelled: no discovery of our service, nothing encrypted} \
    {*}$upf_env -body {
        upf_gw_roster
        set n [upf_count_encrypts {
            upf_upload [upf_file pic.png 2048] -encrypt 1 -peer $UPF_GWUSER
            upf_gw_info
            upf_gw_slot
            $::_client conn clear
            $::_client file cancel -id 7700
        }]
        list $n [upf_last] [catch {upf_request http://jabber.org/protocol/disco#items}] \
            [llength [upf_events <TransferCancel>]] $::upf_res
    } -result {0 {idle {}} 1 1 {}}

test file-upload-gateway-put-stalled-falls-back-to-our-service \
    {a PUT to the gateway's slot with no progress for the watch's time is dropped and the file goes once to the account's own service, encrypted, the upload still live} \
    {*}$upf_env -body {
        upf_gw_roster
        upf_upload [upf_file pic.png 2048] -encrypt 1 -peer $UPF_GWUSER
        upf_gw_info
        upf_gw_slot
        set t1 [lindex [upf_events <Transfer>] 0]
        $::_client file Abort 7700 failed timeout
        set states [lmap u [upf_events <Update>] { dict get $u -state }]
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        upf_serve_slot
        set t2 [lindex [upf_events <Transfer>] end]
        tacky file transfer_done -id [dict get $t2 -id] -status 201 -error ""
        list [expr {"failed" in $states}] [llength [upf_events <TransferCancel>]] \
            [xsearch $req -get @to] [xsearch $req request -get @size] \
            [expr {[dict get $t1 -id] ne [dict get $t2 -id]}] [string match aesgcm://* $::upf_res] [upf_last]
    } -result {0 1 upload.test.example.com 2064 1 1 {done {}}}

test file-upload-gateway-put-stalled-twice-fails \
    {a stall at the account's own service after the gateway's is the end: the upload fails timeout} \
    {*}$upf_env -body {
        upf_gw_roster
        upf_upload [upf_file pic.png 2048] -peer $UPF_GWUSER
        upf_gw_info
        upf_gw_slot
        $::_client file Abort 7700 failed timeout
        upf_serve_disco
        upf_serve_slot
        $::_client file Abort 7700 failed timeout
        list [llength [upf_events <Transfer>]] [upf_last]
    } -result {2 {failed timeout}}

test file-upload-gateway-not-registered-is-not-asked \
    {a gateway domain at subscription from or none, or not in the roster, is not asked: the account's own service at once} \
    {*}$upf_env -body {
        set out {}
        foreach sub {"" none from} {
            $::_client conn clear
            if {$sub ne ""} { upf_gw_roster $sub }
            upf_upload [upf_file pic$sub.png 64] -peer $UPF_GWUSER
            if {$sub eq ""} { upf_serve_disco }
            set toGw 0
            foreach w [$::_client conn get_written] {
                if {[string match *tg.example.org [xsearch $w -get @to]]} { incr toGw }
            }
            lappend out $toGw [xsearch [upf_request urn:xmpp:http:upload:0] -get @to]
            $::_client file cancel -id 7700
        }
        set out
    } -result [lrepeat 3 0 upload.test.example.com]

test file-upload-peer-of-our-own-domain-or-a-bare-domain-is-no-gateway \
    {a contact of the account's own domain, or a bare domain, never routes to a gateway} \
    {*}$upf_env -body {
        $::_client roster StoreItem [j item -jid test.example.com -subscription both]
        upf_gw_roster
        list [$::_client file AtGateway bob@test.example.com] \
            [$::_client file AtGateway $UPF_GW] [$::_client file AtGateway ""] \
            [$::_client file AtGateway $UPF_GWUSER] [$::_client file AtGateway $UPF_GWUSER/res]
    } -result {0 0 0 1 1}

# send_file end to end: a server known to take no upload does not stop a
# file for a gateway's user (the gateway may), and the message carries the
# gateway's https GET URL in the clear.
test file-upload-send-file-to-a-gateway-user-sends-the-gateways-url \
    {send_file to a gateway's user uploads to the gateway in the clear and sends its GET URL as body and OOB} \
    {*}$upf_env -body {
        upf_gw_roster
        $::_client omemo set_enabled -jid $UPF_GWUSER -value 0
        set ::tacky_message::UploadServicesForTest {upload "" upload_max 0 discovered 1}
        try {
            set ts [$::_client message send_file -chat $UPF_GWUSER -path [upf_file pic.png 2048]]
            upf_gw_info
            upf_gw_slot
            set t [lindex [upf_events <Transfer>] 0]
            tacky file transfer_done -id [dict get $t -id] -status 201 -error ""
        } finally {
            set ::tacky_message::UploadServicesForTest ""
        }
        set msg ""
        foreach w [$::_client conn get_written] {
            if {[dict get $w tag] eq "message" && [xsearch $w -get @to] eq $UPF_GWUSER} { set msg $w }
        }
        list [xsearch $msg body -get body] [xsearch $msg x -ns jabber:x:oob url -get body] \
            [expr {[dict get $t -path] ne "" && [file size [dict get $t -path]] == 2048}]
    } -result [list $UPF_GWGET $UPF_GWGET 1]

test file-upload-own-service-is-never-a-gateway \
    {a gateway among the server's items that serves uploads is passed over for the account's own service} \
    {*}$upf_env -body {
        upf_upload [upf_file pic.png 64]
        upf_answer [upf_request http://jabber.org/protocol/disco#items] result {
            j query -ns http://jabber.org/protocol/disco#items {
                j item -jid $::UPF_GW
                j item -jid $::UPF_SVC
            }
        }
        # The account's domain, probed first, serves no uploads itself.
        upf_answer [upf_request http://jabber.org/protocol/disco#info] result {
            j query -ns http://jabber.org/protocol/disco#info { j identity -category server -type im }
        }
        set first [upf_request http://jabber.org/protocol/disco#info]
        upf_answer $first result {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category gateway -type sms
                j feature -var urn:xmpp:http:upload:0
            }
        }
        upf_answer [upf_request http://jabber.org/protocol/disco#info] result {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category store -type file
                j feature -var urn:xmpp:http:upload:0
            }
        }
        list [xsearch $first -get @to] [xsearch [upf_request urn:xmpp:http:upload:0] -get @to] \
            [dict get [$::_client file services] upload]
    } -result {tg.example.org upload.test.example.com upload.test.example.com}

# -- a download answered 429 or 503 (M5 of the gateway review) ---------------
#
# Asked again after the answer's Retry-After (60 s at most), or a few
# seconds doubling when it names none, twice at most; the rest as before.

proc upf_wait {script {ms 5000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 $script]} {
        if {[clock milliseconds] > $end} { return 0 }
        after 10 {set ::upf_tick 1}
        vwait ::upf_tick
    }
    return 1
}

# The host's answer to the newest <Transfer>: $status, its body written
# first to the transfer's path for a 200, and $more (e.g. -retry_after N).
proc upf_get_done {status {more {}}} {
    set t [lindex [upf_events <Transfer>] end]
    if {$status == 200} {
        set f [open [dict get $t -path] wb]; puts -nonewline $f "picture"; close $f
    }
    tacky file transfer_done -id [dict get $t -id] -status $status -error "" {*}$more
}

test file-download-503-is-asked-again \
    {a download answered 503 with no Retry-After is asked again after the short wait, and its 200 lands the file} \
    {*}$upf_env -body {
        set saved $::tacky_file::RETRY_BASE_MS
        set ::tacky_file::RETRY_BASE_MS 20
        try {
            $::_client file download -url https://h.example/pic.png \
                -command [list apply {{p} {set ::upf_res $p}}]
            upf_get_done 503
            set mid [list [llength [upf_events <Transfer>]] [lindex [upf_last] 0]]
            set again [upf_wait { expr {[llength [upf_events <Transfer>]] == 2} }]
            upf_get_done 200
        } finally {
            set ::tacky_file::RETRY_BASE_MS $saved
        }
        list $mid $again [upf_last] [file isfile $::upf_res]
    } -result {{1 active} 1 {done {}} 1}

# L-20 of the tackygram 0.5 audit: a gateway's link is a token valid for a
# year; the retry's log line names its scheme and host alone.
test file-download-retry-logs-the-host-not-the-link \
    {a 503 asked again logs the download as scheme and host, the link's token nowhere} \
    {*}$upf_env -body {
        set saved $::tacky_file::RETRY_BASE_MS
        set savedProc [jlog cget -logproc]
        set savedLevel [jlog cget -defaultlevel]
        set ::tacky_file::RETRY_BASE_MS 60000
        set ::_logged {}
        jlog configure -logproc {apply {{opts} {lappend ::_logged [dict get $opts -text]}}} -defaultlevel info
        try {
            $::_client file download -url https://tg.example.org:5444/tg/m/SECRETTOKEN/pic.jpg
            upf_get_done 503
            set id [dict get [lindex [upf_events <Update>] end] -id]
            $::_client file cancel -id $id
        } finally {
            set ::tacky_file::RETRY_BASE_MS $saved
            jlog configure -logproc $savedProc -defaultlevel $savedLevel
        }
        list [lsearch -all -inline $::_logged *SECRETTOKEN*] \
            [llength [lsearch -all -inline $::_logged "download of https://tg.example.org:5444/…: HTTP 503*"]]
    } -result {{} 1}

test file-download-429-gives-up-after-two-retries \
    {a download answered 429 three times fails with the last answer's words; a 404 is never asked again} \
    {*}$upf_env -body {
        set saved $::tacky_file::RETRY_BASE_MS
        set ::tacky_file::RETRY_BASE_MS 10
        try {
            $::_client file download -url https://h.example/busy.png
            upf_get_done 429
            upf_wait { expr {[llength [upf_events <Transfer>]] == 2} }
            upf_get_done 429
            upf_wait { expr {[llength [upf_events <Transfer>]] == 3} }
            upf_get_done 429
            set three [list [llength [upf_events <Transfer>]] [upf_last]]
            $::_client file download -url https://h.example/gone.png
            upf_get_done 404
            after 100 {set ::upf_tick 1}; vwait ::upf_tick
        } finally {
            set ::tacky_file::RETRY_BASE_MS $saved
        }
        list $three [llength [upf_events <Transfer>]] [upf_last]
    } -result {{3 {failed {download: http status=ok code=429}}} 4 {failed {download: http status=ok code=404}}}

test file-download-honours-retry-after \
    {a 503's Retry-After (1 s) is the wait, not the default (a minute here); a cancel during the wait ends it with nothing asked again} \
    {*}$upf_env -body {
        set saved $::tacky_file::RETRY_BASE_MS
        set ::tacky_file::RETRY_BASE_MS 60000
        try {
            $::_client file download -url https://h.example/ra.png
            set t0 [clock milliseconds]
            upf_get_done 503 {-retry_after 1}
            set again [upf_wait { expr {[llength [upf_events <Transfer>]] == 2} } 4000]
            set waited [expr {[clock milliseconds] - $t0}]
            upf_get_done 503
            set id [dict get [lindex [upf_events <Update>] end] -id]
            $::_client file cancel -id $id
            set n [llength [upf_events <Transfer>]]
        } finally {
            set ::tacky_file::RETRY_BASE_MS $saved
        }
        list $again [expr {$waited >= 900 && $waited < 4000}] $n [lindex [upf_last] 0]
    } -result {1 1 2 idle}

# -- message upload_file (since 1.3.0-beta5) --------------------------------------
#
# A composer's file put up the moment it is picked: the upload send_file
# -path would make, under the host's id, answered with the url, the hash
# and whether it went up encrypted -- and no row, nothing sent.

proc upf_stage {path chat args} {
    set ::upf_staged NONE
    $::_client message upload_file -chat $chat -path $path -id -7701 \
        -command [list apply {{d} {set ::upf_staged $d}}] \
        -onerror [list apply {{w} {set ::upf_staged [list error $w]}}] {*}$args
}

# Nothing of a message: no <New>, no stanza with a body.
proc upf_no_message {} {
    set news 0
    foreach e $::_emitted {
        if {[lindex $e 0] eq "message" && [lindex $e 1] eq "<New>"} { incr news }
    }
    set bodies 0
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] eq "message"} { incr bodies }
    }
    list $news $bodies
}

test message-upload-file-plain-answers-url-and-hash-and-sends-nothing \
    {a plaintext chat's file goes up in the clear under the host's id, answered with the get url and the plaintext's hash, with no row written and no message sent} \
    {*}$upf_env -body {
        $::_client omemo set_enabled -jid bob@test.example.com -value 0
        tacky setting set -key file_never_plain -value 0
        try {
            set path [upf_file pic.png 2048]
            upf_stage $path bob@test.example.com
            upf_serve_disco
            set req [upf_request urn:xmpp:http:upload:0]
            upf_serve_slot
            set t [lindex [upf_events <Transfer>] 0]
            tacky file transfer_done -id [dict get $t -id] -status 201 -error ""
        } finally {
            tacky setting set -key file_never_plain -value ""
        }
        set u [lindex [upf_events <Update>] end]
        list [xsearch $req request -get @size] [dict get $u -id] [upf_last] \
            [dict get $::upf_staged url] \
            [expr {[dict get $::upf_staged hash] eq [sha256_file_b64 $path]}] \
            [dict get $::upf_staged encrypt] [upf_no_message]
    } -result [list 2048 -7701 {done {}} $UPF_GET 1 0 {0 0}]

test message-upload-file-never-plain-is-not-read \
    {with file_never_plain unset or 1 (no longer read since 1.4.0) a plaintext chat's file goes up in the clear: the https get url, not encrypt} \
    {*}$upf_env -body {
        $::_client omemo set_enabled -jid bob@test.example.com -value 0
        tacky setting set -key file_never_plain -value 1
        try {
            upf_stage [upf_file pic.png 2048] bob@test.example.com
            upf_serve_disco
            set req [upf_request urn:xmpp:http:upload:0]
            upf_serve_slot
            set t [lindex [upf_events <Transfer>] 0]
            tacky file transfer_done -id [dict get $t -id] -status 201 -error ""
        } finally {
            tacky setting set -key file_never_plain -value ""
        }
        list [xsearch $req request -get @size] [xsearch $req request -get @filename] \
            [dict get $::upf_staged url] [dict get $::upf_staged encrypt] \
            [$::_client message upload_encrypt -chat bob@test.example.com] [upf_no_message]
    } -result [list 2048 pic.png $UPF_GET 0 0 {0 0}]

test message-upload-file-cancel-is-the-error-cancelled \
    {file cancel -id stops a file upload_file put up, and its answer is the error cancelled} \
    {*}$upf_env -body {
        upf_stage [upf_file pic.png 2048] bob@test.example.com
        upf_serve_disco
        upf_serve_slot
        set tok [dict get [lindex [upf_events <Transfer>] 0] -id]
        $::_client file cancel -id -7701
        tacky file transfer_done -id $tok -status 0 -error cancelled
        list $::upf_staged [upf_last] [upf_no_message]
    } -result {{error cancelled} {idle {}} {0 0}}

test message-upload-file-failures-are-the-file-modules-words \
    {an unreadable or empty file and a refused PUT answer the error in the file module's words} \
    {*}$upf_env -body {
        set out {}
        upf_stage [file join $::upf_dir nosuch.png] bob@test.example.com
        lappend out $::upf_staged
        upf_stage [upf_file empty.png 0] bob@test.example.com
        lappend out $::upf_staged
        upf_stage [upf_file pic.png 2048] bob@test.example.com
        upf_serve_disco
        upf_serve_slot
        tacky file transfer_done -id [dict get [lindex [upf_events <Transfer>] 0] -id] -status 413 -error ""
        lappend out $::upf_staged
    } -result {{error {file not readable}} {error {file is empty}} {error {PUT status=ok code=413}}}

test message-upload-file-needs-an-id \
    {upload_file without a numeric -id is an error: the host could neither follow nor cancel it} \
    {*}$upf_env -body {
        set ::upf_staged NONE
        list [catch {$::_client message upload_file -chat bob@test.example.com -path [upf_file pic.png 8] \
            -command [list apply {{d} {set ::upf_staged $d}}] \
            -onerror [list apply {{w} {set ::upf_staged [list error $w]}}]} why] $why $::upf_staged
    } -result {1 {upload_file: -id is required, a number} NONE}

test message-upload-encrypt-follows-the-chats-rules \
    {upload_encrypt says 0 for a plaintext chat, file_never_plain 0 or unset (no longer read since 1.4.0)} \
    {*}$upf_env -body {
        $::_client omemo set_enabled -jid bob@test.example.com -value 0
        tacky setting set -key file_never_plain -value 0
        try {
            set off [$::_client message upload_encrypt -chat bob@test.example.com]
        } finally {
            tacky setting set -key file_never_plain -value ""
        }
        list $off [$::_client message upload_encrypt -chat bob@test.example.com]
    } -result {0 0}

test message-upload-encrypt-omemo \
    {upload_encrypt says 1 for an OMEMO chat whatever file_never_plain says} \
    -constraints omemoBuilt {*}$upf_env -body {
        $::_client omemo set_enabled -jid bob@test.example.com -value 1
        tacky setting set -key file_never_plain -value 0
        try {
            $::_client message upload_encrypt -chat bob@test.example.com
        } finally {
            tacky setting set -key file_never_plain -value ""
        }
    } -result 1

# -- upload_file -encrypt 1 (since 1.4.1, anotherim-js issue #259) ---------------
#
# The host requires encryption: a chat whose file would go up in the clear
# now gets nothing uploaded and the error {TACKY MESSAGE UPLOAD_CLEAR}.

# upload_file -encrypt 1 under upf_stage: answers {code errorcode words}.
proc upf_stage_sealed {path chat} {
    set code [catch {upf_stage $path $chat -encrypt 1} msg opts]
    list $code [expr {$code ? [dict get $opts -errorcode] : ""}] $msg
}

# Every iq the account wrote (disco, slot), and every PUT handed out.
proc upf_nothing_asked {} {
    list [llength [lmap w [$::_client conn get_written] {
        if {[dict get $w tag] ne "iq"} continue; set w }]] [llength [upf_events <Transfer>]]
}

test message-upload-file-encrypt-in-a-clear-chat-uploads-nothing \
    {upload_file -encrypt 1 for a chat whose file goes in the clear is refused at once with errorcode {TACKY MESSAGE UPLOAD_CLEAR}, words naming UPLOAD_CLEAR: no disco, no slot request, no PUT, no answer, nothing sent} \
    {*}$upf_env -body {
        $::_client omemo set_enabled -jid bob@test.example.com -value 0
        lassign [upf_stage_sealed [upf_file pic.png 2048] bob@test.example.com] code ec msg
        list $code $ec [string match *UPLOAD_CLEAR* $msg] [upf_nothing_asked] $::upf_staged [upf_no_message]
    } -result {1 {TACKY MESSAGE UPLOAD_CLEAR} 1 {0 0} NONE {0 0}}

test message-upload-file-encrypt-0-is-as-before \
    {upload_file -encrypt 0 for a chat in the clear uploads in the clear, as without it} \
    {*}$upf_env -body {
        $::_client omemo set_enabled -jid bob@test.example.com -value 0
        upf_stage [upf_file pic.png 2048] bob@test.example.com -encrypt 0
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        upf_serve_slot
        tacky file transfer_done -id [dict get [lindex [upf_events <Transfer>] 0] -id] -status 201 -error ""
        list [xsearch $req request -get @size] [dict get $::upf_staged url] [dict get $::upf_staged encrypt]
    } -result [list 2048 $UPF_GET 0]

test message-upload-file-encrypt-in-an-omemo-chat-uploads-encrypted \
    {upload_file -encrypt 1 for an OMEMO chat uploads encrypted, as without it: the slot of the ciphertext's size, an aesgcm:// url answered with encrypt 1} \
    -constraints omemoBuilt {*}$upf_env -body {
        $::_client omemo set_enabled -jid bob@test.example.com -value 1
        upf_stage [upf_file pic.png 2048] bob@test.example.com -encrypt 1
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        upf_serve_slot
        tacky file transfer_done -id [dict get [lindex [upf_events <Transfer>] 0] -id] -status 201 -error ""
        list [xsearch $req request -get @size] [string match aesgcm://* [dict get $::upf_staged url]] \
            [dict get $::upf_staged encrypt] [upf_no_message]
    } -result {2064 1 1 {0 0}}

test message-upload-file-encrypt-for-a-gateway-user-uploads-nothing \
    {a gateway user's file goes to the gateway's service in the clear by design; upload_file -encrypt 1 for that chat is refused UPLOAD_CLEAR and asks neither the gateway nor our service, while without it the gateway's user is asked for uploads} \
    {*}$upf_env -body {
        upf_gw_roster
        $::_client omemo set_enabled -jid $UPF_GWUSER -value 0
        set path [upf_file pic.png 2048]
        lassign [upf_stage_sealed $path $UPF_GWUSER] code ec
        set nothing [upf_nothing_asked]
        upf_stage $path $UPF_GWUSER
        upf_gw_info
        set req [upf_request urn:xmpp:http:upload:0]
        list $code $ec $nothing [xsearch $req -get @to]
    } -result [list 1 {TACKY MESSAGE UPLOAD_CLEAR} {0 0} $UPF_GWUSER]

# -- the host's bytes (-data, since 1.4.0) -------------------------------------

test file-upload-data-goes-up-encrypted-as-an-aesgcm-url \
    {upload -data (no path: the browser build's page holds the bytes) encrypts them as a file's, PUTs the ciphertext, answers the aesgcm:// url whose key opens them again, writes no message, and leaves no staged copy} \
    {*}$upf_env -body {
        set bytes [string repeat "\x00\x01saved gif " 100]
        $::_client file upload -id 7701 -data $bytes -name saved.gif -encrypt 1 \
            -command [list apply {{u} {set ::upf_res $u}}]
        set staged [glob -nocomplain [file join [$::_client file Root -cache-dir] attachments upload *.data]]
        upf_serve_disco
        set req [upf_request urn:xmpp:http:upload:0]
        upf_serve_slot
        set t [lindex [upf_events <Transfer>] 0]
        set fd [open [dict get $t -path] rb]; set ct [read $fd]; close $fd
        tacky file transfer_done -id [dict get $t -id] -status 201 -error ""
        lassign [aesgcm_parse $::upf_res] http iv key
        list [llength $staged] [xsearch $req request -get @size] [upf_last] $http \
            [expr {[::tacky::omemo::media_decrypt $key $iv $ct] eq $bytes}] \
            [llength [lmap w [$::_client conn get_written] { if {[dict get $w tag] ne "message"} continue; set w }]] \
            [llength [glob -nocomplain [file join [$::_client file Root -cache-dir] attachments upload *.data]]]
    } -result [list 1 1216 {done {}} $UPF_GET 1 0 0]

test file-upload-data-over-the-bound-fails-at-once \
    {upload -data of more bytes than UPLOAD_DATA_MAX fails at once, `data too large`, with nothing staged or asked} \
    {*}$upf_env -body {
        set ::tacky_file::UPLOAD_DATA_MAX 100
        try {
            $::_client file upload -id 7702 -data [string repeat x 101] -name big.bin -encrypt 1 \
                -command [list apply {{u} {set ::upf_res $u}}]
        } finally {
            set ::tacky_file::UPLOAD_DATA_MAX 67108864
        }
        list [upf_last] [expr {$::upf_res eq ""}] \
            [llength [lmap w [$::_client conn get_written] { if {[dict get $w tag] ne "iq"} continue; set w }]]
    } -result {{failed {data too large (101 > 100)}} 1 0}

test file-upload-data-that-cannot-be-staged-fails-and-leaves-nothing \
    {upload -data whose staging directory cannot be made fails at once (`data not staged`), heard by -onerror, with no transfer left running and nothing asked of the server (audit W-L4)} \
    {*}$upf_env -body {
        set dir [file join [$::_client cget -cache-dir] attachments]
        file mkdir $dir
        file delete -force [file join $dir upload]
        set fd [open [file join $dir upload] w]; close $fd
        try {
            $::_client file upload -id 7705 -data abc -name a.bin -encrypt 1 \
                -command [list apply {{u} {set ::upf_res [list ok $u]}}] \
                -onerror [list apply {{m} {set ::upf_res [list error $m]}}]
        } finally {
            file delete -force [file join $dir upload]
        }
        list [lindex [upf_last] 0] [lindex $::upf_res 0] [string match "data not staged:*" [lindex $::upf_res 1]] \
            [info exists ::tacky_file_transfers::Transfers(7705)] [llength [array names [$::_client.file.transfers info vars Transfers]]] \
            [llength [lmap w [$::_client conn get_written] { if {[dict get $w tag] ne "iq"} continue; set w }]]
    } -result {failed error 1 0 0 0}

test file-upload-stale-staged-data-is-swept-at-start \
    {a staged copy of a host's bytes older than STAGE_STALE_S, left by a process that died mid-upload, is deleted when the file module starts (SweepStaged); a fresh one and another kind of file stay (audit W-L4)} \
    {*}$upf_env -body {
        set dir [file join [$::_client cget -cache-dir] attachments upload]
        file mkdir $dir
        foreach {n age} {old.data 30000 fresh.data 60 old.txt 30000} {
            set f [file join $dir $n]
            set fd [open $f w]; puts -nonewline $fd x; close $fd
            file mtime $f [expr {[clock seconds] - $age}]
        }
        $::_client file SweepStaged
        set out [lsort [lmap f [glob -nocomplain -directory $dir *] { file tail $f }]]
        file delete -force $dir
        set out
    } -result {fresh.data old.txt}

test file-copies-of-matrix-forwards-are-swept-at-start \
    {the copies in the clear that versions up to 1.5-rc3 made of what was forwarded to an encrypted Matrix chat go when the file module starts, of any age} \
    {*}$upf_env -body {
        set root [file join [$::_client cget -cache-dir] attachments]
        set dir [file join $root matrix-out]
        foreach {ts age} {1700000000000001 30000 1700000000000002 0} {
            file mkdir [file join $dir $ts]
            set fd [open [file join $dir $ts deed.txt] w]; puts -nonewline $fd x; close $fd
            file mtime [file join $dir $ts deed.txt] [expr {[clock seconds] - $age}]
        }
        $::_client file SweepStaged
        list [file exists $dir] [file isdirectory $root]
    } -result {0 1}

package require tacky::core::wire
test file-upload-data-arrives-decoded-from-the-wire \
    {the wire decodes upload's data from base64 before the module sees it} \
    -body {
        dict get [::tacky::core::wire::jsonify decode_args file/upload [dict create data [binary encode base64 "a\x00b"]]] data
    } -result "a\x00b"
