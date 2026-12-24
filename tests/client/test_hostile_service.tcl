# What one user may send a component or a room service never holds it: a
# number is read by its length first (tacky::xmpp::isint, uint), a text is
# never compared as a number, and every other room is answered in time. The
# rig is test_mucservice.tcl's: a component on fakepeer, a room service over
# the memory backend.
source [file join [file dirname [info script]] mucservice_rig.tcl]

set ::LONG [string repeat 7 250000]
proc hs_reply {script} {
    set t [clock milliseconds]
    set out [uplevel 1 $script]
    list [expr {[clock milliseconds] - $t < 2000}] $out
}
proc hs_mam {rsm} {
    iq set a@example.test/x $::ROOM "<query xmlns='urn:xmpp:mam:2'><set xmlns='http://jabber.org/protocol/rsm'>$rsm</set></query>"
}
proc hs_items {rsm} {
    iq get a@example.test/x $::D "<query xmlns='http://jabber.org/protocol/disco#items'><set xmlns='http://jabber.org/protocol/rsm'>$rsm</set></query>"
}

test wire-numbers {isint and uint: integers of 64 bits as a stanza writes them, and no text of any other kind or length} -body {
    list [lmap v {0 7 -5 +5 " 12 " 007 9223372036854775807 -9223372036854775808} { tacky::xmpp::isint $v }] \
        [lmap v [list "" " " - 1.5 0x10 1_000 1e3 a7 "7 7" 9223372036854775808 $::LONG " $::LONG" "7[string repeat " " 200000]"] { tacky::xmpp::isint $v }] \
        [lmap v [list 0 " 7 " 007 -1 "" x $::LONG 9223372036854775807] { tacky::xmpp::uint $v }] \
        [lmap v {5 6} { tacky::xmpp::uint $v 5 }]
} -result {{1 1 1 1 1 1 1 1} {0 0 0 0 0 0 0 0 0 0 0 0 0} {0 7 7 {} {} {} {} 9223372036854775807} {5 {}}}

test mam-max-too-long {an archive query whose page size is a very long number is refused at once} {*}$common -body {
    up; enter a@example.test/x aa
    lassign [hs_reply { hs_mam "<max>$::LONG</max>" }] quick out
    list $quick [condition [lindex $out 0]]
} -result {1 {modify bad-request}}

test mam-index-too-long {and one whose index is} {*}$common -body {
    up; enter a@example.test/x aa
    lassign [hs_reply { hs_mam "<index>$::LONG</index>" }] quick out
    list $quick [condition [lindex $out 0]]
} -result {1 {cancel feature-not-implemented}}

test items-max-too-long {a page of the rooms: a page size that is a very long number is refused, an id that is one is a text} {*}$common -body {
    up
    lassign [hs_reply { hs_items "<max>$::LONG</max>" }] q1 out1
    lassign [hs_reply { hs_items "<after>$::LONG</after><max>5</max>" }] q2 out2
    lassign [hs_reply { hs_items "<index>$::LONG</index>" }] q3 out3
    list $q1 [condition [lindex $out1 0]] $q2 [attr [lindex $out2 0] type] \
        [xsearch [lindex $out2 0] query item -gather @jid] $q3 [attr [lindex $out3 0] type]
} -result {1 {modify bad-request} 1 result r1@muc.example.test 1 result}

test join-history-too-long {a join whose history bounds are very long numbers is a join, with the default history} {*}$common -body {
    up
    enter a@example.test/x aa
    say a@example.test/x one
    set n [string repeat 7 120000]
    lassign [hs_reply { enter b@example.test/x bb "<history maxstanzas='$n' seconds='$n'/>" }] quick out
    list $quick [expr {110 in [concat {*}[lmap s $out { codes $s }]]}] \
        [llength [lmap s $out { if {![llength [xsearch $s body]]} continue; set s }]]
} -result {1 1 1}

test groupchat-with-long-numbers {a message with very long numbers beside its body goes out as it came} {*}$common -body {
    up
    enter a@example.test/x aa
    enter b@example.test/x bb
    lassign [hs_reply { say a@example.test/x hi m2 "<fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:reply:0'><body start='0' end='$::LONG'/></fallback>" }] quick out
    list $quick [expr {[xsearch [lindex $out 0] fallback body -get @end] eq $::LONG}]
} -result {1 1}

test honest-pages {ordinary page sizes and history bounds are read as before} {*}$common -body {
    up
    enter a@example.test/x aa
    foreach t {one two three} { say a@example.test/x $t }
    list [llength [lmap s [hs_mam "<max>2</max>"] { if {[dict get $s tag] ne "message"} continue; set s }]] \
        [llength [lmap s [enter b@example.test/x bb "<history maxstanzas='2'/>"] { if {![llength [xsearch $s body]]} continue; set s }]] \
        [llength [lmap s [enter c@example.test/x cc "<history maxstanzas='0'/>"] { if {![llength [xsearch $s body]]} continue; set s }]]
} -result {2 2 0}

test room-history-setting-too-long {a room's history bound that is a very long number is refused, and joins stay quick} {*}$common -body {
    up
    enter owner@example.test/x own
    proc ::hs_form {n} {
        iq set owner@example.test/x $::ROOM "<query xmlns='http://jabber.org/protocol/muc#owner'><x xmlns='jabber:x:data' type='submit'><field var='FORM_TYPE'><value>http://jabber.org/protocol/muc#roomconfig</value></field><field var='muc#maxhistoryfetch'><value>$n</value></field></x></query>"
    }
    lassign [hs_reply { hs_form $::LONG }] q1 out1
    lassign [hs_reply { hs_form 20 }] q2 out2
    lassign [hs_reply { enter a@example.test/x aa }] q3 out3
    list $q1 [lindex [condition [lindex [to $out1 owner@example.test/x] end]] 1] \
        $q2 [attr [lindex [lmap s $out2 { if {[dict get $s tag] ne "iq"} continue; set s }] 0] type] $q3
} -result {1 not-acceptable 1 result 1}
