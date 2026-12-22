# What a host learns of its push route (push.tcl, the push review of
# 2026-12-22): a refused public registration and a refused or unanswered
# automatic enable reach it as push <Refused> (H9), the enable is tried
# again with a backoff, public targets too (M6), and push <Accepted> says
# when one taken again clears it; a replaced token or endpoint goes with
# its old node (M12); a target is forgotten once its disable is answered
# (TL1); no log line carries a node (TL3); a resumed session sends no
# enable or registration that nothing changed (TL5); and where the
# account's server takes the tigase push filters, a target that is no
# apush registration of ours carries the muted chats (Ph-lt). Account
# removal is in test_account_disable.tcl (M5).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com

set health [tacky_env -mock conn -account $acc \
    -bound-jid user@test.example.com/res -extra-setup {
    [$::_client cget -owner] setting set -key push_mute_debounce_ms -value 50
    set ::events {}
    foreach ev {<Refused> <Accepted>} {
        $::_client bus subscribe ::health_test push:$ev [list apply {{ev args} {
            lappend ::events [list $ev {*}$args]
        }} $ev]
    }
    set ::push_log {}
    set ::push_sink [jlog cget -logproc]
    jlog configure -logproc {apply {{opts} {lappend ::push_log $opts}}}
    # the backoff, shortened (push.tcl RetryDelaysMs)
    set ::health_delays ""
    catch {set ::health_delays $::tacky_push::RetryDelaysMs}
    set ::tacky_push::RetryDelaysMs {60 120}
} -extra-cleanup {
    jlog configure -logproc $::push_sink
    if {$::health_delays ne ""} { set ::tacky_push::RetryDelaysMs $::health_delays }
    unset -nocomplain ::push_log ::push_sink ::events ::health_delays
}]

proc written {} { $::_client conn get_written }

proc last_command {} {
    set found ""
    foreach iq [written] {
        if {[xsearch $iq command -ns http://jabber.org/protocol/commands] ne ""} { set found $iq }
    }
    return $found
}

# Every IQ of VERB (enable, disable) written since the last clear, as
# {node iq}.
proc iqs {verb} {
    set out {}
    foreach iq [written] {
        set el [lindex [xsearch $iq $verb -ns urn:xmpp:push:0] 0]
        if {$el ne ""} { lappend out [list [xsearch $el -get @node] $iq] }
    }
    return $out
}

proc answer {iq} {
    $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from user@test.example.com]
    update idletasks
}

proc refuse {iq type condition {text ""} {from user@test.example.com}} {
    $::_client conn feed [j iq -type error -id [xsearch $iq -get @id] -from $from {
        j error -type $type {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
        }
    }]
    update idletasks
}

proc register_answer {iq secret} {
    $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from push.another.im {
        j command -ns http://jabber.org/protocol/commands -node https://ns.another.im/push/register/0 \
            -status completed -sessionid s1 {
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/push/register/0 }
                if {$secret ne ""} { j field -var secret { j value -body $secret } }
            }
        }
    }]
    update idletasks
}

proc public {args} {
    set ::got NONE
    set ::err NONE
    $::_client push set_public_target -serviceJid push.another.im -node TOKEN -module webpush \
        {*}$args \
        -command {apply {{r} { set ::got ok }}} -onerror {apply {{m} { set ::err $m }}}
}

proc wait_ms {ms} {
    set flag [testwait::Flag]
    after $ms [list set $flag 1]
    testwait::Block $flag 10000 "a quiet $ms ms"
}

proc disco_answer {features} {
    set found ""
    foreach iq [written] {
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] eq "user@test.example.com"} { set found $iq }
    }
    $::_client conn feed [j iq -type result -id [xsearch $found -get @id] -from user@test.example.com {
        j query -ns http://jabber.org/protocol/disco#info {
            foreach f $features { j feature -var $f }
        }
    }]
    update idletasks
}

# The tigase filter children of the last enable written for NODE, as
# {muted {jid ...} groupchat {{jid allow nick} ...}}.
proc filters {node} {
    set enable ""
    foreach e [iqs enable] { if {[lindex $e 0] eq $node} { set enable [lindex [xsearch [lindex $e 1] enable] 0] } }
    if {$enable eq ""} { return NONE }
    set muted [lmap i [xsearch $enable muted -ns tigase:push:filter:muted:0 item] { xsearch $i -get @jid }]
    set rooms [lmap r [xsearch $enable groupchat -ns tigase:push:filter:groupchat:0 room] {
        list [xsearch $r -get @jid] [xsearch $r -get @allow] [xsearch $r -get @nick]
    }]
    list muted $muted groupchat $rooms
}

