# What a host learns of its push route (push.tcl, the push review of
# 2026-12-22): a refused public registration and a refused or unanswered
# automatic enable reach it as push <Refused> (H9), the enable is tried
# again with a backoff, public targets too (M6), and push <Accepted> says
# when one taken again clears it; a replaced token or endpoint goes with
# its old node (M12); a target is forgotten once its disable is answered
# (TL1); no log line carries a node (TL3); a resumed session sends no
# enable or registration that nothing changed (TL5); and where the
# account's server takes the tigase push filters, a target that is no
# apush registration of ours carries the muted chats (Ph-lt). An outage is
# no refusal, and push target_states lists what became of each target. Account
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

proc down {} { $::_client conn fire_interrupted "link lost" }
proc resume {} { $::_client conn fire_ready 1; update idletasks }
proc fresh {} { $::_client conn fire_ready 0; update idletasks }
proc nodes {verb} { lmap e [iqs $verb] { lindex $e 0 } }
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
    } -result {{new new} old new}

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
    } -result {TOKEN {NEW NEW} TOKEN NEW}

test push-health-a-disable-is-followed-by-the-other-targets-enables \
    {a target taken away (a token replaced, one removed, the one-shot disable, one removed while the link was down) goes before an enable of each other that stands: ejabberd's session forgets every push at any disable; one not enabled yet is left to its turn} \
    {*}$health -body {
        proc ::order {} {
            set out {}
            foreach s [written] {
                foreach v {enable disable} {
                    set n [xsearch $s $v -ns urn:xmpp:push:0 -get @node]
                    if {$n ne ""} { lappend out $v $n }
                }
            }
            $::_client conn clear
            return $out
        }
        foreach n {a b c} {
            $::_client push set_target -serviceJid push.example.org -node $n
            if {$n ne "c"} { answer [lindex [iqs enable] end 1] }
        }
        refuse [lindex [iqs enable] end 1] wait internal-server-error
        $::_client conn clear
        $::_client push remove_target -serviceJid push.example.org -node a
        set out [list [order]]
        $::_client push disable -serviceJid push.example.org -node other
        lappend out [order]
        down
        $::_client push remove_target -serviceJid push.example.org -node c
        resume
        lappend out [lrange [order] end-1 end]
        $::_client push remove_target -serviceJid push.example.org -node b
        lappend out [order]
    } -result {{disable a enable b} {disable other enable b} {enable b} {disable b}}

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

test push-health-a-resume-renews-an-old-enable-on-another-server \
    {an enable ten minutes old goes again with a resume where the account's server is without our push module (ejabberd's drops a registration unsaid when the push service fails once), once in ten minutes; where it has our module, and an enable younger than that, nothing} \
    {*}$health -body {
        tacky::clock freeze
        try {
            set out {}
            foreach features {urn:xmpp:push:0 {urn:xmpp:push:0 https://ns.another.im/push/apush/0}} {
                fresh
                $::_client push set_target -serviceJid push.example.org -node tok-1
                disco_answer $features
                foreach e [iqs enable] { answer [lindex $e 1] }
                foreach ms {60000 540001 60000} {
                    down
                    tacky::clock advance $ms
                    $::_client conn clear
                    resume
                    lappend out [nodes enable]
                    foreach e [iqs enable] { answer [lindex $e 1] }
                }
            }
            set out
        } finally { tacky::clock thaw }
    } -result {{} tok-1 {} {} {} {}}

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
    {where the account names the tigase filters, a public target's enable carries the chats muted without an end (rooms too) as <muted/> items, and no mentions-only rule (the filter reads XEP-0372 references only)} \
    {*}$health -body {
        $::_client chats mute -jid alice@example.com
        $::_client bookmarks item -jid quiet@conf.example.com -nick bob
        $::_client notify set -chat quiet@conf.example.com?join -muted 0 -mentions 1
        $::_client bookmarks item -jid loud@conf.example.com -nick bob
        $::_client notify set -chat loud@conf.example.com?join -muted 1 -mentions 0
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

# -- the review of the two PRs together (2026-12-24) ------------------------
#
# An outage as a real client has it: -autoreconnect 1, so <Interrupted> and
# then <Resumed> or a fresh <Ready>, never a <Disconnect>.

proc told {} { lmap e $::events { lindex $e 0 } }
proc state {node} {
    foreach t [$::_client push target_states] {
        if {[dict get $t node] eq $node} { return [dict get $t state] }
    }
    return NONE
}
# The publish-options of every enable written for NODE.
proc fields {node} {
    set out {}
    foreach e [iqs enable] {
        if {[lindex $e 0] ne $node} continue
        set f [dict create]
        foreach x [xsearch [lindex [xsearch [lindex $e 1] enable] 0] x field] {
            dict set f [xsearch $x -get @var] [xsearch $x value -gather body]
        }
        lappend out [dict remove $f FORM_TYPE]
    }
    return $out
}
proc disco_refuse {type condition} {
    foreach iq [written] {
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] eq "user@test.example.com"} { set found $iq }
    }
    refuse $found $type $condition
}
set APUSH https://ns.another.im/push/apush/0
set KEY {apushEncryptionPublicKey KEY=}

