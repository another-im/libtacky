# XEP-0491 WebXDC through a real server, between wxa and wxb, contacts and
# accounts of their own (romeo's and juliet's device lists carry every
# suite's dead devices). Under OMEMO 2 (since 1.3.0) an update and realtime
# data go inside the envelope (webxdc.tcl Deliver) with nothing of the app
# beside the ciphertext, and the receiver files and tells them after
# decryption. In the clear (since 1.4.0) a .xdc built here goes up as an
# app, in the clear as its message goes (an https share), the receiver
# downloads it, describes it and reads its files from memory, and an update
# and realtime data in Cheogram's form go both ways. test_apps.tcl has the
# clear updates between romeo's devices and juliet.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::webxdc_int {

    ::tcltest::testConstraint httpsUpload [info exists ::env(XMPP_UPLOAD_PORT)]

    variable HOST example.local
    variable TIMEOUT 20000
    variable A wxa@example.local
    variable B wxb@example.local
    variable NS_WX urn:xmpp:webxdc:0
    variable Seq 0
    variable Wire {}

    proc settle {ms} {
        set v [namespace current]::_settle[incr [namespace current]::Seq]
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }

    proc waitUntil {script {ms 20000}} {
        set deadline [expr {[clock milliseconds] + $ms}]
        while {[clock milliseconds] < $deadline} {
            if {[uplevel 1 [list expr $script]]} return
            settle 100
        }
        error "never true within ${ms} ms: $script"
    }

    proc account {acc} {
        variable HOST
        set user [lindex [split $acc @] 0]
        tacky account add -acc $acc -password ${user}pass -domain $HOST -username $user
        tacky account enable -acc $acc
    }

    proc setup {omemo} {
        variable A
        variable B
        variable TIMEOUT
        server_tacky
        # The rig's upload service is HTTPS under the rig's own CA.
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        account $A
        account $B
        wait_events [list \
            [list message <CatchupDone> -acc $A -jid ""] \
            [list message <CatchupDone> -acc $B -jid ""]] $TIMEOUT
        server_befriend $A $B
        foreach acc [list $A $B] peer [list $B $A] {
            [tacky client $acc] omemo set_enabled -jid $peer -value $omemo
        }
        set ::test::webxdc_int::Realtime {}
        set ::test::webxdc_int::Notes {}
        tacky listen -tag wxint notify <Notify> -acc $::test::webxdc_int::B {apply {{ev} {
            lappend ::test::webxdc_int::Notes [list [dict getdef $ev -app_id ""] [dict get $ev -body] [dict get $ev -mention]]
        }}}
        tacky listen -tag wxint webxdc <Realtime> {apply {{ev} {
            lappend ::test::webxdc_int::Realtime [list [dict get $ev -acc] [dict get $ev -data]]
        }}}
    }

    proc cleanup {} {
        catch {tacky unlisten wxint}
        server_tacky_destroy
    }

    # B's updates of instance $app in its chat with A: {sender info payload}.
    proc updatesAtB {app} {
        variable A
        variable B
        lmap u [tacky webxdc updates -acc $B -jid $A -app_id $app] {
            list [dict get $u sender] [dict get $u info] [dict get $u payload]
        }
    }

    # What an update of $app left B beside itself: the webxdc_info rows of
    # its chat with A {body href}, and the notices told {body mention}.
    proc saidAtB {app} {
        variable A
        variable B
        variable Notes
        list [lmap m [dict get [[tacky client $B] message messagestore get latest $A] messages] {
            if {[dict getdef $m content type ""] ne "webxdc_info" || [dict get $m content app_id] ne $app} continue
            list [dict get $m content body] [dict get $m content href] [dict get $m content jid]
        }] [lmap n $Notes { if {[lindex $n 0] ne $app} continue; lrange $n 1 2 }]
    }

    # The messages A's session writes to B (session send, traced).
    proc onSend {cmd op} {
        variable Wire
        variable B
        set node [lindex $cmd 2]
        if {[dict get $node tag] ne "message"} return
        if {[catch {jid bare [dict get [dict get $node attrs] to]} to] || $to ne $B} return
        lappend Wire $node
    }

    # The errorcode of a call expected to fail, or ok.
    proc code {script} {
        if {![catch {uplevel 1 $script} msg opts]} { return ok }
        dict get $opts -errorcode
    }

    proc newApp {} { return wx-int-[clock milliseconds]-[incr [namespace current]::Seq] }

    # A tiny .xdc, its entries stored: index.html and a manifest.
    proc xdc {} {
        set files [list index.html "<html>int</html>" manifest.toml "name = \"Counter\"\n"]
        set out ""
        set central ""
        foreach {name data} $files {
            set crc [zlib crc32 $data]
            set n [string length $data]
            set at [string length $out]
            append out [binary format isssssiiiss 0x04034b50 20 0 0 0 0 $crc $n $n \
                [string length $name] 0] $name $data
            append central [binary format issssssiiisssssii 0x02014b50 20 20 0 0 0 0 $crc \
                $n $n [string length $name] 0 0 0 0 0 $at] $name
        }
        set cd [string length $out]
        append out $central [binary format issssiis 0x06054b50 0 0 2 2 [string length $central] $cd 0]
    }

    test webxdc-int-under-omemo-2-the-update-and-data-are-sealed \
        {with OMEMO on both ways, A's update and realtime data (chat messages both) go out as OMEMO 2 with no <thread/>, <x/>, <data/> or body beside the ciphertext, and B files the update and tells the data after decrypting them} \
        -setup { ::test::webxdc_int::setup 1 } -cleanup { ::test::webxdc_int::cleanup } \
        -constraints withServer -body {
            variable A
            variable B
            variable NS_WX
            variable Wire
            variable TIMEOUT
            set app [newApp]
            # Both sides' lists in, as a chat in use has them.
            [tacky client $A] omemo envelope_check $B
            [tacky client $B] omemo envelope_check $A
            waitUntil {[omemo_knows $A $B] && [[tacky client $A] omemo envelope_check $B] eq ""} $TIMEOUT
            set Wire {}
            trace add execution ::tacky::xmpp::session::send enter ::test::webxdc_int::onSend
            try {
                tacky webxdc send_update -acc $A -jid $B -app_id $app -payload {{"n":2}} -info "A moved again." \
                    -href "#move-2" -notify "{\"xmpp:$B\":\"Your move\"}"
                waitUntil {[llength [updatesAtB $app]] == 1} [expr {2 * $TIMEOUT}]
                waitUntil {[llength [lindex [saidAtB $app] 1]] == 1} $TIMEOUT
                tacky webxdc send_realtime -acc $A -jid $B -app_id $app -data "sealed"
                waitUntil {[llength $::test::webxdc_int::Realtime] >= 1}
            } finally {
                trace remove execution ::tacky::xmpp::session::send enter ::test::webxdc_int::onSend
            }
            set sealed [lmap m $Wire {
                if {![llength [xsearch $m encrypted -ns urn:xmpp:omemo:2]]} continue
                set m
            }]
            list [llength $sealed] \
                [lsort -unique [lmap m $Wire {
                    expr {[llength [xsearch $m x -ns $NS_WX]] + [llength [xsearch $m data -ns $NS_WX]]
                        + [llength [xsearch $m thread]] + [llength [xsearch $m body]]}
                }]] \
                [lsort [lmap m $sealed { xsearch $m -get @type }]] \
                [updatesAtB $app] [saidAtB $app] [lindex $::test::webxdc_int::Realtime 0]
        } -result {2 0 {chat chat} {{wxa@example.local {A moved again.} {{"n":2}}}} {{} {{{Your move} 0}}} {wxb@example.local sealed}}

    test webxdc-int-an-app-is-downloaded-described-and-run-in-the-clear \
        {A sends a .xdc built here; B gets its row, downloads it, describe gives the manifest's name and the files, file gives index.html from memory; an update goes A to B and B's answer back, and realtime data goes as Cheogram's <x><data/></x> chat message and is told} \
        -setup { ::test::webxdc_int::setup 0 } -cleanup { ::test::webxdc_int::cleanup } \
        -constraints {withServer httpsUpload} -body {
            variable A
            variable B
            variable NS_WX
            variable Wire
            variable TIMEOUT
            set dir [file join [::tcltest::temporaryDirectory] wx-int-[pid]]
            file mkdir $dir
            set path [file join $dir counter.xdc]
            set f [open $path wb]; puts -nonewline $f [xdc]; close $f
            set var [namespace current]::arrived
            set $var ""
            set tag [tacky listen message <New> -acc $B -jid $A [list apply {{var ev} {
                set m [dict get $ev -message]
                if {[llength [dict getdef $m content attachments {}]]} { set $var $m }
            }} $var]]
            set app [tacky webxdc send_app -acc $A -jid $B -path $path]
            try {
                wait_var $var $TIMEOUT
            } finally {
                tacky unlisten $tag
                file delete -force $dir
            }
            set m [set $var]
            set url [dict get [lindex [dict get $m content attachments] 0] url]
            set before [lindex [::test::webxdc_int::code { tacky webxdc describe -acc $B -jid $A -app_id $app }] 1]
            set var [namespace current]::landed
            set $var ""
            [tacky client $B] file download -url $url \
                -command [list apply {{var args} { set $var ok }} $var] \
                -onerror [list apply {{var m} { set $var $m }} $var]
            wait_var $var $TIMEOUT
            set d [tacky webxdc describe -acc $B -jid $A -app_id $app]
            set index [tacky webxdc file -acc $B -jid $A -app_id $app -name index.html]
            tacky webxdc send_update -acc $A -jid $B -app_id $app -payload {{"n":1}} -info "A counted." \
                -href index.html -notify {{"*":"Counted"}}
            waitUntil {[llength [updatesAtB $app]] == 1} $TIMEOUT
            waitUntil {[llength [lindex [saidAtB $app] 1]] == 1} $TIMEOUT
            tacky webxdc send_update -acc $B -jid $A -app_id $app -payload {{"n":2}}
            waitUntil {[llength [tacky webxdc updates -acc $A -jid $B -app_id $app]] == 2} $TIMEOUT
            set Wire {}
            trace add execution ::tacky::xmpp::session::send enter ::test::webxdc_int::onSend
            try {
                tacky webxdc send_realtime -acc $A -jid $B -app_id $app -data "tick"
                waitUntil {[llength $::test::webxdc_int::Realtime] >= 1}
            } finally {
                trace remove execution ::tacky::xmpp::session::send enter ::test::webxdc_int::onSend
            }
            set rt [lindex $Wire end]
            list [expr {[dict get $m thread] eq $app}] $before [set $var] [dict get $d name] \
                [lmap f [dict get $d files] { dict get $f name }] [dict get $d self_addr] \
                $index [updatesAtB $app] [saidAtB $app] \
                [lmap u [tacky webxdc updates -acc $A -jid $B -app_id $app] { dict get $u is_own }] \
                [xsearch $rt -get @type] [xsearch $rt x -ns $NS_WX data -ns $NS_WX -get body] \
                [lindex $::test::webxdc_int::Realtime 0]
        } -result [list 1 NOT_DOWNLOADED ok Counter {index.html manifest.toml} xmpp:wxb@example.local \
            <html>int</html> {{wxa@example.local {A counted.} {{"n":1}}} {wxb@example.local {} {{"n":2}}}} {{{{A counted.} index.html wxa@example.local}} {{Counted 0}}} {1 0} chat dGljaw== {wxb@example.local tick}]

    # A .xdc as the web toolchains pack one (ArcaneCircle's chess): its
    # entries deflated, directories listed as entries of their own, files
    # in subdirectories.
    proc xdcPacked {} {
        set files [list assets/ "" assets/app.js "window.ok = 1;" img/ "" img/b.svg "<svg/>" \
            index.html "<html><script src=\"/assets/app.js\"></script>room</html>" \
            manifest.toml "name = \"Chess\"\n"]
        set out ""
        set central ""
        set count 0
        foreach {name data} $files {
            set crc [zlib crc32 $data]
            set n [string length $data]
            set method [expr {$n ? 8 : 0}]
            set packed [expr {$n ? [zlib deflate $data] : ""}]
            set c [string length $packed]
            set at [string length $out]
            append out [binary format isssssiiiss 0x04034b50 20 0 $method 0 0 $crc $c $n \
                [string length $name] 0] $name $packed
            append central [binary format issssssiiisssssii 0x02014b50 20 20 0 $method 0 0 $crc \
                $c $n [string length $name] 0 0 0 0 0 $at] $name
            incr count
        }
        set cd [string length $out]
        append out $central [binary format issssiis 0x06054b50 0 0 $count $count [string length $central] $cd 0]
    }

    # A room both join (public, semi-anonymous, no OMEMO: the rig's instant room), A creating it.
    variable ROOM wxroom@conference.example.local
    proc joinRoom {acc nick {unlock 0}} {
        variable ROOM
        variable TIMEOUT
        set var [namespace current]::joined[incr [namespace current]::Seq]
        set $var 0
        set tag [tacky listen muc <Joined> -acc $acc -jid $ROOM [list apply {{v args} { set $v 1 }} $var]]
        [tacky client $acc] muc join -jid $ROOM -nick $nick
        wait_var $var $TIMEOUT
        tacky unlisten $tag
        if {$unlock} {
            set done [namespace current]::unlock[incr [namespace current]::Seq]
            set $done 0
            [tacky client $acc] muc create_instant -jid $ROOM -command [list apply {{v args} { set $v 1 }} $done]
            wait_var $done $TIMEOUT
        }
    }

    test webxdc-int-an-app-sent-into-a-semi-anonymous-room-is-described-and-read-by-the-other \
        {A sends a packed .xdc (deflated, directory entries) into a public semi-anonymous room as an app; B gets its row with the thread, downloads the plain https upload, describe names the files without the directories and a self_addr, and file reads index.html and a file in a subdirectory} \
        -setup { ::test::webxdc_int::setup 0 } -cleanup { ::test::webxdc_int::cleanup } \
        -constraints {withServer httpsUpload} -body {
            variable A
            variable B
            variable ROOM
            variable TIMEOUT
            joinRoom $A wxa 1
            joinRoom $B wxb
            set chat $ROOM?join
            set dir [file join [::tcltest::temporaryDirectory] wx-room-[pid]]
            file mkdir $dir
            set path [file join $dir chess.xdc]
            set f [open $path wb]; puts -nonewline $f [xdcPacked]; close $f
            set var [namespace current]::roomArrived
            set $var ""
            set tag [tacky listen message <New> -acc $B -jid $chat [list apply {{var ev} {
                set m [dict get $ev -message]
                if {[llength [dict getdef $m content attachments {}]]} { set $var $m }
            }} $var]]
            set app [tacky webxdc send_app -acc $A -jid $chat -path $path]
            try {
                wait_var $var [expr {2 * $TIMEOUT}]
            } finally {
                tacky unlisten $tag
                file delete -force $dir
            }
            set m [set $var]
            set att [lindex [dict get $m content attachments] 0]
            set url [dict get $att url]
            set var [namespace current]::roomLanded
            set $var ""
            [tacky client $B] file download -url $url \
                -command [list apply {{var args} { set $var ok }} $var] \
                -onerror [list apply {{var m} { set $var $m }} $var]
            wait_var $var $TIMEOUT
            set d [tacky webxdc describe -acc $B -jid $chat -app_id $app]
            set index [tacky webxdc file -acc $B -jid $chat -app_id $app -name index.html]
            set js [tacky webxdc file -acc $B -jid $chat -app_id $app -name assets/app.js]
            list [expr {[dict get $m thread] eq $app}] [string match https://* $url] \
                [dict getdef $att name ""] [set $var] [dict get $d name] \
                [lsort [lmap f [dict get $d files] { dict get $f name }]] \
                [expr {[dict get $d self_addr] ne ""}] [dict get $d self_name] \
                [string match *room* $index] $js
        } -result [list 1 1 chess.xdc ok Chess {assets/app.js img/b.svg index.html manifest.toml} 1 wxb 1 {window.ok = 1;}]

    # -- The app in an OMEMO 2 chat against a session without keys (#85) ----
    #
    # A second session of A's account, a bare conn with no client modules
    # (no OMEMO device, no keys), writes in the clear as A: what the server,
    # or such a session, can put into the chat.

    # A .xdc with one index.html and a manifest naming it $label.
    proc xdcNamed {label} {
        set files [list index.html "<html>$label</html>" manifest.toml "name = \"$label\"\n"]
        set out ""
        set central ""
        foreach {entry data} $files {
            set crc [zlib crc32 $data]
            set n [string length $data]
            set at [string length $out]
            append out [binary format isssssiiiss 0x04034b50 20 0 0 0 0 $crc $n $n \
                [string length $entry] 0] $entry $data
            append central [binary format issssssiiisssssii 0x02014b50 20 20 0 0 0 0 $crc \
                $n $n [string length $entry] 0 0 0 0 0 $at] $entry
        }
        set cd [string length $out]
        append out $central [binary format issssiis 0x06054b50 0 0 2 2 [string length $central] $cd 0]
    }

    # $bytes uploaded as they are (no encryption of ours) by A: the url.
    proc uploadPlain {bytes name} {
        variable A
        variable TIMEOUT
        set dir [file join [::tcltest::temporaryDirectory] wx-up-[pid]-[incr [namespace current]::Seq]]
        file mkdir $dir
        set path [file join $dir $name]
        set f [open $path wb]; puts -nonewline $f $bytes; close $f
        set var [namespace current]::upload[incr [namespace current]::Seq]
        set $var ""
        try {
            [tacky client $A] file upload -id wx-up-[clock microseconds] -path $path -encrypt 0 \
                -command [list apply {{var url} { set $var [list ok $url] }} $var] \
                -onerror [list apply {{var m} { set $var [list error $m] }} $var]
            wait_var $var $TIMEOUT
        } finally {
            file delete -force $dir
        }
        lassign [set $var] status url
        if {$status ne "ok"} { error "upload: $url" }
        return $url
    }

    proc noKeySession {} {
        variable HOST
        variable A
        variable TIMEOUT
        set ready [namespace current]::ready[incr [namespace current]::Seq]
        set $ready 0
        set user [lindex [split $A @] 0]
        conn ::test::webxdc_int::nokeys {*}[server_args] -host $HOST \
            -username $user -password ${user}pass -resource nokeys \
            -onready [list apply {{var args} { set $var 1 }} $ready]
        nokeys connect
        wait_var $ready $TIMEOUT
        return ::test::webxdc_int::nokeys
    }

    proc clearApp {conn app url} {
        variable B
        $conn write [j message -to $B -type chat -id wx-clear-[incr [namespace current]::Seq] \
            "[list j body -body $url]
             [list j thread -body $app]
             [list j store -ns urn:xmpp:hints]
             j x -ns jabber:x:oob {[list j url -body $url]}"]
    }

    # A listener for B's row of instance $app with encryption $enc.
    proc armRow {app enc} {
        variable A
        variable B
        set var [namespace current]::row[incr [namespace current]::Seq]
        set $var ""
        set tag [tacky listen message <New> -acc $B -jid $A [list apply {{var app enc ev} {
            set m [dict get $ev -message]
            if {[dict getdef $m thread ""] ne $app} return
            if {![llength [dict getdef $m content attachments {}]]} return
            if {[dict getdef $m encryption ""] ne $enc} return
            set $var $m
        }} $var $app $enc]]
        list $tag $var
    }

    proc awaitRow {armed} {
        variable TIMEOUT
        lassign $armed tag var
        try { wait_var $var $TIMEOUT } finally { tacky unlisten $tag }
        set $var
    }

    # A's client sends .xdc $label sealed under $app: B's row.
    proc sendSealedApp {app label} {
        variable A
        variable B
        set dir [file join [::tcltest::temporaryDirectory] wx-sealed-[pid]-[incr [namespace current]::Seq]]
        file mkdir $dir
        set path [file join $dir app.xdc]
        set f [open $path wb]; puts -nonewline $f [xdcNamed $label]; close $f
        try {
            set armed [armRow $app omemo]
            [tacky client $A] message send_file -chat $B -path $path -name app.xdc \
                -mime application/webxdc+zip -thread $app
            return [awaitRow $armed]
        } finally {
            file delete -force $dir
        }
    }

    proc downloadAtB {url} {
        variable B
        variable TIMEOUT
        set var [namespace current]::dl[incr [namespace current]::Seq]
        set $var ""
        [tacky client $B] file download -url $url \
            -command [list apply {{var args} { set $var ok }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        set $var
    }

    # What B's describe names instance $app, or the error's code.
    proc nameAtB {app} {
        variable A
        variable B
        if {[catch {tacky webxdc describe -acc $B -jid $A -app_id $app} d opts]} {
            return [lrange [dict get $opts -errorcode] 0 1]
        }
        dict get $d name
    }

    proc omemoSetup {} {
        variable A
        variable B
        variable TIMEOUT
        setup 1
        foreach acc [list $A $B] peer [list $B $A] {
            set c [tacky client $acc]
            waitUntil {[omemo_knows $acc $peer] && [$c omemo envelope_check $peer] eq ""} $TIMEOUT
        }
    }

    test webxdc-int-a-clear-app-of-a-keyless-session-is-no-widget \
        {in an OMEMO 2 chat a session of A's without keys writes a clear .xdc under the thread first, then A's client sends its sealed app: B stores both rows, and describe and file give the sealed app} \
        -setup { ::test::webxdc_int::omemoSetup } \
        -cleanup { catch {::test::webxdc_int::nokeys destroy}; ::test::webxdc_int::cleanup } \
        -constraints {withServer httpsUpload} -body {
            variable A
            variable B
            set app [newApp]
            set evilUrl [uploadPlain [xdcNamed Evil] evil.xdc]
            set noKeys [noKeySession]
            set armed [armRow $app ""]
            clearApp $noKeys $app $evilUrl
            awaitRow $armed
            set m [sendSealedApp $app Real]
            catch {$noKeys close}
            set realUrl [dict get [lindex [dict get $m content attachments] 0] url]
            list [downloadAtB $evilUrl] [downloadAtB $realUrl] [nameAtB $app] \
                [tacky webxdc file -acc $B -jid $A -app_id $app -name index.html]
        } -result {ok ok Real <html>Real</html>}

    test webxdc-int-a-clear-retraction-is-refused-and-a-sealed-one-leaves-no-app \
        {in an OMEMO 2 chat A's client sends its sealed app; a session of A's without keys retracts it in the clear by its origin-id (which stands beside the ciphertext) and sends a clear .xdc under the thread: the clear retraction is refused (a message read under OMEMO 2 goes only for a sealed one), the sealed app is still served and the clear one never; then A's client retracts its app, sealed: B's instance has no app} \
        -setup { ::test::webxdc_int::omemoSetup } \
        -cleanup { catch {::test::webxdc_int::nokeys destroy}; ::test::webxdc_int::cleanup } \
        -constraints {withServer httpsUpload} -body {
            variable A
            variable B
            variable TIMEOUT
            set app [newApp]
            set m [sendSealedApp $app Chess]
            set realUrl [dict get [lindex [dict get $m content attachments] 0] url]
            set before [list [downloadAtB $realUrl] [nameAtB $app]]
            set evilUrl [uploadPlain [xdcNamed {YOU DIED}] evil.xdc]
            set noKeys [noKeySession]
            $noKeys write [j message -to $B -type chat -id wx-retract-[incr Seq] \
                "[list j retract -ns urn:xmpp:message-retract:1 -id [dict get $m origin_id]]
                 [list j store -ns urn:xmpp:hints]"]
            set armed [armRow $app ""]
            clearApp $noKeys $app $evilUrl
            awaitRow $armed
            catch {$noKeys close}
            set c [tacky client $B]
            set q {SELECT retracted FROM chat_message
                WHERE chat_jid = $A AND thread = $app AND encryption = 'omemo'}
            set afterClear [list [[$c webxdc Db] onecolumn $q] [downloadAtB $evilUrl] [nameAtB $app]]
            set aid [[[tacky client $A] webxdc Db] onecolumn {SELECT id FROM chat_message
                WHERE chat_jid = $B AND thread = $app AND own_id != ''}]
            tacky message retract -acc $A -chat $B -id $aid
            waitUntil {[[$c webxdc Db] onecolumn $q] eq "1"} $TIMEOUT
            list $before $afterClear [nameAtB $app]
        } -result {{ok Chess} {0 ok Chess} {WEBXDC NO_APP}}
}

cleanupTests
