# Tests for the nick a 1:1 stanza carries (XEP-0172 §4.2, §4.3; nick.tcl's
# carried nick): it names a stranger's or an unnamed contact's chat row
# (chatlist.tcl) and their messages (author.tcl) while the roster has no
# name and no published nick outranks it. The user, through tackygram on
# 2026-10-24: "new contact writes me; it shows as a '911323' in roster".
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set NS_NICK http://jabber.org/protocol/nick

set mnick_common [tacky_env -mock conn -account $acc -bound-jid $acc/res -extra-setup {
    set ::mnick_items {}
    set ::mnick_nicks {}
    set ::mnick_authors {}
    tacky listen chatlist <Item> {apply {{ev} {
        lappend ::mnick_items [list [dict get $ev -jid] [dict get [dict get $ev -item] name]]
    }}}
    tacky listen nick <Changed> {apply {{ev} { lappend ::mnick_nicks [dict get $ev -jid] }}}
    tacky listen author <Changed> {apply {{ev} {
        if {[dict exists $ev -name]} {
            lappend ::mnick_authors [list [dict get $ev -from] [dict get $ev -name]]
        }
    }}}
}]

# A live message from $from with <nick/> $nick (none when "").
proc mnick_msg {from nick {body hi} args} {
    j message -type chat -from $from -to $::acc/res -id [incr ::mnick_id] {*}$args {
        j body -body $body
        if {$nick ne ""} { j nick -ns $::NS_NICK -body $nick }
    }
}

proc mnick_feed {stanza} { $::_client conn feed $stanza }

# The chat list's row for $jid, as `get` lists it ("" for none).
proc mnick_row {jid} {
    foreach e [$::_client chatlist get] {
        if {[dict get $e jid] eq $jid} { return $e }
    }
    return ""
}

proc mnick_name {jid} {
    set e [mnick_row $jid]
    expr {$e eq "" ? "<no row>" : [dict get $e name]}
}

# The name the author module gives $from in the 1:1 chat $chat.
proc mnick_author {chat from} {
    dict get [$::_client author get -chat $chat] $from
}

# A roster push for $jid with $name, as the server sends after a roster set
# or an approval.
proc mnick_roster_push {jid name {subscription none}} {
    mnick_feed [j iq -type set -id push[incr ::mnick_id] {
        j query -ns jabber:iq:roster {
            j item -jid $jid -name $name -subscription $subscription
        }
    }]
}

proc mnick_pep_push {from nick} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node http://jabber.org/protocol/nick {
                j item -id current { j nick -ns $::NS_NICK -body $nick }
            }
        }
    }
}

test mnick-stranger-message-names-row-and-author {a stranger's message carrying a nick names their chat row, the <Item> the list sends for it, and their messages} \
    {*}$mnick_common -body {
        mnick_feed [mnick_msg 911323@tg.example.com/tg Ivan]
        update
        list [mnick_name 911323@tg.example.com] \
             [lindex $::mnick_items end] \
             [mnick_author 911323@tg.example.com 911323@tg.example.com] \
             [$::_client nick get -jid 911323@tg.example.com]
    } -result {Ivan {911323@tg.example.com Ivan} Ivan {}}

test mnick-later-nick-renames {a later message with another nick renames the row and the author, told as nick <Changed>, chatlist <Item> and author <Changed>} \
    {*}$mnick_common -body {
        mnick_feed [mnick_msg 911323@tg.example.com/tg Ivan]
        mnick_author 911323@tg.example.com 911323@tg.example.com
        set ::mnick_items {}
        set ::mnick_nicks {}
        mnick_feed [mnick_msg 911323@tg.example.com/tg "Ivan Petrov"]
        update
        list [mnick_name 911323@tg.example.com] [lindex $::mnick_items end] \
             $::mnick_nicks [lindex $::mnick_authors end]
    } -result {{Ivan Petrov} {911323@tg.example.com {Ivan Petrov}} 911323@tg.example.com {911323@tg.example.com {Ivan Petrov}}}