test push-health-tigase-filters-leave-a-timed-mute-out \
    {a chat muted for an hour is not in <muted/>, which carries no end: the server would drop its pushes for good; one muted without an end is} \
    {*}$health -body {
        $::_client chats mute -jid alice@example.com
        $::_client notify set -chat bob@example.com -muted 1 -mentions 0 \
            -until [expr {[clock seconds] + 3600}]
        disco_answer $::tigase
        public
        register_answer [last_command] 1.S
        dict get [filters TOKEN] muted
    } -result alice@example.com

test push-health-an-outage-is-not-a-refusal \
    {an enable, and a register command, that wait out the offline clock while the link is interrupted are not push <Refused>; the enable goes when the stream resumes} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node tok-1
        answer [lindex [iqs enable] end 1]
        $::_client iq configure -offline-timeout 80
        $::_client push set_target -serviceJid push.example.org -node tok-2
        down
        public
        wait_ms 400
        $::_client conn clear
        set ::told_down $::events
        resume
        wait_ms 100
        list $::told_down $::events [nodes enable] [string match "*remote-server-timeout*" $::err]
    } -result {{} {} tok-2 1}

test push-health-a-pending-retry-survives-an-outage \
    {a retry due when the link is interrupted goes once when the stream resumes, and declaring the target again meanwhile sends no second one} \
    {*}$health -body {
        public
        register_answer [last_command] 1.S
        refuse [lindex [iqs enable] end 1] wait internal-server-error
        down
        $::_client conn clear
        wait_ms 200
        set while_down [llength [iqs enable]]
        resume
        wait_ms 200
        set once [llength [iqs enable]]
        public
        list $while_down $once [llength [iqs enable]] [last_command] $::got
    } -result {0 1 1 {} ok}

test push-health-a-pending-retry-survives-a-disconnect \
    {the same over a <Disconnect>, as a session with no reconnect of its own has it} \
    {*}$health -body {
        public
        register_answer [last_command] 1.S
        refuse [lindex [iqs enable] end 1] wait internal-server-error
        $::_client bus publish <Disconnect>
        $::_client conn clear
        $::_client bus publish <Resumed>
        update idletasks
        llength [iqs enable]
    } -result 1

test push-health-an-old-streams-timeout-is-not-the-new-ones \
    {an enable of the stream before a fresh session times out after the new session's was taken: no <Refused>, the target stays registered} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node tok-1
        set old [lindex [iqs enable] end 1]
        down
        $::_client conn clear
        fresh
        answer [lindex [iqs enable] end 1]
        refuse $old wait remote-server-timeout
        list $::events [state tok-1]
    } -result {{} registered}

