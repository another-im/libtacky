# The MIX family (tacky/xmpp/modules/mix.tcl and its tree mix/): XEP-0369
# MIX-CORE, XEP-0403 MIX-PRESENCE, XEP-0404 MIX-ANON, XEP-0405 MIX-PAM,
# XEP-0406 MIX-ADMIN, XEP-0407 MIX-MISC and XEP-0408 MIX-MUC interop.
# The module, since 1.3.0, against an in-process channel and service that
# answer what the client writes (fake_run): joining and leaving through our
# own server, the roster's channel marks, a channel's messages filed as a
# room's (channel?join), our sends and their reflection, participants,
# information, presence, retraction, invitations, administration, and the
# refusals. Below them the builders and parsers of ::tacky::mix, held to
# the specifications' own examples (fetched from xmpp.org 2026-10-27): each
# example parses to what it says, and a builder fed what was parsed writes
# the example back, element for element.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc hag66@shakespeare.example
set CH coven@mix.shakespeare.example
set SVC mix.shakespeare.example
set PID 123456
set mix_env [tacky_env -mock conn -account $acc -extra-setup { fake_reset }]

proc mix_parse {text} { ::tacky::core::xml::parse $text }

# -- the fake channel and service ---------------------------------------------
#
# ::fake: answered (the iq ids answered), refuse {what condition ..} (an
# operation refused: client-join, items:<node>, setnick, invite, ...),
# drop (nodes the channel will not subscribe us to), items {node {{id xml}
# ..}}, published {{node id xml} ..}, retracted {{node id} ..}, mam (the
# archive's messages, oldest first: {id stamp xml}), roster (item xml).

proc fake_reset {} {
    set ::fake [dict create answered {} refuse {} drop {} items {} published {} \
        retracted {} mam {} roster {}]
}

proc fake_item {node id xml} {
    set items [dict getdef [dict get $::fake items] $node {}]
    dict set ::fake items $node [linsert $items end [list $id $xml]]
}

