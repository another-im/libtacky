# The push module (push.tcl) against a random host, link and server: each
# seed is a run of set_target, set_public_target, remove_target, mutes,
# answers late, lost or refused, outages resumed or not, account disable
# and enable, account remove and the tier switch (client.tcl HandOver), on
# the virtual clock. Then the link stays up, the server answers everything,
# and what it holds must be what the host asked for: every declared target
# enabled with its fields and muted chats, nothing else enabled, nothing
# left over in the module, no target told as refused but one refused for good.
#
# The host of the test keeps one rule a real one must: having replaced a
# node (-replaces OLD) it does not declare OLD again while the replacing
# registration is still out, whose answer removes OLD.
#
# Environment: PUSH_FUZZ_FROM (first seed, 1), PUSH_FUZZ_N (seeds, 60: about
# 5 s), PUSH_FUZZ_STEPS (steps a seed, 40), PUSH_FUZZ_TRACE=1 (print each
# failing seed's steps).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::test::pushfuzz {
    variable BARE user@test.example.com
    variable PUSHNS urn:xmpp:push:0
    variable APUSH https://ns.another.im/push/apush/0
    variable TIGASE tigase:push:filter:muted:0
    variable OWN own.example.org
    variable PUB push.another.im
    variable KEY {apushEncryptionPublicKey K}
    foreach {name default} {FROM 1 N 60 STEPS 40 TRACE 0} {
        variable $name [expr {[info exists ::env(PUSH_FUZZ_$name)] ? $::env(PUSH_FUZZ_$name) : $default}]
    }

    # the generator, the link, the server and the host
    variable S 0
    variable trace {}
    variable up 1
    variable tier full
    # requests on the wire not served yet; answers on their way, with their
    # requests; what the server has enabled: key -> fields; its features;
    # the App Server's secret; how many withdrawn requests were looked at
    variable wire {}
    variable answers {}
    variable srv {}
    # ejabberd's one flag a session: any enable sets it, any disable takes
    # it away, whichever node
    variable woken 0
    variable feats {}
    variable secret 1
    variable withdrawnSeen 0
    # the server's last word on a key's enable was a refusal for good
    variable forbidden {}
    # what the host wants: key -> 1; replacing registrations out: call ->
    # the old key; its muted chats
    variable intent {}
    variable replacing {}
    variable calls 0
    variable mutes {}

    proc rnd {n} {
        variable S
        set S [expr {($S * 1103515245 + 12345) & 0x7fffffff}]
        expr {($S >> 12) % $n}
    }
    proc pick {l} { lindex $l [rnd [llength $l]] }
    proc say {text} { variable trace; lappend trace $text }
    proc var {name} { set [info object namespace ::fz.push]::$name }
    proc show {key} { string map {\x1f /} $key }

    proc owner {args} { ::tacky {*}$args }

    # A client of the account in TIER over the two stores, adopting HANDOVER
    # when given, connected afresh when not.
    proc build {newTier {handover ""}} {
        variable tier $newTier
        variable BARE
        variable withdrawnSeen
        set args {}
        if {$tier eq "full"} { lappend args -store ::fz_store }
        if {$handover ne ""} { lappend args -adopt $handover }
        tacky_client ::fz -host test.example.com -port 5222 -username user -password pass \
            -resource res -tier $tier -call-store ::fz_calls -owner ::test::pushfuzz::owner {*}$args
        if {$handover ne ""} {
            ::fz connect
        } else {
            ::fz conn configure -bound-jid $BARE/res
            set withdrawnSeen 0
        }
    }

    proc stores {} {
        variable BARE
        tacky_store ::fz_store
        tacky_store ::fz_calls
        ::fz_calls account_id $BARE
    }
    proc unstore {} {
        catch {::fz destroy}
        catch {::fz_store destroy}
        catch {::fz_calls destroy}
    }

    proc kind {iq} {
        variable PUSHNS
        variable BARE
        foreach k {enable disable} { if {[xsearch $iq $k -ns $PUSHNS] ne ""} { return $k } }
        if {[xsearch $iq command -ns http://jabber.org/protocol/commands] ne ""} { return register }
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] eq $BARE} { return disco }
        return ""
    }

    # What the client wrote goes on the wire. A request it gave up on is
    # taken off it when the link is down, and up perhaps: it may be out.
    proc collect {} {
        variable wire
        variable up
        variable withdrawnSeen
        update idletasks
        if {[info commands ::fz.push] eq "" || [catch {::fz conn get_written} written]} return
        foreach iq $written {
            if {[dict get $iq tag] ne "iq" || [xsearch $iq -get @type] ni {get set}} continue
            set k [kind $iq]
            if {$k eq ""} continue
            lappend wire $iq
            say "    > $k [xsearch $iq $k -get @node] id [xsearch $iq -get @id]"
        }
        foreach w [lrange [::fz conn get_withdrawn] $withdrawnSeen end] {
            if {!$up || [rnd 2]} {
                say "    withdrawn [lindex $w 0]"
                set wire [lmap iq $wire {
                    if {[xsearch $iq -get @id] eq [lindex $w 0]} continue
                    set iq
                }]
            }
        }
        ::fz conn clear
        set withdrawnSeen 0
    }

    proc formOf {iq} {
        set enable [lindex [xsearch $iq enable] 0]
        set f [dict create]
        foreach x [xsearch $enable x field] {
            dict set f [xsearch $x -get @var] [xsearch $x value -gather body]
        }
        dict set f <muted> [lsort [xsearch $enable muted item -gather @jid]]
        dict remove $f FORM_TYPE
    }

    proc refusal {iq type condition} {
        j iq -type error -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] {
            j error -type $type { j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
    }

    # The server takes the wire's first request: as it should, or with
    # CHAOS perhaps refusing it for a while or for good, or losing the
    # answer (served or not).
    proc serve {chaos} {
        variable wire
        variable answers
        variable srv
        variable feats
        variable secret
        variable forbidden
        if {![llength $wire]} return
        set wire [lassign $wire iq]
        set k [kind $iq]
        set how ok
        if {$chaos} { set how [pick {ok ok ok ok ok ok wait never silent}] }
        # A disable is refused only for want of a registration, and the
        # account's features are not refused for good.
        if {$k eq "disable" && $how in {wait never}} { set how ok }
        if {$k eq "disco" && $how eq "never"} { set how ok }
        say "  serve $k [xsearch $iq -get @id] $how"
        set id [xsearch $iq -get @id]
        set from [xsearch $iq -get @to]
        set result {}
        switch -- $how {
            wait { set result [refusal $iq wait [expr {$k eq "disco" ? "remote-server-timeout" : "internal-server-error"}]] }
            never { set result [refusal $iq cancel not-allowed] }
        }
        if {$k in {enable disable}} {
            set key [xsearch $iq $k -get @jid]\x1f[xsearch $iq $k -get @node]
            if {$how eq "ok" || ($how eq "silent" && [rnd 2])} {
                if {$k eq "enable"} { dict set srv $key [formOf $iq] } else { dict unset srv $key }
                variable woken [expr {$k eq "enable"}]
            }
            if {$k eq "enable"} { dict set forbidden $key [expr {$how eq "never"}] }
            if {$how eq "ok"} { set result [j iq -type result -id $id -from $from] }
        } elseif {$how eq "ok" && $k eq "register"} {
            if {![rnd 3]} { incr secret }
            set result [j iq -type result -id $id -from $from {
                j command -ns http://jabber.org/protocol/commands -status completed {
                    j x -ns jabber:x:data -type result { j field -var secret { j value -body SEC$secret } }
                }
            }]
        } elseif {$how eq "ok"} {
            set result [j iq -type result -id $id -from $from {
                j query -ns http://jabber.org/protocol/disco#info { foreach f $feats { j feature -var $f } }
            }]
        }
        if {$how ne "silent"} { lappend answers [list $result $iq] }
    }

    proc deliver {} {
        variable answers
        if {![llength $answers]} return
        set answers [lassign $answers first]
        lassign $first stanza
        say "  deliver [xsearch $stanza -get @id] [xsearch $stanza -get @type]"
        ::fz conn feed $stanza
        collect
    }

    proc linkDown {how} {
        variable up
        if {!$up} return
        set up 0
        say "link $how"
        if {$how eq "interrupted"} {
            ::fz conn fire_interrupted x
        } else {
            ::fz conn fire_disconnect x
        }
        collect
    }

    # Up again, resumed or as a fresh session: then the answers on their
    # way are lost, their requests perhaps sent again, and the server may
    # have forgotten the registrations.
    proc linkUp {fresh} {
        variable up
        variable wire
        variable answers
        variable srv
        if {$up} return
        set up 1
        say "link up, fresh $fresh"
        if {$fresh} {
            if {[rnd 2]} { set wire [concat [lmap a $answers { lindex $a 1 }] $wire] }
            set answers {}
            if {[rnd 2]} { set srv {} }
            variable woken 0
            while {[llength $wire] && [rnd 3]} { serve 1 }
        }
        ::fz conn fire_ready [expr {!$fresh}]
        collect
    }

    # -- the host ----------------------------------------------------------

    proc want {key} { variable intent; dict set intent $key 1 }
    proc drop {key} { variable intent; dict unset intent $key }

    proc registered {call key args} {
        variable replacing
        variable intent
        if {[dict exists $intent $key] && [dict exists $replacing $call]} { drop [dict get $replacing $call] }
        dict unset replacing $call
    }
    # The registration failed: with nothing declared under it before, the
    # host has no such target.
    proc notRegistered {call key message} {
        variable replacing
        dict unset replacing $call
        say "    onerror $message"
        if {![dict exists [var Targets] $key] && ![pendingFor $key]} { drop $key }
    }
    # Another registration of KEY still out.
    proc pendingFor {key} {
        dict for {- r} [var Registering] {
            if {"[lindex $r 1]\x1f[lindex $r 2]" eq $key
                    && [lindex $r 0] == [dict getdef [var Gone] $key 0]} { return 1 }
        }
        return 0
    }

    proc host {} {
        variable OWN
        variable PUB
        variable KEY
        variable replacing
        variable calls
        variable mutes
        variable tier
        switch -- [pick {set set public public public remove remove mute mute disable tier tier erase}] {
            set {
                set n [pick {a b c}]
                set options [pick [list {} [list pushModule m {*}$KEY] {secret s}]]
                set old [pick [list {} {} a b]]
                set lists [rnd 2]
                say "set_target $n options {$options} muteLists $lists replaces {$old}"
                want $OWN\x1f$n
                if {$old ne "" && $old ne $n} { drop $OWN\x1f$old }
                ::fz push set_target -serviceJid $OWN -node $n -options $options \
                    -muteLists $lists -replaces $old
            }
            public {
                set n [pick {x y}]
                set key $PUB\x1f$n
                # The rule in the header.
                if {$key in [dict values $replacing]} return
                set old [pick {{} {} {} x y}]
                if {$old eq $n} { set old "" }
                set options [pick [list {} $KEY [list {*}$KEY apushRead 1]]]
                set lists [rnd 2]
                set call [incr calls]
                if {$old ne ""} {
                    # Nor is OLD's own registration out meanwhile.
                    if {[pendingFor $PUB\x1f$old]} return
                    dict set replacing $call $PUB\x1f$old
                }
                say "set_public_target $n options {$options} muteLists $lists replaces {$old}"
                want $key
                ::fz push set_public_target -serviceJid $PUB -node $n -module web -tag t \
                    -options $options -muteLists $lists -replaces $old \
                    -command [list ::test::pushfuzz::registered $call $key] \
                    -onerror [list ::test::pushfuzz::notRegistered $call $key]
            }
            remove {
                set key [pick [list $OWN\x1fa $OWN\x1fb $PUB\x1fx $PUB\x1fy]]
                say "remove_target [show $key]"
                drop $key
                lassign [split $key \x1f] service node
                ::fz push remove_target -serviceJid $service -node $node
            }
            mute {
                # The call tier has no chats.
                if {$tier ne "full"} return
                set who [pick {al@example.com bo@example.com}]
                if {[dict exists $mutes $who]} {
                    say "unmute $who"
                    dict unset mutes $who
                    ::fz chats unmute -jid $who
                } else {
                    say "mute $who"
                    dict set mutes $who 1
                    ::fz chats mute -jid $who
                }
            }
            disable { accountOff }
            tier { switchTier [expr {$tier eq "full" ? "call" : "full"}] }
            erase { if {![rnd 3]} accountRemove }
        }
        collect
    }

    # account disable, and enable again before or after its close.
    proc accountOff {} {
        variable up
        variable wire
        variable answers
        if {!$up} return
        say "account disable"
        ::fz disable x
        collect
        if {[rnd 2]} { serve 1; deliver }
        if {[rnd 2]} { tacky::clock advance [pick {100 1500 2500}]; collect }
        if {![var Ready]} { set up 0; say "  closed" }
        ::fz configure -enabled 1
        collect
        if {!$up} { set wire {}; set answers {}; linkUp 1 }
    }

    # The account's next client, in the other tier: on the stream as it is
    # when it can be handed over, over a new session when not.
    proc switchTier {to} {
        variable up
        variable wire
        variable answers
        set handover ""
        if {$up && [rnd 4]} { ::fz conn fire_state connected; set handover [::fz HandOver] }
        say "tier $to, stream [expr {$handover eq "" ? "closed" : "kept"}]"
        if {$handover ne ""} {
            # The old client's last words, off its conn.
            set c [dict get $handover conn]
            foreach w [$c get_withdrawn] {
                if {[rnd 2]} {
                    set wire [lmap iq $wire { if {[xsearch $iq -get @id] eq [lindex $w 0]} continue; set iq }]
                }
            }
            $c clear
            ::fz destroy
            build $to $handover
            collect
            return
        }
        ::fz destroy
        # What was written may have been taken before the stream closed.
        if {$up} { while {[llength $wire] && [rnd 3]} { serve 1 } }
        set wire {}
        set answers {}
        set up 0
        build $to
        linkUp 1
    }

    # account remove: the server is left with nothing of the account's, but
    # a target whose disable the link took (none does here: it is up). Then
    # the account is added again.
    proc accountRemove {} {
        variable up
        variable wire
        variable answers
        variable srv
        variable intent
        variable replacing
        variable mutes
        variable erased
        if {!$up || [var Support] eq "unsupported"} return
        say "account remove"
        ::fz push DisableNow
        collect
        while {[llength $wire]} { serve 0 }
        if {[dict size $srv]} { lappend erased "LEFT AFTER REMOVE [show [dict keys $srv]]" }
        unstore
        foreach v {wire answers intent replacing mutes srv} { set $v {} }
        set up 0
        stores
        build full
        linkUp 1
    }

    # -- the check ---------------------------------------------------------

    proc check {} {
        variable srv
        variable feats
        variable intent
        variable mutes
        variable APUSH
        variable TIGASE
        set bad {}
        set targets [var Targets]
        dict for {key target} $targets {
            if {![dict exists $srv $key]} { lappend bad "NOT ENABLED [show $key]"; continue }
            set form [dict get $srv $key]
            set wanted [dict get $target options]
            if {$APUSH in $feats && [dict exists $target apushOptions]} {
                set wanted [dict merge $wanted [dict get $target apushOptions]]
            }
            dict for {v x} $wanted {
                if {[dict getdef $form $v ""] ne $x} { lappend bad "FIELD [show $key] $v" }
            }
            foreach v {apushEncryptionPublicKey apushRead} {
                if {[dict exists $form $v] && ![dict exists $wanted $v]} { lappend bad "EXTRA FIELD [show $key] $v" }
            }
            set lists [dict exists $wanted apushEncryptionPublicKey]
            set has [list [lsort [dict getdef $form apushMuted {}]] [dict get $form <muted>]]
            set muted [expr {[dict get $target muteLists] ? [lsort [dict keys $mutes]] : {}}]
            set should [expr {$lists ? [list $muted {}] : [list {} [expr {$TIGASE in $feats ? $muted : {}}]]}]
            if {$has ne $should} { lappend bad "MUTES [show $key] has {$has} should {$should}" }
        }
        variable woken
        if {[dict size $targets] && !$woken} { lappend bad "SESSION SILENT: a disable was its last word" }
        foreach key [dict keys $srv] {
            if {![dict exists $targets $key]} { lappend bad "STILL ENABLED [show $key]" }
        }
        foreach key [dict keys $targets] {
            if {![dict exists $intent $key]} { lappend bad "UNWANTED [show $key]" }
        }
        foreach key [dict keys $intent] {
            if {![dict exists $targets $key]} { lappend bad "FORGOTTEN [show $key]" }
        }
        foreach state [::fz push target_states] {
            if {[dict get $state state] ne "registered"} { lappend bad "STATE $state" }
        }
        foreach v {Removed Disabling Flying Retry Dirty HeldForProbe Registering} {
            if {[dict size [var $v]]} { lappend bad "LEFT $v [show [dict keys [var $v]]]" }
        }
        foreach key [dict keys [var Told]] {
            if {[dict exists $targets $key]} { lappend bad "TOLD [show $key]" }
        }
        return $bad
    }

    proc settle {} {
        variable wire
        variable answers
        for {set i 0} {$i < 300} {incr i} {
            while {[llength $wire] || [llength $answers]} { serve 0; deliver }
            if {$i > 3 && ![dict size [var Retry]] && ![dict size [var Flying]] && ![dict size [var Disabling]]
                    && ![dict size [var Registering]] && [var ProbeTimer] eq "" && [var MuteTimer] eq ""} return
            tacky::clock advance 30000
            collect
        }
    }

    proc run {seed} {
        variable STEPS
        variable S [expr {$seed * 7919 + 17}]
        variable up 0
        variable secret 1
        variable feats
        variable tier
        variable APUSH
        variable TIGASE
        variable forbidden
        variable erased
        foreach v {trace wire answers srv intent replacing mutes forbidden erased} { variable $v {} }
        rnd 2
        set feats urn:xmpp:push:0
        foreach f [list $APUSH $TIGASE] { if {[rnd 2]} { lappend feats $f } }
        say "seed $seed features $feats"
        stores
        build full
        linkUp 1
        for {set i 0} {$i < $STEPS} {incr i} {
            switch -- [pick {host host host serve serve serve deliver deliver deliver time time link}] {
                host { host }
                serve { if {$up} { serve 1 } }
                deliver { if {$up} { deliver } }
                time {
                    set ms [pick {500 2100 31000 61000 125000}]
                    say "+$ms ms"
                    tacky::clock advance $ms
                    collect
                }
                link {
                    if {$up} { linkDown [pick {interrupted interrupted disconnect}] } else { linkUp [rnd 2] }
                }
            }
        }
        say "-- settle"
        if {$tier ne "full"} { switchTier full }
        linkUp [rnd 2]
        settle
        # A target is out for good only as the server's last word on it; the
        # next session registers it.
        set bad $erased
        # Nor is the account asked for its features a third time in one
        # session.
        set again [expr {![var ApushSure]}]
        foreach state [::fz push target_states] {
            if {[dict get $state state] ne "refused"} continue
            set key [dict get $state serviceJid]\x1f[dict get $state node]
            if {![dict get $state definitive] || ![dict getdef $forbidden $key 0]} { lappend bad "REFUSED $state" }
            set again 1
        }
        if {$again} {
            say "-- a fresh session after a refusal for good, or with no features heard"
            linkDown interrupted
            linkUp 1
            settle
        }
        concat $bad [check]
    }

    set env [tacky_env -mock conn -stub-emit 1 -extra-cleanup { ::test::pushfuzz::unstore }]
    # The fixture's own timers on the virtual clock too.
    dict set env -setup "[dict get $env -setup]\ntacky::clock freeze"

    test push-fuzz "seeds $FROM to [expr {$FROM + $N - 1}]: what the server holds is what the host asked for" \
        {*}$env -body {
            set failed {}
            for {set seed $FROM} {$seed < $FROM + $N} {incr seed} {
                if {[catch { run $seed } bad opts]} { set bad [list "ERROR [dict get $opts -errorinfo]"] }
                unstore
                if {[llength $bad]} {
                    lappend failed "seed $seed: [join $bad {; }]"
                    if {$TRACE} { puts [join $trace \n]; puts "== [lindex $failed end]" }
                }
            }
            join $failed \n
        } -result {}
}

cleanupTests
