# live.tcl -- the upgrade on a real server (a rig of tests/servers/), one
# phase per call, each in the tree whose library it runs:
#
#   tclsh9.0 /upgrade/live.tcl old   DIR   the OLD tree: juliet's persistent
#        installation in DIR signs in, writes to the OMEMO bot and to romeo,
#        mutes and pins romeo, leaves a manifest, signs off
#   tclsh9.0 /upgrade/live.tcl away  DIR   any tree: romeo (transient) writes
#        to juliet while she is away
#   tclsh9.0 /upgrade/live.tcl new   DIR   the NEW tree on the same DIR:
#        catches up, compares, OMEMO with the bot both ways again
#   tclsh9.0 /upgrade/live.tcl fresh DIR   the NEW tree: a second device of
#        juliet, transient, beside the upgraded one
#
# The rig's environment (XMPP_PORT, SPOOF_SSL_CERT, XMPP_CONNECT_HOST,
# OMEMO_BOT_DUAL_JID) comes through tests/servers/in_image.sh.
source [file join [file dirname [info script]] common.tcl]
source [file join [file dirname [info script]] snapshot.tcl]

lassign $::UPG_ARGV PHASE DIR
set ::JUL juliet@example.local
set ::ROM romeo@example.local
set ::BOT [expr {[info exists env(OMEMO_BOT_DUAL_JID)] ? $env(OMEMO_BOT_DUAL_JID) : "bot-dual@example.local"}]
set ::ACCS [list $::JUL]
set ::VERSION [expr {[info exists env(LIBTACKY_DESCRIBE)] ? $env(LIBTACKY_DESCRIBE) : "?"}]
set ::NFAIL 0
set ::OUT [open [file join $DIR live-$PHASE.txt] w]
fconfigure $::OUT -encoding utf-8 -buffering line
puts $::OUT "# live $PHASE by $::VERSION"
proc res {status name {expected ""} {seen ""} {sev ""}} {
    set line "$status $name"
    if {$status ne "PASS"} {
        if {$sev ne ""} { append line " \[$sev\]" }
        append line "\n    expected: $expected\n    seen:     $seen"
    }
    if {$status eq "FAIL"} { incr ::NFAIL }
    puts $line; puts $::OUT $line
}
proc check {name expected seen {sev Medium}} {
    if {$expected eq $seen} { res PASS $name } else { res FAIL $name $expected $seen $sev }
}
# Nothing is answered in-process here: the server is real.
proc srv_answer_all {} { return 0 }
proc wait_ms {ms} { after $ms {set ::_upg_tick 1}; vwait ::_upg_tick }

proc server_args {} {
    set a {}
    if {[info exists ::env(SPOOF_SSL_CERT)] && $::env(SPOOF_SSL_CERT) ne ""} { lappend a -tls-ca $::env(SPOOF_SSL_CERT) }
    if {[info exists ::env(XMPP_CONNECT_HOST)] && $::env(XMPP_CONNECT_HOST) ne ""} { lappend a -connect-host $::env(XMPP_CONNECT_HOST) }
    if {[info exists ::env(XMPP_PORT)] && $::env(XMPP_PORT) ne "" && $::env(XMPP_PORT) != 5222} { lappend a -connect-port $::env(XMPP_PORT) }
    return $a
}

set ::EV {}
proc boot {dir transient} {
    if {$transient} {
        tacky_driver create ::tacky -media-backend remote {*}[server_args]
    } else {
        foreach d {config data cache} { file mkdir [file join $dir $d] }
        tacky_driver create ::tacky -media-backend remote -transient 0 {*}[server_args] \
            -config-dir [file join $dir config] -data-dir [file join $dir data] \
            -cache-dir [file join $dir cache]
    }
    oo::objdefine ::tacky method emit {module event args} {
        lappend ::EV [list $module $event {*}$args]
        next $module $event {*}$args
    }
}

