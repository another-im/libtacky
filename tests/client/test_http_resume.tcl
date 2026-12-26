# Resumable downloads: `http download -keep_partial 1 -resume 1`
# (tacky/xmpp/client/http.tcl) and file.tcl's own .part kept and continued,
# over tacky/http's Range and If-Range (spec `offset`, `if_range`). Against
# an in-process HTTP server on 127.0.0.1 that answers ranges as a file
# server does (a 206 from the asked offset when If-Range still names the
# file, a 200 otherwise) and can be told, request by request, to stop
# short and hold the connection (a stall), ignore ranges, answer 416, a 206
# from elsewhere, or a 503.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

proc until {script {ms 5000}} {
    set deadline [expr {[clock milliseconds] + $ms}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $deadline} { return 0 }
        after 20 {set ::_tick 1}
        vwait ::_tick
    }
    return 1
}
proc pump {ms} { after $ms {set ::_pumped 1}; vwait ::_pumped }

proc the_backend {} { return [info object namespace ::tacky]::backend }
proc http {args} { [the_backend] http {*}$args }

proc call {verb args} {
    set ::_res NONE
    http $verb {*}$args -command {apply {{r} {set ::_res [list ok $r]}}} \
        -onerror {apply {{e} {set ::_res [list error $e]}}}
}
proc answer {{ms 10000}} {
    until {$::_res ne "NONE"} $ms
    return $::_res
}

proc progress_of {id} {
    set out {}
    foreach e $::_emitted {
        if {[lrange $e 0 1] eq {http <Progress>} && [dict get [lrange $e 2 end] -id] eq $id} {
            lappend out [list [dict get [lrange $e 2 end] -loaded] [dict get [lrange $e 2 end] -total]]
        }
    }
    return $out
}

proc slurp {path} {
    set ch [open $path rb]
    set b [read $ch]
    close $ch
    return $b
}

# --- the server ------------------------------------------------------------

# A file's bytes, deterministic and not periodic over a CHUNK.
proc bytes_of {n {seed 7}} {
    set out ""
    set x $seed
    for {set i 0} {$i < $n} {incr i} {
        set x [expr {($x * 1103515245 + 12345) & 0x7fffffff}]
        append out [binary format c [expr {($x >> 16) & 0xff}]]
    }
    return $out
}
set ::FILE [bytes_of 200000]
set ::CUT 70000

# Serve NAME: its body, its validators (etag "" for none, lm a date or ""),
# and the plan of its next requests, one word each ({cut N}, ignore, {416
# LENGTH}, badrange, 503, serve, noifrange: a 206 to any Range whatever
# If-Range names, {star N}: a 206 from the Range of N bytes, its
# Content-Range's length `*` and no Content-Length, closed; past the plan,
# serve).
proc rs_file {name body {etag {"v1"}} {lm ""} {plan {}}} {
    set ::R($name) [dict create body $body etag $etag lm $lm plan $plan n 0]
}

