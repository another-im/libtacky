# Tests for tacky_mucsub (ejabberd's MUC/Sub, urn:xmpp:mucsub:0)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set NS urn:xmpp:mucsub:0
set ROOM coven@conference.test.example.com
set SERVICE conference.test.example.com

# The message and muc modules' hooks this module hands events to are
# recorded instead of run: their own suites test what they do with them.
# The component's command is wrapped, everything else passes through.
proc ms_stub {} {
    set ::ms_calls {}
    foreach {comp hooks} {
        message {OnSubscribedRoomMessage}
        muc {OnSubscribedSubject OnSubscribedPresence OnSubscribedConfig OnSubscriberChanged}
    } {
        rename ::c.$comp ::c.$comp.real
        proc ::c.$comp {args} [string map [list %C% $comp %H% $hooks] {
            if {[lindex $args 0] in {%H%}} {
                lappend ::ms_calls [list %C% {*}$args]
                return
            }
            tailcall ::c.%C%.real {*}$args
        }]
    }
}

proc ms_unstub {} {
    foreach comp {message muc} {
        if {[info commands ::c.$comp.real] ne ""} {
            rename ::c.$comp {}
            rename ::c.$comp.real ::c.$comp
        }
    }
}

# Every event this module emits, in order, as {Name payload}.
proc ms_listen {} {
    set ::ms_events {}
    foreach ev {<Subscribed> <Unsubscribed> <SubscriberChanged>} {
        tacky listen mucsub $ev [list apply {{name ev} {
            lappend ::ms_events [list $name [dict remove $ev -acc]]
        }} $ev]
    }
}

set ms_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res \
  -extra-setup {ms_stub; ms_listen} -extra-cleanup {ms_unstub}]

proc last_written {} { lindex [c.conn get_written] end }

# The script builds the payload in the caller's frame, its variables.
proc ms_result {iq {script {}}} {
    c.conn feed [uplevel 1 [list j iq -type result -id [xsearch $iq -get @id] \
        -from [xsearch $iq -get @to] $script]]
    update idletasks
}

proc ms_error {iq condition {text ""}} {
    c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] {
        j error -type cancel {
            j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas
            if {$text ne ""} { j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text }
        }
    }]
    update idletasks
}

# Subscribes to $room as $nick, the room accepting every node asked.
proc ms_subscribe {room nick} {
    c mucsub subscribe -jid $room -nick $nick
    ms_result [last_written]
}

# The last written IQ addressed to $to carrying <$tag xmlns=$ns>, or "".
proc ms_iq_to {to tag ns} {
    set found ""
    foreach st [c.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st -get @to] eq $to
                && [xsearch $st $tag -ns $ns] ne ""} {
            set found $st
        }
    }
    return $found
}

# Answers the domain walk <Ready> started: one conference service, which
# speaks MUC/Sub when $mucsub.
proc ms_walk {{mucsub 1}} {
    set items [ms_iq_to test.example.com query http://jabber.org/protocol/disco#items]
    ms_result $items {
        j query -ns http://jabber.org/protocol/disco#items {
            j item -jid $::SERVICE
        }
    }
    set info [ms_iq_to $::SERVICE query http://jabber.org/protocol/disco#info]
    ms_result $info {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name Chatrooms
            j feature -var http://jabber.org/protocol/muc
            if {$mucsub} { j feature -var $::NS }
        }
    }
}

proc ms_rows {rows} {
    j subscriptions -ns $::NS {
        foreach {jid nick events} $rows {
            j subscription -jid $jid -nick $nick {
                foreach e $events { j event -node urn:xmpp:mucsub:nodes:$e }
            }
        }
    }
}

# A room's MUC/Sub event: $from wraps one $child on node $node.
proc ms_event {from node child} {
    j message -from $from -to user@test.example.com/res {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mucsub:nodes:$node {
                j item -id 1846 {
                    j #as-is $child
                }
            }
        }
    }
}

proc ms_groupchat {from body} {
    j message -ns jabber:client -from $from -to user@test.example.com/res -type groupchat {
        j stanza-id -ns urn:xmpp:sid:0 -by $::ROOM -id 1467896732929849
        j body -body $body
    }
}

# -- subscribe ----------------------------------------------------------------

test mucsub-subscribe-sends-the-iq-with-the-default-events \
    {subscribe sends a set to the room with the nick and every node but presence} \
    {*}$ms_common \
    -body {
        c.conn clear
        c mucsub subscribe -jid Coven@conference.test.example.com -nick hag
        set iq [last_written]
        list [xsearch $iq -get @type] [xsearch $iq -get @to] \
            [xsearch $iq subscribe -ns $NS -get @nick] \
            [xsearch $iq subscribe -ns $NS -get @password] \
            [xsearch $iq subscribe -ns $NS event -gather @node]
    } -result [list set coven@conference.test.example.com hag {} [list \
        urn:xmpp:mucsub:nodes:affiliations urn:xmpp:mucsub:nodes:config \
        urn:xmpp:mucsub:nodes:messages urn:xmpp:mucsub:nodes:subject \
        urn:xmpp:mucsub:nodes:subscribers urn:xmpp:mucsub:nodes:system]]

test mucsub-subscribe-names-the-password-and-the-events-asked \
    {a password and a list of events go into the request as given} \
    {*}$ms_common \
    -body {
        c mucsub subscribe -jid $ROOM -nick hag -password secret -events {presence messages}
        set iq [last_written]
        list [xsearch $iq subscribe -ns $NS -get @password] \
            [xsearch $iq subscribe -ns $NS event -gather @node]
    } -result {secret {urn:xmpp:mucsub:nodes:messages urn:xmpp:mucsub:nodes:presence}}

test mucsub-subscribe-refuses-what-is-no-room-or-no-event \
    {a full JID, a missing nick or an unknown event is the caller's error, and nothing is sent} \
    {*}$ms_common \
    -body {
        c.conn clear
        list [catch {c mucsub subscribe -jid $ROOM/hag -nick hag}] \
            [catch {c mucsub subscribe -jid $ROOM}] \
            [catch {c mucsub subscribe -jid $ROOM -nick hag -events {messages gossip}} err] $err \
            [llength [c.conn get_written]]
    } -result {1 1 1 {mucsub subscribe: unknown event "gossip", expected one of presence messages affiliations subscribers config subject system} 0}

# Since 1.2.15 (lane PW, 2026-11-16): a captcha-protected ejabberd room
# challenges a join and a subscribe alike and keeps one held stanza per full
# JID, so a subscribe beside the join displaced it and the join never
# completed. The subscribe waits for the join's end.
proc ms_subscribe_iqs {} {
    lmap s [c.conn get_written] {
        if {[xsearch $s subscribe -ns $::NS -get node] eq ""} continue
        set s
    }
}