test push-health-replaces-while-down-disables-on-resume \
    {-replaces, and a removal, while the link is interrupted: the old nodes' disables go when the stream resumes, once} \
    {*}$health -body {
        foreach n {tok-1 tok-3} {
            $::_client push set_target -serviceJid push.example.org -node $n
            answer [lindex [iqs enable] end 1]
        }
        down
        $::_client push set_target -serviceJid push.example.org -node tok-2 -replaces tok-1
        $::_client push remove_target -serviceJid push.example.org -node tok-3
        $::_client conn clear
        resume
        set first [list [nodes enable] [nodes disable]]
        down
        $::_client conn clear
        resume
        list $first [nodes disable]
    } -result {{tok-2 {tok-1 tok-3}} {}}

test push-health-a-refused-renewal-that-stands-is-accepted \
    {a renewal refused while the server has the declared target's enable: <Refused>, then <Accepted>, so a warning shown can go} \
    {*}$health -body {
        public
        register_answer [last_command] 1.S
        answer [lindex [iqs enable] end 1]
        fresh
        answer [lindex [iqs enable] end 1]
        public
        refuse [last_command] wait resource-constraint "slow down" push.another.im
        list [told] [state TOKEN]
    } -result {{<Refused> <Accepted>} registered}

test push-health-replaces-despite-a-refused-renewal \
    {a refused renewal answered as a success, since its target stands, replaces the old node all the same} \
    {*}$health -body {
        public
        register_answer [last_command] 1.S
        $::_client push set_public_target -serviceJid push.another.im -node OLD -module webpush
        register_answer [last_command] 2.S
        fresh
        $::_client conn clear
        public -replaces OLD
        refuse [last_command] wait resource-constraint "" push.another.im
        list $::got [nodes disable] [lmap t [$::_client push targets] { dict get $t node }]
    } -result {ok OLD TOKEN}

test push-health-new-options-despite-a-refused-renewal \
    {new -options with the register command rate-limited: the target that stands is enabled with them} \
    {*}$health -body {
        disco_answer [list urn:xmpp:push:0 $::APUSH]
        public -options {apushEncryptionPublicKey KEY= apushRead 1}
        register_answer [last_command] 1.S
        answer [lindex [iqs enable] end 1]
        fresh
        disco_answer [list urn:xmpp:push:0 $::APUSH]
        answer [lindex [iqs enable] end 1]
        $::_client conn clear
        public -options {apushEncryptionPublicKey KEY= apushRead 0}
        refuse [last_command] wait resource-constraint "slow down" push.another.im
        list $::got $::err [lmap f [fields TOKEN] { list [dict get $f secret] [dict get $f apushRead] }] \
            [dict get [lindex [$::_client push targets] 0] apushOptions]
    } -result {ok NONE {{1.S 0}} {apushEncryptionPublicKey KEY= apushRead 0}}

test push-health-new-options-within-a-session \
    {new -options, then -muteLists 0, in the session that registered the target: enabled with them and the secret it has, no register command} \
    {*}$health -body {
        $::_client chats mute -jid alice@example.com
        disco_answer [list urn:xmpp:push:0 $::APUSH]
        public -options {apushEncryptionPublicKey KEY= apushRead 1}
        register_answer [last_command] 1.S
        answer [lindex [iqs enable] end 1]
        $::_client conn clear
        public -options {apushEncryptionPublicKey KEY= apushRead 0}
        public -options {apushEncryptionPublicKey KEY= apushRead 0} -muteLists 0
        list [last_command] $::got [lmap f [fields TOKEN] {
            list [dict get $f secret] [dict get $f apushRead] [dict getdef $f apushMuted -]
        }]
    } -result {{} ok {{1.S 0 alice@example.com} {1.S 0 -}}}

test push-health-a-probe-timeout-is-asked-again \
    {the account's disco#info times out: the held enable goes plain, the account is asked once more, and a yes sends the enable again with the fields and the lists} \
    {*}$health -body {
        $::_client chats mute -jid alice@example.com
        public -options $::KEY
        register_answer [last_command] 1.S
        set held [llength [iqs enable]]
        disco_refuse wait remote-server-timeout
        set plain [fields TOKEN]
        answer [lindex [iqs enable] end 1]
        $::_client conn clear
        wait_ms 150
        disco_answer [list urn:xmpp:push:0 $::APUSH]
        wait_ms 200
        list $held $plain [fields TOKEN] [dict get [$::_client push support] apush]
    } -result {0 {{pushModule webpush secret 1.S}} {{pushModule webpush secret 1.S apushEncryptionPublicKey KEY= apushMuted alice@example.com}} 1}

