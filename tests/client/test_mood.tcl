# Tests for tacky_mood (XEP-0107 User Mood over PEP): publishing and
# clearing our mood, receiving contacts' and our other devices', the store
# across restarts, the events, and our presence status following the mood
# (presencemod.tcl, follow_mood).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set NS_MOOD http://jabber.org/protocol/mood

set mood_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res -extra-setup {
    foreach who {alice bob} {
        c roster StoreItem [j item -jid $who@example.com -subscription both]
    }
    set ::mood_events {}
    tacky listen mood <Changed> {apply {{ev} {
        lappend ::mood_events [list [dict get $ev -jid] [dict get $ev -mood] [dict get $ev -text]]
    }}}
    set ::own_events {}
    tacky listen presence <Own> {apply {{ev} {
        lappend ::own_events [list [dict get $ev -status] [dict get $ev -follow_mood]]
    }}}
}]

# A mood notification from $from: {value text}, or {} for an empty <mood/>.
proc mood_push {from mood {text ""}} {
    j message -from $from {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node http://jabber.org/protocol/mood {
                j item -id current {
                    j mood -ns http://jabber.org/protocol/mood {
                        if {$mood ne ""} { j $mood }
                        if {$text ne ""} { j text -body $text }
                    }
                }
            }
        }
    }
}

# The last pubsub publish written, and an answer to it.
proc mood_last_publish {} {
    foreach iq [lreverse [c.conn get_written]] {
        if {[xsearch $iq pubsub publish -get @node] eq "http://jabber.org/protocol/mood"} {
            return $iq
        }
    }
    return ""
}
proc mood_answer {iq type {script {}}} {
    c.conn feed [j iq -type $type -id [xsearch $iq -get @id] -from user@test.example.com $script]
    update
}

# The last <presence/> written with no type and no to: our own broadcast.
proc mood_last_presence {} {
    foreach st [lreverse [c.conn get_written]] {
        if {[dict get $st tag] eq "presence" && [xsearch $st -get @to] eq ""
                && [xsearch $st -get @type] eq ""} {
            return $st
        }
    }
    return ""
}

test mood-notify-is-in-our-caps {our caps ask for mood notifications, so contacts' moods and our other devices' arrive} \
    {*}$mood_common -body {
        expr {"http://jabber.org/protocol/mood+notify" in [dict get [c caps own] features]}
    } -result 1

test mood-set-publishes-the-value-and-text {mood set publishes one item with the value element and the text, at the default access model} \
    {*}$mood_common -body {
        set ::r none
        c mood set -mood in_love -text "with the sea" -command {apply {{r} { set ::r [list ok $r] }}}
        set iq [mood_last_publish]
        set m [lindex [xsearch $iq pubsub publish item mood -ns $::NS_MOOD] 0]
        set before $::r
        mood_answer $iq result
        list [xsearch $iq -get @type] [xsearch $iq pubsub publish item -get @id] \
            [lmap c [dict get $m children] {dict get $c tag}] \
            [xsearch $m text -get body] [::tacky::core::xml::write $m] \
            [llength [xsearch $iq pubsub publish-options]] $before $::r \
            [dict get [c mood get -jid user@test.example.com] mood] $::mood_events
    } -result {set current {in_love text} {with the sea} {<mood xmlns='http://jabber.org/protocol/mood'><in_love/><text>with the sea</text></mood>} 0 none {ok {}} in_love {{user@test.example.com in_love {with the sea}}}}

test mood-set-text-alone-goes-out-as-undefined {a text with no value is published as <undefined/> with the text, the XEP's value for a mood its list lacks} \
    {*}$mood_common -body {
        c mood set -text "at the dentist"
        set m [lindex [xsearch [mood_last_publish] pubsub publish item mood] 0]
        lmap c [dict get $m children] {dict get $c tag}
    } -result {undefined text}

test mood-set-refuses-a-value-outside-the-list {a value the XEP does not name, or neither value nor text, is an error and nothing is written} \
    {*}$mood_common -body {
        set n [llength [c.conn get_written]]
        set a [catch {c mood set -mood hangry} e1]
        set b [catch {c mood set} e2]
        list $a $b [expr {[llength [c.conn get_written]] - $n}] \
            [string match "*XEP-0107*" $e1]
    } -result {1 1 0 1}