proc reply {iq payload} {
    $::_client.conn feed [j iq -type result -from [xsearch $iq -get @to] -id [xsearch $iq -get @id] {
        if {$payload ne ""} { j #as-is $payload }
    }]
}

proc refuse {iq cond} {
    $::_client.conn feed [j iq -type error -from [xsearch $iq -get @to] -id [xsearch $iq -get @id] {
        j error -type cancel { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

# Answer every iq the client wrote and nobody answered yet, until none is left.
proc fake_run {} {
    for {set round 0} {$round < 20} {incr round} {
        set todo {}
        foreach st [$::_client.conn get_written] {
            if {[dict get $st tag] ne "iq"} continue
            set id [xsearch $st -get @id]
            if {$id in [dict get $::fake answered]} continue
            dict lappend ::fake answered $id
            lappend todo $st
        }
        if {![llength $todo]} return
        foreach st $todo { fake_answer $st }
    }
}

proc refused {iq what} {
    if {[dict exists $::fake refuse $what]} {
        refuse $iq [dict get $::fake refuse $what]
        return 1
    }
    return 0
}

proc fake_answer {iq} {
    set child [lindex [dict get $iq children] 0]
    if {$child eq ""} return
    set tag [dict get $child tag]
    set ns [dict get $child ns]
    set to [xsearch $iq -get @to]
    switch -- $ns/$tag {
        urn:xmpp:mix:pam:2/client-join {
            if {[refused $iq client-join]} return
            set channel [xsearch $child -get @channel]
            set join [xsearch $child join -get node]
            set nodes [lmap n [xsearch $join subscribe -gather @node] {
                if {$n in [dict get $::fake drop]} continue
                set n
            }]
            set nick [xsearch $join nick -get body]
            dict set ::fake joined [list $channel $nodes $nick [xsearch $iq -get @type]]
            # ejabberd 26.09 names its answer urn:xmpp:mix:core:1, the join inside it too.
            set ans [expr {[dict exists $::fake ejabberd] ? "urn:xmpp:mix:core:1" : "urn:xmpp:mix:pam:2"}]
            reply $iq [j client-join -ns $ans {
                j join -ns urn:xmpp:mix:core:1 -jid $::PID#$channel {
                    foreach n $nodes { j subscribe -node $n }
                    if {$nick ne ""} { j nick -body $nick }
                }
            }]
        }
        urn:xmpp:mix:pam:2/client-leave {
            if {[refused $iq client-leave]} return
            dict set ::fake left [xsearch $child -get @channel]
            reply $iq [j client-leave -ns urn:xmpp:mix:pam:2 { j leave -ns urn:xmpp:mix:core:1 }]
        }
        urn:xmpp:mix:core:1/setnick {
            if {[refused $iq setnick]} return
            reply $iq [j setnick -ns urn:xmpp:mix:core:1 { j nick -body [xsearch $child nick -get body]-1 }]
        }
        urn:xmpp:mix:core:1/create {
            if {[refused $iq create]} return
            set name [xsearch $child -get @channel]
            if {$name eq ""} { set name adhoc42 }
            reply $iq [j create -ns urn:xmpp:mix:core:1 -channel $name]
        }
        urn:xmpp:mix:core:1/destroy {
            if {[refused $iq destroy]} return
            dict set ::fake destroyed [list $to [xsearch $child -get @channel]]
            reply $iq ""
        }
        urn:xmpp:mix:misc:0/register {
            if {[refused $iq register]} return
            reply $iq [j register -ns urn:xmpp:mix:misc:0 { j nick -body [xsearch $child nick -get body] }]
        }
        urn:xmpp:mix:misc:0/invite {
            if {[refused $iq invite]} return
            set invitee [xsearch $child invitee -get body]
            dict set ::fake invite_type [xsearch $iq -get @type]
            reply $iq [j invite -ns urn:xmpp:mix:misc:0 {
                j invitation {
                    j inviter -body $::acc
                    j invitee -body $invitee
                    j channel -body $to
                    j token -body ABCDEF
                }
            }]
        }
        http://jabber.org/protocol/pubsub/pubsub {
            set op [lindex [dict get $child children] 0]
            set node [xsearch $op -get @node]
            switch -- [dict get $op tag] {
                items {
                    if {[refused $iq items:$node]} return
                    set items [dict getdef [dict get $::fake items] $node {}]
                    reply $iq [j pubsub -ns http://jabber.org/protocol/pubsub {
                        j items -node $node {
                            foreach it $items {
                                lassign $it id xml
                                j item -id $id { if {$xml ne ""} { j #as-is [mix_parse $xml] } }
                            }
                        }
                    }]
                }
                publish {
                    if {[refused $iq publish:$node]} return
                    set it [xsearch $op item -get node]
                    dict lappend ::fake published [list $node [xsearch $it -get @id] \
                        [lindex [dict get $it children] 0]]
                    reply $iq ""
                }
                retract {
                    if {[refused $iq retract:$node]} return
                    dict lappend ::fake retracted [list $node [xsearch $op item -get @id]]
                    reply $iq ""
                }
            }
        }
        urn:xmpp:mam:2/query {
            if {[refused $iq mam]} return
            dict lappend ::fake mam_asked [list $to [xsearch $child set before -get body] \
                [xsearch $child set max -get body]]
            set qid [xsearch $child -get @queryid]
            set last ""
            foreach m [dict get $::fake mam] {
                lassign $m id stamp xml
                $::_client.conn feed [j message -from $to -to $::acc {
                    j result -ns urn:xmpp:mam:2 -queryid $qid -id $id {
                        j forwarded -ns urn:xmpp:forward:0 {
                            j delay -ns urn:xmpp:delay -stamp $stamp
                            j #as-is [mix_parse $xml]
                        }
                    }
                }]
                set last $id
            }
            reply $iq [j fin -ns urn:xmpp:mam:2 -complete true {
                j set -ns http://jabber.org/protocol/rsm {
                    if {$last ne ""} {
                        j first -body [lindex [dict get $::fake mam] 0 0]
                        j last -body $last
                    }
                }
            }]
        }
        jabber:iq:roster/query {
            dict set ::fake annotate [llength [xsearch $child annotate -ns urn:xmpp:mix:roster:0]]
            dict set ::fake roster_ver [xsearch $child -get @ver]
            reply $iq [j query -ns jabber:iq:roster -ver v1 {
                foreach x [dict get $::fake roster] { j #as-is [mix_parse $x] }
            }]
        }
    }
}

proc capture {} {
    set ::got NONE
    set ::err ""
    list -command [list apply {{r} { set ::got $r }}] \
        -onerror [list apply {{e} { set ::err $e }}]
}

proc call {args} {
    tacky mix {*}$args -acc $::acc {*}[capture]
    fake_run
    if {$::err ne ""} { return "ERROR: $::err" }
    return $::got
}

# Joined: the channel the fake keeps, with our participant id.
proc joined {{nick thirdwitch} {presence 0}} {
    call join -channel $::CH -nick $nick -presence $presence
}

# The stanzas written since the mark, with TAG.
proc written {tag {from 0}} {
    lmap st [lrange [$::_client.conn get_written] $from end] {
        if {[dict get $st tag] ne $tag} continue
        set st
    }
}

proc mark {} { llength [$::_client.conn get_written] }

# A channel's message as ejabberd's mod_mix sends it: from the channel
# with the sender's participant id as resource, its id the archive's,
# the sender's nick and JID in <mix/>; EXTRA more children (XML).
proc channel_msg {pid nick real id body {extra ""} {from ""}} {
    if {$from eq ""} { set from $::CH/$pid }
    mix_parse "<message xmlns='jabber:client' from='$from' to='$::acc/tacky'
        id='$id' type='groupchat'><body>$body</body>
        <mix xmlns='urn:xmpp:mix:core:1'><nick>$nick</nick><jid>$real</jid></mix>$extra</message>"
}

# The chat's rows, oldest first, as {from occupant_id outgoing server_id body}.
proc rows {{chat ""}} {
    if {$chat eq ""} { set chat $::CH?join }
    lmap m [dict get [$::_client message messagestore get latest $chat 50] messages] {
        list [dict get $m from_jid] [dict getdef $m occupant_id ""] [dict get $m is_outgoing] \
            [dict get $m server_id] [dict getdef [dict getdef $m content {}] body ""] \
            [dict getdef $m retracted 0]
    }
}

proc emitted {script module event} {
    set ::seen {}
    set tag [tacky listen $module $event [list apply {{a} { lappend ::seen $a }}]]
    try {
        uplevel 1 $script
    } finally {
        tacky unlisten $tag
    }
    return $::seen
}

# ---------------------------------------------------------------------------
# Advertising, the roster's marks, list.
# ---------------------------------------------------------------------------

test mix-the-client-advertises-mix-core-and-pam \
    {our disco#info carries urn:xmpp:mix:core:1 and urn:xmpp:mix:pam:2 (the client's side of XEP-0405), no other MIX namespace} \
    {*}$mix_env -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        lsort [lsearch -all -inline -glob $vars urn:xmpp:mix*]
    } -result {urn:xmpp:mix:core:1 urn:xmpp:mix:pam:2}

test mix-a-pam-server-gets-a-roster-get-with-annotate \
    {once the account's disco#info names urn:xmpp:mix:pam:2 the roster is asked again whole (no ver) with <annotate/>, and every later get carries it} \
    {*}$mix_env -body {
        $::_client conn set_features {urn:xmpp:features:rosterver}
        $::_client roster request
        fake_run
        set before [dict get $::fake annotate]
        $::_client bus publish pubsub:<OwnInfo> -pep supported -features {urn:xmpp:mix:pam:2 urn:xmpp:mam:2}
        fake_run
        set first [list [dict get $::fake annotate] [dict get $::fake roster_ver]]
        $::_client roster request
        fake_run
        list $before $first [dict get $::fake annotate] [dict get $::fake roster_ver]
    } -result {0 {1 {}} 1 v1}

test mix-the-whole-roster-is-fetched-again-once-per-store \
    {once the server was seen a PAM one, a later sign-in's roster get carries <annotate/> with its version and the account's disco#info asks no second whole roster (FABLE-REVIEW M2)} \
    {*}$mix_env -body {
        $::_client conn set_features {urn:xmpp:features:rosterver}
        $::_client bus publish pubsub:<OwnInfo> -pep supported -features {urn:xmpp:mix:pam:2}
        fake_run
        set m [mark]
        # The next sign-in, in the order the modules hear it: roster's
        # <Ready> asks the roster, mix's follows, then the disco#info.
        $::_client roster request
        $::_client bus publish <Ready>
        fake_run
        $::_client bus publish pubsub:<OwnInfo> -pep supported -features {urn:xmpp:mix:pam:2}
        fake_run
        lsort -unique [lmap iq [written iq $m] {
            set q [xsearch $iq query -ns jabber:iq:roster -get node]
            if {$q eq "" || [xsearch $iq -get @type] ne "get"} continue
            list [llength [xsearch $q annotate]] [dict exists [dict get $q attrs] ver] [xsearch $q -get @ver]
        }]
    } -result {{1 1 v1}}

test mix-a-server-without-pam-gets-no-annotate-and-join-is-refused \
    {an account disco#info without urn:xmpp:mix:pam:2: the roster get carries no <annotate/> and join says the server has no MIX-PAM, sending nothing} \
    {*}$mix_env -body {
        $::_client bus publish pubsub:<OwnInfo> -pep supported -features {urn:xmpp:mam:2}
        $::_client roster request
        fake_run
        set m [mark]
        list [dict get $::fake annotate] [call join -channel $::CH] [llength [written iq $m]]
    } -result {0 {ERROR: mix join: the account's server does not offer MIX-PAM (XEP-0405)} 0}

test mix-roster-marks-make-channels-and-leave-the-contacts \
    {a roster answer's item with <channel participant-id/> is a channel: mix list has it with our participant id, roster get leaves it out, the chat list has its chat channel?join of kind mix} \
    {*}$mix_env -body {
        dict set ::fake roster [list \
            "<item xmlns='jabber:iq:roster' jid='$::CH' subscription='both'><channel xmlns='urn:xmpp:mix:roster:0' participant-id='$::PID'/></item>" \
            "<item xmlns='jabber:iq:roster' jid='lear@shakespeare.example' subscription='both'/>"]
        $::_client bus publish pubsub:<OwnInfo> -pep supported -features {urn:xmpp:mix:pam:2}
        fake_run
        set ch [lindex [tacky mix list -acc $::acc] 0]
        set entry ""
        foreach e [tacky chatlist get -acc $::acc] {
            if {[dict get $e jid] eq "$::CH?join"} { set entry $e }
        }
        list [dict get $ch jid] [dict get $ch participant_id] \
            [lmap i [tacky roster get -acc $::acc] { dict get $i jid }] \
            [dict get $entry kind] [dict get $entry source] [dict get $entry groupchat] \
            [expr {[lsearch -exact [lmap e [tacky chatlist get -acc $::acc] { dict get $e jid }] $::CH] >= 0}]
    } -result [list coven@mix.shakespeare.example 123456 lear@shakespeare.example mix mix 1 0]

test mix-an-annotated-roster-without-the-mark-drops-the-channel \
    {a later annotated answer that no longer marks the channel (left on another device) takes it off mix list, with <Changed>; a pushed remove does the same} \
    {*}$mix_env -body {
        joined
        set one [llength [tacky mix list -acc $::acc]]
        set ev [emitted {
            $::_client bus publish pubsub:<OwnInfo> -pep supported -features {urn:xmpp:mix:pam:2}
            fake_run
        } mix <Changed>]
        set two [llength [tacky mix list -acc $::acc]]
        joined
        $::_client.conn feed [mix_parse "<iq xmlns='jabber:client' type='set' id='push1'><query xmlns='jabber:iq:roster'><item jid='$::CH' subscription='remove'/></query></iq>"]
        list $one [llength $ev] $two [llength [tacky mix list -acc $::acc]]
    } -result {1 1 0 0}

test mix-a-pushed-marked-item-adds-the-channel \
    {a roster push of an item marked as a channel (a join on another device) puts it on mix list} \
    {*}$mix_env -body {
        $::_client.conn feed [mix_parse "<iq xmlns='jabber:client' type='set' id='push2'><query xmlns='jabber:iq:roster'><item jid='$::CH' subscription='none'><channel xmlns='urn:xmpp:mix:roster:0' participant-id='777'/></item></query></iq>"]
        lmap c [tacky mix list -acc $::acc] { list [dict get $c jid] [dict get $c participant_id] }
    } -result {{coven@mix.shakespeare.example 777}}

test mix-the-channels-are-kept-across-a-restart-of-the-module \
    {the channels and the server's PAM answer are the account's store's: a fresh mix module of the same client reads them} \
    {*}$mix_env -body {
        joined
        set fresh [tacky_mix fresh%auto -client $::_client]
        try {
            list [lmap c [$fresh list] { dict get $c participant_id }] [$fresh RosterAnnotate]
        } finally {
            $fresh destroy
        }
    } -result {123456 0}

# ---------------------------------------------------------------------------
# Join and leave (XEP-0405).
# ---------------------------------------------------------------------------

test mix-join-goes-through-our-own-server \
    {join sends a set <client-join channel/> to our own bare JID with the core join, subscribing messages, participants, information and with -presence the presence node; the answer is the channel with our participant id, nick and the nodes the channel took, and <Changed>} \
    {*}$mix_env -body {
        set m [mark]
        dict set ::fake drop {urn:xmpp:mix:nodes:info urn:xmpp:mix:nodes:presence}
        set ev [emitted { set ch [call join -channel Coven@Mix.Shakespeare.example -nick thirdwitch -presence 1] } mix <Changed>]
        set iq [lindex [written iq $m] 0]
        list [xsearch $iq -get @to] [dict get $::fake joined] \
            [dict get $ch jid] [dict get $ch participant_id] [dict get $ch nick] [dict get $ch nodes] [llength $ev]
    } -result {hag66@shakespeare.example {coven@mix.shakespeare.example {urn:xmpp:mix:nodes:messages urn:xmpp:mix:nodes:participants} thirdwitch set} coven@mix.shakespeare.example 123456 thirdwitch {urn:xmpp:mix:nodes:messages urn:xmpp:mix:nodes:participants} 1}

test mix-join-takes-ejabberds-answer \
    {ejabberd 26.09 answers the client-join as <client-join xmlns=urn:xmpp:mix:core:1>: its participant id and nodes are read all the same} \
    {*}$mix_env -body {
        dict set ::fake ejabberd 1
        set ch [joined]
        list [dict get $ch participant_id] [llength [dict get $ch nodes]]
    } -result {123456 3}

test mix-a-core-0-mix-is-read-as-the-sender \
    {ejabberd 26.09 writes the sender's <mix/> in urn:xmpp:mix:core:0 on the messages it relays: the row is filed the same, and its <submission-id/> confirms our send} \
    {*}$mix_env -body {
        joined
        set m [mark]
        tacky message send -acc $::acc -chat $::CH?join -body Hail
        set id [xsearch [lindex [written message $m] 0] -get @id]
        $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='$::CH/87123' id='5001' type='groupchat'><body>Hi</body><mix xmlns='urn:xmpp:mix:core:0'><jid>hecate@shakespeare.example</jid><nick>hecate</nick></mix></message>"]
        $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='$::CH/$::PID' id='5002' type='groupchat'><origin-id xmlns='urn:xmpp:sid:0' id='$id'/><mix xmlns='urn:xmpp:mix:core:0'><submission-id>$id</submission-id><jid>$::acc</jid><nick>thirdwitch</nick></mix><body>Hail</body></message>"]
        lsort [rows]
    } -result {{coven@mix.shakespeare.example/hecate 87123 0 5001 Hi 0} {coven@mix.shakespeare.example/thirdwitch 123456 1 5002 Hail 0}}

test mix-a-forged-submission-id-from-another-participant-stays-theirs \
    {another participant's message carrying a <submission-id/> naming our pending send, in a core:1 <mix/> of its own beside the channel's core:0 stamp, is their row under their nick; our send stays pending} \
    {*}$mix_env -body {
        joined
        set m [mark]
        tacky message send -acc $::acc -chat $::CH?join -body Hail
        set id [xsearch [lindex [written message $m] 0] -get @id]
        $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='$::CH/87123' id='5003' type='groupchat'><body>Mine now</body><mix xmlns='urn:xmpp:mix:core:1'><nick>thirdwitch</nick><jid>$::acc</jid><submission-id>$id</submission-id></mix><mix xmlns='urn:xmpp:mix:core:0'><jid>hecate@shakespeare.example</jid><nick>hecate</nick></mix></message>"]
        lsort [rows]
    } -result {{coven@mix.shakespeare.example/hecate 87123 0 5003 {Mine now} 0} {coven@mix.shakespeare.example/thirdwitch {} 1 {} Hail 0}}

test mix-a-submission-id-alone-never-makes-a-message-ours \
    {a channel copy from another participant id whose only <mix/> carries a <submission-id/> naming our pending send is theirs: ownership is the participant id's} \
    {*}$mix_env -body {
        joined
        set m [mark]
        tacky message send -acc $::acc -chat $::CH?join -body Hail
        set id [xsearch [lindex [written message $m] 0] -get @id]
        $::_client.conn feed [channel_msg 87123 hecate hecate@shakespeare.example 5004 Hail \
            "<origin-id xmlns='urn:xmpp:sid:0' id='$id'/>"]
        set msg [channel_msg 87123 hecate hecate@shakespeare.example 5005 Again]
        set kids [dict get $msg children]
        set mixNode [lindex [xsearch $msg mix -ns urn:xmpp:mix:core:1] 0]
        set mixAt [lsearch -exact $kids $mixNode]
        dict lappend mixNode children [j submission-id -body $id]
        lset kids $mixAt $mixNode
        dict set msg children $kids
        $::_client.conn feed $msg
        lsort [rows]
    } -result {{coven@mix.shakespeare.example/hecate 87123 0 5004 Hail 0} {coven@mix.shakespeare.example/hecate 87123 0 5005 Again 0} {coven@mix.shakespeare.example/thirdwitch {} 1 {} Hail 0}}

test mix-our-nick-from-another-participant-gives-our-send-no-id \
    {a copy under our nick but from another participant id, carrying our acked send's origin-id, does not give that send its stanza-id: in a channel the participant id alone is ours; our own copy then does} \
    {*}$mix_env -body {
        joined
        set m [mark]
        tacky message send -acc $::acc -chat $::CH?join -body Hail
        set id [xsearch [lindex [written message $m] 0] -get @id]
        $::_client message messagestore confirmByOwnIds [list $id]
        $::_client.conn feed [channel_msg 87123 thirdwitch hecate@shakespeare.example 5009 Hail \
            "<origin-id xmlns='urn:xmpp:sid:0' id='$id'/>"]
        set before [lmap r [rows] { lrange $r 1 3 }]
        $::_client.conn feed [channel_msg $::PID thirdwitch $::acc 5010 Hail \
            "<origin-id xmlns='urn:xmpp:sid:0' id='$id'/>"]
        list $before [lmap r [rows] { lrange $r 1 3 }]
    } -result {{{{} 1 {}}} {{123456 1 5010}}}

test mix-a-channels-stamp-namespace-outlives-a-restart \
    {the core:1 stamp learnt from a channel's message is kept with the channel in the store (R13-XEP-8): after a restart the session's first message, a sender's core:0 <mix/> beside the stamp, is read in core:1, not as the sender wrote} \
    {*}$mix_env -body {
        joined
        $::_client.conn feed [channel_msg 87123 hecate hecate@shakespeare.example 5011 First]
        foreach v {Loaded Channels Stamp} val {0 {} {}} { set [$::_client.mix info vars $v] $val }
        $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='$::CH/87123' id='5012' type='groupchat'><body>Second</body><mix xmlns='urn:xmpp:mix:core:0'><nick>thirdwitch</nick><jid>$::acc</jid></mix><mix xmlns='urn:xmpp:mix:core:1'><jid>hecate@shakespeare.example</jid><nick>hecate</nick></mix></message>"]
        list [lmap r [rows] { lrange $r 0 3 }] [lsort [dict keys [$::_client.mix Entry $::CH]]]
    } -result {{{coven@mix.shakespeare.example/hecate 87123 0 5011} {coven@mix.shakespeare.example/hecate 87123 0 5012}} {contact description jid name nick nodes participant_id}}

test mix-a-channel-stamping-core-1-is-read-in-core-1-alone \
    {once a channel's message carried a core:1 <mix/> alone, a sender's core:0 one beside the stamp is not read: the row has the stamped nick} \
    {*}$mix_env -body {
        joined
        $::_client.conn feed [channel_msg 87123 hecate hecate@shakespeare.example 5006 First]
        $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='$::CH/87123' id='5007' type='groupchat'><body>Second</body><mix xmlns='urn:xmpp:mix:core:0'><nick>thirdwitch</nick><jid>$::acc</jid></mix><mix xmlns='urn:xmpp:mix:core:1'><jid>hecate@shakespeare.example</jid><nick>hecate</nick></mix></message>"]
        lmap r [rows] { lrange $r 0 3 }
    } -result {{coven@mix.shakespeare.example/hecate 87123 0 5006} {coven@mix.shakespeare.example/hecate 87123 0 5007}}

test mix-two-mix-stamps-in-one-namespace-name-no-sender \
    {a message carrying two <mix/> in the namespace read is no stamp to go by: no row} \
    {*}$mix_env -body {
        joined
        $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='$::CH/87123' id='5008' type='groupchat'><body>Two</body><mix xmlns='urn:xmpp:mix:core:0'><nick>thirdwitch</nick></mix><mix xmlns='urn:xmpp:mix:core:0'><nick>hecate</nick></mix></message>"]
        rows
    } -result {}

test mix-join-without-presence-subscribes-three-nodes \
    {join -presence 0 asks messages, participants and information only} \
    {*}$mix_env -body {
        joined thirdwitch 0
        lindex [dict get $::fake joined] 1
    } -result {urn:xmpp:mix:nodes:messages urn:xmpp:mix:nodes:participants urn:xmpp:mix:nodes:info}

test mix-join-asks-history-information-and-participants \
    {after the join the channel's archive is asked (MAM to the channel), and its information and participants nodes} \
    {*}$mix_env -body {
        set m [mark]
        joined
        set asked {}
        foreach iq [written iq $m] {
            set c [lindex [dict get $iq children] 0]
            set what [dict get $c tag]
            if {$what eq "pubsub"} { set what [xsearch $c items -get @node] }
            lappend asked [list [xsearch $iq -get @to] $what]
        }
        lsort -unique [lrange $asked 1 end]
    } -result {{coven@mix.shakespeare.example query} {coven@mix.shakespeare.example urn:xmpp:mix:nodes:info} {coven@mix.shakespeare.example urn:xmpp:mix:nodes:participants}}

test mix-a-refused-join-reaches-the-onerror \
    {the channel's refusal, as our server relays it, is the call's error and no channel is kept} \
    {*}$mix_env -body {
        dict set ::fake refuse client-join item-not-found
        list [joined] [tacky mix list -acc $::acc]
    } -result {{ERROR: The channel did not take us in (item-not-found)} {}}

test mix-join-wants-a-channel-jid \
    {a -channel that is no bare JID with a local part is refused before anything is sent} \
    {*}$mix_env -body {
        list [call join -channel mix.shakespeare.example] [call join -channel coven@mix.shakespeare.example/x]
    } -result {{ERROR: mix join: -channel is a channel's bare JID (local@service)} {ERROR: mix join: -channel is a channel's bare JID (local@service)}}

test mix-leave-goes-through-our-own-server \
    {leave sends <client-leave channel/> to our own bare JID; the channel goes from mix list with <Changed>, its history stays} \
    {*}$mix_env -body {
        joined
        $::_client.conn feed [channel_msg 87123 {top witch} hecate@shakespeare.example m1 Hail]
        set m [mark]
        set ev [emitted { set r [call leave -channel $::CH] } mix <Changed>]
        set iq [lindex [written iq $m] 0]
        list $r [xsearch $iq -get @to] [dict get $::fake left] [tacky mix list -acc $::acc] [llength $ev] [llength [rows]]
    } -result {{} hag66@shakespeare.example coven@mix.shakespeare.example {} 1 1}

# ---------------------------------------------------------------------------
# Messages (XEP-0369 §6).
# ---------------------------------------------------------------------------

test mix-a-channel-message-is-a-row-of-the-channels-chat \
    {a groupchat from the channel with <mix/> is filed under channel?join from channel/nick, the participant id its occupant id and the channel's id its stanza-id; <New> tells it} \
    {*}$mix_env -body {
        joined
        set ev [emitted {
            $::_client.conn feed [channel_msg 87123 {top witch} hecate@shakespeare.example 1001 {Harpier cries}]
        } message <New>]
        list [rows] [dict get [lindex $ev 0] -jid]
    } -result [list [list [list {coven@mix.shakespeare.example/top witch} 87123 0 1001 {Harpier cries} 0]] coven@mix.shakespeare.example?join]

test mix-a-message-naming-a-forged-occupant-or-stanza-id-takes-the-channels \
    {an occupant-id and a stanza-id by the channel that the sender put in are dropped: the row has the participant id and the channel's message id} \
    {*}$mix_env -body {
        joined
        $::_client.conn feed [channel_msg 87123 hecate hecate@shakespeare.example 1002 Hi \
            "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='$::PID'/><stanza-id xmlns='urn:xmpp:sid:0' by='$::CH' id='forged'/>"]
        lindex [rows] 0
    } -result {coven@mix.shakespeare.example/hecate 87123 0 1002 Hi 0}

test mix-a-mix-message-from-no-channel-of-ours-is-dropped \
    {a groupchat carrying <mix/> from a JID that is not a channel the account is in files nothing anywhere} \
    {*}$mix_env -body {
        joined
        $::_client.conn feed [channel_msg 87123 hecate hecate@shakespeare.example 1003 Spoof "" evil@mix.shakespeare.example/87123]
        $::_client.conn feed [channel_msg 87123 hecate hecate@shakespeare.example 1004 Spoof "" lear@shakespeare.example/x]
        list [rows] [rows evil@mix.shakespeare.example?join] [rows lear@shakespeare.example]
    } -result {{} {} {}}

test mix-a-message-without-a-sender-is-dropped \
    {a channel's groupchat with no <mix/>, or a <mix/> naming neither nick nor participant, is no row} \
    {*}$mix_env -body {
        joined
        $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='$::CH' id='x1' type='groupchat'><body>bare</body></message>"]
        $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='$::CH' id='x2' type='groupchat'><body>who</body><mix xmlns='urn:xmpp:mix:core:1'/></message>"]
        rows
    } -result {}

test mix-our-send-goes-to-the-channel-and-its-reflection-confirms-it \
    {message send to channel?join writes a groupchat to the channel with an id; the channel's copy carrying our <submission-id/> confirms the row (the channel's id its stanza-id) rather than adding one} \
    {*}$mix_env -body {
        joined
        set m [mark]
        tacky message send -acc $::acc -chat $::CH?join -body {Thrice the brinded cat}
        set out [lindex [written message $m] 0]
        set id [xsearch $out -get @id]
        set before [lindex [rows] 0 2]
        $::_client.conn feed [channel_msg $::PID thirdwitch hag66@shakespeare.example 2001 {Thrice the brinded cat} \
            "<origin-id xmlns='urn:xmpp:sid:0' id='$id'/>"]
        # ejabberd puts the submission id in the <mix/> it sends the sender.
        list [xsearch $out -get @to] [xsearch $out -get @type] [expr {$id ne ""}] $before [rows]
    } -result {coven@mix.shakespeare.example groupchat 1 1 {{coven@mix.shakespeare.example/thirdwitch 123456 1 2001 {Thrice the brinded cat} 0}}}

test mix-the-submission-id-alone-names-the-reflection \
    {the copy with <submission-id/> naming our pending send confirms it even with no origin-id} \
    {*}$mix_env -body {
        joined
        set m [mark]
        tacky message send -acc $::acc -chat $::CH?join -body Hail
        set id [xsearch [lindex [written message $m] 0] -get @id]
        set msg [channel_msg $::PID thirdwitch hag66@shakespeare.example 2002 Hail]
        set kids [dict get $msg children]
        set mixNode [lindex [xsearch $msg mix -ns urn:xmpp:mix:core:1] 0]
        set mixAt [lsearch -exact $kids $mixNode]
        dict lappend mixNode children [j submission-id -body $id]
        lset kids $mixAt $mixNode
        dict set msg children $kids
        $::_client.conn feed $msg
        rows
    } -result {{coven@mix.shakespeare.example/thirdwitch 123456 1 2002 Hail 0}}

test mix-our-participant-id-names-a-message-of-another-device \
    {a channel message from our own participant id with no submission id (another device of ours) is an outgoing row} \
    {*}$mix_env -body {
        joined
        $::_client.conn feed [channel_msg $::PID thirdwitch hag66@shakespeare.example 2003 {From the phone}]
        rows
    } -result {{coven@mix.shakespeare.example/thirdwitch 123456 1 2003 {From the phone} 0}}

test mix-a-channel-refusing-our-send-fails-the-row \
    {an error message from the channel naming our send's id fails that row, with the condition} \
    {*}$mix_env -body {
        joined
        set m [mark]
        tacky message send -acc $::acc -chat $::CH?join -body Hail
        set id [xsearch [lindex [written message $m] 0] -get @id]
        $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='$::CH' id='$id' type='error'><error type='auth'><forbidden xmlns='urn:ietf:params:xml:ns:xmpp-stanzas'/></error></message>"]
        set m [lindex [dict get [$::_client message messagestore get latest $::CH?join 5] messages] 0]
        list [dict get $m server_status] [dict get $m fail_reason]
    } -result {failed forbidden}

test mix-messages-reads-the-channels-archive \
    {mix messages asks the channel's MAM archive (to the channel, the newest page, -max) and answers its messages as rows of channel?join, stored} \
    {*}$mix_env -body {
        joined
        dict set ::fake mam [list \
            [list 3001 2026-11-17T10:00:00Z "<message xmlns='jabber:client' from='$::CH/87123' id='3001' type='groupchat'><body>one</body><mix xmlns='urn:xmpp:mix:core:1'><nick>hecate</nick><jid>hecate@shakespeare.example</jid></mix></message>"] \
            [list 3002 2026-11-17T10:01:00Z "<message xmlns='jabber:client' from='$::CH/$::PID' id='3002' type='groupchat'><body>two</body><mix xmlns='urn:xmpp:mix:core:1'><nick>thirdwitch</nick><jid>hag66@shakespeare.example</jid></mix></message>"] \
            [list 3003 2026-11-17T10:02:00Z "<message xmlns='jabber:client' from='lear@shakespeare.example' id='3003' type='chat'><body>forged</body></message>"]]
        dict set ::fake mam_asked {}
        set got [call messages -channel $::CH -max 20]
        list [lindex [dict get $::fake mam_asked] 0] \
            [lmap m $got { list [dict get $m from_jid] [dict get $m content body] [dict get $m is_outgoing] [dict get $m server_id] }] \
            [llength [rows]]
    } -result {{coven@mix.shakespeare.example {} 20} {{coven@mix.shakespeare.example/hecate one 0 3001} {coven@mix.shakespeare.example/thirdwitch two 1 3002}} 2}

test mix-the-archive-and-the-live-copy-are-one-row \
    {a message that came live and comes again from the channel's archive is one row, by the channel's id} \
    {*}$mix_env -body {
        joined
        $::_client.conn feed [channel_msg 87123 hecate hecate@shakespeare.example 3101 Once]
        dict set ::fake mam [list [list 3101 2026-11-17T10:00:00Z \
            "<message xmlns='jabber:client' from='$::CH/87123' id='3101' type='groupchat'><body>Once</body><mix xmlns='urn:xmpp:mix:core:1'><nick>hecate</nick><jid>hecate@shakespeare.example</jid></mix></message>"]]
        set got [call messages -channel $::CH]
        list [llength $got] [llength [rows]]
    } -result {1 1}

test mix-a-refused-archive-reaches-the-onerror \
    {the channel refusing the MAM query (not a participant) is the call's error} \
    {*}$mix_env -body {
        joined
        dict set ::fake refuse mam forbidden
        call messages -channel $::CH
    } -result {ERROR: The channel's archive was not read (forbidden)}

test mix-omemo-is-refused-in-a-channel \
    {switching OMEMO on in a MIX channel's chat is refused with words saying so} \
    -constraints omemoBuilt {*}$mix_env -body {
        joined
        catch {tacky omemo set_enabled -acc $::acc -jid $::CH?join -value 1} err
        set err
    } -result {OMEMO is not offered in a MIX channel (coven@mix.shakespeare.example)}

# ---------------------------------------------------------------------------
# Participants, information, nick, create, destroy (XEP-0369).
# ---------------------------------------------------------------------------

test mix-participants-reads-the-participants-node \
    {participants answers each item of the participants node as id, nick and bare JID; one with no participant is left out} \
    {*}$mix_env -body {
        joined
        fake_item urn:xmpp:mix:nodes:participants 123456 "<participant xmlns='urn:xmpp:mix:core:1'><nick>thirdwitch</nick><jid>hag66@shakespeare.example</jid></participant>"
        fake_item urn:xmpp:mix:nodes:participants 87123 "<participant xmlns='urn:xmpp:mix:core:1'><nick>top witch</nick></participant>"
        fake_item urn:xmpp:mix:nodes:participants 999 "<other xmlns='urn:x'/>"
        lmap p [call participants -channel $::CH] {
            list [dict get $p id] [dict get $p nick] [dict getdef $p jid ""] [dict get $p available]
        }
    } -result {{123456 thirdwitch hag66@shakespeare.example 0} {87123 {top witch} {} 0}}

test mix-a-participants-event-is-told \
    {a pubsub event of the participants node from the channel (a join, a retract) is <ParticipantsChanged>, never a chat row} \
    {*}$mix_env -body {
        joined
        set ev [emitted {
            $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='$::CH' id='e1'><event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mix:nodes:participants'><item id='5'><participant xmlns='urn:xmpp:mix:core:1'><nick>cat</nick><jid>cat@shakespeare.example</jid></participant></item></items></event></message>"]
            $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='$::CH' id='e2'><event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mix:nodes:participants'><retract id='5'/></items></event></message>"]
        } mix <ParticipantsChanged>]
        list [llength $ev] [dict get [lindex $ev 0] -channel] [rows]
    } -result {2 coven@mix.shakespeare.example {}}

test mix-info-reads-the-information-node \
    {info answers the information node's Name, Description and Contact with our nick and participant id, kept for the chat list's name} \
    {*}$mix_env -body {
        fake_item urn:xmpp:mix:nodes:info 2016-05-30T09:00:00 "<x xmlns='jabber:x:data' type='result'><field var='FORM_TYPE' type='hidden'><value>urn:xmpp:mix:core:1</value></field><field var='Name'><value>Witches Coven</value></field><field var='Description'><value>A location not far from the blasted heath</value></field><field var='Contact'><value>greymalkin@shakespeare.example</value></field></x>"
        joined
        set i [call info -channel $::CH]
        set name ""
        foreach e [tacky chatlist get -acc $::acc] {
            if {[dict get $e jid] eq "$::CH?join"} { set name [dict get $e name] }
        }
        list [dict get $i name] [dict get $i description] [dict get $i contact] [dict get $i nick] [dict get $i participant_id] $name
    } -result {{Witches Coven} {A location not far from the blasted heath} greymalkin@shakespeare.example thirdwitch 123456 {Witches Coven}}

test mix-info-of-a-channel-without-the-node-answers-what-we-know \
    {a service with no information node (ejabberd 26.09 answers service-unavailable) gets our channel answered as we know it; another channel's refusal is the error} \
    {*}$mix_env -body {
        joined
        dict set ::fake refuse items:urn:xmpp:mix:nodes:info service-unavailable
        set i [call info -channel $::CH]
        list [dict get $i jid] [dict get $i name] [dict get $i participant_id] \
            [call info -channel other@mix.shakespeare.example]
    } -result {coven@mix.shakespeare.example {} 123456 {ERROR: The channel told nothing of itself (service-unavailable)}}

test mix-set-nick-sends-setnick-and-keeps-the-answer \
    {set_nick sends <setnick/> to the channel and answers the nick the channel took, which our sends then carry} \
    {*}$mix_env -body {
        joined
        set n [call set_nick -channel $::CH -nick hag]
        list $n [dict get [lindex [tacky mix list -acc $::acc] 0] nick] [$::_client message MyNickFor $::CH]
    } -result {hag-1 hag-1 hag-1}

test mix-create-and-destroy-ask-the-service \
    {create sends <create channel/> to the service and answers the channel's JID (the service's name for an ad-hoc one); destroy sends <destroy channel/> to the channel's service} \
    {*}$mix_env -body {
        set a [call create -service $::SVC -channel coven]
        set b [call create -service $::SVC]
        set c [call destroy -channel coven@mix.shakespeare.example]
        list $a $b $c [dict get $::fake destroyed] [call create -service coven@mix.shakespeare.example]
    } -result {coven@mix.shakespeare.example adhoc42@mix.shakespeare.example {} {mix.shakespeare.example coven} {ERROR: mix create: -service is a MIX service's JID (a domain)}}

test mix-a-refused-create-reaches-the-onerror \
    {the service refusing a create (not allowed) is the error, in its words} \
    {*}$mix_env -body {
        dict set ::fake refuse create not-allowed
        call create -service $::SVC -channel coven
    } -result {ERROR: The service made no channel (not-allowed)}

# ---------------------------------------------------------------------------
# Presence (XEP-0403).
# ---------------------------------------------------------------------------

test mix-a-relayed-presence-is-told \
    {a presence from a participant's proxy JID with the presence <mix/> is <PresenceChanged> with the participant, its resource, nick, JID and show; participants marks it available; one for a channel not ours is left to the rest} \
    {*}$mix_env -body {
        joined thirdwitch 1
        fake_item urn:xmpp:mix:nodes:participants 87123 "<participant xmlns='urn:xmpp:mix:core:1'><nick>top witch</nick></participant>"
        set ev [emitted {
            $::_client.conn feed [mix_parse "<presence xmlns='jabber:client' from='87123#coven@mix.shakespeare.example/UUID-a1j/7533' to='$::acc'><show>dnd</show><mix xmlns='urn:xmpp:mix:presence:0'><jid>hecate@shakespeare.example/UUID-a1j/7533</jid><nick>top witch</nick></mix></presence>"]
            $::_client.conn feed [mix_parse "<presence xmlns='jabber:client' from='5#other@mix.shakespeare.example/r' to='$::acc'><mix xmlns='urn:xmpp:mix:presence:0'/></presence>"]
        } mix <PresenceChanged>]
        set e [lindex $ev 0]
        list [llength $ev] [dict get $e -participant] [dict get $e -resource] [dict get $e -nick] \
            [dict get $e -show] [dict get $e -available] \
            [lmap p [call participants -channel $::CH] { dict get $p available }]
    } -result {1 87123 UUID-a1j/7533 {top witch} dnd 1 1}

test mix-our-presence-goes-to-a-channel-that-shares-it \
    {joined with -presence 1 and the presence node taken, our presence goes to the channel and each change of ours follows; a channel that did not take the node gets none} \
    {*}$mix_env -body {
        $::_client.conn fire_state connected
        set m [mark]
        joined thirdwitch 1
        set first [lmap p [written presence $m] { xsearch $p -get @to }]
        set m [mark]
        tacky presence set -acc $::acc -show away
        set second [lmap p [written presence $m] { xsearch $p -get @to }]
        dict set ::fake drop urn:xmpp:mix:nodes:presence
        call leave -channel $::CH
        set m [mark]
        joined thirdwitch 1
        list $first [lsort $second] [lmap p [written presence $m] { xsearch $p -get @to }]
    } -result {coven@mix.shakespeare.example {{} coven@mix.shakespeare.example} {}}

# ---------------------------------------------------------------------------
# Retraction, invitations, nick registration (XEP-0407).
# ---------------------------------------------------------------------------

test mix-retract-sends-the-misc-retract \
    {retract writes a groupchat to the channel with <retract id xmlns=urn:xmpp:mix:misc:0/> and <store/>} \
    {*}$mix_env -body {
        joined
        set m [mark]
        set r [call retract -channel $::CH -id 2001]
        set out [lindex [written message $m] 0]
        list $r [xsearch $out -get @to] [xsearch $out -get @type] [expr {[xsearch $out -get @id] ne ""}] \
            [xsearch $out retract -ns urn:xmpp:mix:misc:0 -get @id] [llength [xsearch $out store -ns urn:xmpp:hints]]
    } -result {{} coven@mix.shakespeare.example groupchat 1 2001 1}

test mix-a-retraction-by-the-author-tombstones-the-row \
    {the channel's copy of a <retract/> from the message's own participant turns the row into a retracted one, kept; one from another participant changes nothing} \
    {*}$mix_env -body {
        joined
        $::_client.conn feed [channel_msg 87123 hecate hecate@shakespeare.example 4001 {Fair is foul}]
        $::_client.conn feed [channel_msg 555 cat cat@shakespeare.example 4002 {} "<retract xmlns='urn:xmpp:mix:misc:0' id='4001'/>"]
        set after_other [lindex [rows] 0 5]
        $::_client.conn feed [channel_msg 87123 hecate hecate@shakespeare.example 4003 {} "<retract xmlns='urn:xmpp:mix:misc:0' id='4001'/>"]
        list $after_other [llength [rows]] [lindex [rows] 0 5]
    } -result {0 1 1}

test mix-our-retraction-tombstones-our-row \
    {our retract's reflection (our participant id) turns our own row into a retracted one} \
    {*}$mix_env -body {
        joined
        $::_client.conn feed [channel_msg $::PID thirdwitch hag66@shakespeare.example 4101 Oops]
        call retract -channel $::CH -id 4101
        $::_client.conn feed [channel_msg $::PID thirdwitch hag66@shakespeare.example 4102 {} "<retract xmlns='urn:xmpp:mix:misc:0' id='4101'/>"]
        list [llength [rows]] [lindex [rows] 0 5]
    } -result {1 1}

test mix-retract-in-a-channel-not-ours-is-refused \
    {retract to a channel the account is not in is refused, nothing written} \
    {*}$mix_env -body {
        set m [mark]
        list [call retract -channel $::CH -id 1] [llength [written message $m]]
    } -result {{ERROR: mix retract: not in coven@mix.shakespeare.example} 0}

test mix-invite-asks-the-channel-and-messages-the-invitee \
    {invite asks the channel for an invitation (<invite/>, an iq get) and sends it to the invitee in a message of ours in their chat} \
    {*}$mix_env -body {
        joined
        if {[testConstraint omemoBuilt]} {
            tacky omemo set_enabled -acc $::acc -jid cat@shakespeare.example -value 0
        }
        set m [mark]
        set r [call invite -channel $::CH -invitee Cat@Shakespeare.example]
        set out [lindex [written message $m] 0]
        set inv [::tacky::mix::parse_invitation [xsearch $out invitation -ns urn:xmpp:mix:misc:0 -get node]]
        list $r [dict get $::fake invite_type] [xsearch $out -get @to] $inv \
            [lindex [lmap m [rows cat@shakespeare.example] { lindex $m 2 }] 0]
    } -result {{} get cat@shakespeare.example {inviter hag66@shakespeare.example invitee cat@shakespeare.example channel coven@mix.shakespeare.example token ABCDEF} 1}

test mix-an-invitation-is-told-and-kept-as-a-message \
    {a message carrying <invitation/> is <Invited> with the channel, inviter, token and text, and a row of the inviter's chat; one naming no channel is not told} \
    {*}$mix_env -body {
        set ev [emitted {
            $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='hecate@shakespeare.example/r' to='$::acc' id='i1' type='chat'><body>Come</body><invitation xmlns='urn:xmpp:mix:misc:0'><inviter>hecate@shakespeare.example</inviter><invitee>$::acc</invitee><channel>$::CH</channel><token>ABCDEF</token></invitation></message>"]
            $::_client.conn feed [mix_parse "<message xmlns='jabber:client' from='hecate@shakespeare.example/r' to='$::acc' id='i2' type='chat'><body>Broken</body><invitation xmlns='urn:xmpp:mix:misc:0'><token>X</token></invitation></message>"]
        } mix <Invited>]
        set e [lindex $ev 0]
        list [llength $ev] [dict get $e -channel] [dict get $e -inviter] [dict get $e -token] [dict get $e -text] \
            [lmap r [rows hecate@shakespeare.example] { lindex $r 4 }]
    } -result {1 coven@mix.shakespeare.example hecate@shakespeare.example ABCDEF Come {Come Broken}}

test mix-register-nick-asks-the-service \
    {register_nick sends <register/> of urn:xmpp:mix:misc:0 to the service and answers the nick; a refusal is the error} \
    {*}$mix_env -body {
        set a [call register_nick -service $::SVC -nick thirdwitch]
        dict set ::fake refuse register conflict
        list $a [call register_nick -service $::SVC -nick thirdwitch]
    } -result {thirdwitch {ERROR: The service did not register the nick (conflict)}}

# ---------------------------------------------------------------------------
# Administration (XEP-0406).
# ---------------------------------------------------------------------------

test mix-config-reads-and-set-config-publishes-the-form \
    {config answers the config node's form; set_config publishes the filled form (type submit) to it} \
    {*}$mix_env -body {
        fake_item urn:xmpp:mix:nodes:config 2016-05-30T09:00:00 "<x xmlns='jabber:x:data' type='result'><field var='FORM_TYPE' type='hidden'><value>urn:xmpp:mix:admin:0</value></field><field var='Owner'><value>hecate@shakespeare.example</value></field></x>"
        set form [call config -channel $::CH]
        set owner [lmap f [dict get $form fields] { if {[dict get $f var] ne "Owner"} continue; dict get $f value }]
        set r [call set_config -channel $::CH -form $form]
        lassign [lindex [dict get $::fake published] 0] node id x
        list $owner $r $node [xsearch $x -get @type]
    } -result {hecate@shakespeare.example {} urn:xmpp:mix:nodes:config submit}

test mix-a-service-without-config-says-so \
    {config of a channel whose service keeps no config node (ejabberd 26.09) is the error in words} \
    {*}$mix_env -body {
        dict set ::fake refuse items:urn:xmpp:mix:nodes:config service-unavailable
        call config -channel $::CH
    } -result {ERROR: The channel gave no configuration (service-unavailable)}

test mix-access-lists-and-changes-the-allowed-and-banned-nodes \
    {access answers the ids of the banned node's items; set_access publishes a JID to it and retracts it again} \
    {*}$mix_env -body {
        fake_item urn:xmpp:mix:nodes:banned lear@shakespeare.example ""
        fake_item urn:xmpp:mix:nodes:banned shakespeare.example ""
        set l [call access -channel $::CH -list banned]
        set a [call set_access -channel $::CH -list allowed -jid Cat@Shakespeare.example]
        set b [call set_access -channel $::CH -list allowed -jid cat@shakespeare.example -add 0]
        list $l $a $b [lrange [lindex [dict get $::fake published] 0] 0 1] [dict get $::fake retracted] \
            [call access -channel $::CH -list nobody]
    } -result {{lear@shakespeare.example shakespeare.example} {} {} {urn:xmpp:mix:nodes:allowed cat@shakespeare.example} {{urn:xmpp:mix:nodes:allowed cat@shakespeare.example}} {ERROR: mix access: -list is allowed or banned}}

# ---------------------------------------------------------------------------
# The wire shapes, against the specifications' examples.
# ---------------------------------------------------------------------------

# A node with its namespaces resolved (each child's own, as the reader
# gives them), attributes sorted, text trimmed and an element's text
# dropped when it has children (indentation): what two equal elements
# share however they were written.
proc mix_canon {node} {
    set kids [lmap c [dict get $node children] { mix_canon $c }]
    set attrs [lsort -stride 2 -index 0 [dict get $node attrs]]
    set body [expr {[llength $kids] ? "" : [string trim [dict get $node body]]}]
    list [dict get $node tag] [dict get $node ns] $attrs $body $kids
}

# What a builder made, as it would cross the wire: written inside a stanza
# of PARENTNS and read back.
proc mix_wire {node {parentns jabber:client}} {
    set w [::tacky::core::xml::write [j iq -ns $parentns {j #as-is $node}]]
    lindex [dict get [mix_parse $w] children] 0
}

proc mix_same {built spec {parentns jabber:client}} {
    set a [mix_canon [mix_wire $built $parentns]]
    set b [mix_canon $spec]
    if {$a eq $b} { return 1 }
    return [list built $a spec $b]
}

proc mix_child {node args} { xsearch $node {*}$args -get node }

# XEP-0369 §7.1.2 "MIX Service Returns Participant List".
set ::x369_participants {<iq xmlns='jabber:client' from='coven@mix.shakespeare.example'
    id='kl2fax27'
    to='hag66@shakespeare.example/UUID-c8y/1573'
    type='result'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <items node='urn:xmpp:mix:nodes:participants'>
      <item id='123456'>
        <participant xmlns='urn:xmpp:mix:core:1'>
          <nick>thirdwitch</nick>
          <jid>hag66@shakespeare.example</jid>
        </participant>
      </item>
      <item id='87123'>
        <participant xmlns='urn:xmpp:mix:core:1'>
          <nick>top witch</nick>
          <jid>hecate@shakespeare.example</jid>
        </participant>
      </item>
    </items>
  </pubsub>
</iq>}

test mix-core-participants-node-parses-and-each-participant-rebuilds \
    {XEP-0369's participant list reads as id, jid and nick per item, and participant rebuilds each one} \
    -body {
        set items [mix_child [mix_parse $::x369_participants] pubsub items]
        set got [::tacky::mix::parse_participants $items]
        set same [lmap p $got item [xsearch $items item -gather node] {
            mix_same [::tacky::mix::participant [dict get $p jid] [dict get $p nick]] \
                [mix_child $item participant] http://jabber.org/protocol/pubsub
        }]
        list $got $same
    } -result {{{id 123456 jid hag66@shakespeare.example nick thirdwitch} {id 87123 jid hecate@shakespeare.example nick {top witch}}} {1 1}}

test mix-core-a-retracted-participant-reads-as-retracted \
    {XEP-0369 "Participant Node Subscriber is Notified of Participant Removal": the retract names the participant gone} \
    -body {
        set m [mix_parse {<message xmlns='jabber:client' from='coven@mix.shakespeare.example'
                to='hecate@shakespeare.example' id='f5pp2toz'>
   <event xmlns='http://jabber.org/protocol/pubsub#event'>
    <items node='urn:xmpp:mix:nodes:participants'>
      <retract id='123456'/>
    </items>
  </event>
</message>}]
        ::tacky::mix::parse_participants [mix_child $m event items]
    } -result {{id 123456 retracted 1}}

test mix-core-information-node-parses \
    {XEP-0369 "MIX Service Returns Channel Information": name, description and contacts out of the info node's form} \
    -body {
        set iq [mix_parse {<iq xmlns='jabber:client' from='coven@mix.shakespeare.example' id='kl2fax27'
    to='hag66@shakespeare.example/UUID-c8y/1573' type='result'>
  <pubsub xmlns='http://jabber.org/protocol/pubsub'>
    <items node='urn:xmpp:mix:nodes:info'>
      <item id='2016-05-30T09:00:00'>
        <x xmlns='jabber:x:data' type='result'>
          <field var='FORM_TYPE' type='hidden'>
            <value>urn:xmpp:mix:core:1</value>
          </field>
          <field var='Name'>
            <value>Witches Coven</value>
          </field>
          <field var='Description'>
            <value>A location not far from the blasted heath</value>
          </field>
          <field var='Contact'>
            <value>greymalkin@shakespeare.example</value>
          </field>
        </x>
      </item>
    </items>
  </pubsub>
</iq>}]
        ::tacky::mix::parse_info [mix_child $iq pubsub items]
    } -result {name {Witches Coven} description {A location not far from the blasted heath} contact greymalkin@shakespeare.example}

test mix-core-join-answer-parses-and-rebuilds \
    {XEP-0369 "Channel Processes Join With Some Nodes Not Subscribed To": the nodes and nick read, and join writes the element back} \
    -body {
        set iq [mix_parse {<iq xmlns='jabber:client' type='result' from='hag66@shakespeare.example'
    to='coven@mix.shakespeare.example' id='E6E10350-76CF-40C6-B91B-1EA08C332FC7'>
  <join xmlns='urn:xmpp:mix:core:1' id='123456'>
    <subscribe node='urn:xmpp:mix:nodes:messages'/>
    <subscribe node='urn:xmpp:mix:nodes:participants'/>
    <subscribe node='urn:xmpp:mix:nodes:info'/>
    <nick>third witch</nick>
  </join>
</iq>}]
        set join [mix_child $iq join]
        set d [::tacky::mix::parse_join $join]
        # The example's id attribute is the channel's; join writes none.
        dict unset join attrs id
        list $d [mix_same [::tacky::mix::join [dict get $d nodes] [dict get $d nick]] $join]
    } -result {{jid {} nodes {urn:xmpp:mix:nodes:messages urn:xmpp:mix:nodes:participants urn:xmpp:mix:nodes:info} nick {third witch}} 1}

test mix-core-update-subscription-round-trips \
    {XEP-0369 "User Modifies Subscription Request": the request rebuilds, the answer names the participant} \
    -body {
        set req [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='coven@mix.shakespeare.example' id='E6E10350'>
  <update-subscription xmlns='urn:xmpp:mix:core:1'>
    <subscribe node='urn:xmpp:mix:nodes:messages'/>
    <unsubscribe node='urn:xmpp:mix:nodes:presence'/>
  </update-subscription>
</iq>}] update-subscription]
        set res [mix_child [mix_parse {<iq xmlns='jabber:client' type='result' from='coven@mix.shakespeare.example'
     to='hag66@shakespeare.example/UUID-a1j/7533' id='E6E10350'>
  <update-subscription xmlns='urn:xmpp:mix:core:1' jid='hag66@shakespeare.example'>
    <subscribe node='urn:xmpp:mix:nodes:messages'/>
    <unsubscribe node='urn:xmpp:mix:nodes:presence'/>
  </update-subscription>
</iq>}] update-subscription]
        set d [::tacky::mix::parse_update_subscription $req]
        list [mix_same [::tacky::mix::update_subscription [dict get $d subscribe] [dict get $d unsubscribe]] $req] \
            [::tacky::mix::parse_update_subscription $res]
    } -result {1 {jid hag66@shakespeare.example subscribe urn:xmpp:mix:nodes:messages unsubscribe urn:xmpp:mix:nodes:presence}}

test mix-core-setnick-round-trips \
    {XEP-0369 "User sets Nick on Channel"} \
    -body {
        set n [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='coven@mix.shakespeare.example' id='7nve413p'>
  <setnick xmlns='urn:xmpp:mix:core:1'>
    <nick>thirdwitch</nick>
  </setnick>
</iq>}] setnick]
        set nick [::tacky::mix::parse_setnick $n]
        list $nick [mix_same [::tacky::mix::setnick $nick] $n]
    } -result {thirdwitch 1}

test mix-core-create-and-destroy-round-trip \
    {XEP-0369 "Creating a Channel with Default Parameters", "for Ad Hoc Use" and "Client Destroys a Channel"} \
    -body {
        set named [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
    id='lx09df27' to='mix.shakespeare.example' type='set'>
  <create channel='coven' xmlns='urn:xmpp:mix:core:1'/>
</iq>}] create]
        set adhoc [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
    id='lx09df27' to='mix.shakespeare.example' type='set'>
  <create xmlns='urn:xmpp:mix:core:1'/>
</iq>}] create]
        set answer [mix_child [mix_parse {<iq xmlns='jabber:client' from='mix.shakespeare.example'
    id='lx09df27' to='hag66@shakespeare.example/UUID-a1j/7533' type='result'>
  <create channel='A1B2C345' xmlns='urn:xmpp:mix:core:1'/>
</iq>}] create]
        set destroy [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
    id='lx09df27' to='mix.shakespeare.example' type='set'>
  <destroy channel='coven' xmlns='urn:xmpp:mix:core:1'/>
</iq>}] destroy]
        list [mix_same [::tacky::mix::create [::tacky::mix::parse_create $named]] $named] \
            [mix_same [::tacky::mix::create] $adhoc] \
            [::tacky::mix::parse_create $answer] \
            [mix_same [::tacky::mix::destroy coven] $destroy]
    } -result {1 1 A1B2C345 1}

test mix-core-a-reflected-message-names-its-sender \
    {XEP-0369 "Channel Reflects Message to Participants": the <mix/> reads as nick and jid and rebuilds; the from is the sender's proxy JID} \
    -body {
        set m [mix_parse {<message xmlns='jabber:client' from='coven@mix.shakespeare.example/123456'
         to='hecate@shakespeare.example' id='77E07BB0-55CF-4BD4-890E-3F7C0E686BBD' type='groupchat'>
  <body>Harpier cries: 'tis time, 'tis time.</body>
  <mix xmlns='urn:xmpp:mix:core:1'>
    <nick>thirdwitch</nick>
    <jid>hag66@shakespeare.example</jid>
  </mix>
</message>}]
        set d [::tacky::mix::parse_mix_sender $m]
        list $d [mix_same [::tacky::mix::mix_sender [dict get $d nick] [dict get $d jid]] [mix_child $m mix]] \
            [::tacky::mix::parse_mix_sender [mix_parse {<message xmlns='jabber:client'><body>x</body></message>}]]
    } -result {{nick thirdwitch jid hag66@shakespeare.example} 1 {}}

test mix-core-proxy-jids-split-and-join \
    {a participant's proxy JID is id#channel with the client's resource; a plain JID is none} \
    -body {
        set d [::tacky::mix::parse_proxy_jid 123435#coven@mix.shakespeare.example/UUID-a1j/7533]
        list $d \
            [::tacky::mix::proxy_jid [dict get $d id] [dict get $d channel] [dict get $d resource]] \
            [::tacky::mix::parse_proxy_jid 989898#coven@mix.shakespeare.example] \
            [::tacky::mix::parse_proxy_jid coven@mix.shakespeare.example/123456] \
            [::tacky::mix::parse_proxy_jid a#b]
    } -result {{id 123435 channel coven@mix.shakespeare.example resource UUID-a1j/7533} 123435#coven@mix.shakespeare.example/UUID-a1j/7533 {id 989898 channel coven@mix.shakespeare.example resource {}} {} {}}

# XEP-0403 "Channel Distributes Presence"; the example closes <nick> with
# </jid>, corrected here.
test mix-presence-a-channels-presence-parses-and-its-mix-rebuilds \
    {XEP-0403: the participant, its channel and resource from the proxy JID, the real JID and nick from <mix/>, show and status} \
    -body {
        set p [mix_parse {<presence xmlns='jabber:client' from='123435#coven@mix.shakespeare.example/UUID-a1j/7533'
          to='hag99@shakespeare.example' id='77E07BB0-55CF-4BD4-890E-3F7C0E686BBD'>
  <mix xmlns='urn:xmpp:mix:presence:0'>
     <jid>hecate@shakespeare.example/UUID-x4r/2491</jid>
     <nick>thirdwitch</nick>
  </mix>
  <show>dnd</show>
  <status>Making a Brew</status>
</presence>}]
        set d [::tacky::mix::parse_presence $p]
        list $d [mix_same [::tacky::mix::presence_mix [dict get $d jid] [dict get $d nick]] [mix_child $p mix]] \
            [::tacky::mix::parse_presence [mix_parse {<presence xmlns='jabber:client' from='a@b/c'/>}]]
    } -result {{participant 123435 channel coven@mix.shakespeare.example resource UUID-a1j/7533 jid hecate@shakespeare.example/UUID-x4r/2491 nick thirdwitch type available show dnd status {Making a Brew}} 1 {}}

test mix-presence-an-unavailable-and-the-presence-node-parse \
    {XEP-0403 "Channel Distributes Notification of Client going Offline" and "Value of Presence Node" (</jid> on <nick> corrected)} \
    -body {
        set off [mix_parse {<presence xmlns='jabber:client' from='12345#coven@mix.shakespeare.example/UUID-a1j/7533'
          to='hecate@shakespeare.example' id='77E07BB0' type='unavailable'>
      <mix xmlns='urn:xmpp:mix:presence:0'>
        <jid>hecate@shakespeare.example/UUID-x4r/2491</jid>
        <nick>thirdwitch</nick>
      </mix>
</presence>}]
        set node [mix_parse {<items xmlns='http://jabber.org/protocol/pubsub' node='urn:xmpp:mix:nodes:presence'>
  <item id='123456#coven@mix.shakespeare.example/UUID-x4r/2491'>
    <presence xmlns='jabber:client'>
      <mix xmlns='urn:xmpp:mix:presence:0'>
        <jid>hecate@shakespeare.example/UUID-x4r/2491</jid>
        <nick>thirdwitch</nick>
      </mix>
      <show>dnd</show>
      <status>Making a Brew</status>
    </presence>
  </item>
</items>}]
        list [dict get [::tacky::mix::parse_presence $off] type] \
            [::tacky::mix::parse_presence_items $node]
    } -result {unavailable {{participant 123456 channel coven@mix.shakespeare.example resource UUID-x4r/2491 jid hecate@shakespeare.example/UUID-x4r/2491 nick thirdwitch type available show dnd status {Making a Brew}}}}

test mix-pam-client-join-round-trips \
    {XEP-0405 "Client sends request to local server to Join a MIX Channel" rebuilds; the server's answer gives our participant JID} \
    -body {
        set req [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='hag66@shakespeare.example' id='E6E10350-76CF-40C6-B91B-1EA08C332FC7'>
  <client-join xmlns='urn:xmpp:mix:pam:2' channel='coven@mix.shakespeare.example'>
    <join xmlns='urn:xmpp:mix:core:1'>
      <subscribe node='urn:xmpp:mix:nodes:messages'/>
      <subscribe node='urn:xmpp:mix:nodes:presence'/>
      <subscribe node='urn:xmpp:mix:nodes:participants'/>
      <subscribe node='urn:xmpp:mix:nodes:info'/>
    </join>
  </client-join>
</iq>}] client-join]
        set res [mix_child [mix_parse {<iq xmlns='jabber:client' type='result' from='hag66@shakespeare.example'
    to='hag66@shakespeare.example/UUID-a1j/7533' id='E6E10350-76CF-40C6-B91B-1EA08C332FC7'>
      <client-join xmlns='urn:xmpp:mix:pam:2'>
        <join xmlns='urn:xmpp:mix:core:1' jid='123456#coven@mix.shakespeare.example'>
          <subscribe node='urn:xmpp:mix:nodes:messages'/>
          <subscribe node='urn:xmpp:mix:nodes:presence'/>
          <subscribe node='urn:xmpp:mix:nodes:participants'/>
          <subscribe node='urn:xmpp:mix:nodes:info'/>
       </join>
     </client-join>
</iq>}] client-join]
        set d [::tacky::mix::parse_client_join $req]
        set r [::tacky::mix::parse_client_join $res]
        list [mix_same [::tacky::mix::client_join [dict get $d channel] [dict get $d nodes]] $req] \
            [dict get $d channel] [dict get $r jid] \
            [::tacky::mix::parse_proxy_jid [dict get $r jid]]
    } -result {1 coven@mix.shakespeare.example 123456#coven@mix.shakespeare.example {id 123456 channel coven@mix.shakespeare.example resource {}}}

test mix-pam-client-leave-round-trips \
    {XEP-0405 "Client Requests to Leave a Channel" rebuilds, and the server's confirmation reads as left} \
    -body {
        set req [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='hag66@shakespeare.example' id='E6E10350'>
  <client-leave xmlns='urn:xmpp:mix:pam:2' channel='coven@mix.shakespeare.example'>
    <leave xmlns='urn:xmpp:mix:core:1'/>
  </client-leave>
</iq>}] client-leave]
        set res [mix_child [mix_parse {<iq xmlns='jabber:client' type='result' from='hag66@shakespeare.example'
    to='hag66@shakespeare.example/UUID-a1j/7533' id='E6E10350'>
  <client-leave xmlns='urn:xmpp:mix:pam:2'>
    <leave xmlns='urn:xmpp:mix:core:1'/>
  </client-leave>
</iq>}] client-leave]
        list [mix_same [::tacky::mix::client_leave coven@mix.shakespeare.example] $req] \
            [::tacky::mix::parse_client_leave $res]
    } -result {1 {channel {} left 1}}

test mix-pam-roster-annotation-marks-channels-only \
    {XEP-0405 "Roster Item Encoding of a MIX Channel" gives the participant id, a standard item none; the roster get's <annotate/> rebuilds} \
    -body {
        set get [mix_parse {<iq xmlns='jabber:client' from='juliet@example.com/balcony' id='bv1bs71f' type='get'>
  <query xmlns='jabber:iq:roster'>
    <annotate xmlns='urn:xmpp:mix:roster:0'/>
  </query>
</iq>}]
        set q [mix_parse {<query xmlns='jabber:iq:roster'>
<item jid='balcony@example.net'>
  <channel xmlns='urn:xmpp:mix:roster:0' participant-id='123456'/>
</item>
<item jid='romeo@example.net'/>
</query>}]
        list [mix_same [::tacky::mix::roster_annotate] [mix_child $get query annotate] jabber:iq:roster] \
            [lmap item [xsearch $q item] { ::tacky::mix::roster_channel $item }]
    } -result {1 {{participant_id 123456} {}}}

test mix-admin-allowed-banned-and-config-nodes-parse \
    {XEP-0406 "Allowed Node", "Banned Node" and "Configuration Node"} \
    -body {
        set allowed [mix_parse {<items xmlns='http://jabber.org/protocol/pubsub' node='urn:xmpp:mix:nodes:allowed'>
  <item id='shakespeare.example'/>
  <item id='alice@wonderland.example'/>
</items>}]
        set banned [mix_parse {<items xmlns='http://jabber.org/protocol/pubsub' node='urn:xmpp:mix:nodes:banned'>
  <item id='lear@shakespeare.example'/>
  <item id='macbeth@shakespeare.example'/>
</items>}]
        set config [mix_parse {<items xmlns='http://jabber.org/protocol/pubsub' node='urn:xmpp:mix:nodes:config'>
  <item id='2016-05-30T09:00:00'>
      <x xmlns='jabber:x:data' type='result'>
        <field var='FORM_TYPE' type='hidden'>
             <value>urn:xmpp:mix:admin:0</value>
        </field>
        <field var='Owner'>
            <value>hecate@shakespeare.example</value>
            <value>greymalkin@shakespeare.example</value>
        </field>
        <field var='Messages Node Subscription'>
           <value>allowed</value>
         </field>
         <field var='No Private Messages'>
            <value>true</value>
         </field>
         </x>
  </item>
</items>}]
        set form [::tacky::mix::parse_config $config]
        list [::tacky::mix::parse_jid_list $allowed] [::tacky::mix::parse_jid_list $banned] \
            [dict get $form type] \
            [lmap f [dict get $form fields] { list [dict get $f var] [dict get $f value] }]
    } -result {{shakespeare.example alice@wonderland.example} {lear@shakespeare.example macbeth@shakespeare.example} result {{FORM_TYPE urn:xmpp:mix:admin:0} {Owner {hecate@shakespeare.example greymalkin@shakespeare.example}} {{Messages Node Subscription} allowed} {{No Private Messages} true}}}

test mix-admin-adding-and-removing-a-jid-round-trip \
    {XEP-0406 "Client Adds a JID to the Allowed Node" and "Client Removes a JID from the Banned Node"} \
    -body {
        set add [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
    id='lx09df27' to='mix.shakespeare.example' type='set'>
    <pubsub xmlns='http://jabber.org/protocol/pubsub'>
        <publish node='urn:xmpp:mix:nodes:allowed'>
            <item id='marlow.example'/>
         </publish>
    </pubsub>
</iq>}] pubsub]
        set remove [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
    id='lx09df27' to='mix.shakespeare.example' type='set'>
    <pubsub xmlns='http://jabber.org/protocol/pubsub'>
        <retract node='urn:xmpp:mix:nodes:banned'>
            <item id='lear@shakespeare.example'/>
        </retract>
    </pubsub>
</iq>}] pubsub]
        list [mix_same [::tacky::mix::access_add $::tacky::mix::NODE_ALLOWED marlow.example] $add] \
            [mix_same [::tacky::mix::access_remove $::tacky::mix::NODE_BANNED lear@shakespeare.example] $remove]
    } -result {1 1}

