# A fresh bind's traffic, counted (lane C of 2026-11-03, after an Android log
# where a phone's fresh bind sent 35 IQs before its initial presence, 44
# disco#info -- a Telegram gateway asked seven times, the conference service
# once per room -- a vCard per room at every join and the same refused OMEMO
# bundles at every connect). The client is a full one over mock_conn and the
# server is ::storm::serve below, which answers everything the client writes
# the way a plain ejabberd would: an account with M contacts on three
# domains, a gateway (identity gateway, its own rooms), N rooms on the
# conference service, rooms with no avatar.
#
# The numbers each test prints (`storm:` lines) are what the report of the
# change quotes; the assertions hold the shape: the initial presence follows
# the must-haves only, each entity is asked its disco#info once, and a
# reconnect asks no room for a vCard it found empty.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set ACC user@example.test

namespace eval ::storm {
    variable ACC user@example.test
    variable ME user@example.test/res
    variable DOMAIN example.test
    variable CONF conference.example.test
    variable GW tg.example
    variable N 6
    variable M 12
    # What the gateway is: telegram, or matrix (speaking https://ns.another.im/megolm/0).
    variable GwType telegram
    # How many written stanzas serve has answered.
    variable Seen 0
}

proc ::storm::conn {args} { $::_client conn {*}$args }

proc ::storm::rooms {} {
    variable N; variable CONF; variable GW
    set out {}
    for {set i 1} {$i <= $N} {incr i} { lappend out room$i@$CONF }
    lappend out -100$N@$GW
    return $out
}

proc ::storm::contacts {} {
    variable M
    set out {}
    for {set i 1} {$i <= $M} {incr i} { lappend out c$i@d[expr {$i % 3}].example }
    return $out
}

proc ::storm::info {to} {
    variable DOMAIN; variable ACC; variable CONF; variable GW
    j query -ns http://jabber.org/protocol/disco#info {
        if {$to eq "" || $to eq $DOMAIN} {
            j identity -category server -type im
            foreach f {urn:xmpp:carbons:2 urn:xmpp:blocking urn:xmpp:mam:2} { j feature -var $f }
        } elseif {$to eq $ACC} {
            j identity -category account -type registered
            j identity -category pubsub -type pep
            foreach f {http://jabber.org/protocol/pubsub#publish-options urn:xmpp:mam:2
                    urn:xmpp:push:0 urn:xmpp:sid:0} { j feature -var $f }
        } elseif {$to eq $CONF} {
            j identity -category conference -type text
            j feature -var http://jabber.org/protocol/muc
        } elseif {$to eq $GW} {
            j identity -category gateway -type $::storm::GwType
            j identity -category conference -type text
            j feature -var jabber:iq:register
            if {$::storm::GwType eq "matrix"} { j feature -var https://ns.another.im/megolm/0 }
        } elseif {[string match *@* $to]} {
            j identity -category conference -type text
            foreach f {http://jabber.org/protocol/muc muc_public muc_open muc_semianonymous
                    urn:xmpp:mam:2 urn:xmpp:sid:0 vcard-temp} { j feature -var $f }
        } else {
            j identity -category server -type im
        }
    }
}