test mood-clear-publishes-an-empty-mood {mood clear publishes an empty <mood/> and forgets our stored mood} \
    {*}$mood_common -body {
        c mood set -mood happy
        mood_answer [mood_last_publish] result
        c mood clear
        set iq [mood_last_publish]
        set m [lindex [xsearch $iq pubsub publish item mood -ns $::NS_MOOD] 0]
        mood_answer $iq result
        list [llength [dict get $m children]] [c mood get -jid user@test.example.com] \
            [lindex $::mood_events end]
    } -result {0 {jid user@test.example.com mood {} text {} received 0} {user@test.example.com {} {}}}

test mood-refused-publish-answers-the-error {a refused publish reaches -onerror with the server's text, and stores nothing} \
    {*}$mood_common -body {
        set ::err ""
        c mood set -mood happy -onerror {apply {{m} { set ::err $m }}}
        mood_answer [mood_last_publish] error {
            j error -type auth {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "no PEP for you"
            }
        }
        list $::err [dict get [c mood get -jid user@test.example.com] mood] $::mood_events
    } -result {{Could not publish the mood: no PEP for you} {} {}}

test mood-contact-notification-is-stored-and-announced {a contact's mood is kept per bare JID and announced; the same mood again is not announced twice} \
    {*}$mood_common -body {
        c.conn feed [mood_push Alice@Example.com happy "sunny day"]
        c.conn feed [mood_push alice@example.com happy "sunny day"]
        set g [c mood get -jid alice@example.com]
        list [dict get $g mood] [dict get $g text] [expr {[dict get $g received] > 0}] $::mood_events
    } -result {happy {sunny day} 1 {{alice@example.com happy {sunny day}}}}

test mood-unknown-value-reads-as-undefined {a value outside the list is read as undefined with its text; a text alone too} \
    {*}$mood_common -body {
        c.conn feed [mood_push alice@example.com hangry "lunch late"]
        c.conn feed [mood_push bob@example.com "" "just text"]
        list [dict get [c mood get -jid alice@example.com] mood] \
            [dict get [c mood get -jid bob@example.com] mood] \
            [dict get [c mood get -jid bob@example.com] text]
    } -result {undefined undefined {just text}}

test mood-empty-mood-and-retraction-clear {an empty <mood/>, a retraction and a purge each say there is no mood now} \
    {*}$mood_common -body {
        c.conn feed [mood_push alice@example.com sad]
        c.conn feed [mood_push alice@example.com ""]
        set a [dict get [c mood get -jid alice@example.com] mood]
        c.conn feed [mood_push bob@example.com calm]
        c.conn feed [j message -from bob@example.com {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node http://jabber.org/protocol/mood { j retract -id current }
            }
        }]
        list $a [dict get [c mood get -jid bob@example.com] mood] [llength $::mood_events] \
            [c mood list]
    } -result {{} {} 4 {}}

test mood-from-a-stranger-or-full-jid-is-dropped {a mood event from a JID not in the roster, or from a full JID, files nothing} \
    {*}$mood_common -body {
        c.conn feed [mood_push stranger@example.com happy "trust me"]
        c.conn feed [mood_push alice@example.com/phone happy]
        list [c mood list] $::mood_events
    } -result {{} {}}

test mood-list-has-ours-and-contacts {mood list answers every JID with a mood, ours included, by JID} \
    {*}$mood_common -body {
        c.conn feed [mood_push bob@example.com calm]
        c.conn feed [mood_push alice@example.com happy hi]
        c.conn feed [mood_push user@test.example.com tired]
        lmap e [c mood list] { list [dict get $e jid] [dict get $e mood] [dict get $e text] }
    } -result {{alice@example.com happy hi} {bob@example.com calm {}} {user@test.example.com tired {}}}

test mood-survives-a-restart {the moods kept are read back by a fresh client on the same store} \
    {*}[tacky_env -mock conn \
        -extra-setup {tacky_store create mstore} \
        -extra-cleanup {catch {m2 destroy}; catch {m1 destroy}; mstore destroy}] \
    -body {
        tacky_client create m1 -store mstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        m1 roster StoreItem [j item -jid alice@example.com -subscription both]
        m1 configure -jid user@test.example.com/res
        m1.conn feed [mood_push alice@example.com happy "kept"]
        m1 destroy
        tacky_client create m2 -store mstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        m2 configure -jid user@test.example.com/res
        set g [m2 mood get -jid alice@example.com]
        list [dict get $g mood] [dict get $g text]
    } -result {happy kept}