test mix-misc-nick-registration-and-retraction-round-trip \
    {XEP-0407 "User Registers with Service", "User Retracts a Message" and the tombstone in a MAM result} \
    -body {
        set reg [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='mix.shakespeare.example' id='7nve413p'>
  <register xmlns='urn:xmpp:mix:misc:0'>
    <nick>thirdwitch</nick>
  </register>
</iq>}] register]
        set retract [mix_parse {<message xmlns='jabber:client' from='hag66@shakespeare.example/UUID-a1j/7533'
         to='coven@mix.shakespeare.example' id='92vax143g'>
  <retract id='77E07BB0-55CF-4BD4-890E-3F7C0E686BBD' xmlns='urn:xmpp:mix:misc:0'/>
</message>}]
        set tomb [mix_parse {<message xmlns='jabber:client' from="hag66@shakespeare.example" to="macbeth@shakespeare.example">
        <retracted xmlns='urn:xmpp:mix:misc:0' by='hag66@shakespeare.example' time='2010-07-10T23:08:25Z'/>
      </message>}]
        set id [::tacky::mix::parse_retract $retract]
        list [::tacky::mix::parse_register $reg] \
            [mix_same [::tacky::mix::register_nick [::tacky::mix::parse_register $reg]] $reg] \
            $id [mix_same [::tacky::mix::retract $id] [mix_child $retract retract]] \
            [::tacky::mix::parse_retracted $tomb] [::tacky::mix::parse_retracted $retract]
    } -result {thirdwitch 1 77E07BB0-55CF-4BD4-890E-3F7C0E686BBD 1 {by hag66@shakespeare.example time 2010-07-10T23:08:25Z} {}}