test mnick-same-nick-again-is-quiet {the same nick again changes nothing and says nothing} \
    {*}$mnick_common -body {
        mnick_feed [mnick_msg 911323@tg.example.com/tg Ivan]
        set ::mnick_nicks {}
        mnick_feed [mnick_msg 911323@tg.example.com/tg Ivan]
        list [mnick_name 911323@tg.example.com] $::mnick_nicks
    } -result {Ivan {}}

test mnick-roster-name-outranks {a roster name set afterwards outranks the carried nick, in the row and the author} \
    {*}$mnick_common -body {
        mnick_feed [mnick_msg 911323@tg.example.com/tg Ivan]
        mnick_author 911323@tg.example.com 911323@tg.example.com
        mnick_roster_push 911323@tg.example.com "Ivan from work"
        set after [list [mnick_name 911323@tg.example.com] \
            [mnick_author 911323@tg.example.com 911323@tg.example.com]]
        # A later message's nick is not taken for a JID the roster names.
        mnick_feed [mnick_msg 911323@tg.example.com/tg Mallory]
        lappend after [mnick_name 911323@tg.example.com] \
            [$::_client nick Carried 911323@tg.example.com]
    } -result {{Ivan from work} {Ivan from work} {Ivan from work} Ivan}

test mnick-pep-nick-outranks {a published nickname outranks the carried one, and a carried nick heard under it re-emits nothing} \
    {*}$mnick_common -body {
        # PEP nicks are taken from contacts only: an unnamed contact.
        mnick_roster_push bob@example.com "" both
        mnick_feed [mnick_msg bob@example.com/phone Bobby]
        set first [mnick_name bob@example.com]
        mnick_feed [mnick_pep_push bob@example.com Robert]
        set ::mnick_nicks {}
        mnick_feed [mnick_msg bob@example.com/phone Bob2]
        list $first [mnick_name bob@example.com] \
             [mnick_author bob@example.com bob@example.com] $::mnick_nicks \
             [$::_client nick Carried bob@example.com]
    } -result {Bobby Robert Robert {} Bob2}

test mnick-roster-named-jid-not-renamed {a message nick never renames a contact the roster names, nor is it kept} \
    {*}$mnick_common -body {
        mnick_roster_push alice@example.com Alice both
        mnick_feed [mnick_msg alice@example.com/phone "Your Bank"]
        list [mnick_name alice@example.com] \
             [mnick_author alice@example.com alice@example.com] \
             [$::_client nick Carried alice@example.com] $::mnick_nicks
    } -result {Alice Alice {} {}}

test mnick-room-message-does-nothing {a room's groupchat and an occupant's PM carrying a nick name nobody} \
    {*}$mnick_common -body {
        $::_client muc join -jid room@muc.example.com -nick me
        mnick_feed [j presence -from room@muc.example.com/me {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation member
                j status -code 110
            }
        }]
        mnick_feed [j message -type groupchat -from room@muc.example.com/mallory -id g1 {
            j body -body hi
            j nick -ns $::NS_NICK -body Mallory
        }]
        mnick_feed [mnick_msg room@muc.example.com/mallory Mallory pm]
        mnick_feed [j message -type chat -from room@muc.example.com/eve -id p2 {
            j body -body pm
            j nick -ns $::NS_NICK -body Eve
            j x -ns http://jabber.org/protocol/muc#user
        }]
        list [$::_client nick Carried room@muc.example.com] \
             [$::_client nick Carried room@muc.example.com/mallory] \
             [mnick_name room@muc.example.com/mallory] $::mnick_nicks
    } -result {{} {} mallory {}}