test mucsub-subscribe-waits-for-a-join-in-flight \
    {a subscribe to a room we are joining is sent only once the join is in (or failed), not beside it} \
    {*}$ms_common \
    -body {
        c muc join -jid $ROOM -nick hag
        c.conn clear
        c mucsub subscribe -jid $ROOM -nick hag
        set held [llength [ms_subscribe_iqs]]
        set joining [c mucsub IsSubscribing $ROOM]
        c.conn feed [j presence -from $ROOM/hag {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation none
                j status -code 110
            }
        }]
        set iqs [ms_subscribe_iqs]
        list $held $joining [llength $iqs] [xsearch [lindex $iqs 0] -get @to] [c mucsub IsSubscribing $ROOM]
    } -result [list 0 0 1 $ROOM 1]

test mucsub-subscribe-to-a-room-not-joining-goes-at-once \
    {with no join in flight the subscribe goes as before} \
    {*}$ms_common \
    -body {
        c.conn clear
        c mucsub subscribe -jid $ROOM -nick hag
        list [llength [ms_subscribe_iqs]] [c mucsub IsSubscribing $ROOM]
    } -result {1 1}

test mucsub-a-captcha-on-a-subscribe-fails-it-and-holds-the-room \
    {a room that challenged our subscribe (captcha.tcl ChallengedSubscribe) fails every subscribe out to it, ignores its late answer, and is not asked again for a day} \
    {*}$ms_common \
    -body {
        set ::errs {}
        c mucsub subscribe -jid $ROOM -nick hag -command {apply {{r} { lappend ::errs ok }}} \
            -onerror {apply {{e} { lappend ::errs $e }}}
        set iq [last_written]
        c mucsub ChallengedSubscribe $ROOM
        set first $::errs
        c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $ROOM {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        c.conn clear
        c mucsub subscribe -jid $ROOM -nick hag -onerror {apply {{e} { lappend ::errs again:$e }}}
        list $first $::errs [llength [ms_subscribe_iqs]] [c mucsub IsSubscribing $ROOM]
    } -result {{{The room asks a CAPTCHA to subscribe}} {{The room asks a CAPTCHA to subscribe} {again:The room asks a CAPTCHA to subscribe}} 0 0}

test mucsub-subscribe-stores-the-row-on-the-result \
    {only the room's result stores the subscription, emits <Subscribed> and answers} \
    {*}$ms_common \
    -body {
        set ::answer none
        c mucsub subscribe -jid $ROOM -nick hag -command {apply {{r} { set ::answer [list ok $r] }}}
        set iq [last_written]
        set before [c mucsub subscribed -jid $ROOM]
        # The room took fewer nodes than were asked for: those are kept.
        ms_result $iq {
            j subscribe -ns $::NS {
                j event -node urn:xmpp:mucsub:nodes:messages
                j event -node urn:xmpp:mucsub:nodes:subject
            }
        }
        list $before [c mucsub subscribed -jid $ROOM] $::answer $::ms_events \
            [lmap {k v} [[c store] module_prefix [c account_id] mucsub] {
                list $k [encoding convertfrom utf-8 $v]
            }]
    } -result [list 0 1 {ok {}} \
        [list [list <Subscribed> [list -jid $ROOM -nick hag -events {messages subject}]]] \
        [list [list $ROOM {nick hag events {messages subject}}]]]

test mucsub-subscribe-error-reports-and-stores-nothing \
    {a refused subscription goes to -onerror with the room's text, and no row is kept} \
    {*}$ms_common \
    -body {
        set ::err ""
        set ::ok 0
        c mucsub subscribe -jid $ROOM -nick hag \
            -command {apply {{r} { set ::ok 1 }}} \
            -onerror {apply {{m} { set ::err $m }}}
        ms_error [last_written] not-allowed "Subscriptions are not allowed"
        list $::ok $::err [c mucsub subscribed -jid $ROOM] $::ms_events
    } -result {0 {Subscriptions are not allowed} 0 {}}

test mucsub-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused subscription is an error <MethodError> naming the method and the account, never silence} \
    {*}$ms_common \
    -body {
        set ::ok 0
        set me [method_errors {
            c mucsub subscribe -jid $ROOM -nick hag -command {apply {{r} { set ::ok 1 }}}
            ms_error [last_written] not-allowed "Subscriptions are not allowed"
        }]
        set e [lindex $me 0]
        list $::ok [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] [dict get $e -message]
    } -result {0 1 mucsub subscribe user@test.example.com {Subscriptions are not allowed}}

test mucsub-subscribed-takes-a-lone-room-jid \
    {subscribed answers the plain form other modules call, with -jid or the JID alone, any resource stripped} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        list [c mucsub subscribed -jid $ROOM] [c mucsub subscribed $ROOM/someone] \
            [c mucsub subscribed other@conference.test.example.com] \
            [c mucsub subscribed -jid not@a@jid]
    } -result {1 1 0 0}

test mucsub-nick-and-rooms-read-the-store \
    {nick answers the nick of a stored subscription ("" for none), rooms the stored rooms sorted} \
    {*}$ms_common \
    -body {
        set empty [list [c mucsub rooms] [c mucsub nick -jid $ROOM]]
        ms_subscribe $ROOM hag
        ms_subscribe aa@conference.test.example.com wyrd
        list $empty [c mucsub rooms] [c mucsub nick -jid $ROOM/someone] \
            [c mucsub nick -jid aa@conference.test.example.com] \
            [c mucsub nick -jid other@conference.test.example.com]
    } -result [list {{} {}} [list aa@conference.test.example.com $ROOM] hag wyrd {}]

test mucsub-changed-on-the-bus-for-every-row-added-replaced-or-dropped \
    {mucsub:<Changed> -jid reaches the bus when a row is added, replaced by the reconcile and dropped} \
    {*}$ms_common \
    -body {
        set ::changed {}
        c bus subscribe mstest mucsub:<Changed> {apply {{args} { lappend ::changed $args }}}
        ms_subscribe $ROOM hag
        ms_subscribe gone@conference.test.example.com hag
        ms_walk
        ms_result [ms_iq_to $SERVICE subscriptions $NS] {
            j #as-is [ms_rows [list $::ROOM newnick messages]]
        }
        c bus unsubscribe mstest
        set ::changed
    } -result [list [list -jid $ROOM] {-jid gone@conference.test.example.com} \
        [list -jid $ROOM] {-jid gone@conference.test.example.com}]

# -- unsubscribe --------------------------------------------------------------