set ::x407_invitation {inviter hag66@shakespeare.example invitee cat@shakespeare.example channel coven@mix.shakespeare.example token ABCDEF}

test mix-misc-invitations-round-trip \
    {XEP-0407 "Inviter Requests and Receives Invitation" (its closing </invite> corrected) and "Inviter sends Invitation to Invitee"} \
    -body {
        set ask [mix_child [mix_parse {<iq xmlns='jabber:client' from='hag66@shakespeare.example/UUID-h5z/0253'
    id='kl2fax27' to='coven@mix.shakespeare.example' type='get'>
  <invite xmlns='urn:xmpp:mix:misc:0'>
      <invitee>cat@shakespeare.example</invitee>
  </invite>
</iq>}] invite]
        set answer [mix_child [mix_parse {<iq xmlns='jabber:client' from='coven@mix.shakespeare.example'
    id='kl2fax27' to='hag66@shakespeare.example/UUID-h5z/0253' type='result'>
  <invite xmlns='urn:xmpp:mix:misc:0'>
     <invitation>
        <inviter>hag66@shakespeare.example</inviter>
        <invitee>cat@shakespeare.example</invitee>
        <channel>coven@mix.shakespeare.example</channel>
        <token>ABCDEF</token>
      </invitation>
  </invite>
</iq>}] invite]
        set msg [mix_parse {<message xmlns='jabber:client' from='hag66@shakespeare.example/UUID-h5z/0253'
    id='f5pp2toz' to='cat@shakespeare.example'>
    <body>Would you like to join the coven?</body>
    <invitation xmlns='urn:xmpp:mix:misc:0'>
        <inviter>hag66@shakespeare.example</inviter>
        <invitee>cat@shakespeare.example</invitee>
        <channel>coven@mix.shakespeare.example</channel>
        <token>ABCDEF</token>
   </invitation>
</message>}]
        set inv [::tacky::mix::parse_invitation $msg]
        list [mix_same [::tacky::mix::invite_request cat@shakespeare.example] $ask] \
            [expr {[::tacky::mix::parse_invitation $answer] eq $::x407_invitation}] \
            [expr {$inv eq $::x407_invitation}] \
            [mix_same [::tacky::mix::invitation $inv $::tacky::mix::NS_MISC] [mix_child $msg invitation]] \
            [::tacky::mix::parse_invitation [mix_parse {<message xmlns='jabber:client'><body>x</body></message>}]]
    } -result {1 1 1 1 {}}

