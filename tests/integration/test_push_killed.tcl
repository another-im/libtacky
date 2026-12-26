# A phone's client killed with its main tier open, and what a push finds:
# the locked process the push starts tells what came since, once, and nothing
# the open one had told; so does the next, and the unlock tells none of it
# again. The phone is a process of its own (killed_phone.tcl), killed by
# SIGKILL. On any server: with its own push module (XMPP_APUSH=1) or stock.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::push

namespace eval ::test::push_wakes {
    # What the phone's processes said, {process line} each, and the running
    # one's channel.
    variable Said {}
    variable Phone ""
    variable PhoneN 0

    proc phoneSays {ch n} {
        variable Said
        if {[gets $ch line] >= 0} {
            lappend Said [list $n $line]
            logLine .phone [list [clock milliseconds] $n $line]
        } elseif {[eof $ch]} { fileevent $ch readable {} }
        set [namespace current]::tick 1
    }
    # The lines of the running process that begin with WHAT, without it.
    proc said {what} {
        variable Said
        variable PhoneN
        lmap s $Said {
            if {[lindex $s 0] != $PhoneN || ![string match "$what *" "[lindex $s 1] "]} continue
            string range [lindex $s 1] [string length $what]+1 end
        }
    }
    proc phoneStart {dir how args} {
        variable Phone
        variable PhoneN
        set Phone [open "|[list [info nameofexecutable] [file join [file dirname [file normalize [info script]]] killed_phone.tcl] \
            $::auto_path $dir $how {*}$args 2>@ stderr]" r+]
        fconfigure $Phone -blocking 0 -buffering line -encoding utf-8
        fileevent $Phone readable [list [namespace current]::phoneSays $Phone [incr PhoneN]]
        if {![waitFor {[llength [said ready]]} 90000]} { error "the $how phone did not come up: [said failed:]" }
    }
    proc phoneKill {} {
        variable Phone
        if {$Phone eq ""} return
        foreach p [pid $Phone] { catch {exec kill -9 $p} }
        catch {close $Phone}
        set Phone ""
    }
    # The last phone of a case signs out. A session killed and held keeps its
    # registration on Prosody's own push module (mod_cloud_notify) whatever
    # another session takes back: its disable forgets it for the account and
    # for the session that asks, and the held one goes on being pushed for.
    proc phoneLeave {} {
        variable Phone
        if {$Phone eq ""} return
        catch { puts $Phone bye; waitFor {[llength [said gone]]} 30000 }
        phoneKill
    }
    proc writeTo {id} {
        variable ROMEO
        [juliet] write [j message -to $ROMEO -type chat -id $id {
            j body -body "line $id"
            j origin-id -ns urn:xmpp:sid:0 -id $id
        }]
    }

    # The first of the suite: a phone killed by a case before it is a session
    # held for minutes, which would take what is to come to no session at all.
    test push-killed-offline-store-not-told-again {messages that came while he had no session at all, then filed by the open app from the archive, a last one told by it, the app killed; another comes: the locked process tells that one alone, whatever the server kept for him besides the archive} \
        -constraints withServer -setup {
            variable Publishes {}
            set dir [file tempdir tacky-killed]
            componentUp
            server_tacky
            up $JULIET
            [juliet] omemo set_enabled -jid $ROMEO -value 0
        } -body {
            set tag [clock seconds]
            foreach n {1 2 3} { writeTo gone$n-$tag }
            settle 2000
            phoneStart $dir new 0
            writeTo k1-$tag
            waitFor {[llength [said told]] >= 1}
            settle 7000
            set out [list [said ready] [said told]]
            phoneKill
            settle 1000
            set Publishes {}
            writeTo k2-$tag
            lappend out [waitFor {[llength $Publishes]} 90000]
            phoneStart $dir locked
            settle 5000
            lappend out [said ready] [said given]
            phoneKill
            phoneStart $dir open
            settle 5000
            puts $Phone rows
            waitFor {[llength [said rows]]}
            lappend out [said told] [lsearch -all -inline [lindex [said rows] 0] "line *-$tag"]
            string map [list -$tag ""] $out
        } -cleanup {
            phoneLeave
            up $ROMEO
            push_forget $ROMEO $::test::server::COMPONENT_DOMAIN killed1
            catch {server_tacky_destroy}
            catch {tacky::xmpp::component destroy $C}
            set C ""
            file delete -force $dir
        } -result {full k1 1 call k2 {} {{line gone1} {line gone2} {line gone3} {line k1} {line k2}}}

    test push-killed-open-tells-each-message-once {two messages told by the open app, the app killed; a third comes: its push starts a locked process, which tells the third alone; killed too, a fourth: the next tells the fourth alone; the unlock rings for none, and holds each once} \
        -constraints withServer -setup {
            variable Publishes {}
            set dir [file tempdir tacky-killed]
            componentUp
            server_tacky
            up $JULIET
            [juliet] omemo set_enabled -jid $ROMEO -value 0
        } -body {
            set tag [clock seconds]
            phoneStart $dir new
            foreach n {1 2} { writeTo k$n-$tag }
            waitFor {[llength [said told]] >= 2}
            # Past the bound of what is written for the locked tier (client.tcl
            # CALL_KEEP_MS).
            settle 7000
            set out [list [said ready] [said told]]
            foreach n {3 4} {
                phoneKill
                settle 1000
                set Publishes {}
                writeTo k$n-$tag
                # (MongooseIM pushes once it ends the held session, a minute.)
                lappend out [waitFor {[llength $Publishes]} 90000]
                phoneStart $dir locked
                settle 5000
                lappend out [said ready] [said given]
            }
            phoneKill
            phoneStart $dir open
            settle 5000
            puts $Phone rows
            waitFor {[llength [said rows]]}
            lappend out [said ready] [said told] \
                [lsearch -all -inline [lindex [said rows] 0] "line k*-$tag"]
            string map [list -$tag ""] $out
        } -cleanup {
            phoneLeave
            # The registration outlives the phone, and the next suite's
            # pushes would go to it too.
            up $ROMEO
            push_forget $ROMEO $::test::server::COMPONENT_DOMAIN killed1
            catch {server_tacky_destroy}
            catch {tacky::xmpp::component destroy $C}
            set C ""
            file delete -force $dir
        } -result {full {k1 k2} 1 call k3 1 call k4 full {} {{line k1} {line k2} {line k3} {line k4}}}
}

cleanupTests