test mnick-relayed-and-own-copies-do-nothing {a room's relayed message from an unknown room, a groupchat-typed one, and the carbon of our own send name nobody} \
    {*}$mnick_common -body {
        # A room we do not know relays (a muc#user <x/>, bare from).
        mnick_feed [j message -from room2@muc.example.com -id r1 {
            j body -body relayed
            j nick -ns $::NS_NICK -body Relay
            j x -ns http://jabber.org/protocol/muc#user
        }]
        mnick_feed [j message -type groupchat -from carol@example.com -id r2 {
            j body -body hi
            j nick -ns $::NS_NICK -body Carol
        }]
        # Our own send, from another device (a sent carbon's inner message).
        mnick_feed [j message -from $::acc -to $::acc/res -id r3 {
            j sent -ns urn:xmpp:carbons:2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j message -type chat -from $::acc/other -to dave@example.com -id r3in {
                        j body -body hi
                        j nick -ns $::NS_NICK -body Me
                    }
                }
            }
        }]
        list [$::_client nick Carried room2@muc.example.com] \
             [$::_client nick Carried carol@example.com] \
             [$::_client nick Carried dave@example.com] \
             [$::_client nick Carried $::acc] $::mnick_nicks
    } -result {{} {} {} {} {}}

test mnick-older-archived-nick-does-not-undo {the newest stanza's nick wins: an archive page read after a live message does not bring an older nick back, a newer one does} \
    {*}$mnick_common -body {
        mnick_feed [mnick_msg 911323@tg.example.com/tg Ivan]
        set old [j message -type chat -from 911323@tg.example.com/tg -to $::acc {
            j body -body old
            j nick -ns $::NS_NICK -body "Old Ivan"
        }]
        tacky_catchup_run \
            [dict create complete 1 messages [list [j result -ns urn:xmpp:mam:2 -id a1 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:00Z
                    j #as-is $old
                }
            }]]]
        set first [mnick_name 911323@tg.example.com]
        set new [j message -type chat -from 911323@tg.example.com/tg -to $::acc {
            j body -body new
            j nick -ns $::NS_NICK -body "New Ivan"
        }]
        set stamp [clock format [expr {[clock seconds] + 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        tacky_catchup_run \
            [dict create complete 1 messages [list [j result -ns urn:xmpp:mam:2 -id a2 {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp $stamp
                    j #as-is $new
                }
            }]]]
        list $first [mnick_name 911323@tg.example.com]
    } -result {Ivan {New Ivan}}

test mnick-subscribe-nick-names-approved-row {a subscribe's nick names the row once approved with no name of the host's, and a host's roster name outranks it} \
    {*}$mnick_common -body {
        mnick_feed [j presence -type subscribe -from 911323@tg.example.com {
            j nick -ns $::NS_NICK -body Ivan
        }]
        $::_client roster approve -jid 911323@tg.example.com
        # The server's push for the approval: an item with no name.
        set ::mnick_items {}
        mnick_roster_push 911323@tg.example.com "" from
        set unnamed [list [mnick_name 911323@tg.example.com] [lindex $::mnick_items end]]
        # The host's `roster item -name` comes back as a push with the name.
        $::_client roster item -jid 911323@tg.example.com -name "Ivan P"
        mnick_roster_push 911323@tg.example.com "Ivan P" from
        list {*}$unnamed [mnick_name 911323@tg.example.com] [lindex $::mnick_items end]
    } -result {Ivan {911323@tg.example.com Ivan} {Ivan P} {911323@tg.example.com {Ivan P}}}

test mnick-survives-a-reopen {the carried nick is kept in the store and names the row and the author after a restart} \
    {*}[tacky_env -mock conn \
        -extra-setup {tacky_store create mnstore} \
        -extra-cleanup {catch {n2 destroy}; catch {n1 destroy}; mnstore destroy}] \
    -body {
        tacky_client create n1 -store mnstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        n1 configure -jid user@test.example.com/res
        n1.conn feed [mnick_msg 911323@tg.example.com/tg Ivan]
        n1 destroy
        tacky_client create n2 -store mnstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        n2 configure -jid user@test.example.com/res
        set row ""
        foreach e [n2 chatlist get] {
            if {[dict get $e jid] eq "911323@tg.example.com"} { set row [dict get $e name] }
        }
        list $row [dict get [n2 author get -chat 911323@tg.example.com] 911323@tg.example.com] \
             [n2 nick Carried 911323@tg.example.com]
    } -result {Ivan Ivan Ivan}

cleanupTests

test mnick-the-row-says-where-its-name-comes-from \
    {AUDIT 2026-10-25 #20: a person's row carries name_source: carried for a stranger's carried nick, pep for a published one, roster for the user's own name; '' for a row nothing names} \
    {*}$mnick_common -body {
        mnick_feed [mnick_msg stranger@example.com/x Mom]
        mnick_roster_push bob@example.com "" both
        mnick_feed [mnick_msg bob@example.com/phone Bobby]
        mnick_feed [mnick_pep_push bob@example.com Robert]
        mnick_roster_push carol@example.com Carol both
        mnick_feed [mnick_msg carol@example.com/x ""]
        mnick_feed [mnick_msg nobody@example.com/x ""]
        lmap jid {stranger@example.com bob@example.com carol@example.com nobody@example.com} {
            set e [mnick_row $jid]
            list [dict get $e name] [dict get $e name_source]
        }
    } -result {{Mom carried} {Robert pep} {Carol roster} {{} {}}}

test mnick-a-carried-nick-loses-invisible-and-control-characters \
    {AUDIT 2026-10-25 #20: a carried nick's bidi overrides and isolates, zero-width characters, the BOM and C1 controls are taken out (C0 and C1 controls become spaces), so it cannot reverse or hide what the row shows} \
    {*}$mnick_common -body {
        mnick_feed [mnick_msg a@example.com/x "‮evil‬ Mo​m﻿"]
        mnick_feed [mnick_msg b@example.com/x "⁧Ann⁩\u0085Lee‍"]
        list [mnick_name a@example.com] [mnick_name b@example.com]
    } -result {{evil Mom} {Ann Lee}}

proc mnick_ask {jid nick} {
    mnick_feed [j presence -type subscribe -from $jid { j nick -ns $::NS_NICK -body $nick }]
}
proc mnick_carried {} { lsort [dict keys [$::_client nick Names]] }

test mnick-a-refused-or-blocked-strangers-nick-goes \
    {the nick of a contact request goes with the request declined and with the JID or its domain blocked; whoever wrote to us or is in the roster keeps it} \
    {*}$mnick_common -body {
        foreach jid {a@example.com b@example.com c@example.net d@example.org wrote@example.com} { mnick_ask $jid Nick }
        mnick_feed [mnick_msg wrote@example.com/x Mom]
        mnick_roster_push listed@example.com "" both
        mnick_ask listed@example.com Bobby
        set out [list [llength [mnick_carried]]]
        foreach jid {a@example.com wrote@example.com listed@example.com} { $::_client roster deny -jid $jid }
        lappend out [mnick_carried]
        $::_client emit blocking <Changed> -list {b@example.com example.net wrote@example.com}
        lappend out [mnick_carried]
    } -result {6 {b@example.com c@example.net d@example.org listed@example.com wrote@example.com} {d@example.org listed@example.com wrote@example.com}}

test mnick-strangers-requests-keep-a-bounded-number-of-nicks \
    {of the nicks contact requests carried only the newest are kept, one of a person with a history is not counted} \
    {*}$mnick_common -body {
        set was $::tacky_nick::CarriedLoose
        set ::tacky_nick::CarriedLoose 2
        try {
            mnick_feed [mnick_msg wrote@example.com/x Mom]
            foreach n {1 2 3 4} { mnick_ask s$n@example.com N$n; after 3 }
            mnick_carried
        } finally { set ::tacky_nick::CarriedLoose $was }
    } -result {s3@example.com s4@example.com wrote@example.com}