proc srv_start {} {
    set ::_seen {}
    set ::_conns {}
    set srv [socket -server srv_accept -myaddr 127.0.0.1 0]
    set ::_port [lindex [fconfigure $srv -sockname] 2]
    return $srv
}
proc srv_stop {srv} {
    foreach c $::_conns { catch {close $c} }
    catch {close $srv}
}
proc srv_accept {ch addr port} {
    lappend ::_conns $ch
    set ::_buf($ch) ""
    fconfigure $ch -translation binary -blocking 0
    fileevent $ch readable [list srv_read $ch]
}
proc url {name} { return http://127.0.0.1:$::_port/$name }

proc srv_read {ch} {
    append ::_buf($ch) [read $ch]
    if {[eof $ch]} { catch {close $ch}; return }
    set d $::_buf($ch)
    set i [string first "\r\n\r\n" $d]
    if {$i < 0} return
    fileevent $ch readable {}
    set head [string range $d 0 $i-1]
    regexp {^(\S+) /(\S+)} $head -> method name
    set range ""
    set ifr ""
    regexp -nocase {\r\nRange: bytes=(\d+)-\r?} $head -> range
    regexp -nocase {\r\nIf-Range: ([^\r]*)} $head -> ifr
    lappend ::_seen [list $name $range $ifr]
    if {![info exists ::R($name)]} {
        puts -nonewline $ch "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        catch {close $ch}
        return
    }
    dict incr ::R($name) n
    set f $::R($name)
    set step [lindex [dict get $f plan] [dict get $f n]-1]
    if {$step eq ""} { set step serve }
    set body [dict get $f body]
    set size [string length $body]
    set val [list]
    if {[dict get $f etag] ne ""} { lappend val ETag [dict get $f etag] }
    if {[dict get $f lm] ne ""} { lappend val Last-Modified [dict get $f lm] }
    set current [expr {[dict get $f etag] ne "" ? [dict get $f etag] : [dict get $f lm]}]
    set cut ""
    switch -- [lindex $step 0] {
        416 {
            srv_head $ch "416 Range Not Satisfiable" \
                [list Content-Range "bytes */[lindex $step 1]"] "no such range"
            catch {close $ch}
            return
        }
        503 {
            srv_head $ch "503 Service Unavailable" {Retry-After 1} "busy"
            catch {close $ch}
            return
        }
        badrange {
            set part [string range $body 5 end]
            srv_head $ch "206 Partial Content" [list {*}$val Content-Range \
                "bytes 5-[expr {$size - 1}]/$size"] $part
            catch {close $ch}
            return
        }
        star {
            set part [string range $body $range [expr {$range + [lindex $step 1] - 1}]]
            set head "HTTP/1.1 206 Partial Content\r\nConnection: close\r\n"
            foreach {k v} [concat $val [list Content-Range "bytes $range-[expr {$size - 1}]/*"]] {
                append head "$k: $v\r\n"
            }
            puts -nonewline $ch "$head\r\n$part"
            catch {close $ch}
            return
        }
        cut { set cut [lindex $step 1] }
    }
    if {$range ne "" && [lindex $step 0] ne "ignore"
            && ($ifr eq "" || $ifr eq $current || [lindex $step 0] eq "noifrange")
            && $range < $size} {
        set status "206 Partial Content"
        set extra [list Content-Range "bytes $range-[expr {$size - 1}]/$size"]
        set out [string range $body $range end]
    } else {
        set status "200 OK"
        set extra {}
        set out $body
    }
    if {$cut ne ""} {
        # Stop short and hold the connection: a stall.
        set head "HTTP/1.1 $status\r\nContent-Length: [string length $out]\r\nConnection: close\r\n"
        foreach {k v} [concat $val $extra] { append head "$k: $v\r\n" }
        puts -nonewline $ch "$head\r\n[string range $out 0 $cut-1]"
        flush $ch
        return
    }
    srv_head $ch $status [concat $val $extra] $out
    catch {close $ch}
}
proc srv_head {ch status headers body} {
    set head "HTTP/1.1 $status\r\nContent-Length: [string length $body]\r\nConnection: close\r\n"
    foreach {k v} $headers { append head "$k: $v\r\n" }
    puts -nonewline $ch "$head\r\n$body"
    flush $ch
}

set plainEnv [tacky_env -capture-emit 1]

# A download of NAME to OUT that stops at the cut, kept: cancelled once the
# cut's bytes are in (or stalled, with STALL), -> its error.
proc stop_short {id name out {how cancel}} {
    if {$how eq "stall"} {
        set keep $::tacky_http::STALL_MS
        set ::tacky_http::STALL_MS 300
        try {
            call download -id $id -url [url $name] -path $out -keep_partial 1
            return [answer]
        } finally {
            set ::tacky_http::STALL_MS $keep
        }
    }
    call download -id $id -url [url $name] -path $out -keep_partial 1
    until {[llength [progress_of $id]] > 0}
    pump 300
    http cancel -id $id
    return [answer]
}

# --- http download ---------------------------------------------------------

test http-resume-206-appends-from-the-kept-bytes \
    {a download cancelled with -keep_partial leaves its bytes; -resume asks Range from there with If-Range, appends the 206 and answers status 206, resumed N and the whole size, progress counting from N with the whole length} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file a $::FILE {"v1"} "" [list [list cut $::CUT]]
        set out [file join [temporaryDirectory] rs-a.bin]
        set first [stop_short a1 a $out]
        set kept [file size $out]
        call download -id a2 -url [url a] -path $out -resume 1 -keep_partial 1
        set r [answer]
        srv_stop $srv
        set got [slurp $out]
        file delete $out
        set p [progress_of a2]
        list $first $kept [lindex $::_seen end] [lindex $r 0] [dict get [lindex $r 1] status] \
            [dict get [lindex $r 1] resumed] [dict get [lindex $r 1] size] [expr {$got eq $::FILE}] \
            [expr {[lindex $p 0 0] >= $::CUT}] [lindex $p 0 1] [lindex $p end]
    } -result [list {error cancelled} 70000 {a 70000 {"v1"}} ok 206 70000 200000 1 1 200000 {200000 200000}]

