# The phone of test_push_killed.tcl, a process of its own so that it can be
# killed as a system kills an app: no word, no close, nothing written after.
# It says on stdout what its host hears, a line each, and lives until it is
# killed.
#   killed_phone.tcl AUTO_PATH DIR new|open|locked ?MARGIN_US?
# new: the account made and the store encrypted, its two keys in DIR/keys;
# open: both tiers opened, as after a person unlocked the phone; locked: the
# call tier alone, as a push starts it.
lassign $argv auto_path dir how margin
# (tcltest takes them for its own)
set argv {}
package require tcltest
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
fconfigure stdout -buffering line -encoding utf-8

set A pushromeo@example.local
set J pushjuliet@example.local
proc until {script ms} {
    set end [expr {[clock milliseconds] + $ms}]
    while {![uplevel #0 [list expr $script]]} {
        if {[clock milliseconds] > $end} { puts "failed: $script"; exit 1 }
        after 50 {set ::tick 1}
        vwait ::tick
    }
}
proc heard {what ev} {
    # (a room's or a chat's end of a sync says nothing of the account's)
    if {$what eq "walked"} {
        if {[dict getdef $ev -jid ""] eq ""} { puts walked; set ::walked 1 }
        return
    }
    puts "$what [dict getdef $ev -id ""]"
}

# What the open app writes for the locked one of the messages it holds reaches
# five minutes back from the last; MARGIN_US instead, so that a suite need not
# wait for older ones.
if {$margin ne ""} { set ::tacky_client::CALL_WALK_MARGIN_US $margin }
foreach d {data cache} { file mkdir [file join $dir $d] }
tacky_init -transient 0 -config-dir $dir -data-dir [file join $dir data] -cache-dir [file join $dir cache] \
    -media-backend remote {*}[server_args backend]
interp alias {} backend {} [set [info object namespace ::tacky]::Backend]
set walked 0
foreach {mod event what} {notify <Notify> told notify <Sealed> given message <CatchupDone> walked} {
    tacky listen $mod $event -acc $A [list heard $what]
}
set keys [file join $dir keys]
if {$how eq "new"} {
    foreach {k v} {messages_from_strangers 1 notify_delay_ms 0 notify_grace_ms 0} { tacky setting set -key $k -value $v }
    tacky account add -acc $A -password pushromeopass -domain example.local -username pushromeo
    lassign [list [::tacky::core::keyring::random 32] [::tacky::core::keyring::random 32]] K1 K2
    backend storage encrypt -passphrase hunter2
    backend storage split -passphrase hunter2 -mainKey $K2
    backend storage set_device_key -key $K1 -mainKey $K2
    set f [open $keys w]
    puts $f [list [binary encode hex $K1] [binary encode hex $K2]]
    close $f
    tacky account enable -acc $A
    until {$walked && [[tacky client $A] push supported] ne "unknown"} 60000
    set c [tacky client $A]
    $c omemo set_enabled -jid $J -value 0
    if {[info exists ::env(XMPP_APUSH)] && $::env(XMPP_APUSH) eq "1"} {
        # As the Android app does at its own server's push.<domain>.
        $c push set_target -serviceJid $::test::server::COMPONENT_DOMAIN -node killed1 -sealedMentions 1 \
            -options [list pushModule fcm apushEncryptionPublicKey [$c push encryption_public_key_base64] \
                apushCalls also apushRead 1]
    } else {
        # And as it does on a server that is not ours.
        $c push set_public_target -serviceJid $::test::server::COMPONENT_DOMAIN -node killed1 -module fcm \
            -onerror {apply {{e} { puts "failed: $e" }}}
    }
    until {[lsearch -glob [$c push target_states] "*node killed1*state registered*"] >= 0} 20000
} else {
    set f [open $keys]
    lassign [lmap k [gets $f] { binary decode hex $k }] K1 K2
    close $f
    backend storage unlock -key $K1 {*}[if {$how eq "open"} { list -mainKey $K2 }]
    until {$walked} 60000
}
puts "ready [[tacky client $A] tier]"
# Asked by a line on stdin: `rows`, what it holds of the chat; `bye`, the
# account signed out as a person does it, its registration taken back by the
# session that made it, and the stream closed.
fileevent stdin readable {
    if {[gets stdin line] < 0} {
        if {[eof stdin]} { exit }
    } elseif {$line eq "bye"} {
        fileevent stdin readable {}
        push_forget $A $::test::server::COMPONENT_DOMAIN killed1
        tacky account disable -acc $A
        after 1000 { puts gone; exit }
    } else {
        puts "rows [lmap r [[tacky client $A] message messagestore rows $J] { dict get $r body }]"
    }
}
vwait forever