test mucsub-unsubscribe-drops-the-row \
    {unsubscribe sends an empty <unsubscribe/> and, on the result, drops the row with reason requested} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        set ::ms_events {}
        c mucsub unsubscribe -jid $ROOM
        set iq [last_written]
        set shape [list [xsearch $iq -get @type] [xsearch $iq -get @to] \
            [llength [xsearch $iq unsubscribe -ns $NS]] [xsearch $iq unsubscribe -ns $NS -get @jid]]
        ms_result $iq
        list $shape [c mucsub subscribed -jid $ROOM] $::ms_events \
            [[c store] module_prefix [c account_id] mucsub]
    } -result [list [list set $ROOM 1 {}] 0 \
        [list [list <Unsubscribed> [list -jid $ROOM -reason requested]]] {}]

# -- subscriptions ------------------------------------------------------------

test mucsub-subscriptions-run-after-the-domain-walk \
    {the walk each <Ready> starts ends in a subscriptions get to the MUC/Sub service} \
    {*}$ms_common \
    -body {
        set before [ms_iq_to $SERVICE subscriptions $NS]
        ms_walk
        set iq [ms_iq_to $SERVICE subscriptions $NS]
        list [expr {$before eq ""}] [xsearch $iq -get @type]
    } -result {1 get}

test mucsub-subscriptions-skip-a-service-without-the-feature \
    {a conference service that does not say urn:xmpp:mucsub:0 (Prosody) is not asked} \
    {*}$ms_common \
    -body {
        ms_walk 0
        ms_iq_to $SERVICE subscriptions $NS
    } -result {}

test mucsub-subscriptions-at-ready-replace-the-rows \
    {the server's list replaces the rows on its service: a room it lacks is unsubscribed (server), a new one subscribed; another domain's room stays} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        ms_subscribe gone@conference.test.example.com hag
        ms_subscribe far@muc.elsewhere.example hag
        set ::ms_events {}
        ms_walk
        ms_result [ms_iq_to $SERVICE subscriptions $NS] {
            j #as-is [ms_rows [list $::ROOM hag {messages subject} \
                new@conference.test.example.com wyrd messages \
                stray@muc.elsewhere.example liar messages]]
        }
        list [lmap {k v} [[c store] module_prefix [c account_id] mucsub] { set k }] \
            [lsort $::ms_events]
    } -result [list {coven@conference.test.example.com far@muc.elsewhere.example new@conference.test.example.com} \
        [list [list <Subscribed> {-jid new@conference.test.example.com -nick wyrd -events messages}] \
              [list <Unsubscribed> {-jid gone@conference.test.example.com -reason server}]]]

test mucsub-subscriptions-answers-the-servers-list \
    {subscriptions asks the service again and answers its rows as {jid nick events}} \
    {*}$ms_common \
    -body {
        ms_walk
        ms_result [ms_iq_to $SERVICE subscriptions $NS] { j #as-is [ms_rows {}] }
        c.conn clear
        set ::answer none
        c mucsub subscriptions -command {apply {{r} { set ::answer $r }}}
        ms_result [last_written] {
            j #as-is [ms_rows [list $::ROOM MyNick {messages affiliations}]]
        }
        set ::answer
    } -result [list [list jid $ROOM nick MyNick events {affiliations messages}]]

test mucsub-subscriptions-error-keeps-the-rows \
    {a service that refuses the list leaves the stored rows alone and reports} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        ms_walk
        ms_result [ms_iq_to $SERVICE subscriptions $NS] {
            j #as-is [ms_rows [list $::ROOM hag messages]]
        }
        set ::err ""
        c mucsub subscriptions -onerror {apply {{m} { set ::err $m }}} -command {apply {{r} {}}}
        ms_error [last_written] service-unavailable
        list $::err [c mucsub subscribed -jid $ROOM]
    } -result {{The service did not list the subscriptions (service-unavailable)} 1}

# -- the admin forms ----------------------------------------------------------

test mucsub-subscribers-lists-a-rooms-subscribers \
    {subscribers asks the room and answers its rows} \
    {*}$ms_common \
    -body {
        set ::answer none
        c mucsub subscribers -jid $ROOM -command {apply {{r} { set ::answer $r }}}
        set iq [last_written]
        ms_result $iq {
            j #as-is [ms_rows {juliet@test.example.com Juliet {messages affiliations}
                               romeo@test.example.com Romeo messages}]
        }
        list [xsearch $iq -get @type] [xsearch $iq -get @to] $::answer
    } -result [list get $ROOM {{jid juliet@test.example.com nick Juliet events {affiliations messages}} {jid romeo@test.example.com nick Romeo events messages}}]

test mucsub-subscribe-user-and-unsubscribe-user-name-the-user \
    {the admin forms carry the user's jid (and nick), and answer on the result} \
    {*}$ms_common \
    -body {
        set ::answers {}
        c mucsub subscribe_user -jid $ROOM -user_jid Bob@test.example.com/phone -nick bob \
            -command {apply {{r} { lappend ::answers sub }}}
        set sub [last_written]
        ms_result $sub
        c mucsub unsubscribe_user -jid $ROOM -user_jid bob@test.example.com \
            -command {apply {{r} { lappend ::answers unsub }}}
        set unsub [last_written]
        ms_result $unsub
        list [xsearch $sub subscribe -ns $NS -get {@jid @nick}] \
            [llength [xsearch $sub subscribe -ns $NS event]] \
            [xsearch $unsub unsubscribe -ns $NS -get @jid] $::answers \
            [c mucsub subscribed -jid $ROOM]
    } -result {{bob@test.example.com bob} 6 bob@test.example.com {sub unsub} 0}

# -- supported ----------------------------------------------------------------

test mucsub-supported-answers-a-service-from-the-walk \
    {a service the walk found is answered from its features, with nothing sent} \
    {*}$ms_common \
    -body {
        ms_walk
        c.conn clear
        set ::answer none
        c mucsub supported -jid $SERVICE -command {apply {{r} { set ::answer $r }}}
        list $::answer [llength [c.conn get_written]]
    } -result {1 0}