# -- the presence status following the mood ------------------------------

test mood-own-publish-moves-the-presence-status {our published mood goes into our presence <status/>, <show/> kept} \
    {*}$mood_common -body {
        c presence set -show away -follow_mood 1
        c mood set -mood happy -text "on holiday"
        mood_answer [mood_last_publish] result
        set st [mood_last_presence]
        list [xsearch $st show -get body] [xsearch $st status -get body] \
            [dict get [c presence own] status] [dict get [c presence own] follow_mood] \
            [lindex $::own_events end]
    } -result {away {on holiday} {on holiday} 1 {{on holiday} 1}}

test mood-from-another-own-device-moves-the-presence-status {a mood our other device published reaches our presence status here, in words when it has no text; a clear empties it} \
    {*}$mood_common -body {
        c presence set -show dnd -follow_mood 1
        c.conn feed [mood_push user@test.example.com in_love]
        set first [xsearch [mood_last_presence] status -get body]
        set show [xsearch [mood_last_presence] show -get body]
        c.conn feed [mood_push user@test.example.com ""]
        set st [mood_last_presence]
        list $first $show [llength [xsearch $st status]] [xsearch $st show -get body] \
            [lindex $::mood_events 0]
    } -result {{in love} dnd 0 dnd {user@test.example.com in_love {}}}

test mood-echo-of-our-own-publish-sends-presence-once {the server's echo of our own publish is no change: one presence, one event} \
    {*}$mood_common -body {
        c presence set -show available -follow_mood 1
        set n [llength [lsearch -all -exact [lmap s [c.conn get_written] {dict get $s tag}] presence]]
        c mood set -mood calm
        mood_answer [mood_last_publish] result
        c.conn feed [mood_push user@test.example.com calm]
        set m [llength [lsearch -all -exact [lmap s [c.conn get_written] {dict get $s tag}] presence]]
        list [expr {$m - $n}] [llength $::mood_events]
    } -result {1 1}

test mood-explicit-status-is-not-overwritten {a status set by hand stops the following: our mood no longer moves it, until follow_mood is set again} \
    {*}$mood_common -body {
        c presence set -show away -status "in a meeting"
        set n [llength [c.conn get_written]]
        c.conn feed [mood_push user@test.example.com happy "from the phone"]
        set after [expr {[llength [c.conn get_written]] - $n}]
        set own [c presence own]
        c presence set -show away -follow_mood 1
        set back [xsearch [mood_last_presence] status -get body]
        list $after [dict get $own status] [dict get $own follow_mood] \
            [dict get $own explicit_status] $back [dict get [c presence own] explicit_status]
    } -result {0 {in a meeting} 0 {in a meeting} {from the phone} {in a meeting}}

test mood-status-with-follow-mood-keeps-following {a status given with -follow_mood 1 is kept for later but the mood is what is sent} \
    {*}$mood_common -body {
        c.conn feed [mood_push user@test.example.com sleepy]
        c presence set -show xa -status "zzz" -follow_mood 1
        list [xsearch [mood_last_presence] status -get body] [dict get [c presence own] explicit_status]
    } -result {sleepy zzz}

test mood-following-is-the-default-for-a-new-account {a fresh account follows the mood; one with a stored status from before keeps it} \
    {*}[tacky_env -mock conn \
        -extra-setup {tacky_store create fstore} \
        -extra-cleanup {catch {f2 destroy}; catch {f1 destroy}; fstore destroy}] \
    -body {
        tacky_client create f1 -store fstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        set fresh [dict get [f1 presence own] follow_mood]
        f1 setting set -key presence_status -value "old status"
        f1 destroy
        tacky_client create f2 -store fstore -host test.example.com -port 5222 \
            -username user -password pass -resource res
        list $fresh [dict get [f2 presence own] follow_mood] [dict get [f2 presence own] status]
    } -result {1 0 {old status}}

test mood-own-mood-is-in-the-bind-presence {after a restart the bind presence carries the stored own mood as its status} \
    {*}$mood_common -body {
        c.conn feed [mood_push user@test.example.com grateful "thanks all"]
        c.conn clear
        c.conn fire_bound
        xsearch [mood_last_presence] status -get body
    } -result {thanks all}