test mix-misc-an-invitation-ack-round-trips \
    {XEP-0407 "Invitee sends Acknowledgement to Inviter" (its unclosed <body> and </iq> corrected)} \
    -body {
        set msg [mix_parse {<message xmlns='jabber:client' from='cat@shakespeare.example/UUID-l1w/8813'
    id='b6p9llze' to='hag66@shakespeare.example/UUID-h5z/0253'>
    <body>No Thanks - too busy chasing mice....</body>
    <invitation-ack xmlns='urn:xmpp:mix:misc:0'>
        <value>Declined</value>
        <invitation>
           <inviter>hag66@shakespeare.example</inviter>
           <invitee>cat@shakespeare.example</invitee>
           <channel>coven@mix.shakespeare.example</channel>
           <token>ABCDEF</token>
         </invitation>
     </invitation-ack>
</message>}]
        set d [::tacky::mix::parse_invitation_ack $msg]
        list [dict get $d value] [expr {[dict get $d invitation] eq $::x407_invitation}] \
            [mix_same [::tacky::mix::invitation_ack [dict get $d value] [dict get $d invitation]] \
                 [mix_child $msg invitation-ack]]
    } -result {Declined 1 1}

test mix-muc-mirrors-are-read-from-disco-info \
    {XEP-0408: a MIX service's muc-mirror form and a MUC service's mix-mirror form name the other service; a plain answer names none} \
    -body {
        set mix [mix_parse {<iq xmlns='jabber:client' from='mix.shakespeare.example' id='lx09df27'
    to='hag66@shakespeare.example/UUID-c8y/1573' type='result'>
  <query xmlns='http://jabber.org/protocol/disco#info'>
    <identity category='conference' name='Shakespearean Chat Service' type='text'/>
    <feature var='urn:xmpp:mix:core:1'/>
    <x xmlns='jabber:x:data' type='result'>
      <field var='FORM_TYPE' type='hidden'>
        <value>urn:xmpp:mix:muc:0#muc-mirror</value>
      </field>
      <field var='muc-mirror' type='jid-single' label='Location of MUC mirror service'>
        <value>chat.shakespeare.example</value>
      </field>
    </x>
  </query>
</iq>}]
        set muc [mix_parse {<iq xmlns='jabber:client' from='chat.shakespeare.example' id='lx09df27'
    to='hag66@shakespeare.example/UUID-c8y/1573' type='result'>
  <query xmlns='http://jabber.org/protocol/disco#info'>
    <identity category='conference' name='Shakespearean Chat Service' type='text'/>
    <feature var='http://jabber.org/protocol/muc'/>
    <x xmlns='jabber:x:data' type='result'>
      <field var='FORM_TYPE' type='hidden'>
        <value>urn:xmpp:mix:muc:0#mix-mirror</value>
      </field>
      <field var='mix-mirror' type='jid-single' label='Location of MUC mirror service'>
        <value>mix.shakespeare.example</value>
      </field>
    </x>
  </query>
</iq>}]
        set plain [mix_parse {<query xmlns='http://jabber.org/protocol/disco#info'><feature var='urn:xmpp:mix:core:1'/></query>}]
        list [::tacky::mix::parse_mirror [mix_child $mix query]] \
            [::tacky::mix::parse_mirror [mix_child $muc query]] \
            [::tacky::mix::parse_mirror $plain]
    } -result {{muc_mirror chat.shakespeare.example mix_mirror {}} {muc_mirror {} mix_mirror mix.shakespeare.example} {muc_mirror {} mix_mirror {}}}

