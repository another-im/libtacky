# Silent messages, https://ns.another.im/silent/0 (docs/protocol/silent-0.md): the
# sends' -silent (message.tcl SilentEl, WriteOrFail), what a received
# marker (or XEP-0334's proposed <no-notify/>) makes of a row and its alert
# (Classify, notify.tcl), and the marker's place outside the encryption
# (omemo.tcl SERVER_SIDE).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set NS_SILENT https://ns.another.im/silent/0

set silent_env [tacky_env -mock conn -account $acc -extra-setup {
    $::_client omemo set_enabled -jid alice@example.com -value 0
    [$::_client cget -owner] setting set -key notify_delay_ms -value 0
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    set ::alerts {}
    tacky listen notify <Notify> {apply {{ev} {
        lappend ::alerts [list [dict get $ev -jid] [dict getdef $ev -silent ""]]
    }}}
}]

proc si_latest {jid} {
    lindex [dict get [$::_client message messagestore get latest $jid] messages] end
}

proc si_last_message {} {
    set out ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "message" && [xsearch $st body -get node] ne ""} { set out $st }
    }
    return $out
}

proc si_marker {st} {
    lmap c [dict get $st children] {
        if {[dict get $c tag] ne "silent" || [dict get $c ns] ne $::NS_SILENT} continue
        set c
    }
}

test silent-a-silent-send-carries-the-marker-and-keeps-it {send -silent 1 writes <silent xmlns='https://ns.another.im/silent/0'/> as a direct child, and the row says silent; an ordinary send has neither} \
    {*}$silent_env -body {
        tacky message send -acc $acc -chat alice@example.com -body "good night" -silent 1
        set quiet [si_last_message]
        set qrow [si_latest alice@example.com]
        tacky message send -acc $acc -chat alice@example.com -body "loud"
        set loud [si_last_message]
        set lrow [si_latest alice@example.com]
        list [llength [si_marker $quiet]] [dict getdef $qrow silent 0] \
            [llength [si_marker $loud]] [dict exists $lrow silent]
    } -result {1 1 0 0}

test silent-a-retry-sends-the-marker-again {a silent row still pending is resent with its marker} \
    {*}$silent_env -body {
        $::_client message messagestore store [list [dict create \
            timestamp 100 chat_jid alice@example.com \
            from_jid user@test.example.com body "again quietly" \
            server_id "" own_id retry-silent raw_xml "" server_status pending silent 1]]
        $::_client conn clear
        $::_client message RetryPending
        llength [si_marker [si_last_message]]
    } -result {1}

test silent-a-silent-file-carries-the-marker {send_file -silent 1 (a url the host uploaded) goes out with the marker} \
    {*}$silent_env -body {
        tacky message send_file -acc $acc -chat alice@example.com -url https://up.example/a.png \
            -name a.png -size 10 -mime image/png -silent 1
        list [llength [si_marker [si_last_message]]] [dict getdef [si_latest alice@example.com] silent 0]
    } -result {1 1}

test silent-a-received-marker-makes-a-silent-row-and-a-quiet-alert {a message with the marker is stored and alerts as any, its row and its <Notify> saying silent} \
    {*}$silent_env -body {
        $::_client conn feed [j message -type chat -id s1 -from alice@example.com/phone {
            j body -body "sleep well"
            j silent -ns https://ns.another.im/silent/0
        }]
        list [dict get [si_latest alice@example.com] silent] [dict get [si_latest alice@example.com] content body] \
            $::alerts
    } -result {1 {sleep well} {{alice@example.com 1}}}

test silent-no-notify-is-read-as-silent {XEP-0334's proposed <no-notify/> is read as the marker} \
    {*}$silent_env -body {
        $::_client conn feed [j message -type chat -id s2 -from alice@example.com/phone {
            j body -body "hush"
            j no-notify -ns urn:xmpp:hints
        }]
        list [dict get [si_latest alice@example.com] silent] $::alerts
    } -result {1 {{alice@example.com 1}}}

test silent-an-ordinary-message-alerts-loudly {a message without the marker has no silent field and its <Notify> says 0} \
    {*}$silent_env -body {
        $::_client conn feed [j message -type chat -id s3 -from alice@example.com/phone {
            j body -body "wake up"
        }]
        list [dict exists [si_latest alice@example.com] silent] $::alerts
    } -result {0 {{alice@example.com 0}}}

test silent-a-muted-chat-stays-muted {a silent message to a muted chat does not alert at all} \
    {*}$silent_env -body {
        tacky notify set -acc $acc -chat alice@example.com -muted 1
        $::_client conn feed [j message -type chat -id s4 -from alice@example.com/phone {
            j body -body "quiet anyway"
            j silent -ns https://ns.another.im/silent/0
        }]
        set ::alerts
    } -result {}

test silent-a-carbon-of-our-own-silent-send-is-silent {our other device's silent send, as a sent carbon, is a silent row of ours} \
    {*}$silent_env -body {
        $::_client conn feed [j message -from user@test.example.com -to user@test.example.com/res {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -id c9 -from user@test.example.com/phone -to alice@example.com {
                        j body -body "from the phone, quietly"
                        j silent -ns https://ns.another.im/silent/0
                    }
                }
            }
        }]
        set row [si_latest alice@example.com]
        list [dict get $row is_outgoing] [dict get $row silent]
    } -result {1 1}

test silent-the-marker-is-read-outside-the-encryption-only {a decrypted OMEMO message keeps the marker beside the ciphertext and drops one inside the envelope} \
    {*}$silent_env -body {
        set outside [j message -type chat -from alice@example.com/phone -id e1 {
            j encrypted -ns urn:xmpp:omemo:2 { j header -sid 7 }
            j silent -ns https://ns.another.im/silent/0
        }]
        set inside [j message -type chat -from alice@example.com/phone -id e2 {
            j encrypted -ns urn:xmpp:omemo:2 { j header -sid 7 }
        }]
        set a [$::_client omemo SynthesisePlain $outside "text" fp v2]
        set b [$::_client omemo SynthesisePlain $inside "text" fp v2 [list [j silent -ns https://ns.another.im/silent/0]]]
        list [IsSilent $a] [IsSilent $b]
    } -result {1 0}
