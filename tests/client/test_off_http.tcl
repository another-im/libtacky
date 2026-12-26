package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client

# A disabled account over HTTP (client/httptransfer.tcl Admit),
# counted by listeners in the place of a file host, of a server and of a
# SOCKS5 proxy, and by the calls of the socket's `connect`, which looks the
# name up and dials:
#
#   - no request with its -acc is made, whatever module asks, restored by
#     `storage import -enable 0` or disabled by hand, with a route or without;
#   - what is on the device is answered all the same;
#   - a sign-in the user asked for goes on, by the account's route.

set ::of_argon2 $::tacky_backup::Argon2
set ::tacky_backup::Argon2 {m 8 t 1 p 1}
set of_acc me@capulet.lit
set of_events {}

proc ::tacky {verb args} {
    if {$verb eq "emit"} { lappend ::of_events $args }
}

proc of_accept {name sock args} {
    incr ::of_hits($name)
    fconfigure $sock -translation binary -blocking 0
    lappend ::of_open $sock
    fileevent $sock readable [list of_read $name $sock]
}
# The file host answers what is under /file/, and nothing else at all.
proc of_read {name sock} {
    set bytes [read $sock]
    if {[eof $sock]} { close $sock; return }
    if {$name eq "files" && [string match "GET /file/*" $bytes]} {
        puts -nonewline $sock "HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nbytes"
        close $sock
    }
}