test http-resume-after-a-stall {a stalled download with -keep_partial keeps what came, and the resume completes it} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file b $::FILE {"v1"} "" [list [list cut $::CUT]]
        set out [file join [temporaryDirectory] rs-b.bin]
        set first [stop_short b1 b $out stall]
        set kept [file size $out]
        call download -id b2 -url [url b] -path $out -resume 1
        set r [answer]
        srv_stop $srv
        set got [slurp $out]
        file delete $out
        list $first $kept [lindex $::_seen end 1] [dict get [lindex $r 1] status] [expr {$got eq $::FILE}]
    } -result {{error stalled} 70000 70000 206 1}

test http-resume-a-server-ignoring-range-starts-again {a server that answers the Range with a 200 gives the whole file, written from the start: status 200, resumed 0, progress from 0} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file c $::FILE {"v1"} "" [list [list cut $::CUT] ignore]
        set out [file join [temporaryDirectory] rs-c.bin]
        stop_short c1 c $out
        call download -id c2 -url [url c] -path $out -resume 1
        set r [answer]
        srv_stop $srv
        set got [slurp $out]
        file delete $out
        list [lindex $::_seen end 1] [dict get [lindex $r 1] status] [dict get [lindex $r 1] resumed] \
            [dict get [lindex $r 1] size] [expr {$got eq $::FILE}] [expr {[lindex [progress_of c2] 0 0] < $::CUT}]
    } -result {70000 200 0 200000 1 1}

test http-resume-a-changed-file-starts-again {a file changed since (another ETag) fails If-Range: the server's 200 is the new file, whole, never the old bytes with the new appended} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file d $::FILE {"v1"} "" [list [list cut $::CUT]]
        set out [file join [temporaryDirectory] rs-d.bin]
        stop_short d1 d $out
        set new [bytes_of 150000 11]
        dict set ::R(d) body $new
        dict set ::R(d) etag {"v2"}
        call download -id d2 -url [url d] -path $out -resume 1
        set r [answer]
        srv_stop $srv
        set got [slurp $out]
        file delete $out
        list [lrange [lindex $::_seen end] 1 2] [dict get [lindex $r 1] status] \
            [dict get [lindex $r 1] resumed] [dict get [lindex $r 1] size] [expr {$got eq $new}]
    } -result {{70000 {"v1"}} 200 0 150000 1}

test http-resume-416-of-the-kept-length-is-whole {a 416 whose Content-Range names the length already here is the file complete (status 200, resumed N); one naming another length starts again from 0} \
    {*}$plainEnv -body {
        set srv [srv_start]
        set short [string range $::FILE 0 $::CUT-1]
        rs_file e $::FILE {"v1"} "" [list [list cut $::CUT] [list 416 $::CUT]]
        set out [file join [temporaryDirectory] rs-e.bin]
        stop_short e1 e $out
        call download -id e2 -url [url e] -path $out -resume 1
        set whole [answer]
        set got [slurp $out]
        rs_file f $::FILE {"v1"} "" [list [list cut $::CUT] [list 416 300000]]
        stop_short f1 f $out
        call download -id f2 -url [url f] -path $out -resume 1
        set again [answer]
        set got2 [slurp $out]
        srv_stop $srv
        file delete $out
        list [dict get [lindex $whole 1] status] [dict get [lindex $whole 1] resumed] \
            [dict get [lindex $whole 1] size] [expr {$got eq $short}] \
            [lmap s [lrange $::_seen end-1 end] {lindex $s 1}] \
            [dict get [lindex $again 1] status] [dict get [lindex $again 1] resumed] [expr {$got2 eq $::FILE}]
    } -result {200 70000 70000 1 {70000 {}} 200 0 1}

test http-resume-a-206-from-elsewhere-starts-again {a 206 whose Content-Range does not start at the offset asked is not appended: the download starts again from 0, once} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file g $::FILE {"v1"} "" [list [list cut $::CUT] badrange]
        set out [file join [temporaryDirectory] rs-g.bin]
        stop_short g1 g $out
        call download -id g2 -url [url g] -path $out -resume 1
        set r [answer]
        srv_stop $srv
        set got [slurp $out]
        file delete $out
        list [lmap s [lrange $::_seen end-1 end] {lindex $s 1}] [lindex $r 0] \
            [dict get [lindex $r 1] status] [expr {$got eq $::FILE}]
    } -result {{70000 {}} ok 200 1}

test http-resume-a-206-under-another-validator-starts-again {a server that honours Range but not If-Range answers a changed file's 206 under its new ETag: those bytes are not appended to the old ones, the download starts again from 0 and gives the new file whole} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file ga $::FILE {"v1"} "" [list [list cut $::CUT] noifrange]
        set out [file join [temporaryDirectory] rs-ga.bin]
        stop_short ga1 ga $out
        set new [bytes_of 200000 13]
        dict set ::R(ga) body $new
        dict set ::R(ga) etag {"v2"}
        call download -id ga2 -url [url ga] -path $out -resume 1
        set r [answer]
        srv_stop $srv
        set got [slurp $out]
        file delete $out
        list [lmap s [lrange $::_seen end-1 end] {lrange $s 1 2}] [lindex $r 0] \
            [dict get [lindex $r 1] status] [dict get [lindex $r 1] resumed] [expr {$got eq $new}]
    } -result {{{70000 {"v1"}} {{} {}}} ok 200 0 1}