# Answer what the client wrote since the last call; how many stanzas that was.
proc ::storm::answer {} {
    variable Seen; variable ME; variable DOMAIN; variable CONF; variable GW
    set written [::storm::conn get_written]
    set fresh [lrange $written $Seen end]
    set Seen [llength $written]
    foreach st $fresh {
        set tag [dict get $st tag]
        set to [xsearch $st -get @to]
        if {$tag eq "presence" && $to ne "" && [xsearch $st x -ns http://jabber.org/protocol/muc] ne ""} {
            set room [jid bare $to]
            ::storm::conn feed [j presence -from $to -to $ME {
                j x -ns http://jabber.org/protocol/muc#user {
                    j item -role participant -affiliation member
                    j status -code 110
                }
            }]
            continue
        }
        if {$tag ne "iq" || [xsearch $st -get @type] ni {get set}} continue
        set id [xsearch $st -get @id]
        set child [lindex [dict get $st children] 0]
        set ns [dict get $child ns]
        set from [expr {$to eq "" ? $DOMAIN : $to}]
        switch -- $ns {
            http://jabber.org/protocol/disco#info {
                set payload [::storm::info $to]
                ::storm::conn feed [j iq -type result -id $id -from $from -to $ME { j #as-is $payload }]
            }
            http://jabber.org/protocol/disco#items {
                ::storm::conn feed [j iq -type result -id $id -from $from -to $ME {
                    j query -ns http://jabber.org/protocol/disco#items {
                        if {$from eq $DOMAIN} {
                            j item -jid $CONF
                            j item -jid $GW
                        }
                    }
                }]
            }
            jabber:iq:roster {
                ::storm::conn feed [j iq -type result -id $id -to $ME {
                    j query -ns jabber:iq:roster {
                        j item -jid $GW -subscription both
                        foreach c [::storm::contacts] { j item -jid $c -subscription both }
                    }
                }]
            }
            http://jabber.org/protocol/pubsub {
                set node [xsearch $child items -get @node]
                if {$node eq "urn:xmpp:bookmarks:1"} {
                    ::storm::conn feed [j iq -type result -id $id -to $ME {
                        j pubsub -ns http://jabber.org/protocol/pubsub {
                            j items -node urn:xmpp:bookmarks:1 {
                                foreach r [::storm::rooms] {
                                    j item -id $r {
                                        j conference -ns urn:xmpp:bookmarks:1 -autojoin true {
                                            j nick -body me
                                        }
                                    }
                                }
                            }
                        }
                    }]
                } else {
                    ::storm::conn feed [j iq -type error -id $id -from $from -to $ME {
                        j error -type cancel {
                            j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
                        }
                    }]
                }
            }
            urn:xmpp:mam:2 {
                ::storm::conn feed [j iq -type result -id $id -from $from -to $ME {
                    j fin -ns urn:xmpp:mam:2 -complete true {
                        j set -ns http://jabber.org/protocol/rsm { j count -body 0 }
                    }
                }]
            }
            https://ns.another.im/megolm/0 {
                # The gateway's own protocol is not played here.
                ::storm::conn feed [j iq -type error -id $id -from $from -to $ME {
                    j error -type cancel {
                        j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    }
                }]
            }
            vcard-temp {
                ::storm::conn feed [j iq -type error -id $id -from $from -to $ME {
                    j vCard -ns vcard-temp
                    j error -type cancel {
                        j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    }
                }]
            }
            default {
                ::storm::conn feed [j iq -type result -id $id -from $from -to $ME]
            }
        }
    }
    return [llength $fresh]
}

proc ::storm::serve {} {
    for {set i 0} {$i < 50} {incr i} {
        update
        if {[::storm::answer] == 0} {
            after 20 {set ::storm::tick 1}
            vwait ::storm::tick
            if {[::storm::answer] == 0} return
        }
    }
}

# A fresh bind, served to the end: the stanzas it wrote, from $from on.
proc ::storm::connect {} {
    set from [llength [::storm::conn get_written]]
    set ::storm::Seen $from
    ::storm::conn configure -bound-jid $::storm::ME
    ::storm::conn fire_ready 0
    ::storm::serve
    lrange [::storm::conn get_written] $from end
}

proc ::storm::iqs {stanzas} {
    lmap st $stanzas { expr {[dict get $st tag] eq "iq" ? $st : [continue]} }
}

# The IQs written before the first presence of our own (none to anyone).
proc ::storm::before_presence {stanzas} {
    set n 0
    foreach st $stanzas {
        if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq ""} { return $n }
        if {[dict get $st tag] eq "iq"} { incr n }
    }
    return -1
}

# The namespaces of those IQs, in order.
proc ::storm::before_presence_ns {stanzas} {
    set out {}
    foreach st $stanzas {
        if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq ""} break
        if {[dict get $st tag] eq "iq"} {
            lappend out [dict get [lindex [dict get $st children] 0] ns]
        }
    }
    return $out
}

proc ::storm::disco_info_by_jid {stanzas} {
    set out [dict create]
    foreach st [::storm::iqs $stanzas] {
        if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        # A room's reserved-nick query (XEP-0045 7.12) is another node.
        if {[xsearch $st query -get @node] ne ""} continue
        dict incr out [xsearch $st -get @to]
    }
    return $out
}

proc ::storm::room_vcards {stanzas} {
    set n 0
    foreach st [::storm::iqs $stanzas] {
        if {[xsearch $st vCard -ns vcard-temp] ne "" && [xsearch $st -get @to] in [::storm::rooms]} {
            incr n
        }
    }
    return $n
}

proc ::storm::report {label stanzas} {
    set info [::storm::disco_info_by_jid $stanzas]
    set total 0
    set dup 0
    dict for {jid n} $info { incr total $n; if {$n > 1} { incr dup [expr {$n - 1}] } }
    puts "storm: $label: [llength [::storm::iqs $stanzas]] IQs,\
        [::storm::before_presence $stanzas] before the initial presence,\
        $total disco#info ($dup repeated), [::storm::room_vcards $stanzas] room vCards"
}