test mucsub-supported-asks-a-room \
    {a room nobody has asked is sent a disco#info, and its features answer} \
    {*}$ms_common \
    -body {
        set ::answers {}
        foreach feature [list $NS http://jabber.org/protocol/muc] {
            c mucsub supported -jid $ROOM -command {apply {{r} { lappend ::answers $r }}}
            set iq [last_written]
            ms_result $iq {
                j query -ns http://jabber.org/protocol/disco#info {
                    j feature -var $feature
                }
            }
        }
        list [xsearch $iq -get @to] [llength [xsearch $iq query -ns http://jabber.org/protocol/disco#info]] $::answers
    } -result [list $ROOM 1 {1 0}]

# -- incoming events ----------------------------------------------------------

test mucsub-messages-event-reaches-the-message-module \
    {a messages event from a subscribed room hands its inner groupchat to message OnSubscribedRoomMessage} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        set inner [ms_groupchat $ROOM/secondwitch "Hello from the MUC room !"]
        c.conn feed [ms_event $ROOM messages $inner]
        update idletasks
        lassign [lindex $::ms_calls 0] comp hook room got
        list [llength $::ms_calls] $comp $hook $room [expr {$got eq $inner}]
    } -result [list 1 message OnSubscribedRoomMessage $ROOM 1]

test mucsub-a-held-message-whose-start-cannot-be-kept-is-not-acked \
    {a room's first message waits for its disco#info in memory, and the store takes no start for the next walk ("database is locked"): the event is not acked, so the server delivers it again} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        ms_unstub
        set out {}
        mock_rename ::tacky_message KeepLostStarts KeepLostStarts.real
        mock_proc ::tacky_message KeepLostStarts {starts} {
            if {[incr ::ms_kept] == 1} { error "database is locked" }
            $self KeepLostStarts.real $starts
        }
        set ::ms_kept 0
        try {
            lappend out [catch { c.conn feed [ms_event $ROOM messages [ms_groupchat $ROOM/secondwitch "Hello"]] } err] $err
            update
            lappend out [c ackHeld]
        } finally {
            mock_rename ::tacky_message KeepLostStarts {}
            mock_rename ::tacky_message KeepLostStarts.real KeepLostStarts
        }
    } -result {1 {database is locked} 1}

test mucsub-events-from-a-room-not-subscribed-are-dropped \
    {an event from a room we are not subscribed to, from an occupant's full JID, or relaying another room's message goes nowhere} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        set other other@conference.test.example.com
        c.conn feed [ms_event $other messages [ms_groupchat $other/x hi]]
        c.conn feed [ms_event $ROOM/secondwitch messages [ms_groupchat $ROOM/secondwitch hi]]
        c.conn feed [ms_event $ROOM messages [ms_groupchat $other/x hi]]
        c.conn feed [ms_event $ROOM messages [j message -from $ROOM/x -type chat { j body -body hi }]]
        update idletasks
        set ::ms_calls
    } -result {}

test mucsub-claims-only-mucsub-events \
    {a real PEP event and a plain message are left to the rest of the chain; an unsubscribed room's event is claimed and dropped} \
    {*}$ms_common \
    -body {
        set pep [j message -from juliet@test.example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node urn:xmpp:avatar:metadata { j item -id abc }
            }
        }]
        list [c mucsub OnMessage $pep] \
            [c mucsub OnMessage [j message -from $ROOM { j body -body hi }]] \
            [c mucsub OnMessage [ms_event $ROOM messages [ms_groupchat $ROOM/x hi]]]
    } -result {0 0 1}

test mucsub-subject-affiliation-presence-and-config-reach-muc \
    {the subject, affiliations, presence and config nodes go to muc's hooks with the room and the inner stanza} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        set subject [j message -from $ROOM/secondwitch -type groupchat { j subject -body Brew }]
        set pres [j presence -from $ROOM/secondwitch -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user { j item -affiliation none -role none }
        }]
        set config [j message -from $ROOM -type groupchat {
            j x -ns http://jabber.org/protocol/muc#user { j status -code 104 }
        }]
        foreach {node child} [list subject $subject affiliations $pres presences $pres \
                presence $pres config $config] {
            c.conn feed [ms_event $ROOM $node $child]
        }
        update idletasks
        lmap call $::ms_calls {
            lassign $call comp hook room got
            list $comp $hook $room [expr {$got in [list $subject $pres $config]}]
        }
    } -result [list \
        [list muc OnSubscribedSubject $ROOM 1] \
        [list muc OnSubscribedPresence $ROOM 1] \
        [list muc OnSubscribedPresence $ROOM 1] \
        [list muc OnSubscribedPresence $ROOM 1] \
        [list muc OnSubscribedConfig $ROOM 1]]

test mucsub-subscribers-event-emits-subscriber-changed \
    {a subscribers event says who subscribed or left, as <SubscriberChanged>} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        set ::ms_events {}
        c.conn feed [ms_event $ROOM subscribers [j subscribe -ns $NS -jid Bob@server.com -nick bob]]
        c.conn feed [ms_event $ROOM subscribers [j unsubscribe -ns $NS -jid bob@server.com -nick bob]]
        update idletasks
        list $::ms_events [c mucsub subscribed -jid $ROOM]
    } -result [list [list \
        [list <SubscriberChanged> [list -jid $ROOM -user_jid bob@server.com -nick bob -subscribed 1]] \
        [list <SubscriberChanged> [list -jid $ROOM -user_jid bob@server.com -nick bob -subscribed 0]]] 1]

test mucsub-subscribers-event-tells-the-room-its-people \
    {a subscribers event is handed to the muc module, which lists subscribers among a room's people} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        set ::ms_calls {}
        c.conn feed [ms_event $ROOM subscribers [j subscribe -ns $NS -jid Bob@server.com -nick bob]]
        c.conn feed [ms_event $ROOM subscribers [j unsubscribe -ns $NS -nick eve]]
        update idletasks
        set ::ms_calls
    } -result [list [list muc OnSubscriberChanged $ROOM bob@server.com bob 1] \
        [list muc OnSubscriberChanged $ROOM {} eve 0]]

test mucsub-a-semi-anonymous-room-names-subscribers-by-nick {M25: a subscriber row or event with a nick and no jid (a semi-anonymous room) is kept with jid ""; one with neither, or a bad jid, is not} \
    {*}$ms_common \
    -body {
        set ::answer none
        c mucsub subscribers -jid $ROOM -command {apply {{r} { set ::answer $r }}}
        ms_result [last_written] {
            j subscriptions -ns $::NS {
                j subscription -nick Juliet { j event -node urn:xmpp:mucsub:nodes:messages }
                j subscription { j event -node urn:xmpp:mucsub:nodes:messages }
                j subscription -jid "bad@@jid" -nick X
            }
        }
        ms_subscribe $ROOM hag
        set ::ms_events {}
        c.conn feed [ms_event $ROOM subscribers [j subscribe -ns $NS -nick bob]]
        c.conn feed [ms_event $ROOM subscribers [j subscribe -ns $NS]]
        update idletasks
        list $::answer $::ms_events
    } -result [list {{jid {} nick Juliet events messages}} \
        [list [list <SubscriberChanged> [list -jid $ROOM -user_jid {} -nick bob -subscribed 1]]]]

test mucsub-a-moderator-unsubscribing-us-drops-the-row \
    {our own JID leaving the room's subscribers drops the row with reason removed} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        set ::ms_events {}
        c.conn feed [ms_event $ROOM subscribers [j unsubscribe -ns $NS -jid user@test.example.com -nick hag]]
        update idletasks
        list [lindex $::ms_events end] [c mucsub subscribed -jid $ROOM]
    } -result [list [list <Unsubscribed> [list -jid $ROOM -reason removed]] 0]