test push-health-a-probe-refused-is-not-asked-again \
    {a disco#info refused for good is an answer: no second question; one timed out twice is not asked a third time in the session} \
    {*}$health -body {
        disco_refuse cancel service-unavailable
        $::_client conn clear
        wait_ms 150
        set after_no [llength [written]]
        fresh
        disco_refuse wait remote-server-timeout
        wait_ms 100
        disco_refuse wait remote-server-timeout
        $::_client conn clear
        wait_ms 150
        list $after_no [llength [written]]
    } -result {0 0}

test push-health-held-for-the-probe-over-an-outage \
    {a target held for the account's disco#info when the link is interrupted goes once the resumed stream has the answer} \
    {*}$health -body {
        public -options $::KEY
        register_answer [last_command] 1.S
        down
        resume
        set held [llength [iqs enable]]
        disco_answer [list urn:xmpp:push:0 $::APUSH]
        list $held [fields TOKEN]
    } -result {0 {{pushModule webpush secret 1.S apushEncryptionPublicKey KEY=}}}

test push-health-a-mute-while-down-waits-for-the-probe \
    {a mute made while the stream was down reaches a public apush target though the debounce ends before the account's answer does} \
    {*}$health -body {
        disco_answer [list urn:xmpp:push:0 $::APUSH]
        public -options $::KEY
        register_answer [last_command] 1.S
        answer [lindex [iqs enable] end 1]
        $::_client bus publish <Disconnect>
        $::_client conn clear
        $::_client chats mute -jid carol@example.com
        $::_client bus publish <Resumed>
        update idletasks
        wait_ms 200
        set before [llength [iqs enable]]
        disco_answer [list urn:xmpp:push:0 $::APUSH]
        wait_ms 200
        list $before [lmap f [fields TOKEN] { dict getdef $f apushMuted - }]
    } -result {0 carol@example.com}

test push-health-a-mute-while-interrupted-goes-on-resume \
    {a mute made while the link is interrupted goes with the resume, once} \
    {*}$health -body {
        disco_answer [list urn:xmpp:push:0 $::APUSH]
        public -options $::KEY
        register_answer [last_command] 1.S
        answer [lindex [iqs enable] end 1]
        down
        $::_client conn clear
        $::_client chats mute -jid carol@example.com
        wait_ms 150
        set before [llength [iqs enable]]
        resume
        wait_ms 200
        list $before [lmap f [fields TOKEN] { dict getdef $f apushMuted - }]
    } -result {0 carol@example.com}

test push-health-no-enable-while-unregistering \
    {neither a retry nor a set_target enables a target while account disable waits for its disables} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node tok-1
        refuse [lindex [iqs enable] end 1] wait internal-server-error
        $::_client conn clear
        $::_client push Unregister 5000 list
        $::_client push set_target -serviceJid push.example.org -node tok-2
        wait_ms 200
        list [nodes disable] [nodes enable]
    } -result {tok-1 {}}

test push-health-replaces-is-redacted \
    {a trace's -replaces value, the old token, is blanked, and a frame's} \
    -body {
        list [::tacky::redact::trace {push set_target -node N -replaces SECRET-1}] \
            [string match *SECRET* [::tacky::redact::trace {{"replaces":"SECRET-2","node":"SECRET-3"}}]]
    } -result {{push set_target -node <redacted> -replaces <redacted>} 0}

