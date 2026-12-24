# Contacts with special characters, through every layer that handles a
# contact's JID or name: the JID itself (RFC 7622, XEP-0106 escapes,
# IDN), the roster (result, push, set, remove), presence and subscriptions,
# messages to and from such a contact, the chat list, a mention's URI and
# the JSON a host reads. Valid but unusual addresses must keep working and
# reach the host as they are; an invalid one a server hands us (a trailing
# space, an empty localpart, a control character) is dropped without a
# throw, and the tests record what is said about it today.
#
# The report behind it (2026-11-25): a server roster held
# 'username@jabber.fr ' (trailing space) with ask='subscribe'; every login
# logged "Ignoring roster item ..." and "drop: unroutable address" for the
# bounced presence, and the item never reached the app.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core

set acc user@example.com

set sj_common [tacky_env -mock conn \
    -account user@example.com \
    -bound-jid user@example.com/res1 \
    -extra-setup {
        $::_client configure -jid user@example.com/res1
        $::_client.conn clear
        set ::sj_events {}
        tacky listen roster <Changed> {apply {{ev} {
            lappend ::sj_events [list [dict get $ev -action] [dict getdef $ev -jid ""]]
        }}}
        sj_capture
    } \
    -extra-cleanup { sj_release }]

# -- the fixture's helpers ------------------------------------------------------

# Every jlog record from here on, {level text} each, in ::sj_logs.
proc sj_capture {} {
    set ::sj_logs {}
    set ::sj_saved_level [jlog cget -defaultlevel]
    jlog configure -defaultlevel debug -logproc {apply {{opts} {
        lappend ::sj_logs [list [dict getdef $opts -level ""] [dict getdef $opts -text ""]]
    }}}
}

proc sj_release {} {
    jlog configure -defaultlevel $::sj_saved_level -logproc ""
}

# The records at warning or error whose text matches the glob $pattern.
proc sj_noise {pattern} {
    lmap r $::sj_logs {
        if {[lindex $r 0] ni {warning error} || ![string match $pattern [lindex $r 1]]} continue
        set r
    }
}

# A roster push of $items (attribute lists for <item>) from our server.
proc sj_push {id items} {
    set body ""
    foreach it $items { append body [list j item {*}$it] \n }
    $::_client.conn feed [j iq -type set -id $id [list j query -ns jabber:iq:roster $body]]
}

# Ask for the roster and answer with $items: what a login does.
proc sj_result {items} {
    $::_client.conn clear
    $::_client roster request
    set id [xsearch [lindex [$::_client.conn get_written] end] -get @id]
    set body ""
    foreach it $items { append body [list j item {*}$it] \n }
    $::_client.conn feed [j iq -type result -id $id [list j query -ns jabber:iq:roster $body]]
}

# The stored roster as {jid name subscription ask} rows, sorted.
proc sj_roster {} {
    lsort [lmap it [tacky roster get -acc $::acc] {
        list [dict get $it jid] [dict get $it name] [dict get $it subscription] [dict getdef $it ask ""]
    }]
}

# The latest stored messages of chat $jid.
proc sj_latest {jid} {
    dict get [$::_client message messagestore get latest $jid] messages
}

# Valid but unusual contacts: what a server routes and stores.
set sj_valid [list \
    {bob\40example.org@gw.example} \
    {john\20doe@example.com} \
    {o\27brien@example.com} \
    {at\26t@example.com} \
    {a\22b\3ac@example.com} \
    {c\3a\5cpath\2ffile@example.com} \
    {\3ctag\3e@example.com} \
    иван@пример.рф \
    李小龍@例子.中国 \
    😀smile@example.com \
    user@xn--bcher-kva.example \
    myserver.org?x@evil.example]

# Names a roster may carry: markup, RTL, zero-width, a newline, an XSS
# payload, quotes and ampersands. Stored and handed on as they are.
set sj_names [list \
    {<b>Bold</b> & "co" 'x'} \
    {<img src=x onerror=alert(1)>} \
    "‮evil‬ txt.exe" \
    "زید الأحمد" \
    "zero​width‍﻿" \
    "two\nlines" \
    "  spaced  " \
    {</query><item jid='mallory@evil.example'/>}]

