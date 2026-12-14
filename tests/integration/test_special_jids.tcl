# Contacts with special characters against a real server (the report of
# 2026-11-25: a roster item 'username@jabber.fr ' the client could neither
# show nor remove): roster add of XEP-0106-escaped, Cyrillic, upper-case
# and IDN contacts with names holding markup, RTL, zero-width characters
# and a newline; what the server pushes back is what the store keeps, the
# next session's fetch reads the same and logs nothing about them, and
# remove takes each away again. The contacts are no accounts: the server
# keeps their roster items all the same.
#
# specialjid is an account no other suite signs in to.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::specialjid {
    variable HOST example.local
    variable A specialjid@example.local
    variable TIMEOUT 30000
    # The contacts as the host types them, each with its name.
    variable CONTACTS [list \
        {john\20doe@example.local}      {<b>John</b> & "Doe"} \
        {o\27brien@example.local}       "O'Brien ‮evil‬" \
        {bob\40example.org@example.local} "zero​width" \
        {at\26t@example.local}          "AT&T <sales>" \
        ИВАН@EXAMPLE.LOCAL              "Иван Петров" \
        李小龍@example.local              "زید الأحمد" \
        user@XN--BCHER-KVA.example      {<img src=x onerror=alert(1)>}]
    # Every warning or error the library logged: {level text}.
    variable logs {}

    proc settle {ms} {
        set v ::test::specialjid::_tick
        set $v 0
        after $ms [list set $v 1]
        vwait $v
    }
    proc until {script ms} {
        set end [expr {[clock milliseconds] + $ms}]
        while {![uplevel 1 [list expr $script]]} {
            if {[clock milliseconds] > $end} { return 0 }
            settle 50
        }
        return 1
    }
    proc roster {} {
        variable A
        set out [dict create]
        foreach it [tacky roster get -acc $A] {
            dict set out [dict get $it jid] [dict get $it name]
        }
        return $out
    }
    proc want {} {
        variable CONTACTS
        set out [dict create]
        foreach {j n} $CONTACTS { dict set out [jid norm $j] $n }
        return $out
    }
    proc same {a b} {
        if {[dict size $a] != [dict size $b]} { return 0 }
        dict for {k v} $a {
            if {![dict exists $b $k] || [dict get $b $k] ne $v} { return 0 }
        }
        return 1
    }
    # What tells roster $a from $b: {jid ours theirs} per difference, the
    # names in a readable form (U+XXXX for anything outside printable ASCII).
    proc diff {a b} {
        set out {}
        foreach k [lsort -unique [concat [dict keys $a] [dict keys $b]]] {
            set x [expr {[dict exists $a $k] ? [shown [dict get $a $k]] : "MISSING"}]
            set y [expr {[dict exists $b $k] ? [shown [dict get $b $k]] : "MISSING"}]
            if {$x ne $y} { lappend out [list [shown $k] $x $y] }
        }
        return $out
    }
    proc shown {s} {
        set out ""
        foreach c [split $s ""] {
            scan $c %c n
            append out [expr {$n >= 0x20 && $n < 0x7f ? $c : [format U+%04X $n]}]
        }
        return $out
    }
    proc noise {pattern} {
        variable logs
        lmap r $logs {
            if {![string match $pattern [lindex $r 1]]} continue
            set r
        }
    }
    proc connect {} {
        variable A
        variable TIMEOUT
        tacky account enable -acc $A
        wait_events [list [list message <CatchupDone> -acc $A -jid ""]] $TIMEOUT
    }

    proc setup {} {
        variable A
        variable HOST
        variable logs
        set logs {}
        server_tacky
        jlog configure -logproc {apply {{o} {
            if {[dict getdef $o -level ""] in {warning error}} {
                lappend ::test::specialjid::logs [list [dict get $o -level] [dict getdef $o -text ""]]
            }
        }}}
        tacky account add -acc $A -password specialjidpass -domain $HOST -username specialjid
        connect
    }

    proc cleanup {} {
        variable A
        variable CONTACTS
        foreach {j n} $CONTACTS { catch {tacky roster remove -acc $A -jid $j} }
        catch {until {[dict size [roster]] == 0} 5000}
        catch {jlog configure -logproc ""}
        catch {server_tacky_destroy}
        catch {tacky destroy}
    }
}