test push-health-mute-lists-0-declines-the-tigase-filters \
    {set_public_target -muteLists 0, with -options or without, keeps the muted chats from the account's server, and the choice is stored either way} \
    {*}$health -body {
        $::_client chats mute -jid alice@example.com
        disco_answer $::tigase
        set out {}
        foreach extra [list {} [list -options $::KEY]] {
            foreach m {0 1} {
                $::_client conn clear
                public -muteLists $m {*}$extra
                if {[last_command] ne ""} { register_answer [last_command] 1.S }
                lappend out [dict get [filters TOKEN] muted] [dict get [lindex [$::_client push targets] 0] muteLists]
                answer [lindex [iqs enable] end 1]
            }
        }
        set out
    } -result {{} 0 alice@example.com 1 {} 0 alice@example.com 1}

test push-health-apush-and-tigase-named-one-enable \
    {an account that names mod_apush and the tigase filters gets one enable, with our lists and no <muted/>; one without mod_apush one enable with <muted/>} \
    {*}$health -body {
        $::_client chats mute -jid alice@example.com
        public -options $::KEY
        register_answer [last_command] 1.S
        disco_answer [concat $::tigase [list $::APUSH]]
        set both [list [fields TOKEN] [dict get [filters TOKEN] muted]]
        $::_client conn clear
        fresh
        disco_answer $::tigase
        list $both [fields TOKEN] [dict get [filters TOKEN] muted]
    } -result {{{{pushModule webpush secret 1.S apushEncryptionPublicKey KEY= apushMuted alice@example.com}} {}} {{pushModule webpush secret 1.S}} alice@example.com}

test push-health-the-node-is-redacted-in-a-stanza-dump \
    {the node of an enable, a disable and the register command is blanked in a stanza dump (log_redact_node) and the XML console} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node TOKEN
        $::_client push remove_target -serviceJid push.example.org -node TOKEN
        public
        set out {}
        foreach iq [list [lindex [iqs enable] end 1] [lindex [iqs disable] end 1] [last_command]] {
            lappend out [string match *TOKEN* $iq] [string match *TOKEN* [log_redact_node $iq]] \
                [string match *TOKEN* [::tacky::xmpp::session::console::Redact $iq]]
        }
        set out
    } -result {1 0 0 1 0 0 1 0 0}

test push-health-a-held-target-in-flight-over-an-outage \
    {a target declared again with -options while its plain enable is in flight, held for the account's disco#info, and then the link interrupted: the new form goes after the resume} \
    {*}$health -body {
        public
        register_answer [last_command] 1.S
        public -options $::KEY
        down
        resume
        foreach e [iqs enable] { answer [lindex $e 1] }
        disco_answer [list urn:xmpp:push:0 $::APUSH]
        foreach e [iqs enable] { catch { answer [lindex $e 1] } }
        list [fields TOKEN] [state TOKEN]
    } -result {{{pushModule webpush secret 1.S} {pushModule webpush secret 1.S apushEncryptionPublicKey KEY=}} registered}

test push-health-a-handover-is-not-a-refusal \
    {the client gives its ready stream to the account's next one (the tier switch): neither an enable nor a register command in flight is <Refused>} \
    {*}$health -body {
        $::_client conn fire_state connected
        $::_client push set_target -serviceJid push.example.org -node tok-1
        public
        set gave [expr {[$::_client HandOver] ne ""}]
        list $gave $::events [state tok-1] $::err
    } -result {1 {} pending {account handed over (undefined-condition)}}

test push-health-a-removal-in-flight-survives-the-close \
    {a disable not answered as the client closes is not taken as answered: it goes on the account's next session} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node tok-1
        answer [lindex [iqs enable] end 1]
        $::_client push remove_target -serviceJid push.example.org -node tok-1
        $::_client shutdown "account closed"
        $::_client configure -enabled 1
        $::_client conn clear
        fresh
        nodes disable
    } -result tok-1