# Invalid JIDs a server may still hand us.
set sj_invalid [list \
    "username@jabber.fr " \
    " username@jabber.fr" \
    "user@jab ber.fr" \
    "@example.com" \
    "a@@example.com" \
    "a@b@example.com" \
    "a\tb@example.com" \
    "a\x01b@example.com" \
    "a\x7f@example.com" \
    "[string repeat a 1024]@example.com" \
    "a@[string repeat b 1024]" \
    "a@example.com/[string repeat r 1024]"]

# -- the JID ---------------------------------------------------------------------

test special-jid-xep0106-escapes-are-valid-localparts {every XEP-0106 escape (\20 \22 \26 \27 \2f \3a \3c \3e \40 \5c) is a valid localpart, kept as written by norm (an upper-case hex digit lower-cased with the rest) and by username} -body {
    set out {}
    foreach e {20 22 26 27 2f 3a 3c 3e 40 5c 2F 3A} {
        set j "a\\${e}b@Example.com/r"
        set want [string tolower "a\\${e}b"]
        lappend out [expr {[jid valid $j] && [jid valid-account [jid bare $j]]
            && [jid norm $j] eq "$want@example.com/r" && [jid username $j] eq "a\\${e}b"}]
    }
    set out
} -result [lrepeat 12 1]

test special-jid-unicode-localparts {Cyrillic, CJK and emoji localparts and IDN domains are valid on receipt; norm lower-cases Cyrillic and keeps CJK; all three pass valid-account too} -body {
    lmap j {ИВАН@Пример.РФ 李小龍@例子.中国 😀smile@example.com} {
        list [jid valid $j] [jid norm $j] [jid valid-account $j]
    }
} -result {{1 иван@пример.рф 1} {1 李小龍@例子.中国 1} {1 😀smile@example.com 1}}

test special-jid-idn-forms {an IDN domain in mixed case is lower-cased; its xn-- form is kept as written by norm but compares equal to the Unicode form} -body {
    list [jid norm User@BÜCHER.Example] [jid norm User@XN--BCHER-KVA.Example] \
        [jid matches-bare user@xn--bcher-kva.example user@bücher.example] \
        [expr {[jid compared user@xn--bcher-kva.example] eq [jid compared User@BÜCHER.example]}]
} -result {user@bücher.example user@xn--bcher-kva.example 1 1}

test special-jid-resource-with-spaces-slashes-at {a resource holds spaces, slashes and @: everything after the first slash is the resource, the bare JID is before it} -body {
    lmap j {room@muc.example/Ann\ B room@muc.example/a/b/c room@muc.example/x@y.z bob@example.com/@/} {
        list [jid valid $j] [jid bare $j] [jid resource $j]
    }
} -result {{1 room@muc.example {Ann B}} {1 room@muc.example a/b/c} {1 room@muc.example x@y.z} {1 bob@example.com @/}}

test special-jid-multibyte-part-limit {a localpart of 341 three-byte characters (1023 bytes) is valid, one more character is not, and the why says so} -body {
    set ok [string repeat 李 341]
    set long [string repeat 李 342]
    list [jid valid $ok@example.com] [jid valid $long@example.com] [jid why $long@example.com] \
        [jid valid a@example.com/[string repeat 李 341]] [jid valid a@example.com/[string repeat 李 342]]
} -result {1 0 {the localpart is longer than 1023 bytes} 1 0}

test special-jid-invalid-shapes-never-throw {every invalid JID a server may send is refused by valid, explained by why, and none throws from bare or valid} -body {
    lmap j $::sj_invalid {
        list [jid valid $j] [expr {[jid why $j] ne "" || [string length $j] > 1023}] [catch {jid valid $j}]
    }
} -result [lrepeat 12 {0 1 0}]

# -- the roster: a login's full fetch ----------------------------------------------