proc of_install {args} {
    set at [file join $::of_root i[incr ::of_n]]
    tacky_type create ::t -media-backend remote -transient 0 -config-dir $at/c \
        -data-dir $at/d -cache-dir $at/k {*}$args
}
proc of_way {} { list -host 127.0.0.1 -port $::of_port(xmpp) }
proc of_url {{path /x}} { return http://127.0.0.1:$::of_port(files)$path }
proc of_proxy {} { t account set -acc $::of_acc -proxy socks5://127.0.0.1:$::of_port(proxy) }

# ::t with the account disabled, HOW it came to be so; ROUTE 1 gives it a
# proxy.
proc of_off {how route args} {
    of_install {*}$args
    if {$how eq "import"} {
        set path [file join $::of_root backup]
        set f [open $path w]
        puts $f "<server-data xmlns='urn:xmpp:pie:0'><host jid='capulet.lit'><user name='me' password='pw'><client xmlns='https://ns.another.im/pie/0'><account enabled='true' host='127.0.0.1' port='$::of_port(xmpp)'/></client></user></host></server-data>"
        close $f
        t storage import -path $path -passphrase pw -enable 0
        if {$route} of_proxy
    } else {
        t account add -acc $::of_acc -password pw {*}[of_way]
        if {$route} of_proxy
        t account enable -acc $::of_acc
        t account disable -acc $::of_acc
        of_run 50
    }
    of_zero
}
proc of_on {args} {
    of_install {*}$args
    t account add -acc $::of_acc -password pw {*}[of_way]
    t account enable -acc $::of_acc
}
proc of_zero {} {
    array set ::of_hits {files 0 proxy 0 xmpp 0}
    set ::of_dials 0; set ::of_events {}; set ::of_end {}
}
proc of_run {ms} { after $ms {set ::of_tick 1}; vwait ::of_tick }
proc of_until {cond} {
    set until [expr {[clock milliseconds] + 10000}]
    while {![uplevel #0 [list expr $cond]] && [clock milliseconds] < $until} { of_run 20 }
    uplevel #0 [list expr $cond]
}
# {connections to the file host, to the proxy, to the server, socket
# connects} once the loop ran on.
proc of_count {{ms 150}} {
    of_run $ms
    list $::of_hits(files) $::of_hits(proxy) $::of_hits(xmpp) $::of_dials
}
proc of_events {name} { lsearch -all -inline -index 1 $::of_events $name }
proc of_ended {what args} {
    lappend ::of_end $what [dict getdef [::tacky::xmpp::refusal::current] code ""] [lindex $args end]
}
# SCRIPT's own refusal, else "-".
proc of_try {script} {
    if {[catch {uplevel 1 $script} err opts]} {
        return [list [dict getdef $opts -errorcode ""] $err]
    }
    return -
}

set of_setup {
    set ::of_root [file tempdir]
    set ::of_n 0; set ::of_open {}
    of_zero
    foreach name {files proxy xmpp} {
        set of_server($name) [socket -server [list of_accept $name] -myaddr 127.0.0.1 0]
        set ::of_port($name) [lindex [fconfigure $of_server($name) -sockname] 2]
    }
    package require tacky::core
    rename ::tacky::core::net::socket::connect ::of_connect
    proc ::tacky::core::net::socket::connect {args} { incr ::of_dials; ::of_connect {*}$args }
}
set of_cleanup {
    catch {::t destroy}
    rename ::tacky::core::net::socket::connect {}
    rename ::of_connect ::tacky::core::net::socket::connect
    foreach s [list {*}[lmap {- s} [array get of_server] {set s}] {*}$::of_open] { catch {close $s} }
    file delete -force $::of_root
}

# -- the roads -----------------------------------------------------------------
#
# Each asks for one thing over HTTP on behalf of the account.

proc of_road_request {} {
    t http request -acc $::of_acc -method GET -url [of_url] \
        -command {of_ended ok} -onerror {of_ended error}
}
proc of_road_post {} {
    t http request -acc $::of_acc -method POST -url [of_url] -body x \
        -command {of_ended ok} -onerror {of_ended error}
}
proc of_road_upload {} {
    t http upload -id u -acc $::of_acc -url [of_url] -data x \
        -command {of_ended ok} -onerror {of_ended error}
}
proc of_road_download {} {
    t http download -id d -acc $::of_acc -url [of_url] -path $::of_root/got \
        -command {of_ended ok} -onerror {of_ended error}
}
proc of_road_file {} {
    [t client $::of_acc] file download -url [of_url /a.bin] \
        -command {of_ended ok} -onerror {of_ended error}
}
proc of_road_avatar {} { [t client $::of_acc] avatar FetchUrl a@b.lit h https://127.0.0.1:$::of_port(files)/a }
proc of_road_sticker {} { [t client $::of_acc] stickers Fetch [of_url] "" 100 {of_ended ok} }
proc of_road_preview {} { [t client $::of_acc] linkpreview Get [of_url] 100 1000 {of_ended ok} }
proc of_road_outage {} { [t client $::of_acc] serverinfo OutageFetch [list https://127.0.0.1:$::of_port(files)/o] {} }
proc of_road_raw {} { t transfer request -acc $::of_acc -method GET -url [of_url] -command {of_ended ok} }
# A MatrixRTC call's token, over matrixrtc's own HTTP handle.
proc of_road_sfu {} {
    t setting set -key matrix_rtc_private_focus -value 1
    [t client $::of_acc] matrixrtc SfuPost [of_url /sfu/get] {{}} {of_ended sfu}
}

set of_roads {request post upload download file avatar sticker preview outage raw}
package require tacky::core
if {[::tacky::core::build::has matrixrtc]} { lappend of_roads sfu }
testConstraint matrixrtc [::tacky::core::build::has matrixrtc]

foreach how {import hand} {
    foreach route {0 1} {
        test off-http-$how-route-$route "a disabled account ([dict get {import {restored by storage import -enable 0} hand {disabled by hand}} $how][expr {$route ? ", with a proxy" : ""}]) makes no HTTP request: no connection and no lookup, to the host or to the proxy, whatever module asks" \
            -setup $of_setup -cleanup $of_cleanup -body {
                of_off $how $route
                set out {}
                foreach road $of_roads {
                    of_try of_road_$road
                    if {[set n [of_count 60]] ne {0 0 0 0}} { lappend out $road $n }
                }
                set out
            } -result {}
    }
}

test off-http-enabled-roads {the same roads of an enabled account do dial: the host, or its proxy alone} \
    -setup $of_setup -cleanup $of_cleanup -body {
        set out {}
        foreach route {0 1} {
            of_on
            if {$route} of_proxy
            foreach road $of_roads {
                # These two take no loopback address (-public).
                if {$road in {preview avatar}} continue
                of_run 30; of_zero
                of_try of_road_$road
                of_until {$::of_dials > 0}
                # The account's stream goes to the proxy as well.
                of_until {$::of_hits(files) + $::of_hits(proxy) > 0}
                set n [list $::of_hits(files) [expr {$::of_hits(proxy) > 0}] $::of_dials]
                if {$n ne [expr {$route ? {0 1 1} : {1 0 1}}]} { lappend out $route $road $n }
            }
            t destroy
        }
        set out
    } -result {}

test off-http-says-so {the refusal is "account disabled" with the errorcode TACKY ACCOUNT DISABLED, thrown by the http methods, handed to -onerror by a file download; the scratch and the host's path are not made} \
    -setup $of_setup -cleanup $of_cleanup -body {
        of_off hand 0
        set out {}
        foreach road {request upload download raw} { lappend out [of_try of_road_$road] }
        of_road_file
        lappend out $::of_end [file exists $::of_root/got]
    } -result {{{TACKY ACCOUNT DISABLED} {account disabled}} {{TACKY ACCOUNT DISABLED} {account disabled}} {{TACKY ACCOUNT DISABLED} {account disabled}} {{TACKY ACCOUNT DISABLED} {account disabled}} {error {TACKY ACCOUNT DISABLED} {account disabled}} 0}

test off-http-removed {a request that names a removed account is refused rather than made around the route it had} \
    -setup $of_setup -cleanup $of_cleanup -body {
        of_on
        t account remove -acc $::of_acc
        of_run 50; of_zero
        list [of_try of_road_raw] [of_try of_road_request] [lindex [of_count] 3]
    } -result {{{TACKY ACCOUNT UNKNOWN} {no such account: me@capulet.lit}} {{TACKY ACCOUNT UNKNOWN} {no such account: me@capulet.lit}} 0}

test off-http-file-on-the-device {a file fetched while the account was enabled is answered after it is disabled, with no request; one that is not here is the error, with none either; enabled again, asking once more loads it, by the account's route} \
    -setup $of_setup -cleanup $of_cleanup -body {
        of_on
        t setting set -key keep_attachments_decrypted -value 1
        set ask {{path} {
            set ::of_end {}
            t file download -acc $::of_acc -url [of_url $path] -command {of_ended ok} -onerror {of_ended error}
            of_until {[llength $::of_end]}
            if {[lindex $::of_end 0] ne "ok"} { return $::of_end }
            set f [open [lindex $::of_end 2] rb]; set data [read $f]; close $f
            return $data
        }}
        set out [list [apply $ask /file/one.bin]]
        t account disable -acc $::of_acc
        of_run 50; of_zero
        lappend out [apply $ask /file/one.bin] [apply $ask /file/two.bin] [of_count]
        of_proxy
        t account enable -acc $::of_acc
        of_zero
        t file download -acc $::of_acc -url [of_url /file/two.bin] -command {of_ended ok} -onerror {of_ended error}
        of_until {$::of_dials > 0 && $::of_hits(proxy) > 0}
        lappend out $::of_hits(files) $::of_dials
        t file cancel -acc $::of_acc -url [of_url /file/two.bin]
        t account set -acc $::of_acc -proxy ""
        lappend out [apply $ask /file/two.bin]
    } -result {bytes bytes {error {TACKY ACCOUNT DISABLED} {account disabled}} {0 0 0 0} 0 1 bytes}

test off-http-locked {a request naming an account of a locked store dials nothing} \
    -setup $of_setup -cleanup $of_cleanup -body {
        of_install
        t storage encrypt -passphrase pw
        t account add -acc $::of_acc -password pw {*}[of_way] -enabled 0
        t storage lock
        of_zero
        list [expr {[of_try of_road_raw] ne "-"}] [expr {[of_try of_road_request] ne "-"}] [of_count]
    } -result {1 1 {0 0 0 0}}

test off-http-host {where the host carries the transfers it is handed none for a disabled account} \
    -setup $of_setup -cleanup $of_cleanup -body {
        set out {}
        foreach backend {host memory} {
            of_off hand 0 -transfer $backend
            foreach road $of_roads { of_try of_road_$road }
            of_run 50
            lappend out [llength [of_events <Transfer>]]
            t account enable -acc $::of_acc
            of_road_request
            lappend out [llength [of_events <Transfer>]]
            t destroy
        }
        set out
    } -result {0 1 0 1}

test off-http-installation {a request with no -acc is the installation's: it goes out as it did} \
    -setup $of_setup -cleanup $of_cleanup -body {
        of_off hand 1
        t http request -method GET -url [of_url] -command {of_ended ok} -onerror {of_ended error}
        of_until {$::of_hits(files) > 0}
        of_count
    } -result {1 0 0 1}

test off-http-on-again {enabled again, the account's requests go out} \
    -setup $of_setup -cleanup $of_cleanup -body {
        of_off hand 0
        t account enable -acc $::of_acc
        of_road_request
        of_until {$::of_hits(files) > 0}
        list $::of_hits(files) $::of_end
    } -result {1 {}}

# -- on the way to enabling ----------------------------------------------------

proc of_sign_oauth_begin {} { t account oauth_begin -acc $::of_acc -command list -onerror list }
proc of_sign_link_device {} { t account link_device -acc $::of_acc -command list -onerror list }
proc of_sign_check_password {} { t account check_password -acc $::of_acc -password pw -command list -onerror list }
proc of_sign_register {} {
    t register connect -domain capulet.lit {*}[of_way] -proxy socks5://127.0.0.1:$::of_port(proxy)
}
# The token endpoint's request, by the way of every HTTPS one of the sign-in.
proc of_sign_token {} { t account TokenRequest $::of_acc [of_url /token] {} list list }

foreach road {oauth_begin link_device check_password register token} {
    test off-http-sign-in-$road "a disabled account's sign-in still dials ($road), through its proxy alone" \
        -setup $of_setup -cleanup $of_cleanup -body {
            of_off import 1
            of_sign_$road
            of_until {$::of_hits(proxy) > 0}
            lrange [of_count] 0 2
        } -result {0 1 0}
}

# -- an account whose client says another JID ---------------------------------

# The account under its key, KEY added with ARGS, its client bound as JID.
proc of_bound {key jid args} {
    of_install
    set ::of_acc $key
    t account add -acc $key {*}[of_way] {*}$args
    t account enable -acc $key
    set ::of_until_client [t client $key]
    oo::objdefine $::of_until_client [list method cget {o} [format {
        if {$o eq "-jid"} { return %s }
        next $o
    } [list $jid]]]
    oo::objdefine $::of_until_client [list method bare {} [list return [jid norm [jid bare $jid]]]]
}

foreach {name key jid args} {
    guest      capulet.lit     4f2a9c@capulet.lit/r1  {-anonymous 1 -nick Guest}
    other-case Me@Capulet.lit  ME@capulet.LIT/Desk    {-password pw}
    other-jid  me@capulet.lit  me2@capulet.lit/r1     {-password pw}
} {
    test off-http-key-$name "an account added as $key whose client is bound as $jid makes every request, by its proxy alone when it has one; disabled, none" \
        -setup $of_setup -cleanup [string cat $of_cleanup {; set ::of_acc me@capulet.lit}] -body [string map [list %K [list $key] %J [list $jid] %A $args] {
            set out {}
            foreach route {0 1} {
                of_bound %K %J %A
                if {$route} of_proxy
                foreach road $of_roads {
                    if {$road in {preview avatar}} continue
                    of_run 30; of_zero
                    set e [of_try of_road_$road]
                    for {set i 0} {$i < 50 && $::of_hits(files) + $::of_hits(proxy) == 0} {incr i} { of_run 20 }
                    set n [list $::of_hits(files) [expr {$::of_hits(proxy) > 0}] $::of_dials]
                    if {$n ne [expr {$route ? {0 1 1} : {1 0 1}}]} { lappend out $route $road $n $e }
                }
                t account disable -acc $::of_acc
                of_run 50
                foreach road $of_roads {
                    of_zero
                    of_try of_road_$road
                    if {[set n [of_count 60]] ne {0 0 0 0}} { lappend out off $route $road $n }
                }
                of_zero
                of_road_file
                lappend out {*}$::of_end
                t destroy
            }
            set out
        }] -result [lrepeat 2 error {TACKY ACCOUNT DISABLED} {account disabled}]
}

# -- what a host may say -------------------------------------------------------

test off-http-the-wire-has-no-sign-in {a host's `http request` cannot say it is a sign-in's, nor name a route: both arguments are refused, and nothing goes out, for a disabled account and with no acc} \
    -setup $of_setup -cleanup [string cat $of_cleanup {; catch {rename ::tacky::backend {}}}] -body {
        package require tacky::core::wire
        of_off hand 0
        proc ::tacky::backend {args} { ::t {*}$args }
        set out {}
        foreach extra [list "\"signin\":true,\"acc\":\"$::of_acc\"" "\"signin\":1" \
                "\"route\":{\"host\":\"127.0.0.1\",\"port\":$::of_port(proxy)}" "\"acc\":\"$::of_acc\""] {
            of_zero
            ::tacky::core::wire::dispatch "\[\"http\",\"request\",{\"method\":\"GET\",\"url\":\"[of_url]\",$extra},7\]"
            set n [of_count 60]
            lappend out [lmap e $::of_events { if {[lindex $e 0] ne "callback"} continue; list [lindex $e 1] [dict get [lrange $e 2 end] -result] }] $n
        }
        lappend out [catch {::tacky::core::wire::dispatch {["http","SignIn",{"method":"GET","url":"https://a.example/"}]}} err] $err
    } -result [list {{<Error> {http request: unknown option -signin}}} {0 0 0 0} {{<Error> {http request: unknown option -signin}}} {0 0 0 0} \
        {{<Error> {http request: unknown option -route}}} {0 0 0 0} {{<Error> {account disabled}}} {0 0 0 0} 1 {unknown method: http SignIn}]

test off-http-token-renewal {the renewal of a session's token is no sign-in: refused for a disabled account} \
    -setup $of_setup -cleanup $of_cleanup -body {
        of_off hand 0
        t account TokenRequest $::of_acc [of_url /token] {} {of_ended ok} {of_ended error} "" 1
        list [lindex $::of_end end] [of_count]
    } -match glob -result {{*account disabled} {0 0 0 0}}

rename ::tacky {}
set ::tacky_backup::Argon2 $::of_argon2
cleanupTests