# -- H9: refusals reach the host -------------------------------------------

test push-health-a-refused-public-registration-is-told-to-the-host \
    {a register command the App Server refuses is push <Refused> -step register with its condition, definitive for forbidden and not retried} \
    {*}$health -body {
        public -tag tg
        refuse [last_command] cancel forbidden "domain denied" push.another.im
        list $::err $::events
    } -result {{domain denied (forbidden)} {{<Refused> -serviceJid push.another.im -public 1 -step register -condition forbidden -reason {domain denied} -definitive 1 -retry 0}}}

test push-health-a-refused-renewal-is-told-though-the-declared-one-stands \
    {a rate-limited renewal keeps the declared target and answers a success, and still tells the host, not definitive} \
    {*}$health -body {
        public -tag tg
        register_answer [last_command] 1.S
        $::_client bus publish <Disconnect>
        $::_client bus publish <Ready>
        update idletasks
        set ::events {}
        public -tag tg
        refuse [last_command] wait resource-constraint "" push.another.im
        list $::got [lindex $::events 0 0] [dict get [lrange [lindex $::events 0] 1 end] -definitive] \
            [dict get [lrange [lindex $::events 0] 1 end] -condition]
    } -result {ok <Refused> 0 resource-constraint}

test push-health-a-register-answered-without-a-secret-is-definitive \
    {a completed command with no secret is a definitive refusal} \
    {*}$health -body {
        public
        register_answer [last_command] ""
        dict get [lrange [lindex $::events 0] 1 end] -definitive
    } -result 1

# -- M6: a failed automatic enable is told and tried again ------------------

test push-health-a-refused-enable-is-told-and-tried-again \
    {a declared target's enable refused for a while (internal-server-error) is push <Refused> -step enable with when it is tried again, the enable goes out again after the backoff, and its result is push <Accepted>} \
    {*}$health -body {
        $::_client conn clear
        $::_client push set_target -serviceJid push.example.org -node tok-1 -options {pushModule m apushEncryptionPublicKey K=}
        refuse [lindex [iqs enable] 0 1] wait internal-server-error
        set first $::events
        $::_client conn clear
        wait_ms 150
        set again [llength [iqs enable]]
        answer [lindex [iqs enable] 0 1]
        list $first $again [lrange $::events 1 end]
    } -result {{{<Refused> -serviceJid push.example.org -public 0 -step enable -condition internal-server-error -reason internal-server-error -definitive 0 -retry 1}} 1 {{<Accepted> -serviceJid push.example.org -public 0}}}

test push-health-the-backoff-grows \
    {a second refusal waits the next delay of the backoff} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node tok-1
        refuse [lindex [iqs enable] end 1] wait internal-server-error
        $::_client conn clear
        wait_ms 100
        refuse [lindex [iqs enable] end 1] wait internal-server-error
        $::_client conn clear
        wait_ms 80
        set early [llength [iqs enable]]
        wait_ms 100
        list $early [llength [iqs enable]] [llength $::events]
    } -result {0 1 2}

test push-health-an-unanswered-enable-is-tried-again \
    {an enable the session timed out on (remote-server-timeout while the stream stays) is tried again} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node tok-1
        refuse [lindex [iqs enable] end 1] wait remote-server-timeout
        $::_client conn clear
        wait_ms 150
        list [llength [iqs enable]] [dict get [lrange [lindex $::events 0] 1 end] -definitive]
    } -result {1 0}

test push-health-a-definitive-refusal-is-not-tried-again \
    {an enable refused with not-allowed is told as definitive and not sent again this session} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node tok-1
        refuse [lindex [iqs enable] end 1] cancel not-allowed "no push for you"
        $::_client conn clear
        wait_ms 200
        list [llength [iqs enable]] [dict get [lrange [lindex $::events 0] 1 end] -retry] \
            [dict get [lrange [lindex $::events 0] 1 end] -definitive]
    } -result {0 0 1}

