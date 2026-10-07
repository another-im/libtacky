# The directory role's component link: reported down until the XEP-0114
# handshake with the Tcl fake peer is done, up after it.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client
package require tacky::fakepeer

set ::dir people.test

proc dl_until {script {timeout 5000}} {
    set end [expr {[clock milliseconds] + $timeout}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { return 0 }
        set ::_dl_tick 0
        after 20 {set ::_dl_tick 1}
        vwait ::_dl_tick
    }
    return 1
}

proc dl_lookup {url out command} {
    after 0 [list {*}$command tok [dict create status ok code 404]]
}

proc dl_setup {secret} {
    proc ::tacky {args} {}
    set ::dlDir [file join [temporaryDirectory] dirlink-[pid]]
    file delete -force $::dlDir
    file mkdir $::dlDir
    fakepeer create ::peer -domain $::dir -component-secret hunter2
    jlog configure -logproc {apply {{msg} {}}}
    tacky_type create ::tacky::backend -media-backend remote -transient 1 \
        -config-dir $::dlDir -data-dir $::dlDir -cache-dir $::dlDir \
        -directory [list domain $::dir host 127.0.0.1 port [peer port] secret $secret \
            broker http://broker.test:8080 token t0ken rate 3 lookup dl_lookup]
}
proc dl_cleanup {} {
    catch {::tacky::backend destroy}
    catch {rename ::tacky {}}
    catch {peer destroy}
    catch {file delete -force $::dlDir}
    jlog configure -logproc ""
}

test dirlink-1.1 {the directory reports its link up once the component handshake is done} \
    -setup {dl_setup hunter2} -cleanup dl_cleanup -body {
        list [tacky::backend directory connected] [dl_until {[tacky::backend directory connected]}] \
            [expr {[peer wait ready 0] ne ""}]
    } -result {0 1 1}

test dirlink-1.2 {a directory whose secret the server refuses never reports its link up} \
    -setup {dl_setup wrong} -cleanup dl_cleanup -body {
        dl_until {[tacky::backend directory connected]} 500
    } -result {0}

# The one failure the session reports as final under -autoreconnect 1 is a
# reconnect it cannot schedule (the Rust session's no_timer until 2026-10-07: "cannot schedule the
# reconnect"); every other one it retries. No socket brings that about, so
# the session is the stand-in (mock_session.tcl) and the event is handed to
# the directory's link as the core would.
test dirlink-1.3 {a link the session gives up on is logged as the directory's, with the session's reason} \
    -setup {
        package require tacky::mocksession
        mocksession::install
        set ::dlLog {}
        jlog configure -logproc {apply {{msg} {lappend ::dlLog $msg}}}
        set d [tacky_directory create ::dlDirectory -domain $::dir -port 5347 -secret hunter2 \
            -lookup dl_lookup -spool [file join [temporaryDirectory] dirlink-spool-[pid]]]
        $d start
    } -cleanup {
        catch {$d destroy}
        mocksession::uninstall
        catch {file delete -force [file join [temporaryDirectory] dirlink-spool-[pid]]}
        jlog configure -logproc ""
    } -body {
        mocksession::event [mocksession::last] \
            {type disconnected reason {cannot schedule the reconnect: no threads}}
        list [$d connected] [lsearch -all -inline -glob $::dlLog \
            "*directory people.test: cannot schedule the reconnect: no threads*"]
    } -result {0 {{-obj ::dlDirectory -level warning -text {directory people.test: cannot schedule the reconnect: no threads}}}}