test special-jid-roster-result-keeps-unusual-contacts {a full roster of unusual but valid contacts is stored whole, each JID as norm writes it, nothing logged at warn or error} \
    {*}$sj_common -body {
        sj_result [lmap j $::sj_valid { list -jid $j -subscription both }]
        list [expr {[lsort [lmap r [sj_roster] { lindex $r 0 }]] eq [lsort [lmap j $::sj_valid { jid norm $j }]]}] \
            [sj_noise *] $::sj_events
    } -result {1 {} {{clear {}}}}

test special-jid-roster-names-are-kept-verbatim {roster names with markup, RTL and bidi overrides, zero-width characters, a newline, an XSS payload or a would-be XML injection are stored and handed to the host exactly as sent} \
    {*}$sj_common -body {
        set items {}
        set i 0
        foreach n $::sj_names { lappend items [list -jid c[incr i]@example.com -name $n -subscription both] }
        sj_result $items
        set got [dict create]
        foreach it [tacky roster get -acc $::acc] { dict set got [dict get $it jid] [dict get $it name] }
        set i 0
        lmap n $::sj_names { expr {[dict get $got c[incr i]@example.com] eq $n} }
    } -result [lrepeat 8 1]

test special-jid-roster-result-drops-invalid-items {a full roster with every invalid JID beside a good item stores the good one only, logs one error per invalid item and throws nothing} \
    {*}$sj_common -body {
        set items [lmap j $::sj_invalid { list -jid $j -subscription none -ask subscribe }]
        lappend items {-jid good@example.com -subscription both}
        sj_result $items
        list [sj_roster] [llength [sj_noise {Ignoring roster item*}]] [llength $::sj_invalid] $::sj_events
    } -result {{{good@example.com {} both {}}} 12 12 {{clear {}}}}