test mucsub-server-side-unsubscribe-emits-unsubscribed \
    {a message from the room carrying <unsubscribe/> drops the row and emits <Unsubscribed>; from another room it changes nothing} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        set ::ms_events {}
        c.conn feed [j message -from other@conference.test.example.com { j unsubscribe -ns $NS }]
        update idletasks
        set kept [c mucsub subscribed -jid $ROOM]
        c.conn feed [j message -from $ROOM -to user@test.example.com { j unsubscribe -ns $NS }]
        update idletasks
        list $kept [c mucsub subscribed -jid $ROOM] $::ms_events
    } -result [list 1 0 [list [list <Unsubscribed> [list -jid $ROOM -reason removed]]]]

test mucsub-a-room-gone-drops-the-row-with-mucs-reason \
    {muc telling of a destroyed room drops its row with that reason; a room we never subscribed to emits nothing} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        set ::ms_events {}
        c mucsub OnRoomGone other@conference.test.example.com destroyed
        c mucsub OnRoomGone $ROOM/hag destroyed
        list [c mucsub subscribed -jid $ROOM] $::ms_events
    } -result [list 0 [list [list <Unsubscribed> [list -jid $ROOM -reason destroyed]]]]

test mucsub-a-kick-or-ban-unsubscribes-at-the-room \
    {OnRoomGone kicked or banned sends <unsubscribe/> to the room (ejabberd keeps a kicked user's subscription); destroyed sends nothing; a refusal leaves the row dropped} \
    {*}$ms_common \
    -body {
        set out {}
        foreach {room reason} [list $ROOM kicked b@conference.test.example.com banned \
                d@conference.test.example.com destroyed] {
            ms_subscribe $room hag
            c.conn clear
            c mucsub OnRoomGone $room $reason
            set iq [last_written]
            lappend out $reason [llength [c.conn get_written]]
            if {$iq ne ""} {
                lappend out [xsearch $iq -get @to] [llength [xsearch $iq unsubscribe -ns $NS]]
                ms_error $iq item-not-found
            }
            lappend out [c mucsub subscribed -jid $room]
        }
        set out
    } -result [list kicked 1 $ROOM 1 0 banned 1 b@conference.test.example.com 1 0 destroyed 0 0]

test mucsub-own-subscription-announced-before-the-result-is-taken \
    {the room's subscribers event for our own subscribe, ahead of the IQ result, is ours: told, not dropped; other nodes wait for the result} \
    {*}$ms_common \
    -body {
        set ::ms_events {}
        c mucsub subscribe -jid $ROOM -nick hag
        set iq [last_written]
        set claimed [c mucsub OnMessage [ms_event $ROOM subscribers \
            [j subscribe -ns $NS -jid user@test.example.com -nick hag]]]
        c.conn feed [ms_event $ROOM messages [ms_groupchat $ROOM/x early]]
        update idletasks
        set early [list $claimed $::ms_events $::ms_calls]
        set ::ms_events {}
        ms_result $iq
        # Once answered, an unsubscribed room's event is a stranger's again.
        set other other@conference.test.example.com
        list $early [c mucsub OnMessage [ms_event $other subscribers \
            [j subscribe -ns $NS -jid user@test.example.com -nick hag]]] $::ms_events
    } -result [list [list 1 [list [list <SubscriberChanged> \
            {-jid coven@conference.test.example.com -user_jid user@test.example.com -nick hag -subscribed 1}]] {}] \
        1 [list [list <Subscribed> [list -jid $ROOM -nick hag -events {affiliations config messages subject subscribers system}]]]]

# -- the wire -----------------------------------------------------------------

test mucsub-wire-types-the-lists-and-events \
    {subscriptions and subscribers cross as arrays of objects with an events array; the bools as bools} \
    -body {
        list [::tacky::core::wire::jsonify convert mucsub/subscriptions \
                [list [dict create jid $ROOM nick hag events {messages subject}]] string] \
            [::tacky::core::wire::jsonify convert mucsub/subscribers \
                [list [dict create jid bob@server.com nick bob events messages]] string] \
            [::tacky::core::wire::jsonify convert mucsub/subscribed 1 string] \
            [::tacky::core::wire::jsonify convert mucsub/<Subscribed> \
                [dict create jid $ROOM nick hag events messages]] \
            [::tacky::core::wire::jsonify convert mucsub/<SubscriberChanged> \
                [dict create jid $ROOM user_jid bob@server.com nick bob subscribed 0]]
    } -result [list \
        {[{"jid":"coven@conference.test.example.com","nick":"hag","events":["messages","subject"]}]} \
        {[{"jid":"bob@server.com","nick":"bob","events":["messages"]}]} \
        true \
        {{"jid":"coven@conference.test.example.com","nick":"hag","events":["messages"]}} \
        {{"jid":"coven@conference.test.example.com","user_jid":"bob@server.com","nick":"bob","subscribed":false}}]

# r14 (the report of 2026-11-18): an event from a room our rows do not list
# (another device subscribed after this one's connect read the list) was
# dropped until the next connect. Now the room's service, one of our
# domain's, is asked, the events held meanwhile and read once it lists the
# room.
proc ms_groupchat {body} {
    j message -type groupchat -from $::ROOM/witch -id [clock microseconds] { j body -body $body }
}

proc ms_subscriptions_iqs {} {
    lmap st [c.conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st subscriptions -ns $::NS] eq ""} continue
        set st
    }
}