test push-health-a-public-target-is-tried-again-too \
    {a public target's enable refused for a while is tried again (only apush targets with mute lists were before)} \
    {*}$health -body {
        public
        register_answer [last_command] 1.S
        refuse [lindex [iqs enable] end 1] wait internal-server-error
        $::_client conn clear
        wait_ms 150
        list [lmap e [iqs enable] { lindex $e 0 }] [dict get [lrange [lindex $::events 0] 1 end] -public]
    } -result {TOKEN 1}

test push-health-a-fresh-session-cancels-the-retry \
    {a disconnect drops the pending retry: the next fresh session sends every target anyway} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node tok-1
        refuse [lindex [iqs enable] end 1] wait internal-server-error
        $::_client bus publish <Disconnect>
        $::_client conn clear
        wait_ms 150
        llength [iqs enable]
    } -result 0

# -- M12: replacing a token or an endpoint ---------------------------------

test push-health-set-target-replaces-the-old-node \
    {set_target -replaces OLD declares the new node and disables and forgets the old one} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node old
        answer [lindex [iqs enable] end 1]
        $::_client conn clear
        $::_client push set_target -serviceJid push.example.org -node new -replaces old
        list [lmap e [iqs enable] { lindex $e 0 }] [lmap e [iqs disable] { lindex $e 0 }] \
            [lmap t [$::_client push targets] { dict get $t node }]
    } -result {new old new}

test push-health-set-public-target-replaces-the-old-endpoint-once-registered \
    {set_public_target -replaces OLD removes the old target once the new one is registered; a refusal keeps it} \
    {*}$health -body {
        public
        register_answer [last_command] 1.S
        set ::got NONE
        $::_client push set_public_target -serviceJid push.another.im -node NEW -module webpush -replaces TOKEN \
            -onerror {apply {{m} { set ::err $m }}}
        refuse [last_command] cancel forbidden "" push.another.im
        set kept [lmap t [$::_client push targets] { dict get $t node }]
        $::_client conn clear
        $::_client push set_public_target -serviceJid push.another.im -node NEW -module webpush -replaces TOKEN
        register_answer [last_command] 2.S
        list $kept [lmap e [iqs enable] { lindex $e 0 }] [lmap e [iqs disable] { lindex $e 0 }] \
            [lmap t [$::_client push targets] { dict get $t node }]
    } -result {TOKEN NEW TOKEN NEW}

# -- TL1: forgotten once the disable is answered ----------------------------

test push-health-remove-target-keeps-the-disable-until-it-is-answered \
    {a target removed while connected whose disable the stream lost (remote-server-timeout) is disabled again on the next fresh session} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node tok-1
        $::_client conn clear
        $::_client push remove_target -serviceJid push.example.org -node tok-1
        refuse [lindex [iqs disable] end 1] wait remote-server-timeout
        $::_client conn clear
        $::_client bus publish <Disconnect>
        $::_client bus publish <Ready>
        update idletasks
        set again [lmap e [iqs disable] { lindex $e 0 }]
        answer [lindex [iqs disable] end 1]
        $::_client conn clear
        $::_client bus publish <Disconnect>
        $::_client bus publish <Ready>
        update idletasks
        list $again [llength [iqs disable]] [llength [$::_client push targets]]
    } -result {tok-1 0 0}

# -- TL3: no node in a log line ---------------------------------------------

test push-health-no-log-line-names-the-node \
    {a refused enable and a refused disable are logged with the service, never the node (the device's token or endpoint)} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node SECRET-TOKEN-1
        refuse [lindex [iqs enable] end 1] cancel not-allowed
        $::_client push remove_target -serviceJid push.example.org -node SECRET-TOKEN-1
        refuse [lindex [iqs disable] end 1] cancel item-not-found
        list [llength $::push_log] [string match *SECRET-TOKEN* $::push_log]
    } -match glob -result {[1-9]* 0}

test push-health-a-node-option-is-redacted \
    {a trace's -node value is blanked like a token's} \
    -body {
        list [string match *SECRET* [::tacky::redact::trace {push set_target -serviceJid p.example -node SECRET-1}]] [string match *SECRET* [log_redact {push: x -node SECRET-2}]]
    } -result {0 0}

# -- TL5: a resume changes nothing --------------------------------------------

test push-health-a-resume-sends-no-unchanged-enable \
    {after a resume the host declaring its target again, unchanged, sends nothing; a public one runs no register command} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node tok-1
        answer [lindex [iqs enable] end 1]
        public
        register_answer [last_command] 1.S
        answer [lindex [iqs enable] end 1]
        $::_client bus publish <Disconnect>
        $::_client conn clear
        $::_client bus publish <Resumed>
        update idletasks
        $::_client push set_target -serviceJid push.example.org -node tok-1
        public
        wait_ms 100
        list [llength [iqs enable]] [last_command] $::got
    } -result {0 {} ok}