set storm_env [tacky_env -mock conn -account $ACC -extra-setup {
    set ::storm::Seen 0
} -extra-cleanup {
    set ::storm::Seen 0
    set ::storm::GwType telegram
    catch {[$::_client cget -owner] setting set -key olm_enabled -value ""}
}]

# The account's own nodes asked for (pubsub items gets with no `to`), in order.
proc ::storm::own_nodes {stanzas} {
    set out {}
    foreach st [::storm::iqs $stanzas] {
        if {[xsearch $st -get @type] ne "get" || [xsearch $st -get @to] ne ""} continue
        set node [xsearch $st pubsub items -get @node]
        if {$node ne ""} { lappend out $node }
    }
    return $out
}

# Whose first questions go ahead is said exactly: each of those IQs that is
# no must-have, by its type and node (its namespace where it names none).
proc ::storm::ahead {stanzas} {
    set out {}
    foreach st $stanzas {
        if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq ""} break
        if {[dict get $st tag] ne "iq"} continue
        set child [lindex [dict get $st children] 0]
        set ns [dict get $child ns]
        if {$ns in {jabber:iq:roster urn:xmpp:carbons:2 urn:xmpp:mam:2 urn:xmpp:blocking}} continue
        set what [lindex [dict get $child children] 0]
        lappend out [xsearch $st -get @type] \
            [expr {$what eq "" ? $ns : "[dict get $what tag] [xsearch $what -get @node]"}]
    }
    return $out
}

test storm-presence-follows-the-must-haves-only \
    {a fresh bind of a device that has its OMEMO identity writes the roster, carbons, the blocklist and the archive's catch-up before its initial presence, and everything else the modules ask after it} \
    {*}$storm_env -body {
        ::storm::connect
        ::storm::conn fire_disconnect "gone"
        set out [::storm::connect]
        ::storm::report "fresh bind, N=$::storm::N rooms, M=$::storm::M contacts" $out
        set must [lsort -unique [::storm::before_presence_ns $out]]
        list [expr {[::storm::before_presence $out] >= 0}] [::storm::ahead $out] $must
    } -result {1 {} {jabber:iq:roster urn:xmpp:carbons:2 urn:xmpp:mam:2}}

test storm-a-new-device-asks-for-its-lists-before-its-presence-too \
    {a device with no OMEMO identity yet asks three things more ahead of its presence, the configuration of our OMEMO 2 bundles node and our two device lists, and nothing else; the presence goes in the same turn, with not one answer in} \
    {*}$storm_env -body {
        ::storm::conn configure -bound-jid $::storm::ME
        set from [llength [::storm::conn get_written]]
        ::storm::conn fire_ready 0
        set out [lrange [::storm::conn get_written] $from end]
        set ::storm::Seen $from
        ::storm::serve
        list [expr {[::storm::before_presence $out] >= 0}] [::storm::ahead $out] \
            [lsort -unique [lmap n [::storm::before_presence_ns $out] { expr {[string match *pubsub* $n] ? [continue] : $n} }]]
    } -result {1 {get {configure urn:xmpp:omemo:2:bundles} get {items urn:xmpp:omemo:2:devices} get {items eu.siacs.conversations.axolotl.devicelist}} {jabber:iq:roster urn:xmpp:carbons:2 urn:xmpp:mam:2}}

test storm-each-entity-is-asked-its-disco-info-once \
    {the server, our account, the conference service and the gateway are each asked once however many modules and rooms need them} \
    {*}$storm_env -body {
        set out [::storm::connect]
        set info [::storm::disco_info_by_jid $out]
        set repeated [dict filter $info value {[2-9]*}]
        list $repeated [dict getdef $info $::storm::GW 0] [dict getdef $info $::storm::CONF 0] \
            [dict getdef $info $::storm::ACC 0] [dict getdef $info $::storm::DOMAIN 0]
    } -result {{} 1 1 1 1}

test storm-a-room-without-an-avatar-is-not-asked-again \
    {a room whose vCard has no avatar is asked once; the next connect's joins ask it nothing} \
    {*}$storm_env -body {
        set first [::storm::connect]
        ::storm::conn fire_disconnect "gone"
        set second [::storm::connect]
        ::storm::report "reconnect" $second
        list [::storm::room_vcards $first] [::storm::room_vcards $second]
    } -result [list [expr {$::storm::N + 1}] 0]