test special-jids-roster-add-push-fetch-remove \
    {unusual contacts added with unusual names come back from the server under their norm JIDs with their names as given, a new session's fetch reads the same and logs nothing about them, and remove takes each away} \
    -constraints withServer \
    -setup ::test::specialjid::setup -cleanup ::test::specialjid::cleanup -body {
        namespace upvar ::test::specialjid A A CONTACTS CONTACTS TIMEOUT TIMEOUT logs logs
        set want [::test::specialjid::want]
        foreach {j n} $CONTACTS {
            tacky roster add -acc $A -jid $j -name $n
        }
        ::test::specialjid::until {[::test::specialjid::same [::test::specialjid::roster] $want]} $TIMEOUT
        set pushed [::test::specialjid::diff [::test::specialjid::roster] $want]
        # A new session: the server's roster again (a versioned fetch may
        # answer "nothing changed", which keeps the stored rows).
        tacky account disable -acc $A
        set logs {}
        ::test::specialjid::connect
        set afterLogin [::test::specialjid::diff [::test::specialjid::roster] $want]
        set ignored [llength [::test::specialjid::noise {Ignoring*}]]
        foreach {j n} $CONTACTS { tacky roster remove -acc $A -jid $j }
        set removed [::test::specialjid::until {[dict size [::test::specialjid::roster]] == 0} $TIMEOUT]
        list $pushed $afterLogin $ignored $removed
    } -result {{} {} 0 1}

# A name's newline goes out as &#xa; (tests/client/test_special_jids.tcl);
# Prosody's serialiser (util.stanza) writes it back raw in the push and
# the fetch, and a conforming parser reads a raw newline in an attribute
# as a space (XML 1.0 3.3.3): there the name comes back "two lines".
# Recorded per server: a fix would be Prosody's.
test special-jids-roster-name-with-newline \
    {a roster name with a newline comes back with it from ejabberd, and with a space in its place from Prosody, MongooseIM and Openfire} \
    -constraints withServer \
    -setup ::test::specialjid::setup -cleanup {
        catch {tacky roster remove -acc $::test::specialjid::A -jid nl@example.local}
        ::test::specialjid::cleanup
    } -body {
        namespace upvar ::test::specialjid A A TIMEOUT TIMEOUT
        tacky roster add -acc $A -jid nl@example.local -name "two\nlines"
        ::test::specialjid::until {[dict exists [::test::specialjid::roster] nl@example.local]} $TIMEOUT
        set name [dict getdef [::test::specialjid::roster] nl@example.local MISSING]
        expr {$name eq ($::env(TACKY_SERVER) eq "ejabberd" ? "two\nlines" : "two lines")}
    } -result 1

test special-jids-invalid-jids-never-leave {roster add, subscribe and message send to the reported 'username@jabber.fr ' and to '@example.local' are refused by the library, and a new session's roster holds nothing of them} \
    -constraints withServer \
    -setup ::test::specialjid::setup -cleanup ::test::specialjid::cleanup -body {
        namespace upvar ::test::specialjid A A
        set codes {}
        foreach j [list "username@jabber.fr " "@example.local"] {
            lappend codes [catch {tacky roster add -acc $A -jid $j}] \
                [catch {tacky roster subscribe -acc $A -jid $j}] \
                [catch {tacky message send -acc $A -chat $j -body hi}]
        }
        ::test::specialjid::settle 1000
        tacky account disable -acc $A
        ::test::specialjid::connect
        list $codes [dict size [::test::specialjid::roster]]
    } -result {{1 1 1 1 1 1} 0}

cleanupTests