test push-health-a-fresh-session-runs-the-register-command-again \
    {after a fresh session a public target declared again runs the command (a rotated key heals)} \
    {*}$health -body {
        public
        register_answer [last_command] 1.S
        $::_client bus publish <Disconnect>
        $::_client bus publish <Ready>
        update idletasks
        $::_client conn clear
        public
        expr {[last_command] ne ""}
    } -result 1

test push-health-a-target-declared-while-down-goes-out-on-resume \
    {a target declared while the stream was down is enabled when it resumes} \
    {*}$health -body {
        $::_client bus publish <Disconnect>
        $::_client push set_target -serviceJid push.example.org -node tok-2
        $::_client conn clear
        $::_client bus publish <Resumed>
        update idletasks
        lmap e [iqs enable] { lindex $e 0 }
    } -result tok-2

# -- Ph-lt: the tigase push filters -----------------------------------------

set tigase {urn:xmpp:push:0 tigase:push:filter:muted:0 tigase:push:filter:groupchat:0 tigase:push:filter:ignore-unknown:0}

test push-health-tigase-filters-carry-the-muted-chats \
    {where the account names the tigase filters, a public target's enable carries the muted chats (rooms too) as <muted/> items, and no mentions-only rule (the filter reads XEP-0372 references only)} \
    {*}$health -body {
        $::_client chats mute -jid alice@example.com
        $::_client bookmarks item -jid quiet@conf.example.com -nick bob
        $::_client notify set -chat quiet@conf.example.com?join -muted 0 -mentions 1
        $::_client bookmarks item -jid loud@conf.example.com -nick bob
        $::_client notify set -chat loud@conf.example.com?join -muted 1 -mentions 0 \
            -until [expr {[clock seconds] + 3600}]
        disco_answer $::tigase
        $::_client conn clear
        public
        register_answer [last_command] 1.S
        set f [filters TOKEN]
        list [lsort [dict get $f muted]] [dict get $f groupchat]
    } -result {{alice@example.com loud@conf.example.com} {}}

test push-health-tigase-filters-follow-a-mute \
    {a mute after the target is enabled enables it again with the new list} \
    {*}$health -body {
        disco_answer $::tigase
        public
        register_answer [last_command] 1.S
        answer [lindex [iqs enable] end 1]
        $::_client conn clear
        $::_client chats mute -jid carol@example.com
        wait_ms 300
        dict get [filters TOKEN] muted
    } -result carol@example.com

test push-health-tigase-filters-go-once-the-account-answers \
    {a target enabled before the account's disco#info answered is enabled again with the filters once it names them} \
    {*}$health -body {
        $::_client chats mute -jid alice@example.com
        public
        register_answer [last_command] 1.S
        set before [filters TOKEN]
        disco_answer $::tigase
        list $before [dict get [filters TOKEN] muted] [llength [iqs enable]]
    } -result {{muted {} groupchat {}} alice@example.com 2}

test push-health-no-tigase-filters-without-the-feature \
    {an account that does not name them gets none} \
    {*}$health -body {
        $::_client chats mute -jid alice@example.com
        disco_answer {urn:xmpp:push:0}
        public
        register_answer [last_command] 1.S
        filters TOKEN
    } -result {muted {} groupchat {}}

test push-health-no-tigase-filters-on-an-apush-target \
    {an apush target of ours never carries them (its lists are mod_apush's), nor one whose host declined the lists} \
    {*}$health -body {
        $::_client chats mute -jid alice@example.com
        disco_answer $::tigase
        $::_client push set_target -serviceJid push.example.org -node own -options {pushModule m apushEncryptionPublicKey K=}
        $::_client push set_target -serviceJid other.example.org -node declined -options {secret s} -muteLists 0
        $::_client push set_target -serviceJid other.example.org -node plain -options {secret s}
        list [filters own] [filters declined] [dict get [filters plain] muted]
    } -result {{muted {} groupchat {}} {muted {} groupchat {}} alice@example.com}

cleanupTests