test storm-the-same-push-target-is-not-enabled-twice \
    {a host declaring its push target again, unchanged, after the <Ready> flush sent it, sends nothing} \
    {*}$storm_env -body {
        tacky push set_target -acc $ACC -serviceJid push.example.test -node tok1
        ::storm::connect
        set n0 [llength [::storm::conn get_written]]
        tacky push set_target -acc $ACC -serviceJid push.example.test -node tok1
        set same [expr {[llength [::storm::conn get_written]] - $n0}]
        tacky push set_target -acc $ACC -serviceJid push.example.test -node tok2
        list $same [expr {[llength [::storm::conn get_written]] - $n0}]
    } -result {0 1}

# The archive's peek is what the user waits for: on a fresh bind with an
# archive position it is written ahead of every list of the account's own
# nodes, whose answers (an OMEMO trust list of 47 KB in a dump of
# 2026-11-06) would otherwise stand in front of the page.
test storm-the-peek-goes-ahead-of-the-account-nodes \
    {with an archive position, the account's catch-up query is written before any of the account's own ns.another.im nodes is asked for} \
    {*}$storm_env -body {
        $::_client message messagestore store [list [dict create timestamp 1000000 \
            chat_jid alice@example.com from_jid alice@example.com/phone body hello \
            server_id s1 own_id "" raw_xml ""]]
        set out [::storm::connect]
        set mam -1
        set tacky -1
        set i 0
        foreach st $out {
            if {$mam < 0 && [xsearch $st query -ns urn:xmpp:mam:2] ne "" && [xsearch $st -get @to] eq ""} {
                set mam $i
            }
            if {$tacky < 0 && [string match https://ns.another.im/* [xsearch $st pubsub items -get @node]]} {
                set tacky $i
            }
            incr i
        }
        list [expr {$mam >= 0}] [expr {$tacky > $mam}]
    } -result {1 1}

test storm-no-matrix-lists-without-a-matrix-gateway \
    {an account whose server and roster have no Matrix gateway asks for none of the Matrix lists at a fresh bind, nor at the next} -constraints {omemoBuilt olmBuilt} \
    {*}$storm_env -body {
        set first [::storm::own_nodes [::storm::connect]]
        ::storm::conn fire_disconnect "gone"
        set second [::storm::own_nodes [::storm::connect]]
        list [lsearch -all -inline -glob $first https://ns.another.im/matrix-*] \
            [lsearch -all -inline -glob $second https://ns.another.im/matrix-*] \
            [expr {"https://ns.another.im/omemo-trust/0" in $first}]
    } -result {{} {} 1}

test storm-matrix-old-lists-are-read-once-to-move-them \
    {an account with a Matrix gateway in its roster asks for each 1.3.10 Matrix list once, at the first bind when the gateway answers, to move it into the sync store; the next bind asks for neither} -constraints {omemoBuilt olmBuilt} \
    {*}$storm_env -body {
        set ::storm::GwType matrix
        # On (unset is on since 1.3.0), said outright.
        [$::_client cget -owner] setting set -key olm_enabled -value 1
        $::_client matrix OnSetting olm_enabled 1
        set first [::storm::own_nodes [::storm::connect]]
        ::storm::conn fire_disconnect "gone"
        set second [::storm::own_nodes [::storm::connect]]
        list [lsearch -all -inline -glob $first https://ns.another.im/matrix-*] \
            [lsearch -all -inline -glob $second https://ns.another.im/matrix-*] \
            [$::_client sync moved matrix-secrets] [$::_client sync moved matrix-verified]
    } -result {{https://ns.another.im/matrix-secrets/0 https://ns.another.im/matrix-verified/0} {} 1 1}

test storm-a-matrix-verification-goes-to-the-store-not-to-the-old-node \
    {a user verified here goes into the sync store's verified tier; nothing is asked of or published to the 1.3.10 node matrix-verified/0} -constraints {omemoBuilt olmBuilt} \
    {*}$storm_env -body {
        ::storm::connect
        set from [llength [::storm::conn get_written]]
        $::_client matrix Put xsign_verified/@bob:matrix.org {master M1 signed {} ts 5}
        $::_client matrix VerifiedChanged @bob:matrix.org
        ::storm::serve
        set out [lrange [::storm::conn get_written] $from end]
        list [::storm::own_nodes $out] \
            [llength [lmap st $out { expr {[string match https://ns.another.im/matrix-* [xsearch $st pubsub publish -get @node]] ? $st : [continue]} }]] \
            [dict get [[$::_client sync tier verified] own_get matrix-verified/@bob:matrix.org] value]
    } -result {{} 0 {{"master":"M1"}}}

cleanupTests