test push-health-a-removal-beats-a-late-registration \
    {a public target removed while its register command is out, a first one or a renewal: the late answer declares and enables nothing and tells nothing, the host's call is answered; one asked after the removal counts} \
    {*}$health -body {
        set out {}
        public
        set first [last_command]
        $::_client push remove_target -serviceJid push.another.im -node TOKEN
        register_answer $first 1.S
        lappend out $::got $::err [llength [$::_client push targets]] [nodes enable]
        public
        register_answer [last_command] 2.S
        fresh
        $::_client conn clear
        public
        set renewal [last_command]
        $::_client push remove_target -serviceJid push.another.im -node TOKEN
        refuse $renewal wait resource-constraint "" push.another.im
        lappend out $::got $::err [llength [$::_client push targets]] [nodes enable] $::events
        public
        set old [last_command]
        $::_client push remove_target -serviceJid push.another.im -node TOKEN
        public
        set new [last_command]
        register_answer $new 4.S
        register_answer $old 3.S
        lappend out [lmap f [fields TOKEN] { dict get $f secret }]
    } -result {NONE {The target was removed before the push service answered} 0 {} NONE {The target was removed before the push service answered} 0 {} {} 4.S}

test push-health-an-unanswered-disable-is-sent-again \
    {a removed target's disable that times out while the stream is up goes again with the enables' backoff, until it is answered; declaring the target again ends it} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node tok-1
        answer [lindex [iqs enable] end 1]
        $::_client push remove_target -serviceJid push.example.org -node tok-1
        set out {}
        foreach delay {100 160} {
            refuse [lindex [iqs disable] end 1] wait remote-server-timeout
            $::_client conn clear
            wait_ms $delay
            lappend out [nodes disable]
        }
        refuse [lindex [iqs disable] end 1] wait remote-server-timeout
        $::_client push set_target -serviceJid push.example.org -node tok-1
        answer [lindex [iqs enable] end 1]
        $::_client conn clear
        wait_ms 200
        list $out [nodes disable] [nodes enable] $::events
    } -result {{tok-1 tok-1} {} {} {}}

test push-health-no-callback-carries-the-node \
    {the module's callbacks and timers name no node: a failed one's errorInfo quotes its arguments} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node TOKEN
        refuse [lindex [iqs enable] end 1] wait internal-server-error
        $::_client push set_target -serviceJid push.example.org -node TOKEN-2
        $::_client push set_target -serviceJid push.example.org -node TOKEN-3
        $::_client push remove_target -serviceJid push.example.org -node TOKEN-3
        public
        set all [lmap id [after info] { after info $id }]
        foreach {k v} [array get [info object namespace $::_client.iq]::ResponseHandlers] { lappend all $v }
        list [regexp -all {RetryFire} $all] [regexp -all {OnTargetFlushResult} $all] \
            [regexp -all {OnRemovalFlushResult} $all] [regexp -all {OnPublicRegistered} $all] \
            [string match *TOKEN* $all]
    } -result {1 3 1 1 0}

test push-health-target-states \
    {push target_states (issue #117): each declared target registered, pending or refused with what the last <Refused> said, until the server takes it} \
    {*}$health -body {
        $::_client push set_target -serviceJid push.example.org -node good
        answer [lindex [iqs enable] end 1]
        $::_client push set_target -serviceJid push.example.org -node waits
        $::_client push set_target -serviceJid push.example.org -node bad
        refuse [lindex [iqs enable] end 1] modify not-acceptable "push is not allowed for this service"
        set first [$::_client push target_states]
        $::_client push set_target -serviceJid push.example.org -node bad
        answer [lindex [iqs enable] end 1]
        list $first [state bad] [state good]
    } -result {{{serviceJid push.example.org node good public 0 sealedMentions 0 state registered} {serviceJid push.example.org node waits public 0 sealedMentions 0 state pending} {serviceJid push.example.org node bad public 0 sealedMentions 0 state refused step enable condition not-acceptable reason {push is not allowed for this service} definitive 1}} registered registered}

test push-health-target-states-on-the-wire \
    {a frame's push target_states is answered with typed values} \
    -setup { package require tacky::core::wire } -body {
        ::tacky::core::wire::jsonify convert push/target_states \
            [list [dict create serviceJid p.example node 123 public 1 state refused step register \
                condition forbidden reason no definitive 1]]
    } -match glob -result {*"node":"123","public":true*"definitive":true*}

cleanupTests