# The report of 2026-11-25, as it happens today: recorded, not endorsed.
test special-jid-trailing-space-roster-item-as-reported {the reported item 'username@jabber.fr ' with ask=subscribe: never stored or shown, one "Ignoring roster item" error per login's fetch (so again on every login), the bounced presence error from it dropped as unroutable with one warning, and the host cannot name it to remove it (the jid argument is refused)} \
    {*}$sj_common -body {
        set bad "username@jabber.fr "
        set items [list [list -jid $bad -subscription none -ask subscribe] {-jid alice@example.com -subscription both}]
        sj_result $items
        sj_result $items
        set ignored [llength [sj_noise "Ignoring roster item with JID 'username@jabber.fr '"]]
        set ::sj_presence {}
        tacky listen presence <Changed> {apply {{ev} { lappend ::sj_presence $ev }}}
        tacky listen roster <Subscribe> {apply {{ev} { lappend ::sj_presence $ev }}}
        $::_client.conn feed [j presence -type error -from $bad -to user@example.com/res1 {
            j error -type cancel {
                j remote-server-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        set dropped [llength [sj_noise {drop: unroutable address}]]
        $::_client.conn clear
        set refused [catch {tacky roster remove -acc $::acc -jid $bad} err]
        list [sj_roster] $ignored $dropped $::sj_presence $refused \
            [string match {*argument "jid" is not a valid JID*} $err] [llength [$::_client.conn get_written]]
    } -result {{{alice@example.com {} both {}}} 2 1 {} 1 1 0}

# -- the roster: pushes ------------------------------------------------------------

test special-jid-roster-push-round-trip {a pushed escaped, Cyrillic or IDN contact is added, renamed and removed under its norm form, each push answered with a result} \
    {*}$sj_common -body {
        set out {}
        foreach j [list {john\20doe@Example.com} ИВАН@пример.рф user@XN--BCHER-KVA.example] {
            set n [jid norm $j]
            set ::sj_events {}
            sj_push p1 [list [list -jid $j -name "<i>one</i>" -subscription to]]
            sj_push p2 [list [list -jid $j -name "two & 'three'" -subscription both]]
            set mid [sj_roster]
            sj_push p3 [list [list -jid $j -subscription remove]]
            lappend out [expr {$mid eq [list [list $n "two & 'three'" both ""]]
                && $::sj_events eq [list [list add $n] [list update $n] [list remove $n]]
                && [sj_roster] eq ""}]
        }
        set answers [lmap st [$::_client.conn get_written] {
            if {[dict get $st tag] ne "iq"} continue
            xsearch $st -get @type
        }]
        list $out [lsort -unique $answers] [llength $answers]
    } -result {{1 1 1} result 9}

test special-jid-roster-push-skips-invalid-items {a push carrying the trailing-space item beside a good one applies the good one and logs the bad one once} \
    {*}$sj_common -body {
        sj_push p1 {{-jid "username@jabber.fr " -subscription none -ask subscribe} {-jid bob@example.com -subscription from}}
        list [sj_roster] $::sj_events [llength [sj_noise {Ignoring roster item*}]] \
            [xsearch [lindex [$::_client.conn get_written] end] -get @type]
    } -result {{{bob@example.com {} from {}}} {{add bob@example.com}} 1 result}

# -- the roster: what we send -------------------------------------------------------

test special-jid-roster-add-sends-escaped-jid-and-markup-name {roster add of an escaped JID with a markup name sends both as given; the serialised stanza escapes the name's markup and parses back to the same item} \
    {*}$sj_common -body {
        set name {<b>Bob</b> & "co" 'x'}
        tacky roster add -acc $::acc -jid {bob\40example.org@gw.example} -name $name
        set iq [lindex [$::_client.conn get_written] 0]
        set xml [::tacky::core::xml::write $iq]
        list [xsearch $iq query item -get @jid] [expr {[xsearch $iq query item -get @name] eq $name}] \
            [string match {*&lt;b&gt;Bob&lt;/b&gt; &amp;*} $xml] [string first <b> $xml] \
            [xsearch [lindex [$::_client.conn get_written] 1] -get @to]
    } -result {{bob\40example.org@gw.example} 1 1 -1 {bob\40example.org@gw.example}}

test special-jid-roster-add-normalises-unicode {roster add of an upper-case Cyrillic JID on an upper-case IDN sends and subscribes to its norm form} \
    {*}$sj_common -body {
        tacky roster add -acc $::acc -jid ИВАН@ПРИМЕР.РФ -name "Иван"
        lmap st [$::_client.conn get_written] {
            list [xsearch $st -get @to] [xsearch $st query item -get @jid]
        }
    } -result {{{} иван@пример.рф} {иван@пример.рф {}}}

test special-jid-roster-calls-refuse-invalid-jids {roster add, item, remove, subscribe and approve refuse an invalid JID with an error naming the argument and send nothing} \
    {*}$sj_common -body {
        set out {}
        foreach j [list "username@jabber.fr " "@example.com" "a\x01b@example.com"] {
            foreach m {add item remove subscribe approve} {
                set code [catch {tacky roster $m -acc $::acc -jid $j} err]
                lappend out [list $code [string match {*argument "jid" is not a valid JID*} $err]]
            }
        }
        list [lsort -unique $out] [llength [$::_client.conn get_written]]
    } -result {{{1 1}} 0}

# The session refuses a node the XML writer cannot write (session.tcl
# send), so on a live stream the call fails with the writer's error; the
# mock connection keeps whatever it is given, which shows what was built.
test special-jid-roster-name-with-control-character {a name the host gives with a control character (not XML) is not cleaned: roster item returns, but the item it builds is one the XML writer refuses, so a live session refuses the call (recorded as it is today)} \
    {*}$sj_common -body {
        set code [catch {tacky roster item -acc $::acc -jid bob@example.com -name "a\x01b\x0bc"} err]
        set sent [$::_client.conn get_written]
        list $code [llength $sent] [expr {[xsearch [lindex $sent end] query item -get @name] eq "a\x01b\x0bc"}] \
            [catch {::tacky::core::xml::write [lindex $sent end]}]
    } -result {0 1 1 1}

# XML 1.0 3.3.3: a parser normalises a literal newline, tab or carriage
# return in an attribute value to a space, so a writer keeps one only as a
# character reference. Ours does; Prosody's (util.stanza escapes only
# ' " < > &) does not, so a roster name "two\nlines" comes back from it as
# "two lines" (tests/integration/test_special_jids.tcl).
test special-jid-roster-name-whitespace-written-as-references {a roster name with a newline, a tab or a carriage return is written with them as character references, and reads back as it was} \
    {*}$sj_common -body {
        tacky roster item -acc $::acc -jid bob@example.com -name "two\nlines\tand\rcr"
        set node [lindex [$::_client.conn get_written] end]
        dict set node ns jabber:client
        set xml [::tacky::core::xml::write $node]
        list [regexp {[\n\t\r]} $xml] [string match {*name='two&#xa;lines&#x9;and&#xd;cr'*} $xml] \
            [expr {[xsearch [::tacky::core::xml::parse $xml] query item -get @name] eq "two\nlines\tand\rcr"}]
    } -result {0 1 1}

# -- presence and subscriptions --------------------------------------------------

test special-jid-subscribe-from-unusual-contacts {a subscription request from an escaped, Cyrillic or IDN contact (any case, with a resource holding spaces) is a <Subscribe> for its bare norm JID} \
    {*}$sj_common -body {
        set ::sj_subs {}
        tacky listen roster <Subscribe> {apply {{ev} { lappend ::sj_subs [dict get $ev -jid] }}}
        foreach j [list {O\27Brien@Example.com/My Phone} ИВАН@Пример.РФ/телефон user@XN--BCHER-KVA.example/a/b] {
            $::_client.conn feed [j presence -type subscribe -from $j]
        }
        list $::sj_subs [sj_noise *]
    } -result {{{o\27brien@example.com} иван@пример.рф user@xn--bcher-kva.example} {}}

test special-jid-subscribe-from-invalid-jids-dropped {presence of any type from an invalid JID is dropped with one unroutable warning each, never an event or a throw} \
    {*}$sj_common -body {
        set ::sj_subs {}
        tacky listen roster <Subscribe> {apply {{ev} { lappend ::sj_subs $ev }}}
        tacky listen presence <Changed> {apply {{ev} { lappend ::sj_subs $ev }}}
        set bad [list "username@jabber.fr " "@example.com/r" "a\tb@example.com"]
        foreach j $bad {
            foreach type {subscribe available error} {
                if {$type eq "available"} {
                    $::_client.conn feed [j presence -from $j/r]
                } else {
                    $::_client.conn feed [j presence -type $type -from $j]
                }
            }
        }
        list $::sj_subs [llength [sj_noise {drop: unroutable address}]]
    } -result {{} 9}

# -- messages -----------------------------------------------------------------------

test special-jid-message-from-unusual-contacts {a chat message from an escaped, Cyrillic, CJK or emoji contact is stored under the bare norm JID, its HTML body kept as text} \
    {*}$sj_common -body {
        set out {}
        foreach j [list {Bob\40Example.org@GW.example} ИВАН@пример.рф 李小龍@例子.中国 😀smile@example.com] {
            $::_client.conn feed [j message -type chat -from $j/Phone\ 1 {
                j body -body {<script>alert('x')</script> & co}
            }]
            set row [lindex [sj_latest [jid norm $j]] end]
            lappend out [list [dict get $row chat_jid] [dict get $row content body]]
        }
        set out
    } -result {{{bob\40example.org@gw.example} {<script>alert('x')</script> & co}} {иван@пример.рф {<script>alert('x')</script> & co}} {李小龍@例子.中国 {<script>alert('x')</script> & co}} {😀smile@example.com {<script>alert('x')</script> & co}}}

test special-jid-message-send-to-unusual-contacts {a message sent to an escaped or Cyrillic contact goes to its norm JID and is stored in that chat} \
    {*}$sj_common -body {
        set out {}
        foreach j [list {John\20Doe@Example.com} ИВАН@пример.рф] {
            set n [jid norm $j]
            $::_client omemo set_enabled -jid $n -value 0
            $::_client.conn clear
            tacky message send -acc $::acc -chat $j -body "hi <b>&</b>"
            set msg [lindex [lmap st [$::_client.conn get_written] {
                if {[dict get $st tag] ne "message"} continue
                set st
            }] end]
            lappend out [list [xsearch $msg -get @to] [xsearch $msg body -get body] \
                [dict get [lindex [sj_latest $n] end] content body]]
        }
        set out
    } -result {{{john\20doe@example.com} {hi <b>&</b>} {hi <b>&</b>}} {иван@пример.рф {hi <b>&</b>} {hi <b>&</b>}}}

test special-jid-message-from-invalid-jids-dropped {a message from the trailing-space address or an empty localpart is dropped as unroutable: nothing stored, nothing thrown} \
    {*}$sj_common -body {
        foreach j [list "username@jabber.fr /r" "@example.com/r"] {
            $::_client.conn feed [j message -type chat -from $j { j body -body hi }]
        }
        list [llength [$::_client message messagestore rows]] [llength [sj_noise {drop: unroutable address}]]
    } -result {0 2}

# An IDN contact written once as xn-- and once in Unicode is one contact
# (RFC 7622 3.2; jid matches-bare equates them), but norm keeps the form as
# written, and the store keys chats by norm: the two spellings are two chats.
test special-jid-idn-forms-are-one-chat {a message from user@xn--bcher-kva.example and one from user@bücher.example land in one chat} \
    -constraints knownBug \
    {*}$sj_common -body {
        $::_client.conn feed [j message -type chat -from user@xn--bcher-kva.example/r { j body -body one }]
        $::_client.conn feed [j message -type chat -from user@bücher.example/r { j body -body two }]
        lsort -unique [lmap row [$::_client message messagestore rows] { dict get $row chat_jid }]
    } -result {user@xn--bcher-kva.example}

test special-jid-idn-forms-are-two-chats-today {today a message from user@xn--bcher-kva.example and one from user@bücher.example land in two chats (the knownBug test above is what should hold)} \
    {*}$sj_common -body {
        $::_client.conn feed [j message -type chat -from user@xn--bcher-kva.example/r { j body -body one }]
        $::_client.conn feed [j message -type chat -from user@bücher.example/r { j body -body two }]
        lsort -unique [lmap row [$::_client message messagestore rows] { dict get $row chat_jid }]
    } -result {user@bücher.example user@xn--bcher-kva.example}

# -- the chat list --------------------------------------------------------------------

test special-jid-chatlist-lists-unusual-contacts-verbatim {the chat list carries every unusual roster contact under its norm JID with its name exactly as stored} \
    {*}$sj_common -body {
        set items {}
        set i 0
        foreach j $::sj_valid {
            lappend items [list -jid $j -name [lindex $::sj_names [expr {[incr i] % [llength $::sj_names]}]] -subscription both]
        }
        sj_result $items
        set got [dict create]
        foreach e [tacky chatlist get -acc $::acc] { dict set got [dict get $e jid] [dict get $e name] }
        set i 0
        lmap j $::sj_valid {
            set n [lindex $::sj_names [expr {[incr i] % [llength $::sj_names]}]]
            expr {[dict exists $got [jid norm $j]] && [dict get $got [jid norm $j]] eq $n}
        }
    } -result [lrepeat 12 1]

# -- the wire to the host --------------------------------------------------------------

test special-jid-json-escapes-names-and-jids {the JSON a host gets for the roster escapes quotes, backslashes and newlines, and carries RTL, zero-width and emoji text unchanged} \
    -setup { package require tacky::core::wire } -body {
        set items [list \
            [dict create jid {a\5cb@example.com} name "say \"hi\"\n<b>&</b>" subscription both ask "" approved 0 groups {} last_seen 0] \
            [dict create jid иван@пример.рф name "‮RTL​😀" subscription none ask subscribe approved 0 groups {"Group \"one\""} last_seen 0]]
        set json [::tacky::core::wire::jsonify convert roster/get $items]
        set want [string cat \
            {[{"jid":"a\\5cb@example.com","name":"say \"hi\"\n<b>&</b>","subscription":"both","ask":"","approved":false,"groups":[],"last_seen":0},} \
            "{\"jid\":\"иван@пример.рф\",\"name\":\"‮RTL​😀\",\"subscription\":\"none\",\"ask\":\"subscribe\",\"approved\":false," \
            {"groups":["Group \"one\""],"last_seen":0}]}]
        list [expr {$json eq $want}] [string first \n $json]
    } -result {1 -1}

# -- mentions ----------------------------------------------------------------------------

test special-jid-mention-uri-round-trip {a mention of an occupant whose nick holds a space, a slash, an @ or non-ASCII is percent-encoded on the wire and read back as the same JID; a ? cannot be said and the mention is dropped (documented)} -body {
    set out {}
    foreach who [list {room@muc.example/Ann B} room@muc.example/a/b room@muc.example/x@y {room@muc.example/Иван 😀} {a\40b@gw.example} room@muc.example/Who?] {
        set wire [MentionUriWire xmpp:$who]
        lappend out [list $wire [MentionUriFromWire $wire]]
    }
    set out
} -result {{xmpp:room@muc.example/Ann%20B {xmpp:room@muc.example/Ann B}} {xmpp:room@muc.example/a%2Fb xmpp:room@muc.example/a/b} {xmpp:room@muc.example/x%40y xmpp:room@muc.example/x@y} {xmpp:room@muc.example/%D0%98%D0%B2%D0%B0%D0%BD%20%F0%9F%98%80 {xmpp:room@muc.example/Иван 😀}} {xmpp:a%5C40b@gw.example {xmpp:a\40b@gw.example}} {xmpp:room@muc.example/Who xmpp:room@muc.example/Who}}

# megolm-0 §1.1: the localpart of a room's or a user's JID at a Matrix gateway
# holds `#`, `%` and `\`, none of which a URI's path may.
set gwjids [list {#\52\c3\a4ume%example.org@matrix.example.com} {!\41b\43%example.org@matrix.example.com} {\42ob%example.org@matrix.example.com}]
set gwpaths {xmpp:%23%5C52%5Cc3%5Ca4ume%25example.org@matrix.example.com xmpp:!%5C41b%5C43%25example.org@matrix.example.com xmpp:%5C42ob%25example.org@matrix.example.com}

test special-jid-uri-of-a-gateways-jid-is-built {every xmpp: URI made of a JID percent-encodes a Matrix gateway's as RFC 5122 has it: an invitation link, a post's and a space's, a trust message's, a sticker pack's, a card's text; an ordinary JID stays as it is} -body {
    set bad {}
    foreach j [concat $::gwjids room@muc.example] p [concat $::gwpaths xmpp:room@muc.example] {
        foreach {name uri} [list \
            invite [::tacky::muctoken::uri $j T] post [microblog::item_uri $j n i] space [::tacky::spaces::uri $j n] \
            trust [::tacky::tm::uri [dict create jid $j trust [list \1]] urn:xmpp:omemo:2] \
            pack [string map {%21 !} [StickerPackUri $j "" i]] card [lindex [split [content::contact_body [dict create name x jid $j]] \n] end] \
            mention [string map {%21 !} [MentionUriWire xmpp:$j]]] {
            if {$uri ne $p && ![string match $p\?* $uri]} { lappend bad $name $uri }
        }
    }
    set bad
} -result {}

test special-jid-uri-of-a-gateways-jid-is-read {every reader of an xmpp: URI has the JID back: the links above, a pasted address, a link opened} -body {
    set bad {}
    foreach j $::gwjids p $::gwpaths {
        foreach {name got} [list \
            uri [dict get [::tacky::XmppUri $p?join] jid] \
            invite [dict get [::tacky::muctoken::parse_uri [::tacky::muctoken::uri $j T]] room] \
            post [dict get [microblog::parse_item_uri [microblog::item_uri $j n i]] jid] \
            space [dict get [::tacky::spaces::parse_uri [::tacky::spaces::uri $j n]] service] \
            trust [dict get [::tacky::tm::parse_uri [::tacky::tm::uri [dict create jid $j trust [list \1]] urn:xmpp:omemo:2]] owner jid] \
            mention [string range [MentionUriFromWire $p] 5 end] \
            pasted [dict getdef [::tacky::identify::parse $p?join] jid "refused"] \
            opened [dict get [::tacky_account::LinkUri $p?join] jid] \
            raw [::tacky::XmppUriPathJid $j]] {
            if {$got ne $j} { lappend bad $name $got }
        }
    }
    set bad
} -result {}

cleanupTests
