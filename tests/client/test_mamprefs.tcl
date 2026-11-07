# Tests for XEP-0441 MAM Preferences (mam.tcl: `mam prefs`, `mam
# set_prefs`): the IQs to the account's own archive, the answers read back,
# a result with no <prefs/>, the server's refusal, and the lists checked
# before anything is sent.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@test.example.com
set mp_common [tacky_env -mock conn -account $acc -extra-setup {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client conn clear
}]

# The last IQ written carrying <prefs xmlns='urn:xmpp:mam:2'/>, or "".
proc mp_iq {} {
    foreach st [lreverse [$::_client conn get_written]] {
        if {[dict get $st tag] eq "iq" && [xsearch $st prefs -ns urn:xmpp:mam:2] ne ""} { return $st }
    }
    return ""
}

# Answer the IQ: a result carrying $payload (a node, or "" for none), or
# an error with the condition and text.
proc mp_answer {iq payload} {
    $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from user@test.example.com {
        if {$payload ne ""} { j #as-is $payload }
    }]
    update
}
proc mp_refuse {iq cond text} {
    $::_client conn feed [j iq -type error -id [xsearch $iq -get @id] -from user@test.example.com {
        j error -type cancel {
            j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text
        }
    }]
    update
}

proc mp_call {args} {
    set ::mp_got {}
    tacky mam {*}$args -acc $::acc \
        -command [list apply {{r} { set ::mp_got [list ok $r] }}] \
        -onerror [list apply {{e} { set ::mp_got [list error $e] }}]
}

test mamprefs-prefs-asks-our-archive-and-answers-what-it-holds \
    {mam prefs sends an IQ get of an empty <prefs/> to our own archive (no to) and answers its default and lists} \
    {*}$mp_common -body {
        mp_call prefs
        set iq [mp_iq]
        set before $::mp_got
        mp_answer $iq [mamprefs::node roster {romeo@montague.lit} {montague@montague.lit}]
        list [xsearch $iq -get @type] [xsearch $iq -get @to] \
            [llength [xsearch $iq prefs -ns urn:xmpp:mam:2 always]] $before $::mp_got
    } -result {get {} 0 {} {ok {default roster always romeo@montague.lit never montague@montague.lit}}}

test mamprefs-set-prefs-sends-the-lists-whole \
    {mam set_prefs sends an IQ set with the default and both lists, the JIDs normalised and once each} \
    {*}$mp_common -body {
        mp_call set_prefs -default never -always {Romeo@Montague.lit romeo@montague.lit} -never {}
        set iq [mp_iq]
        list [xsearch $iq -get @type] [xsearch $iq prefs -ns urn:xmpp:mam:2 -get @default] \
            [xsearch $iq prefs always jid -gather body] [llength [xsearch $iq prefs never]] \
            [llength [xsearch $iq prefs never jid]]
    } -result {set never romeo@montague.lit 1 0}

test mamprefs-set-prefs-answers-the-archives-echo \
    {the archive's echoed <prefs/> is what set_prefs answers} \
    {*}$mp_common -body {
        mp_call set_prefs -default never
        mp_answer [mp_iq] [mamprefs::node never {} {juliet@capulet.lit}]
        set ::mp_got
    } -result {ok {default never always {} never juliet@capulet.lit}}

test mamprefs-set-prefs-with-an-empty-result-answers-what-was-set \
    {a server whose result to the set carries no <prefs/> holds what was set, and that is the answer} \
    {*}$mp_common -body {
        mp_call set_prefs -default always -never {spam@example.com}
        mp_answer [mp_iq] ""
        set ::mp_got
    } -result {ok {default always always {} never spam@example.com}}

test mamprefs-prefs-with-an-empty-result-is-an-error \
    {a get answered with no <prefs/> answers an error rather than made-up preferences} \
    {*}$mp_common -body {
        mp_call prefs
        mp_answer [mp_iq] ""
        set ::mp_got
    } -result {error {the archive answered no preferences}}

test mamprefs-a-refusal-reaches-onerror-with-the-servers-text \
    {a server that does not let the preferences be set answers an error, passed on with its text; -command never runs} \
    {*}$mp_common -body {
        mp_call set_prefs -default never
        mp_refuse [mp_iq] feature-not-implemented "No preferences here"
        set ::mp_got
    } -result {error {No preferences here}}

test mamprefs-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused set_prefs is an error <MethodError> naming the method and the account, never silence} \
    {*}$mp_common -body {
        set ::mp_got NONE
        set me [method_errors {
            tacky mam set_prefs -default never -acc $::acc -command [list apply {{r} { set ::mp_got [list ok $r] }}]
            mp_refuse [mp_iq] feature-not-implemented "No preferences here"
        }]
        set e [lindex $me 0]
        list $::mp_got [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] [dict get $e -message]
    } -result [list NONE 1 mam set_prefs $::acc {No preferences here}]

test mamprefs-bad-arguments-send-nothing \
    {an unknown default, a full JID, or a JID in both lists is refused before any IQ goes} \
    {*}$mp_common -body {
        set out {}
        foreach a {
            {-default sometimes}
            {-default always -always {romeo@montague.lit/phone}}
            {-default roster -always {a@example.com} -never {A@example.com}}
        } {
            mp_call set_prefs {*}$a
            lappend out [lindex $::mp_got 0]
        }
        list $out [mp_iq]
    } -result {{error error error} {}}

test mamprefs-a-forged-answer-from-another-jid-is-ignored \
    {an IQ result with the request's id from someone else's JID answers nothing} \
    {*}$mp_common -body {
        mp_call prefs
        set iq [mp_iq]
        $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from mallory@evil.example {
            j #as-is [mamprefs::node always {} {}]
        }]
        update
        set ::mp_got
    } -result {}

test mamprefs-the-wire-answers-a-mam-prefs-object \
    {the answer as tacky::core::wire serialises a mam prefs reply: the lists JSON arrays, an empty one included} \
    {*}$mp_common -body {
        mp_call set_prefs -default never -never {s@example.com}
        mp_answer [mp_iq] ""
        ::tacky::core::wire::jsonify convert mam/set_prefs [lindex $::mp_got 1] string
    } -result {{"default":"never","always":[],"never":["s@example.com"]}}