proc connected {acc} {
    expr {![catch {[client_of $acc] conn state} s] && $s eq "connected"}
}
proc await_up {acc {ms 60000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![connected $acc]} {
        if {[clock milliseconds] > $end} { return 0 }
        wait_ms 200
    }
    # the catch-up and the PEP reads
    wait_ms 8000
    return 1
}
proc history_of {acc chat {n 200}} {
    lindex [try_call message history -acc $acc -chat $chat -limit $n] 1
}
proc bodies {acc chat} {
    lmap m [history_of $acc $chat] { dict getdef [dict getdef $m content {}] body "" }
}
proc await_body {acc chat pattern {ms 30000}} {
    set end [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $end} {
        foreach m [history_of $acc $chat 20] {
            if {[string match $pattern [dict getdef [dict getdef $m content {}] body ""]]
                    && ![dict get $m is_outgoing]} { return $m }
        }
        wait_ms 300
    }
    return ""
}
proc bot_round {acc text} {
    catch {acall omemo set_enabled -acc $acc -jid $::BOT -value 1}
    if {[catch {acall message send -acc $acc -chat $::BOT -body $text} e]} { return "send failed: $e" }
    set m [await_body $acc $::BOT *$text*]
    if {$m eq ""} { return "no answer" }
    list [dict get $m encryption] [dict getdef $m omemo_profiles ""]
}

proc eff {acc k} {
    lassign [try_call setting privacy_status -acc $acc] st r
    if {$st ne "OK"} { return "ERR $r" }
    set v [dict getdef [dict get $r values] $k absent]
    if {[catch {expr {$v ? 1 : 0}} b]} { return $v }
    return $b
}
proc snap_omemo_live {} {
    set d [dict create own_fingerprint [lindex [try_call omemo own_fingerprint -acc $::JUL] 1]]
    set tl [lindex [try_call omemo trust_list -acc $::JUL -jid $::BOT] 1]
    dict set d bot [lsort -index 1 [lmap x $tl { dict filter $x key device fingerprint trust verified }]]
    return $d
}