test http-resume-a-206-of-no-length-read-to-the-close-starts-again {a 206 naming no whole length (bytes N-M/*) with no Content-Length cannot tell a cut body from a whole one: it is not appended, the download starts again from 0} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file gb $::FILE {"v1"} "" [list [list cut $::CUT] [list star 1000]]
        set out [file join [temporaryDirectory] rs-gb.bin]
        stop_short gb1 gb $out
        call download -id gb2 -url [url gb] -path $out -resume 1
        set r [answer]
        srv_stop $srv
        set got [slurp $out]
        file delete $out
        list [lmap s [lrange $::_seen end-1 end] {lindex $s 1}] [lindex $r 0] \
            [dict get [lindex $r 1] status] [expr {$got eq $::FILE}]
    } -result {{70000 {}} ok 200 1}

test http-resume-a-416-is-held-to-the-cap {a 416 naming the kept length is the file whole only within this call's -max_bytes: bytes an uncapped download kept are too large for a capped one, and go} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file gc $::FILE {"v1"} "" [list [list cut $::CUT] [list 416 $::CUT]]
        set out [file join [temporaryDirectory] rs-gc.bin]
        stop_short gc1 gc $out
        call download -id gc2 -url [url gc] -path $out -resume 1 -max_bytes 50000
        set r [answer]
        srv_stop $srv
        set left [file exists $out]
        file delete $out
        list [lindex $::_seen end 1] $r $left
    } -result {70000 {error {too large}} 0}

test http-resume-by-last-modified {with no ETag the Last-Modified date is the If-Range} \
    {*}$plainEnv -body {
        set srv [srv_start]
        set lm "Sun, 29 Nov 2026 10:00:00 GMT"
        rs_file h $::FILE "" $lm [list [list cut $::CUT]]
        set out [file join [temporaryDirectory] rs-h.bin]
        stop_short h1 h $out
        call download -id h2 -url [url h] -path $out -resume 1
        set r [answer]
        srv_stop $srv
        set got [slurp $out]
        file delete $out
        list [lindex $::_seen end 2] [dict get [lindex $r 1] status] [expr {$got eq $::FILE}]
    } -result {{Sun, 29 Nov 2026 10:00:00 GMT} 206 1}

test http-resume-nothing-kept-without-a-validator {an answer with only a weak ETag names nothing an If-Range may carry: the partial file is deleted as without -keep_partial, and a resume starts from 0 without a Range} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file i $::FILE {W/"weak"} "" [list [list cut $::CUT]]
        set out [file join [temporaryDirectory] rs-i.bin]
        set first [stop_short i1 i $out]
        set left [file exists $out]
        call download -id i2 -url [url i] -path $out -resume 1
        set r [answer]
        srv_stop $srv
        file delete $out
        list $first $left [lindex $::_seen end 1] [dict get [lindex $r 1] status]
    } -result {{error cancelled} 0 {} 200}

test http-resume-without-keep-partial-keeps-nothing {without -keep_partial a cancel leaves nothing, and -resume finds nothing to continue} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file j $::FILE {"v1"} "" [list [list cut $::CUT]]
        set out [file join [temporaryDirectory] rs-j.bin]
        call download -id j1 -url [url j] -path $out
        until {[llength [progress_of j1]] > 0}
        pump 300
        http cancel -id j1
        set first [answer]
        set left [file exists $out]
        call download -id j2 -url [url j] -path $out -resume 1
        set r [answer]
        srv_stop $srv
        file delete $out
        list $first $left [lindex $::_seen end 1] [dict get [lindex $r 1] status] [dict get [lindex $r 1] resumed]
    } -result {{error cancelled} 0 {} 200 0}

test http-resume-moves-the-kept-file-to-the-new-path {a resume to another path continues the kept file there (a host whose scratch path changes per try): the old path is gone} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file k $::FILE {"v1"} "" [list [list cut $::CUT]]
        set a [file join [temporaryDirectory] rs-k1.bin]
        set b [file join [temporaryDirectory] rs-k2.bin]
        stop_short k1 k $a
        call download -id k2 -url [url k] -path $b -resume 1
        set r [answer]
        srv_stop $srv
        set got [slurp $b]
        set old [file exists $a]
        file delete $b
        list $old [dict get [lindex $r 1] status] [dict get [lindex $r 1] resumed] [expr {$got eq $::FILE}]
    } -result {0 206 70000 1}

test http-resume-a-kept-file-changed-on-disk-starts-again {a kept file whose size changed since is no longer the one left: the download starts from 0} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file l $::FILE {"v1"} "" [list [list cut $::CUT]]
        set out [file join [temporaryDirectory] rs-l.bin]
        stop_short l1 l $out
        set ch [open $out ab]; puts -nonewline $ch "xyz"; close $ch
        call download -id l2 -url [url l] -path $out -resume 1
        set r [answer]
        srv_stop $srv
        set got [slurp $out]
        file delete $out
        list [lindex $::_seen end 1] [dict get [lindex $r 1] status] [expr {$got eq $::FILE}]
    } -result {{} 200 1}

test http-resume-503-keeps-the-file-and-asks-again-from-it {a 503 to a resumed download leaves the kept bytes as they were and the next ask continues from them} \
    {*}$plainEnv -body {
        set srv [srv_start]
        rs_file m $::FILE {"v1"} "" [list [list cut $::CUT] 503]
        set out [file join [temporaryDirectory] rs-m.bin]
        stop_short m1 m $out
        call download -id m2 -url [url m] -path $out -resume 1
        set r [answer]
        srv_stop $srv
        set got [slurp $out]
        file delete $out
        list [lmap s [lrange $::_seen end-1 end] {lindex $s 1}] [dict get [lindex $r 1] status] \
            [dict get [lindex $r 1] resumed] [expr {$got eq $::FILE}]
    } -result {{70000 70000} 206 70000 1}

test http-resume-an-encrypted-file-opens-only-whole {an aesgcm share's ciphertext is resumed as bytes and opens, tag and all, only as the whole; a resume that appended other bytes under the same validator fails the tag rather than open} \
    {*}$plainEnv -body {
        set plain [bytes_of 150000 3]
        set enc [::tacky::omemo::media_encrypt $plain]
        set ct [dict get $enc ct]
        set srv [srv_start]
        rs_file n $ct {"v1"} "" [list [list cut $::CUT]]
        set out [file join [temporaryDirectory] rs-n.bin]
        stop_short n1 n $out
        set partOpens [expr {![catch {::tacky::omemo::media_decrypt_file [dict get $enc key] \
            [dict get $enc iv] $out $out.plain}]}]
        call download -id n2 -url [url n] -path $out -resume 1
        set r [answer]
        ::tacky::omemo::media_decrypt_file [dict get $enc key] [dict get $enc iv] $out $out.plain
        set opened [expr {[slurp $out.plain] eq $plain}]
        # A server that keeps the ETag but serves other bytes past the cut.
        set bad $ct
        set bad [string replace $bad 100000 100000 [binary format c [expr {([scan [string index $ct 100000] %c] ^ 1)}]]]
        rs_file o $ct {"v1"} "" [list [list cut $::CUT]]
        stop_short o1 o $out
        dict set ::R(o) body $bad
        call download -id o2 -url [url o] -path $out -resume 1
        set r2 [answer]
        set tagged [catch {::tacky::omemo::media_decrypt_file [dict get $enc key] \
            [dict get $enc iv] $out $out.plain2}]
        srv_stop $srv
        file delete -force $out $out.plain $out.plain2
        list $partOpens [dict get [lindex $r 1] status] $opened [dict get [lindex $r2 1] status] $tagged
    } -result {0 206 1 206 1}

test http-resume-options-need-a-path {-keep_partial and -resume take a boolean and need -path} \
    {*}$plainEnv -body {
        list [catch {http download -id x -url http://127.0.0.1:1/x -resume 1 -command c} m1] $m1 \
            [catch {http download -id x -url http://127.0.0.1:1/x -keep_partial 1 -command c} m2] $m2 \
            [catch {http download -id x -url http://127.0.0.1:1/x -path /tmp/x -resume maybe -command c} m3] $m3
    } -result {1 {http download: -resume needs -path} 1 {http download: -keep_partial needs -path} 1 {http download: -resume must be a boolean}}

test http-resume-as-json-frames {keep_partial and resume cross as booleans, the answer's resumed as a number, and <Progress> counts from the kept bytes} \
    -setup {
        set ::jsonFrames {}
        ::tacky::core::wire::install_emit {apply {{json} {lappend ::jsonFrames $json}}}
        set ::jdir [file join [temporaryDirectory] tj-httpresume-[pid]]
        file mkdir $::jdir
        tacky_type create ::tacky::backend -media-backend remote -transient 1 -transfer builtin \
            -config-dir $::jdir -data-dir $::jdir -cache-dir $::jdir
    } -cleanup {
        catch {::tacky::backend destroy}
        catch {rename ::tacky {}}
        file delete -force $::jdir
    } -body {
        set srv [srv_start]
        rs_file p $::FILE {"v1"} "" [list [list cut $::CUT]]
        set out [file join $::jdir rs-p.bin]
        ::tacky::core::wire::dispatch [format {["http","download",{"id":"p1","url":"%s","path":"%s","keep_partial":true},6]} [url p] $out]
        until {[lsearch -glob $::jsonFrames {*"Progress"*"p1"*}] >= 0}
        pump 300
        ::tacky::core::wire::dispatch {["http","cancel",{"id":"p1"}]}
        until {[lsearch -glob $::jsonFrames {*"error",6,*}] >= 0}
        set kept [file size $out]
        ::tacky::core::wire::dispatch [format {["http","download",{"id":"p2","url":"%s","path":"%s","resume":true,"keep_partial":true},7]} [url p] $out]
        until {[lsearch -glob $::jsonFrames {*"result",7,*}] >= 0}
        srv_stop $srv
        set frame [lsearch -inline -glob $::jsonFrames {*"result",7,*}]
        set prog [lsearch -inline -glob $::jsonFrames {*"Progress"*"p2"*}]
        list $kept [regexp {"status":206} $frame] [regexp {"resumed":70000} $frame] \
            [regexp {"size":200000} $frame] [regexp {"loaded":(\d+),"total":200000} $prog -> first] \
            [expr {$first >= 70000}]
    } -result {70000 1 1 1 1 1}

# --- file download: its own .part --------------------------------------------

set acc user@test.example.com

proc fu_last {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Update>"} continue
        set ev [lrange $e 2 end]
        set out [list [dict get $ev -state] [dict get $ev -error] [dict get $ev -loaded] [dict get $ev -total]]
    }
    return $out
}
proc fu_loaded {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "file" && [lindex $e 1] eq "<Update>"} {
            lappend out [dict get [lrange $e 2 end] -loaded]
        }
    }
    return $out
}

test file-download-resumes-its-kept-part {a download of a plain file cancelled short keeps its .part, and the next download of the url continues it with a Range: done, the file whole, its updates counting from the kept bytes} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set srv [srv_start]
        rs_file fa $::FILE {"v1"} "" [list [list cut $::CUT]]
        set u [url fa]
        set full [$::_client file AttachPath $u]
        $::_client file download -url $u
        until {[file exists $full.part]}
        pump 300
        $::_client file cancel -url $u
        set first [lindex [fu_last] 0]
        set kept [file size $full.part]
        set ::_emitted {}
        set ::_done NONE
        $::_client file download -url $u -command {apply {{p} {set ::_done $p}}}
        until {$::_done ne "NONE"}
        srv_stop $srv
        set got [slurp $::_done]
        list $first $kept [lindex $::_seen end 1] [lindex [fu_last] 0] [expr {$got eq $::FILE}] \
            [file exists $full.part] [expr {[lindex [fu_loaded] 1] >= $::CUT}]
    } -result {idle 70000 70000 done 1 0 1}

test file-download-a-stall-keeps-the-part {the stall watch's end (failed timeout) keeps the .part as a cancel does} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set srv [srv_start]
        rs_file fb $::FILE {"v1"} "" [list [list cut $::CUT]]
        set u [url fb]
        set full [$::_client file AttachPath $u]
        set saved $::tacky_file::TIMEOUT_MS
        set ::tacky_file::TIMEOUT_MS 300
        try {
            $::_client file download -url $u
            until {[lindex [fu_last] 0] eq "failed"}
        } finally {
            set ::tacky_file::TIMEOUT_MS $saved
        }
        set kept [file size $full.part]
        set ::_done NONE
        $::_client file download -url $u -command {apply {{p} {set ::_done $p}}}
        until {$::_done ne "NONE"}
        srv_stop $srv
        list $kept [lindex $::_seen end 1] [lindex [fu_last] 0] [expr {[slurp $::_done] eq $::FILE}]
    } -result {70000 70000 done 1}

# An aesgcm:// share is fetched by its https form; the suite's server is
# plain http on this machine, so the transfer is started as Download
# starts it, with the fetch url the server's.
proc start_share {url fetch cmd} {
    set id [$::_client file NewTransfer download $url]
    lassign [aesgcm_parse $url] - iv key
    $::_client file SetTransfer $id mediakey $key
    $::_client file SetTransfer $id mediaiv $iv
    set full [$::_client file AttachPath $url]
    file mkdir [file dirname $full]
    $::_client file SetTransfer $id tmpfile $full.part
    $::_client file SetTransfer $id fetchurl $fetch
    if {$cmd ne ""} { $::_client file AddWaiter $id {*}$cmd }
    $::_client file StartFetch $id $full
    return $id
}

test file-download-resumes-an-encrypted-share-and-checks-it-whole {an OMEMO share's ciphertext is resumed as bytes from the kept .part and decrypted and tag-checked only once whole; a resume whose bytes fail the tag is refused, nothing kept, neither the file nor the .part} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set plain [bytes_of 150000 5]
        set enc [::tacky::omemo::media_encrypt $plain]
        set ct [dict get $enc ct]
        set srv [srv_start]
        rs_file fc $ct {"v1"} "" [list [list cut $::CUT]]
        set share [aesgcm_url https://up.test.example.com/fc [dict get $enc iv] [dict get $enc key]]
        set full [$::_client file AttachPath $share]
        set id [start_share $share [url fc] ""]
        until {[file exists $full.part]}
        pump 300
        $::_client file cancel -id $id
        set kept [file size $full.part]
        set ::_done NONE
        start_share $share [url fc] [list {apply {{p} {set ::_done [list ok $p]}}} {apply {{e} {set ::_done [list error $e]}}}]
        until {$::_done ne "NONE"}
        set opened [expr {[slurp [$::_client file PlainPath [$::_client file CachedFile [$::_client file UrlHash $share]]]] eq $plain}]
        set good [list $kept [lindex $::_seen end 1] [lindex $::_done 0] $opened]

        # The same with a server that serves other bytes past the cut.
        set bad [string replace $ct 100000 100000 [binary format c [expr {([scan [string index $ct 100000] %c] ^ 1)}]]]
        rs_file fd $ct {"v1"} "" [list [list cut $::CUT]]
        set share2 [aesgcm_url https://up.test.example.com/fd [dict get $enc iv] [dict get $enc key]]
        set full2 [$::_client file AttachPath $share2]
        set id [start_share $share2 [url fd] ""]
        until {[file exists $full2.part]}
        pump 300
        $::_client file cancel -id $id
        dict set ::R(fd) body $bad
        set ::_done NONE
        start_share $share2 [url fd] [list {apply {{p} {set ::_done [list ok $p]}}} {apply {{e} {set ::_done [list error $e]}}}]
        until {$::_done ne "NONE"}
        srv_stop $srv
        list $good [lindex $::_seen end 1] [lindex $::_done 0] [string match decrypt:* [lindex $::_done 1]] \
            [file exists $full2.part] [file exists $full2] [$::_client file CachedFile [$::_client file UrlHash $share2]]
    } -result {{70000 70000 ok 1} 70000 error 1 0 0 {}}

test file-download-a-416-is-held-to-the-cap {a .part another fetch of the url left, larger than this automatic fetch's cap, is not taken whole from a 416 naming its length: the fetch ends idle as one past its cap} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set srv [srv_start]
        rs_file ff $::FILE {"v1"} "" [list [list 416 $::CUT]]
        set u [url ff]
        set full [$::_client file AttachPath $u]
        file mkdir [file dirname $full]
        set ch [open $full.part wb]
        puts -nonewline $ch [string range $::FILE 0 $::CUT-1]
        close $ch
        array set [$::_client.file.downloads info vars Partials] [list $full.part \
            [dict create size $::CUT validator {"v1"} fetchurl $u at [clock milliseconds]]]
        set id [$::_client file NewTransfer download $u "" 50000]
        $::_client file SetTransfer $id tmpfile $full.part
        $::_client file SetTransfer $id fetchurl $u
        $::_client file StartFetch $id $full
        until {[lindex [fu_last] 0] in {idle failed done}}
        srv_stop $srv
        list [lindex $::_seen end 1] [lrange [fu_last] 0 1] [file exists $full]
    } -result {70000 {idle {}} 0}

test file-download-the-size-cap-keeps-no-part {an automatic fetch stopped by its size cap leaves no .part for a resume} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set srv [srv_start]
        rs_file fe $::FILE {"v1"} "" [list [list cut $::CUT]]
        set u [url fe]
        set full [$::_client file AttachPath $u]
        set id [$::_client file NewTransfer download $u "" 50000]
        $::_client file SetTransfer $id tmpfile $full.part
        $::_client file SetTransfer $id fetchurl $u
        file mkdir [file dirname $full]
        $::_client file StartFetch $id $full
        until {[lindex [fu_last] 0] in {idle failed}}
        srv_stop $srv
        list [fu_last] [file exists $full.part]
    } -result {{idle {} 0 0} 0}

# --- the .part's other ends (the branches of the coverage of 2026-12-25) ----

# A download of NAME stopped by a cancel once COUNT bytes are in its .part,
# -> its url. The .part is left as file.tcl keeps it.
proc cut_download {name count} {
    set u [url $name]
    set part [$::_client file AttachPath $u].part
    $::_client file download -url $u
    until {[file exists $part] && [file size $part] >= $count}
    $::_client file cancel -url $u
    return $u
}
proc whole_download {u} {
    set ::_done NONE
    $::_client file download -url $u -command {apply {{p} {set ::_done $p}}} \
        -onerror {apply {{e} {set ::_done error:$e}}}
    until {$::_done ne "NONE"} 10000
    return $::_done
}
# What the server was asked: each request's Range offset.
proc asked {} { lmap r $::_seen { lindex $r 1 } }

test file-download-a-416-of-the-kept-length-is-the-file {a .part that is the whole file already, the connection cut after its last byte: the server's 416 naming that length ends the download done, nothing fetched again} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set srv [srv_start]
        rs_file g1 $::FILE {"v1"} "" [list [list cut $::CUT] [list 416 $::CUT]]
        set u [cut_download g1 $::CUT]
        set path [whole_download $u]
        srv_stop $srv
        list [asked] [lindex [fu_last] 0] [expr {[slurp $path] eq [string range $::FILE 0 $::CUT-1]}] \
            [file exists $path.part]
    } -result {{{} 70000} done 1 0}

test file-download-a-416-of-another-length-starts-again {a 416 naming another length than the .part's: the download starts again from the first byte, once} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set srv [srv_start]
        rs_file g2 $::FILE {"v1"} "" [list [list cut $::CUT] {416 5}]
        set u [cut_download g2 $::CUT]
        set path [whole_download $u]
        srv_stop $srv
        list [asked] [lindex [fu_last] 0] [expr {[slurp $path] eq $::FILE}] [file exists $path.part]
    } -result {{{} 70000 {}} done 1 0}

test file-download-a-503-keeps-the-part-it-resumes {a resume answered 503 is asked again after the answer's Retry-After, from the same offset, its .part as it was} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set srv [srv_start]
        rs_file g3 $::FILE {"v1"} "" [list [list cut $::CUT] 503]
        set u [cut_download g3 $::CUT]
        set path [whole_download $u]
        srv_stop $srv
        list [asked] [lindex [fu_last] 0] [expr {[slurp $path] eq $::FILE}]
    } -result {{{} 70000 70000} done 1}

test file-download-stopped-twice-goes-on-from-the-second-stop {a resume stopped short itself keeps what it added: the third download goes on from there} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set srv [srv_start]
        rs_file g4 $::FILE {"v1"} "" [list [list cut $::CUT] {cut 30000}]
        cut_download g4 $::CUT
        set u [cut_download g4 [expr {$::CUT + 30000}]]
        set path [whole_download $u]
        srv_stop $srv
        list [asked] [lindex [fu_last] 0] [expr {[slurp $path] eq $::FILE}]
    } -result {{{} 70000 100000} done 1}

test file-download-a-resume-the-network-refuses-keeps-the-part {a resume that never got an answer leaves the .part it came with, and the next one goes on from it} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set srv [srv_start]
        rs_file g5 $::FILE {"v1"} "" [list [list cut $::CUT]]
        set u [cut_download g5 $::CUT]
        srv_stop $srv
        set refused [string match error:* [whole_download $u]]
        set kept [file size [$::_client file AttachPath $u].part]
        set srv [socket -server srv_accept -myaddr 127.0.0.1 $::_port]
        set path [whole_download $u]
        srv_stop $srv
        list $refused $kept [asked] [lindex [fu_last] 0] [expr {[slurp $path] eq $::FILE}]
    } -result {1 70000 {{} 70000} done 1}

test file-download-keeps-so-many-parts {past PARTIALS_MAX kept .part files the oldest is deleted, and its download starts from the first byte} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set srv [srv_start]
        set saved $::tacky_file::PARTIALS_MAX
        set ::tacky_file::PARTIALS_MAX 2
        set parts {}
        try {
            foreach n {h1 h2 h3} {
                rs_file $n $::FILE {"v1"} "" [list [list cut $::CUT]]
                lappend parts [$::_client file AttachPath [cut_download $n $::CUT]].part
                pump 5
            }
            set there [lmap p $parts { file exists $p }]
            set ok [lmap n {h1 h3} { expr {[slurp [whole_download [url $n]]] eq $::FILE} }]
        } finally { set ::tacky_file::PARTIALS_MAX $saved }
        srv_stop $srv
        list $there $ok [lrange [asked] 3 end]
    } -result {{0 1 1} {1 1} {{} 70000}}

cleanupTests
