# The directory role's component link: reported down until the XEP-0114
# handshake with the Tcl fake peer is done, up after it.
package require tcltest
namespace import ::tcltest::*
package require taco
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
    taco_type create ::taco -media-backend datachannel -transient 1 \
        -config-dir $::dlDir -data-dir $::dlDir -cache-dir $::dlDir \
        -directory [list domain $::dir host 127.0.0.1 port [peer port] secret $secret \
            broker http://broker.test:8080 token t0ken rate 3 lookup dl_lookup]
}
proc dl_cleanup {} {
    catch {taco destroy}
    catch {rename ::tacky {}}
    catch {peer destroy}
    catch {file delete -force $::dlDir}
    jlog configure -logproc ""
}

test dirlink-1.1 {the directory reports its link up once the component handshake is done} \
    -setup {dl_setup hunter2} -cleanup dl_cleanup -body {
        list [taco directory connected] [dl_until {[taco directory connected]}] \
            [expr {[peer wait ready 0] ne ""}]
    } -result {0 1 1}

test dirlink-1.2 {a directory whose secret the server refuses never reports its link up} \
    -setup {dl_setup wrong} -cleanup dl_cleanup -body {
        dl_until {[taco directory connected]} 500
    } -result {0}