test mix-anon-jidmap-and-preferences-round-trip \
    {XEP-0404 "Value of JID Map Node", "User Requests and Recieves Preferences Template Form" and "User Updates Preferences"} \
    -body {
        set map [mix_parse {<items xmlns='http://jabber.org/protocol/pubsub' node='urn:xmpp:mix:nodes:jidmap'>
  <item id='123456'>
      <participant xmlns='urn:xmpp:mix:anon:0'>
         <jid>hecate@mix.shakespeare.example</jid>
      </participant>
  </item>
</items>}]
        set ask [mix_child [mix_parse {<iq xmlns='jabber:client' type='get' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='coven@mix.shakespeare.example' id='E6E10350'>
    <user-preference xmlns='urn:xmpp:mix:anon:0'/>
</iq>}] user-preference]
        set set [mix_child [mix_parse {<iq xmlns='jabber:client' type='set' from='hag66@shakespeare.example/UUID-a1j/7533'
    to='coven@mix.shakespeare.example' id='E6E10350'>
  <user-preference xmlns='urn:xmpp:mix:anon:0'>
    <x xmlns='jabber:x:data' type='submit'>
      <field var='FORM_TYPE' type='hidden'>
        <value>urn:xmpp:mix:anon:0</value>
      </field>
      <field var='JID Visibility'>
        <value>never</value>
      </field>
      <field var='Private Messages'>
        <value>allow</value>
      </field>
      <field var='vCard'>
        <value>block</value>
       </field>
     </x>
  </user-preference>
</iq>}] user-preference]
        set form [::tacky::mix::parse_user_preference $set]
        # The spec's untyped fields come back typed text-single from the
        # form helpers; the element and its values are the same otherwise.
        set built [mix_canon [mix_wire [::tacky::mix::user_preference $form]]]
        set spec [mix_canon $set]
        regsub -all {type text-single } $built {} built
        list [::tacky::mix::parse_jidmap $map] \
            [mix_same [::tacky::mix::user_preference] $ask] \
            [lmap f [dict get $form fields] { list [dict get $f var] [dict get $f value] }] \
            [expr {$built eq $spec}]
    } -result {{{id 123456 jid hecate@mix.shakespeare.example}} 1 {{FORM_TYPE urn:xmpp:mix:anon:0} {{JID Visibility} never} {{Private Messages} allow} {vCard block}} 1}

test mix-anon-join-takes-its-namespace \
    {XEP-0404 "User Joins a Channel and Specifies a preference": the join of urn:xmpp:mix:anon:0 is the core join's shape} \
    -body {
        set node [::tacky::mix::join {urn:xmpp:mix:nodes:messages urn:xmpp:mix:nodes:presence} "" $::tacky::mix::NS_ANON]
        list [dict get $node ns] [::tacky::mix::parse_join $node]
    } -result {urn:xmpp:mix:anon:0 {jid {} nodes {urn:xmpp:mix:nodes:messages urn:xmpp:mix:nodes:presence} nick {}}}