test mucsub-unknown-room-event-asks-the-service-and-reads-it \
    {an event from a room of our MUC/Sub service that our rows do not list is held while the service is asked; listed, the room is subscribed and the held events read in order} \
    {*}$ms_common \
    -body {
        ms_walk
        ms_result [ms_iq_to $SERVICE subscriptions $NS] { j #as-is [ms_rows {}] }
        c.conn clear
        c.conn feed [ms_event $ROOM messages [ms_groupchat one]]
        c.conn feed [ms_event $ROOM messages [ms_groupchat two]]
        update idletasks
        set held [llength $::ms_calls]
        set asked [llength [ms_subscriptions_iqs]]
        ms_result [lindex [ms_subscriptions_iqs] 0] { j #as-is [ms_rows [list $::ROOM hag messages]] }
        list $held $asked [c mucsub subscribed -jid $ROOM] \
            [lmap call $::ms_calls { xsearch [lindex $call 3] body -get body }]
    } -result {0 1 1 {one two}}

test mucsub-unknown-room-event-not-listed-is-dropped \
    {a room the service does not list: its held events are dropped, and the next event within the wait is dropped at once, unasked} \
    {*}$ms_common \
    -body {
        ms_walk
        ms_result [ms_iq_to $SERVICE subscriptions $NS] { j #as-is [ms_rows {}] }
        c.conn clear
        c.conn feed [ms_event $ROOM messages [ms_groupchat one]]
        update idletasks
        ms_result [lindex [ms_subscriptions_iqs] 0] { j #as-is [ms_rows {}] }
        c.conn clear
        c.conn feed [ms_event $ROOM messages [ms_groupchat two]]
        update idletasks
        list [llength $::ms_calls] [c mucsub subscribed -jid $ROOM] [llength [ms_subscriptions_iqs]]
    } -result {0 0 0}

test mucsub-ask-for-a-room-our-archive-has-an-event-of \
    {a room of our service is one that may be ours, and the service is asked once, whatever rooms ask while it is; one of another domain is neither} \
    {*}$ms_common \
    -body {
        ms_walk
        ms_result [ms_iq_to $SERVICE subscriptions $NS] { j #as-is [ms_rows {}] }
        c.conn clear
        set out [list [c mucsub Ask $ROOM] [c mucsub Ask other@$SERVICE] [c mucsub Ask room@elsewhere.example]]
        lappend out [llength [ms_subscriptions_iqs]]
        ms_result [lindex [ms_subscriptions_iqs] 0] { j #as-is [ms_rows [list $::ROOM hag messages]] }
        lappend out [c mucsub subscribed -jid $ROOM]
    } -result {1 1 0 1 1}

# A room's moderator may subscribe anybody (ejabberd process_iq_mucsub), so
# with strangers kept out a listed room is ours once something of ours says so.
set ms_shut [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    ms_stub; ms_listen
    mock_rename ::tacky_message_strangers door door.real
    mock_proc ::tacky_message_strangers door {key} { return 0 }
} -extra-cleanup {
    ms_unstub
    mock_rename ::tacky_message_strangers door {}
    mock_rename ::tacky_message_strangers door.real door
}]
proc ms_invites {} {
    lmap r [c message messagestore invitesToRoom $::ROOM] { lindex $r 1 }
}
proc ms_walked {rows} {
    ms_walk
    ms_result [ms_iq_to $::SERVICE subscriptions $::NS] { j #as-is [ms_rows $rows] }
}
proc ms_unsubscribes {} {
    llength [lmap st [c.conn get_written] {
        if {[xsearch $st -get @to] ne $::ROOM || [xsearch $st unsubscribe -ns $::NS] eq ""} continue
        set st
    }]
}

test mucsub-a-subscription-nobody-of-ours-asked-for-is-an-invitation \
    {a room listed for us that nothing of ours names is not subscribed: its messages are not read, its occupants stay strangers, and the user is asked once, over later lists too; turned down, it is ended at the room and not asked about again} \
    {*}$ms_shut \
    -body {
        tacky::clock freeze
        ms_walked [list $ROOM hag messages]
        c.conn feed [ms_event $ROOM messages [ms_groupchat "user: look"]]
        set out [list [c mucsub subscribed -jid $ROOM] [llength [ms_invites]]]
        tacky::clock advance 10000
        c.conn feed [ms_event $ROOM messages [ms_groupchat "more"]]
        update idletasks
        lappend out [c mucsub subscribed -jid $ROOM] [llength [ms_invites]] [llength $::ms_calls] \
            [c message strangers isStranger $ROOM [j message -type chat -from $ROOM/x { j body -body hi }]]
        c mucsub subscriptions
        ms_result [last_written] { j #as-is [ms_rows [list $::ROOM hag messages]] }
        tacky::clock advance 10000
        lappend out [llength [ms_invites]] [ms_unsubscribes]
        set row [lindex [dict get [c message messagestore get latest $ROOM?join] messages] end]
        c muc decline_invite -chat $ROOM?join -id [dict get $row id]
        lappend out [ms_unsubscribes]
        c mucsub subscriptions
        ms_result [last_written] { j #as-is [ms_rows [list $::ROOM hag messages]] }
        tacky::clock advance 10000
        lappend out [llength [ms_invites]] $::ms_events
    } -result {0 0 0 1 0 1 1 0 1 0 {}}

test mucsub-a-listed-room-is-ours-by-a-bookmark-that-comes-later \
    {a new device reads the subscriptions before the bookmarks: the room's events wait, and are read in order once the bookmark is in; no invitation is made of it} \
    {*}$ms_shut \
    -body {
        tacky::clock freeze
        ms_walked [list $ROOM hag messages]
        c.conn feed [ms_event $ROOM messages [ms_groupchat one]]
        c.conn feed [ms_event $ROOM messages [ms_groupchat two]]
        set out [list [c mucsub subscribed -jid $ROOM] [llength $::ms_calls]]
        c bookmarks item -jid $ROOM -name Coven
        update idletasks
        tacky::clock advance 10000
        lappend out [c mucsub subscribed -jid $ROOM] [llength [ms_invites]] \
            [lmap call $::ms_calls { xsearch [lindex $call 3] body -get body }]
    } -result {0 0 1 0 {one two}}

foreach {what vouch} {
    "bookmarked" { c bookmarks item -jid $ROOM -name Coven }
    "with a line of it here" {
        c message messagestore store [list [dict create timestamp 1000000 chat_jid $ROOM?join from_jid $ROOM/x \
            body old server_id s0 own_id "" raw_xml ""]]
    }
    "of a gateway we are registered with" { c roster StoreItem [j item -jid $SERVICE -subscription both] }
    "on a MUX service" { c mux KeepChannel $ROOM [dict create room $ROOM kind text] }
} {
    test "mucsub-a-listed-room-[string map {{ } -} $what]-is-subscribed" \
        "a room another device subscribed to, $what: taken from the list at once" \
        {*}$ms_shut \
        -body {
            eval $vouch
            ms_walked [list $ROOM hag messages]
            list [c mucsub subscribed -jid $ROOM] [llength [ms_invites]]
        } -result {1 0}
}

proc ms_log {record} { lappend ::ms_log [dict get $record -text] }

test mucsub-unknown-room-overflow-is-said \
    {events of an unlisted room past UNKNOWN_HELD_MAX while the service is asked are dropped and said so, once as it starts and with their count at the answer; the held ones are read (r14 review L5)} \
    {*}$ms_common \
    -body {
        set savedMax $::tacky_mucsub::UNKNOWN_HELD_MAX
        set savedLog [jlog cget -logproc]
        set ::ms_log {}
        set ::tacky_mucsub::UNKNOWN_HELD_MAX 2
        jlog configure -logproc ms_log
        try {
            ms_walk
            ms_result [ms_iq_to $SERVICE subscriptions $NS] { j #as-is [ms_rows {}] }
            c.conn clear
            foreach b {one two three four} { c.conn feed [ms_event $ROOM messages [ms_groupchat $b]] }
            update idletasks
            ms_result [lindex [ms_subscriptions_iqs] 0] { j #as-is [ms_rows [list $::ROOM hag messages]] }
            list [lmap call $::ms_calls { xsearch [lindex $call 3] body -get body }] \
                [llength [lsearch -all $::ms_log "*later ones are dropped*"]] \
                [llength [lsearch -all $::ms_log "*2 event(s) of $::ROOM past the 2 held were dropped*"]]
        } finally {
            set ::tacky_mucsub::UNKNOWN_HELD_MAX $savedMax
            jlog configure -logproc $savedLog
        }
    } -result {{one two} 1 1}

test mucsub-unknown-room-event-of-another-domain-is-dropped \
    {an event from a room of a service that is not our domain's MUC/Sub service is dropped as before, no one asked} \
    {*}$ms_common \
    -body {
        ms_walk
        ms_result [ms_iq_to $SERVICE subscriptions $NS] { j #as-is [ms_rows {}] }
        c.conn clear
        c.conn feed [ms_event far@muc.elsewhere.example messages \
            [j message -type groupchat -from far@muc.elsewhere.example/x -id f1 { j body -body far }]]
        update idletasks
        list [llength $::ms_calls] [llength [ms_subscriptions_iqs]]
    } -result {0 0}

test mucsub-unknown-room-event-of-a-known-remote-mux-room-asks-its-service \
    {since 1.3.0-rc7: an event from a MUX room of another server that this account knows (the native join's MUC/Sub subscription, which no connect's walk learns) is held while that service is asked, and read once it lists the room} \
    {*}$ms_common \
    -body {
        set far far@mux.elsewhere.example
        ms_walk
        ms_result [ms_iq_to $SERVICE subscriptions $NS] { j #as-is [ms_rows {}] }
        c mux KeepChannel $far [dict create room $far kind text]
        c.conn clear
        c.conn feed [ms_event $far messages \
            [j message -type groupchat -from $far/x -id f1 { j body -body far }]]
        update idletasks
        set iq [lindex [ms_subscriptions_iqs] 0]
        set to [xsearch $iq -get @to]
        ms_result $iq { j #as-is [ms_rows [list far@mux.elsewhere.example hag messages]] }
        list $to [c mucsub subscribed -jid $far] \
            [lmap call $::ms_calls { xsearch [lindex $call 3] body -get body }]
    } -result {mux.elsewhere.example 1 far}

# Issue 74: ejabberd keeps a subscription's own nick, which a nick change in
# the room does not touch, and lists the subscriber under it beside the
# occupant (one person twice, the old nick offline). The subscription
# follows our nick: a join under another nick, or a nick change of ours,
# subscribes again under the new one, its nodes kept.
proc ms_self_presence {room nick args} {
    j presence -from $room/$nick {*}$args {
        j x -ns http://jabber.org/protocol/muc#user {
            j item -role participant -affiliation none
            j status -code 110
        }
    }
}

test mucsub-a-join-under-another-nick-resubscribes-with-it \
    {joined under another nick than the subscription's, the room is subscribed to again under the joined one, with the nodes it gave; the row takes the new nick} \
    {*}$ms_common \
    -body {
        c mucsub subscribe -jid $ROOM -nick hag -events {messages subject}
        ms_result [last_written] {
            j subscribe -ns $::NS {
                j event -node urn:xmpp:mucsub:nodes:messages
                j event -node urn:xmpp:mucsub:nodes:subject
            }
        }
        c muc join -jid $ROOM -nick crone
        c.conn clear
        c.conn feed [ms_self_presence $ROOM crone]
        update idletasks
        set iqs [ms_subscribe_iqs]
        set iq [lindex $iqs 0]
        set sent [list [llength $iqs] [xsearch $iq -get @to] \
            [xsearch $iq subscribe -ns $NS -get @nick] \
            [xsearch $iq subscribe -ns $NS event -gather @node]]
        ms_result $iq
        list $sent [c mucsub nick -jid $ROOM]
    } -result [list [list 1 $ROOM crone {urn:xmpp:mucsub:nodes:messages urn:xmpp:mucsub:nodes:subject}] crone]

# A MUX service of before 0.4.0-beta2 lists our subscriptions with no nick,
# and takes any subscribe with the messages node for the level `all`.
test mucsub-a-row-without-a-nick-keeps-its-level \
    {the service's row names no nick, at `mentions` (the messages node alone) or at `none` (no node): the join subscribes to nothing again, the row takes our nick and keeps it when the service lists it once more} \
    {*}$ms_common \
    -body {
        set rows [j subscriptions -ns $::NS {
            j subscription -jid $::ROOM { j event -node urn:xmpp:mucsub:nodes:messages }
            j subscription -jid quiet@$::SERVICE
        }]
        ms_walk
        ms_result [ms_iq_to $SERVICE subscriptions $NS] { j #as-is $rows }
        c.conn clear
        foreach room [list $ROOM quiet@$SERVICE] {
            c muc join -jid $room -nick me
            c.conn feed [ms_self_presence $room me]
        }
        update idletasks
        set r [list [llength [ms_subscribe_iqs]] [c mucsub nick -jid $ROOM] [c mucsub nick -jid quiet@$SERVICE]]
        c.conn clear
        c mucsub subscriptions
        ms_result [ms_iq_to $SERVICE subscriptions $NS] { j #as-is $rows }
        lappend r [c mucsub nick -jid $ROOM] [lmap row [c mucsub Rows] { dict get $row events }]
    } -result {0 me me me {messages {}}}

test mucsub-on-a-mux-service-the-nick-is-the-room-s \
    {a room of a service known as MUX, joined under another nick than the row's: nothing is subscribed again, the row takes the nick} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        c mux NoteService $ROOM
        c muc join -jid $ROOM -nick crone
        c.conn clear
        c.conn feed [ms_self_presence $ROOM crone]
        update idletasks
        list [llength [ms_subscribe_iqs]] [c mucsub nick -jid $ROOM]
    } -result {0 crone}

foreach {how cmd} {
    throws {apply {{args} { error "store is locked" }}}
    answers-nonsense {apply {{args} { return perhaps }}}
} {
    test mucsub-who-keeps-our-nick-$how-nothing-is-sent \
        "an owner of rooms that $how when asked whether the room's service has our nick from the room (client/ask.tcl keepsNick): a join under another nick subscribes nothing, the row takes the nick" \
        {*}$ms_common \
        -body [string map [list @CMD@ [list $cmd]] {
            ms_subscribe $ROOM hag
            c ask answer keepsNick other @CMD@
            c muc join -jid $ROOM -nick crone
            c.conn clear
            c.conn feed [ms_self_presence $ROOM crone]
            update idletasks
            list [llength [ms_subscribe_iqs]] [c mucsub nick -jid $ROOM]
        }] -result {0 crone}

    test mucsub-whether-a-room-may-be-ours-$how-is-a-no \
        "an owner of rooms that $how when asked whether an unknown room on another server may be one of ours (mayBeOurs): it is not, and that server is asked nothing; with a yes it is asked" \
        {*}$ms_common \
        -body [string map [list @CMD@ [list $cmd]] {
            ms_walk
            ms_result [ms_iq_to $SERVICE subscriptions $NS] { j #as-is [ms_rows {}] }
            c.conn clear
            set out {}
            foreach answer [list @CMD@ {apply {{room} { return 1 }}}] {
                c ask answer mayBeOurs other $answer
                lappend out [c mucsub Ask team.x@elsewhere.example] [llength [ms_subscriptions_iqs]]
            }
            set out
        }] -result {0 0 1 1}
}

test mucsub-a-join-under-the-same-nick-or-unsubscribed-sends-nothing \
    {a join under the subscription's nick, or to a room we are not subscribed to, subscribes nothing} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM hag
        c muc join -jid $ROOM -nick hag
        set other other@conference.test.example.com
        c muc join -jid $other -nick hag
        c.conn clear
        c.conn feed [ms_self_presence $ROOM hag]
        c.conn feed [ms_self_presence $other hag]
        update idletasks
        list [llength [ms_subscribe_iqs]] [c mucsub nick -jid $ROOM] [c mucsub subscribed -jid $other]
    } -result {0 hag 0}

test mucsub-our-nick-change-resubscribes-with-the-new-nick \
    {a nick change of ours in a subscribed room (303 with 110) subscribes again under the new nick, once; a refusal keeps the row and is only logged} \
    {*}$ms_common \
    -body {
        ms_subscribe $ROOM Max
        c muc join -jid $ROOM -nick Max
        c.conn feed [ms_self_presence $ROOM Max]
        update idletasks
        c.conn clear
        c.conn feed [j presence -from $ROOM/Max -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role participant -affiliation none -nick Maxx
                j status -code 303
                j status -code 110
            }
        }]
        c.conn feed [ms_self_presence $ROOM Maxx]
        update idletasks
        set iqs [ms_subscribe_iqs]
        set iq [lindex $iqs 0]
        set sent [list [llength $iqs] [xsearch $iq subscribe -ns $NS -get @nick] \
            [llength [xsearch $iq subscribe -ns $NS event -gather @node]]]
        ms_error $iq conflict
        set refused [c mucsub nick -jid $ROOM]
        # Asked again on the next join: the refusal held nothing back.
        c.conn clear
        c.conn feed [j presence -from $ROOM/Maxx -type unavailable {
            j x -ns http://jabber.org/protocol/muc#user {
                j item -role none -affiliation none
                j status -code 110
            }
        }]
        c muc join -jid $ROOM -nick Maxx
        c.conn feed [ms_self_presence $ROOM Maxx]
        update idletasks
        set again [ms_subscribe_iqs]
        ms_result [lindex $again 0]
        list $sent $refused [llength $again] [c mucsub nick -jid $ROOM]
    } -result {{1 Maxx 6} Max 1 Maxx}

# === held in memory, and the next walk's start (message HeldCopy) ===

proc ms_start {} { expr {[c message LostStart ""] ne ""} }
proc ms_bodies {} { lmap r [c message messagestore rows $::ROOM?join] { dict get $r body } }
# An event of a room our rows do not list, the service asked for it.
proc ms_unlisted {args} {
    ms_unstub
    ms_walk
    ms_result [ms_iq_to $::SERVICE subscriptions $::NS] { j #as-is [ms_rows {}] }
    # A line stored before: what the account's walk would go on after.
    c.conn feed [j message -type chat -id o0 -from alice@example.com/p -to user@test.example.com {
        j body -body before; j stanza-id -ns urn:xmpp:sid:0 -id s0 -by user@test.example.com
    }]
    c.conn clear
    foreach b $args { c.conn feed [ms_event $::ROOM messages [ms_groupchat $b]] }
    update
}
# The room's disco#info, which its messages wait for once it is listed.
proc ms_room_says {} {
    foreach st [c.conn get_written] {
        if {[xsearch $st -get @to] ne $::ROOM || [xsearch $st query -ns http://jabber.org/protocol/disco#info] eq ""} continue
        c.conn feed [j iq -type error -id [xsearch $st -get @id] -from $::ROOM {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
    }
    update
}

test mucsub-an-unlisted-room-s-events-give-the-next-walk-its-start \
    {events held while the service is asked, and lines stored after them: a process that ends then leaves the account's walk a start below them} \
    {*}$ms_common \
    -body {
        tacky::clock freeze
        try {
            ms_unlisted one two
            tacky::clock advance 5000
            c.conn feed [j message -type chat -id o1 -from alice@example.com/p -to user@test.example.com {
                j body -body after; j stanza-id -ns urn:xmpp:sid:0 -id s1 -by user@test.example.com
            }]
            update
            list [ms_bodies] [ms_start] [lindex [c message CatchupAnchor] 1]
        } finally { tacky::clock thaw -drop }
    } -result {{} 1 s0}

foreach {what answer fails result} {
    listed      {ms_result $iq { j #as-is [ms_rows [list $::ROOM hag messages]] }} 0 {{} 1 {one two} 0}
    not-listed  {ms_result $iq { j #as-is [ms_rows {}] }}                          0 {{} 0 {} 0}
    refused     {c.conn feed [j iq -type error -id [xsearch $iq -get @id] -from $::SERVICE {
                    j error -type wait { j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]}                                                                0 {{} 1 {} 1}
    one-failed  {ms_result $iq { j #as-is [ms_rows [list $::ROOM hag messages]] }} 1 {{} 1 two 1}
} {
test mucsub-an-unlisted-room-s-start-$what \
    {the start goes once the held events are stored (listed, and the room has said what it is) or are none of ours (not listed); it stays when the service refuses or the store fails one} \
    {*}$ms_common \
    -body [string map [list @ANSWER@ $answer @FAILS@ $fails] {
        ms_unlisted one two
        set iq [lindex [ms_subscriptions_iqs] 0]
        @ANSWER@
        update
        set out [list [ms_bodies] [ms_start]]
        set ::ms_fail @FAILS@
        mock_rename ::tacky_messagestore store store.real
        mock_proc ::tacky_messagestore store {args} {
            if {$::ms_fail > 0} { incr ::ms_fail -1; error "database is locked" }
            $self store.real {*}$args
        }
        try { ms_room_says } finally {
            mock_rename ::tacky_messagestore store {}
            mock_rename ::tacky_messagestore store.real store
        }
        lappend out [ms_bodies] [ms_start]
    }] -result $result
}
