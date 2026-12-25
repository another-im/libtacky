# A push target at a public App Server (push.tcl set_public_target, since
# 1.2.17): the registration command first, its secret into the enable, and
# nothing of ours -- the mute lists, the envelope key, apushCalls/apushRead --
# ever in that enable, since the account's server (not ours) forwards the
# form to the App Server. And `push support`: XEP-0357 on the account apart
# from our own App Servers on its server.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com

set public_common [tacky_env -mock conn -account $acc \
    -bound-jid user@test.example.com/res -extra-setup {
    [$::_client cget -owner] setting set -key push_mute_debounce_ms -value 50
}]

proc pub_written {} { $::_client conn get_written }

# The last ad-hoc command written to the App Server.
proc pub_command {} {
    set found ""
    foreach iq [pub_written] {
        if {[xsearch $iq command -ns http://jabber.org/protocol/commands] ne ""} { set found $iq }
    }
    return $found
}

# Every push enable written since the last clear, as {jid node fields}.
proc pub_enables {} {
    set out {}
    foreach iq [pub_written] {
        set enable [lindex [xsearch $iq enable -ns urn:xmpp:push:0] 0]
        if {$enable eq ""} continue
        set fields [dict create]
        foreach f [xsearch $enable x field] {
            dict set fields [xsearch $f -get @var] [xsearch $f value -gather body]
        }
        lappend out [list [xsearch $enable -get @jid] [xsearch $enable -get @node] $fields]
    }
    return $out
}

proc pub_answer {iq secret} {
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

proc pub_refuse {iq condition {text ""}} {
    $::_client conn feed [j iq -type error -id [xsearch $iq -get @id] -from push.another.im {
        j error -type wait {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
        }
    }]
    update idletasks
}

proc pub_ack_enables {} {
    foreach iq [pub_written] {
        if {[xsearch $iq enable -ns urn:xmpp:push:0] eq ""} continue
        $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from user@test.example.com]
    }
    update idletasks
}

proc pub_set {args} {
    set ::pub_got NONE
    set ::pub_err NONE
    $::_client push set_public_target -serviceJid push.another.im -node TOKEN \
        -module webpush {*}$args \
        -command {apply {{r} { set ::pub_got [list ok $r] }}} \
        -onerror {apply {{m} { set ::pub_err $m }}}
}

# The account's disco#info answered with FEATURES and, when XEP-0357 is not
# among them, the server's own (asked then) with SERVER ("timeout": the wait
# for it ends unanswered).
proc pub_disco_answer {features {server {}}} {
    pub_disco_of user@test.example.com $features
    if {"urn:xmpp:push:0" ni $features} { pub_disco_of test.example.com $server }
}

proc pub_disco_of {jid features} {
    set found ""
    foreach iq [pub_written] {
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] eq $jid} { set found $iq }
    }
    if {$features eq "timeout"} {
        $::_client conn feed [j iq -type error -id [xsearch $found -get @id] -from $jid {
            j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update idletasks
        return
    }
    $::_client conn feed [j iq -type result -id [xsearch $found -get @id] -from $jid {
        j query -ns http://jabber.org/protocol/disco#info {
            foreach f $features { j feature -var $f }
        }
    }]
    update idletasks
}

test push-public-runs-the-register-command-with-module-node-tag \
    {set_public_target executes https://ns.another.im/push/register/0 at the App Server with a submitted form of FORM_TYPE, push-module, node and tag, and sends no enable before its answer} \
    {*}$public_common -body {
        $::_client conn clear
        pub_set -tag t-1_A
        set iq [pub_command]
        set cmd [lindex [xsearch $iq command -ns http://jabber.org/protocol/commands] 0]
        set fields {}
        foreach f [xsearch $cmd x field] {
            lappend fields [xsearch $f -get @var] [xsearch $f value -get body]
        }
        list [xsearch $iq -get @type] [xsearch $iq -get @to] [xsearch $cmd -get @node] \
            [xsearch $cmd -get @action] [xsearch $cmd x -get @type] $fields [llength [pub_enables]]
    } -result {set push.another.im https://ns.another.im/push/register/0 execute submit {FORM_TYPE https://ns.another.im/push/register/0 push-module webpush node TOKEN tag t-1_A} 0}

test push-public-enable-carries-only-module-secret-tag \
    {the answer's secret goes into the enable at our own server with pushModule and apushTag and nothing else: no mute lists although chats are muted and rooms are on mentions} \
    {*}$public_common -body {
        $::_client chats mute -jid alice@example.com
        $::_client bookmarks item -jid quiet@conf.example.com -nick bob
        $::_client notify set -chat quiet@conf.example.com?join -muted 0 -mentions 1
        $::_client conn clear
        pub_set -tag tg
        pub_answer [pub_command] 1.SECRET
        set iq ""
        foreach w [pub_written] { if {[xsearch $w enable] ne ""} { set iq $w } }
        lassign [lindex [pub_enables] 0] jid node fields
        list $::pub_got $::pub_err [xsearch $iq -get @to] $jid $node $fields \
            [llength [pub_enables]]
    } -result {{ok {}} NONE user@test.example.com push.another.im TOKEN {FORM_TYPE http://jabber.org/protocol/pubsub#publish-options pushModule webpush secret 1.SECRET apushTag tg} 1}

test push-public-without-tag-sends-no-apushTag \
    {no -tag: neither the command's tag nor the enable's apushTag} \
    {*}$public_common -body {
        $::_client conn clear
        pub_set
        set iq [pub_command]
        set vars [lmap f [xsearch $iq command x field] { xsearch $f -get @var }]
        pub_answer $iq 1.S
        list $vars [dict keys [lindex [pub_enables] 0 2]]
    } -result {{FORM_TYPE push-module node} {FORM_TYPE pushModule secret}}

test push-public-target-stays-off-the-mute-lists-when-they-change \
    {a mute after a public target is declared enables the apush target again with the new lists and leaves the public one alone} \
    {*}$public_common -body {
        $::_client push set_target -serviceJid push.example.org -node own \
            -options {pushModule exampleIOSprod apushEncryptionPublicKey KEY=}
        pub_set
        pub_answer [pub_command] 1.S
        pub_ack_enables
        $::_client conn clear
        $::_client chats mute -jid carol@example.com
        set flag [testwait::Flag]
        after 400 [list set $flag 1]
        testwait::Block $flag 10000 "a quiet 400 ms"
        list [lmap e [pub_enables] { lindex $e 1 }] \
            [dict exists [lindex [pub_enables] 0 2] apushMuted]
    } -result {own 1}

test push-public-target-is-declared-and-flushed-on-a-fresh-session \
    {the public target is persisted with public 1 and its stored secret goes out again on the next fresh <Ready>, without the command} \
    {*}$public_common -body {
        pub_set -tag tg
        pub_answer [pub_command] 1.S
        set t [lindex [$::_client push targets] 0]
        $::_client conn clear
        $::_client bus publish <Disconnect>
        $::_client bus publish <Ready>
        update idletasks
        set cmds [llength [lmap iq [pub_written] {
            if {[xsearch $iq command -ns http://jabber.org/protocol/commands] eq ""} continue
            set iq
        }]]
        list [dict get $t public] [dict get $t muteLists] [dict get $t options] $cmds \
            [lindex [pub_enables] 0 2]
    } -result {1 1 {pushModule webpush secret 1.S apushTag tg} 0 {FORM_TYPE http://jabber.org/protocol/pubsub#publish-options pushModule webpush secret 1.S apushTag tg}}

test push-public-declared-again-unchanged-sends-no-second-enable \
    {declared again unchanged in the session that registered it (a resume included): no command and no enable, answered at once (since 1.5.0; apushd takes ten registrations an hour)} \
    {*}$public_common -body {
        pub_set
        pub_answer [pub_command] 1.S
        pub_ack_enables
        $::_client conn clear
        pub_set
        list $::pub_got [pub_command] [llength [pub_enables]]
    } -result {{ok {}} {} 0}

test push-public-a-fresh-session-runs-the-command-again \
    {on a fresh session it is declared again with the command, and an unchanged secret sends no second enable} \
    {*}$public_common -body {
        pub_set
        pub_answer [pub_command] 1.S
        $::_client bus publish <Disconnect>
        $::_client bus publish <Ready>
        update idletasks
        pub_ack_enables
        $::_client conn clear
        pub_set
        pub_answer [pub_command] 1.S
        list $::pub_got [llength [pub_enables]]
    } -result {{ok {}} 0}

test push-public-a-new-secret-enables-again \
    {a rotated secret, answered on a fresh session, replaces the stored one and is enabled at once} \
    {*}$public_common -body {
        pub_set
        pub_answer [pub_command] 1.S
        pub_ack_enables
        $::_client bus publish <Disconnect>
        $::_client bus publish <Ready>
        update idletasks
        pub_ack_enables
        $::_client conn clear
        pub_set
        pub_answer [pub_command] 2.T
        list [dict get [lindex [pub_enables] 0 2] secret] \
            [dict get [lindex [$::_client push targets] 0] options secret]
    } -result {2.T 2.T}

test push-public-refusal-is-an-error-with-the-condition \
    {a refused command reaches -onerror with its text and condition; nothing is declared, no enable sent} \
    {*}$public_common -body {
        $::_client conn clear
        pub_set
        pub_refuse [pub_command] resource-constraint "Too many registrations"
        list $::pub_got $::pub_err [llength [$::_client push targets]] [llength [pub_enables]]
    } -result {NONE {Too many registrations (resource-constraint)} 0 0}

test push-public-refusal-keeps-the-declared-one \
    {a refused renewal while the same target is declared keeps it and its secret, answered as a success} \
    {*}$public_common -body {
        pub_set -tag tg
        pub_answer [pub_command] 1.S
        pub_set -tag tg
        pub_refuse [pub_command] resource-constraint
        list $::pub_got $::pub_err [dict get [lindex [$::_client push targets] 0] options secret]
    } -result {{ok {}} NONE 1.S}

test push-public-refusal-with-another-tag-is-an-error \
    {a refusal for a target declared with another tag is not covered by the stored one} \
    {*}$public_common -body {
        pub_set -tag tg
        pub_answer [pub_command] 1.S
        pub_set -tag other
        pub_refuse [pub_command] forbidden
        list $::pub_got $::pub_err
    } -result {NONE {The push service refused the registration (forbidden)}}

test push-public-answer-without-secret-is-an-error \
    {a completed command with no secret field is an error and declares nothing} \
    {*}$public_common -body {
        pub_set
        pub_answer [pub_command] ""
        list $::pub_got $::pub_err [llength [$::_client push targets]]
    } -result {NONE {The push service answered no secret} 0}

test push-public-refused-locally-when-the-server-has-no-xep0357 \
    {once the account's disco#info and the server's answered without urn:xmpp:push:0, set_public_target says so and sends no command} \
    {*}$public_common -body {
        pub_disco_answer {}
        $::_client conn clear
        pub_set
        list $::pub_err [pub_command]
    } -result {{The account's server does not support XEP-0357 push} {}}

test push-public-argument-errors \
    {-node, -module and a valid -serviceJid are required; -tag is at most 64 of A-Za-z0-9-_} \
    {*}$public_common -body {
        set out {}
        foreach a {
            {-serviceJid push.another.im -module webpush}
            {-serviceJid push.another.im -node N}
            {-serviceJid "" -node N -module webpush}
            {-serviceJid push.another.im -node N -module webpush -tag "a b"}
        } {
            catch {$::_client push set_public_target {*}$a} e
            lappend out [string range $e 0 [string first : $e]]
        }
        set long [string repeat a 65]
        lappend out [catch {$::_client push set_public_target -serviceJid push.another.im \
            -node N -module webpush -tag $long}]
        set out
    } -result {{push set_public_target:} {push set_public_target:} {push set_public_target:} {push set_public_target:} 1}

test push-public-set-target-replaces-it \
    {set_target on the same service and node replaces the public target (public gone, its options the caller's)} \
    {*}$public_common -body {
        pub_set
        pub_answer [pub_command] 1.S
        $::_client push set_target -serviceJid push.another.im -node TOKEN -options {pushModule webpush}
        set t [lindex [$::_client push targets] 0]
        list [llength [$::_client push targets]] [dict exists $t public] [dict get $t options]
    } -result {1 0 {pushModule webpush}}

test push-public-remove-target-disables-it \
    {remove_target withdraws the public target: a <disable/> for it, and it is no longer declared} \
    {*}$public_common -body {
        pub_set
        pub_answer [pub_command] 1.S
        $::_client conn clear
        $::_client push remove_target -serviceJid push.another.im -node TOKEN
        set d [lindex [xsearch [lindex [pub_written] end] disable -ns urn:xmpp:push:0] 0]
        list [xsearch $d -get @jid] [xsearch $d -get @node] [llength [$::_client push targets]]
    } -result {push.another.im TOKEN 0}

test push-public-the-secret-is-redacted-in-the-stanza-dump \
    {the enable's secret field is blanked in a stanza dump (log_redact_node)} \
    {*}$public_common -body {
        pub_set
        pub_answer [pub_command] 1.SECRETVALUE
        set iq ""
        foreach w [pub_written] { if {[xsearch $w enable] ne ""} { set iq $w } }
        set red [log_redact_node $iq]
        list [string match *SECRETVALUE* $iq] [string match *SECRETVALUE* $red]
    } -result {1 0}

proc pub_iq_to {to ns} {
    set found ""
    foreach iq [pub_written] {
        if {[xsearch $iq -get @to] eq $to && [xsearch $iq query -ns $ns] ne ""} { set found $iq }
    }
    return $found
}

test push-support-standard-apart-from-our-services \
    {push support answers the XEP-0357 probe apart from the server's https://ns.another.im/push/* services (search's sweep), each with those features alone} \
    {*}$public_common -body {
        set before [$::_client push support]
        pub_disco_answer {urn:xmpp:push:0}
        set iq [pub_iq_to test.example.com http://jabber.org/protocol/disco#items]
        $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from test.example.com {
            j query -ns http://jabber.org/protocol/disco#items {
                j item -jid push.test.example.com
                j item -jid muc.test.example.com
            }
        }]
        update idletasks
        foreach {svc features} {
            push.test.example.com {http://jabber.org/protocol/commands https://ns.another.im/push/webpush/0 https://ns.another.im/push/fcm/0 https://ns.another.im/hints/0}
            muc.test.example.com {http://jabber.org/protocol/muc}
        } {
            set iq [pub_iq_to $svc http://jabber.org/protocol/disco#info]
            $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from $svc {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category pubsub -type push
                    foreach f $features { j feature -var $f }
                }
            }]
            update idletasks
        }
        set after [$::_client push support]
        list $before [dict get $after standard] [lmap s [dict get $after tacky] {
            list [dict get $s jid] [lsort [dict get $s features]]
        }]
    } -result {{standard unknown tacky {} apush 0} supported {{push.test.example.com {https://ns.another.im/push/fcm/0 https://ns.another.im/push/webpush/0}}}}

test push-support-named-by-the-server-alone \
    {a server that names urn:xmpp:push:0 on its own address and not on the account's (MongooseIM) is supported: a target set after that is registered and enabled} \
    {*}$public_common -body {
        pub_disco_answer {} {urn:xmpp:push:0}
        $::_client conn clear
        pub_set
        pub_answer [pub_command] 1.S
        list [dict get [$::_client push support] standard] $::pub_err [llength [pub_enables]]
    } -result {supported NONE 1}

test push-support-server-does-not-answer \
    {the account names no push and the server's own answer times out: unknown, not unsupported} \
    {*}$public_common -body {
        pub_disco_answer {} timeout
        dict get [$::_client push support] standard
    } -result unknown

test push-support-no-xep0357 \
    {a server that names urn:xmpp:push:0 neither on the account nor on its own address is unsupported} \
    {*}$public_common -body {
        pub_disco_answer {}
        dict get [$::_client push support] standard
    } -result unsupported

# ---- an account server with a mod_apush (https://ns.another.im/push/apush/0) ----
set APUSH_NS https://ns.another.im/push/apush/0
set APUSH_OPTS {apushEncryptionPublicKey KEY= apushCalls also apushRead 1}

test push-public-apush-options-wait-for-the-probe \
    {set_public_target -options: the enable waits for the account's disco#info; with https://ns.another.im/push/apush/0 there it carries the options and the mute lists beside pushModule, secret and apushTag} \
    {*}$public_common -body {
        $::_client chats mute -jid alice@example.com
        pub_set -tag tg -options $::APUSH_OPTS
        pub_answer [pub_command] 1.S
        set before [llength [pub_enables]]
        pub_disco_answer [list urn:xmpp:push:0 $::APUSH_NS]
        set f [lindex [pub_enables] 0 2]
        list $::pub_got $before [llength [pub_enables]] [dict get $f pushModule] [dict get $f secret] \
            [dict get $f apushTag] [dict get $f apushEncryptionPublicKey] [dict get $f apushCalls] \
            [dict get $f apushRead] [dict get $f apushMuted] [dict get [$::_client push support] apush]
    } -result {{ok {}} 0 1 webpush 1.S tg KEY= also 1 alice@example.com 1}

test push-public-apush-options-stay-home-without-the-feature \
    {the account's server names no https://ns.another.im/push/apush/0 (a stock mod_cloud_notify or mod_push): the enable is pushModule, secret and apushTag alone, no key, no calls, no lists} \
    {*}$public_common -body {
        $::_client chats mute -jid alice@example.com
        pub_set -tag tg -options $::APUSH_OPTS
        pub_answer [pub_command] 1.S
        pub_disco_answer {urn:xmpp:push:0}
        list [llength [pub_enables]] [lindex [pub_enables] 0 2] [dict get [$::_client push support] apush]
    } -result {1 {FORM_TYPE http://jabber.org/protocol/pubsub#publish-options pushModule webpush secret 1.S apushTag tg} 0}

test push-public-apush-known-sends-at-once \
    {the probe answered before: the enable goes with the secret's answer} \
    {*}$public_common -body {
        pub_disco_answer [list urn:xmpp:push:0 $::APUSH_NS]
        pub_set -options $::APUSH_OPTS
        pub_answer [pub_command] 1.S
        list [llength [pub_enables]] [dict get [lindex [pub_enables] 0 2] apushEncryptionPublicKey]
    } -result {1 KEY=}

test push-public-apush-target-follows-the-mute-lists \
    {with the feature, a mute enables the public target again with the new lists; with -muteLists 0 it does not, and carries none} \
    {*}$public_common -body {
        pub_disco_answer [list urn:xmpp:push:0 $::APUSH_NS]
        pub_set -options $::APUSH_OPTS
        pub_answer [pub_command] 1.S
        set ::pub_got NONE
        $::_client push set_public_target -serviceJid push.another.im -node OTHER -module webpush \
            -options $::APUSH_OPTS -muteLists 0 -command {apply {{r} { set ::pub_got ok }}}
        pub_answer [pub_command] 1.T
        pub_ack_enables
        $::_client conn clear
        $::_client chats mute -jid carol@example.com
        set flag [testwait::Flag]
        after 400 [list set $flag 1]
        testwait::Block $flag 10000 "a quiet 400 ms"
        list [lmap e [pub_enables] { lindex $e 1 }] [dict get [lindex [pub_enables] 0 2] apushMuted]
    } -result {TOKEN carol@example.com}

test push-public-apush-held-again-on-a-fresh-session \
    {a fresh <Ready> asks the account's disco#info again and holds the target's enable until it answers} \
    {*}$public_common -body {
        pub_disco_answer [list urn:xmpp:push:0 $::APUSH_NS]
        pub_set -options $::APUSH_OPTS
        pub_answer [pub_command] 1.S
        $::_client conn clear
        $::_client bus publish <Disconnect>
        $::_client bus publish <Ready>
        update idletasks
        set before [llength [pub_enables]]
        pub_disco_answer [list urn:xmpp:push:0 $::APUSH_NS]
        list $before [llength [pub_enables]] [dict get [lindex [pub_enables] 0 2] apushCalls] \
            [dict get [lindex [$::_client push targets] 0] options]
    } -result {0 1 also {pushModule webpush secret 1.S}}

test push-public-apush-options-are-checked \
    {-options takes apushEncryptionPublicKey, apushCalls and apushRead only, a key/value list} \
    {*}$public_common -body {
        set out {}
        foreach o {{pushModule x} {apushMuted a@b} {apushTag t} {secret s} {apushRead}} {
            lappend out [catch {$::_client push set_public_target -serviceJid push.another.im \
                -node N -module webpush -options $o} e]
        }
        lappend out [catch {$::_client push set_public_target -serviceJid push.another.im \
            -node N -module webpush -options {apushRead 1} -muteLists maybe}]
        set out
    } -result {1 1 1 1 1 1}

cleanupTests