switch -- $PHASE {
    old {
        boot $DIR 0
        tacky storage encrypt -passphrase $::PASS
        tacky storage set_device_key -key [string repeat 1 32]
        tacky storage split -passphrase $::PASS -mainKey [string repeat 2 32]
        foreach k $::PRIVACY_KEYS { tacky setting set -key $k -value 0 }
        tacky account add -acc $::JUL -password julietpass
        tacky account enable -acc $::JUL
        check live-old-signs-in 1 [await_up $::JUL] High
        catch {acall roster add -acc $::JUL -jid $::ROM -name Romeo}
        set r [bot_round $::JUL "before the upgrade"]
        res INFO live-old-bot-round "" $r
        acall message send -acc $::JUL -chat $::ROM -body "romeo, from the old version"
        catch {acall chats mute -acc $::JUL -jid $::ROM -until never}
        catch {acall chatlist pin -acc $::JUL -jid $::ROM}
        wait_ms 3000
        set m [dict create version $::VERSION \
            rom [bodies $::JUL $::ROM] bot [bodies $::JUL $::BOT] \
            omemo [snap_omemo_live] chatlist [snap_chatlist $::JUL] \
            device [lindex [try_call omemo device_id -acc $::JUL] 1]]
        write_manifest $DIR $m live-manifest.tcl
    }
    away {
        boot $DIR 1
        tacky account add -acc $::ROM -password romeopass
        tacky account enable -acc $::ROM
        check live-away-romeo-signs-in 1 [await_up $::ROM] High
        foreach i {1 2 3} {
            acall message send -acc $::ROM -chat $::JUL -body "while you were away $i"
        }
        wait_ms 3000
    }
    new - second {
        set old [read_manifest $DIR live-manifest.tcl]
        boot $DIR 0
        check live-new-locked locked [tacky storage status] High
        catch {tacky storage unlock -key [string repeat 1 32] -mainKey [string repeat 2 32]} e
        check live-new-unlocked unlocked [tacky storage status] High
        foreach k $::PRIVACY_KEYS {
            check live-new-$k-before-sync 0 [tacky_privacy_value [client_of $::JUL] $k] High
            check live-new-$k-effective-before-sync 0 [eff $::JUL $k] High
        }
        catch {[client_of $::JUL] configure -enabled 1}
        check live-new-signs-in 1 [await_up $::JUL] High
        set rom [bodies $::JUL $::ROM]
        foreach b [dict get $old rom] {
            check "live-new-kept: $b" 1 [expr {[llength [lsearch -all -exact $rom $b]] == 1}] High
        }
        foreach i {1 2 3} {
            check "live-new-caught-up-once: away $i" 1 \
                [llength [lsearch -all -exact $rom "while you were away $i"]] High
        }
        check live-new-bot-history-kept [dict get $old bot] \
            [lrange [bodies $::JUL $::BOT] 0 [expr {[llength [dict get $old bot]] - 1}]] High
        check live-new-device-id [dict get $old device] [lindex [try_call omemo device_id -acc $::JUL] 1] High
        set o [snap_omemo_live]
        check live-new-omemo-identity [dict get $old omemo own_fingerprint] [dict get $o own_fingerprint] High
        check live-new-bot-trust [dict get $old omemo bot] [dict get $o bot] High
        res INFO live-new-bot-round "" [bot_round $::JUL "after the upgrade $PHASE"]
        set cl [snap_chatlist $::JUL]
        foreach e [lindex $cl 1] {
            if {[dict get $e jid] eq $::ROM} {
                check live-new-romeo-muted never [dict get $e muted_until] Medium
                check live-new-romeo-pinned 1 [dict get $e pinned] Medium
            }
        }
        foreach k $::PRIVACY_KEYS {
            check live-new-$k-after-sync 0 [tacky_privacy_value [client_of $::JUL] $k] High
            check live-new-$k-effective-after-sync 0 [eff $::JUL $k] High
        }
        foreach t {mute chatpins privacy omemo-chats omemo-trust} {
            catch {res INFO live-new-sync-moved-$t "" [[client_of $::JUL] setting get -key sync_moved:$t]}
        }
    }
    fresh {
        boot $DIR 1
        tacky account add -acc $::JUL -password julietpass
        tacky account enable -acc $::JUL
        check live-fresh-signs-in 1 [await_up $::JUL 60000] High
        set end [expr {[clock milliseconds] + 60000}]
        while {[clock milliseconds] < $end} {
            set rom [bodies $::JUL $::ROM]
            if {[lsearch -exact $rom "while you were away 3"] >= 0} break
            wait_ms 1000
        }
        set rom [bodies $::JUL $::ROM]
        res INFO live-fresh-romeo-bodies "" $rom
        res INFO live-fresh-blocked "" [lmap e $::EV { if {[lindex $e 1] ne "<Blocked>"} continue; set e }]
        # romeo's messages went under OMEMO to the devices juliet had then:
        # a device made later reads them only through history/0 once
        # verified; here it must at least account for all three, once.
        set seen 0
        foreach i {1 2 3} { incr seen [llength [lsearch -all -exact $rom "while you were away $i"]] }
        if {$seen < 3} {
            foreach b $rom { if {[regexp {^(\d+) encrypted messages? cannot be read} $b -> n]} { incr seen $n } }
        }
        check live-fresh-accounts-for-the-away-messages-once 3 $seen Medium
        foreach e [lindex [snap_chatlist $::JUL] 1] {
            if {[dict get $e jid] eq $::ROM} {
                res INFO live-fresh-romeo-row "" $e
            }
        }
        res INFO live-fresh-own-devices "" [try_call omemo own_devices -acc $::JUL]
    }
}

res INFO summary "" "$::NFAIL failed"
close $::OUT
catch {tacky destroy}
exit 0
