# OTR v3 secret chats (module otr) between two accounts on a real server:
# juliet asks romeo's device, romeo accepts, the AKE runs through the
# server, text goes both ways under OTR, SMP with a question verifies, and
# the end reaches the other side. What the server keeps is checked too: the
# archive it holds for juliet with romeo has the ordinary messages and
# nothing of the secret chat (the no-store hints at work).
# protocols: otr
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::otr_int {
    variable HOST "example.local"
    variable TIMEOUT 15000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"
    variable N 0
    variable START ""

    # Run SCRIPT and wait for one event of `module event` matching the
    # -key value pairs given; the event's arguments.
    proc await {module event match script} {
        variable TIMEOUT
        variable N
        set var [namespace current]::_ev[incr N]
        set $var ""
        set tag [tacky listen $module $event [list apply {{var match argsL} {
            foreach {k v} $match {
                if {![dict exists $argsL $k] || [dict get $argsL $k] ne $v} return
            }
            if {[set $var] eq ""} { set $var $argsL }
        }} $var $match]]
        uplevel 1 $script
        try {
            wait_var $var $TIMEOUT
        } finally {
            tacky unlisten $tag
        }
        return [set $var]
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable START
        # From here on: the archive query asks for this case's messages
        # only, as romeo and juliet's archive holds every earlier suite's
        # too and its first page (oldest first) has none of this one's.
        set START [clock format [expr {[clock seconds] - 2}] \
            -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
        server_tacky
        foreach {user pass} {romeo romeopass juliet julietpass} {
            tacky account add -acc $user@$HOST -password $pass -domain $HOST -username $user
            tacky account enable -acc $user@$HOST
        }
        wait_events [list \
            [list conn <State> -acc $ROMEO -state connected] \
            [list conn <State> -acc $JULIET -state connected] \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]]
        # Contacts by history: one ordinary message each way, so neither is a
        # stranger to the other's secret chat rule. OMEMO off on both sides
        # before the first: where an earlier suite has made them contacts, a
        # receipt still owed under OMEMO would leave sealed during the case.
        foreach {from to} [list $JULIET $ROMEO $ROMEO $JULIET] {
            [tacky client $from] omemo set_enabled -jid $to -value 0
        }
        foreach {from to} [list $JULIET $ROMEO $ROMEO $JULIET] {
            await message <New> [list -acc $to -jid $from] {
                tacky message send -acc $from -chat $to -body "hello, $to"
            }
        }
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    proc full {acc} { [tacky client $acc] cget -jid }

    # The account's archive with WITH since this case began, as the server
    # hands it out: every result's body (the client's <Message>, before any
    # module).
    proc archived {acc with} {
        variable START
        set ::test::otr_int::archived {}
        set ::test::otr_int::done ""
        set client [tacky client $acc]
        $client bus subscribe otrspy <Message> [list apply {{args} {
            set stanza [lindex $args end]
            foreach m [xsearch $stanza result -ns urn:xmpp:mam:2 forwarded -ns urn:xmpp:forward:0 message] {
                lappend ::test::otr_int::archived [xsearch $m body -get body]
            }
        }}]
        $client iq request -type set -payload [j query -ns urn:xmpp:mam:2 -queryid otrcheck {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:mam:2 }
                j field -var with { j value -body $with }
                j field -var start { j value -body $START }
            }
            j set -ns http://jabber.org/protocol/rsm { j max -body 200 }
        }] -command [list apply {{args} { set ::test::otr_int::done 1 }}]
        wait_var ::test::otr_int::done 10000
        $client bus unsubscribe otrspy
        return $::test::otr_int::archived
    }

    # Which privacy rules a <message/> with an OTR body breaks, as it
    # crossed the wire ("" for none): test_otr.tcl's breaches, on the XML
    # the client's console kept.
    # The <private/> is checked on what the client wrote only: XEP-0280 §6
    # has the server take it off before delivery (Prosody does, ejabberd
    # does not).
    proc breaches {xml dir} {
        set s [::tacky::core::xml::parse $xml]
        set out {}
        if {[xsearch $s -get @type] ne "chat"} { lappend out type }
        set want {no-copy urn:xmpp:hints  no-store urn:xmpp:hints  no-permanent-store urn:xmpp:hints}
        if {$dir eq "out"} { lappend want private urn:xmpp:carbons:2 }
        foreach {tag ns} $want {
            if {![llength [xsearch $s $tag -ns $ns]]} { lappend out no-$tag }
        }
        if {[xsearch $s encryption -ns urn:xmpp:eme:0 -get @namespace] ne "urn:xmpp:otr:0"} { lappend out eme }
        if {[xsearch $s no-push -ns https://ns.another.im/hints/0 -get @kind] ne "otr"} { lappend out no-push }
        foreach {tag ns} {
            request urn:xmpp:receipts  received urn:xmpp:receipts
            markable urn:xmpp:chat-markers:0  displayed urn:xmpp:chat-markers:0
            active http://jabber.org/protocol/chatstates  composing http://jabber.org/protocol/chatstates
            store urn:xmpp:hints
        } {
            if {[llength [xsearch $s $tag -ns $ns]]} { lappend out $tag }
        }
        foreach child [dict get $s children] {
            if {[dict get $child tag] eq "encrypted"} { lappend out encrypted }
        }
        return $out
    }

    # The console's <message/> elements with an OTR body, {dir xml} each:
    # out what the client wrote, in what the server delivered.
    proc otr_wire {acc} {
        set out {}
        foreach e [[tacky client $acc] conn console 1] {
            set xml [dict get $e xml]
            if {![string match <message* $xml] || ![string match {*\?OTR*} $xml]} continue
            lappend out [list [expr {[string match out* [dict get $e dir]] ? "out" : "in"}] $xml]
        }
        return $out
    }

    # `message history` of CHAT on ACC, waited for: the page's rows.
    proc history {acc chat} {
        variable TIMEOUT
        set var [namespace current]::_hist[incr [namespace current]::N]
        set $var ""
        [tacky client $acc] message history -chat $chat -limit 200 \
            -command [list apply {{var msgs} { set $var [list ok $msgs] }} $var] \
            -onerror [list apply {{var err} { set $var [list error $err] }} $var]
        wait_var $var $TIMEOUT
        lassign [set $var] how page
        if {$how ne "ok"} { error "history of $chat refused: $page" }
        return $page
    }

    # The rows of a page that could not be read here.
    proc unreadable {page} {
        llength [lmap m $page { expr {[dict getdef $m unreadable ""] ne "" ? 1 : [continue]} }]
    }

    # The rows of a page that omemoHistory wrote, read here: its six
    # messages, by their text.
    proc ownOmemo {page} {
        llength [lmap m $page {
            expr {[dict getdef $m unreadable ""] eq ""
                && [regexp {^omemo [123] from } [::test::helpers::msgText $m]] ? 1 : [continue]}
        }]
    }

    # The MAM queries ACC wrote whose `with` is WITH (its console).
    proc mamQueries {acc with} {
        set n 0
        foreach e [[tacky client $acc] conn console 1] {
            if {![string match out* [dict get $e dir]]} continue
            set xml [dict get $e xml]
            if {[string match *urn:xmpp:mam:2* $xml] && [string match *<iq* $xml]
                    && [string match "*<value>$with</value>*" $xml]} { incr n }
        }
        return $n
    }

    # The chat-list row of JID on ACC, "" for none.
    proc row {acc jid} {
        foreach e [[tacky client $acc] chatlist get] {
            if {[dict get $e jid] eq $jid} { return $e }
        }
        return ""
    }

    # A few OMEMO messages each way between juliet and romeo, archived by
    # the server: the history a secret chat must never show.
    proc omemoHistory {} {
        variable ROMEO
        variable JULIET
        foreach {acc peer} [list $JULIET $ROMEO $ROMEO $JULIET] {
            [tacky client $acc] omemo set_enabled -jid $peer -value 1
        }
        foreach i {1 2 3} {
            foreach {from to} [list $JULIET $ROMEO $ROMEO $JULIET] {
                set got [await message <New> [list -acc $to -jid $from] {
                    tacky message send -acc $from -chat $to -body "omemo $i from $from"
                }]
                if {[dict get $got -message encryption] ne "omemo"} {
                    error "not OMEMO: [dict get $got -message]"
                }
            }
        }
    }

    # juliet asks romeo's device; romeo accepts; both encrypted.
    proc ake {} {
        variable ROMEO
        variable JULIET
        set rfull [full $ROMEO]
        set jfull [full $JULIET]
        set req [await otr <Request> [list -acc $ROMEO -jid $jfull] {
            tacky otr start -acc $JULIET -jid $rfull
        }]
        await otr <State> [list -acc $JULIET -jid $rfull -state encrypted] {
            await otr <State> [list -acc $ROMEO -jid $jfull -state encrypted] {
                tacky otr accept -acc $ROMEO -jid $jfull
            }
        }
        return $req
    }

    set common {
        -constraints withServer
        -setup { ::test::otr_int::setup }
        -cleanup { ::test::otr_int::cleanup }
    }

    test otr-int-secret-chat-through-the-server \
        {a request, the AKE, text both ways and SMP with a question, between two accounts on a real server} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set rfull [full $ROMEO]
            set jfull [full $JULIET]
            set req [ake]
            set fpR [tacky otr fingerprint -acc $ROMEO]
            set seen [dict get [tacky otr state -acc $JULIET -jid $rfull] fingerprint]
            set got [await message <New> [list -acc $ROMEO -jid $jfull] {
                tacky message send -acc $JULIET -chat $rfull -body "wherefore art thou"
            }]
            set back [await message <New> [list -acc $JULIET -jid $rfull] {
                tacky message send -acc $ROMEO -chat $jfull -body "here, in the garden"
            }]
            set asked [await otr <Smp> [list -acc $ROMEO -jid $jfull -phase asked] {
                tacky otr smp_start -acc $JULIET -jid $rfull -secret "the balcony" -question "where?"
            }]
            await otr <Smp> [list -acc $JULIET -jid $rfull -phase succeeded] {
                tacky otr smp_respond -acc $ROMEO -jid $jfull -secret "the balcony"
            }
            set trust [dict get [tacky otr state -acc $JULIET -jid $rfull] trust]
            list [expr {[dict get $req -jid] eq $jfull}] [expr {$seen eq $fpR}] \
                [::test::helpers::msgText [dict get $got -message]] [dict get $got -message encryption] \
                [::test::helpers::msgText [dict get $back -message]] \
                [dict get $asked -question] $trust
        } -result {1 1 {wherefore art thou} otr {here, in the garden} where? smp}

    test otr-int-end-reaches-the-peer \
        {juliet ends; romeo's side is finished by the peer, and a new start encrypts again} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set rfull [full $ROMEO]
            set jfull [full $JULIET]
            ake
            set ended [await otr <State> [list -acc $ROMEO -jid $jfull -state finished] {
                tacky otr end -acc $JULIET -jid $rfull
            }]
            set req [await otr <Request> [list -acc $ROMEO -jid $jfull] {
                tacky otr start -acc $JULIET -jid $rfull
            }]
            list [dict get $ended -by] [expr {[dict get $req -jid] eq $jfull}]
        } -result {peer 1}

    # Not on Openfire: its archive (the monitoring plugin's
    # ArchiveInterceptor) keeps every message with a body, XEP-0334's
    # <no-store/> and <no-permanent-store/> notwithstanding (only its
    # offline store reads <no-store/>).
    test otr-int-the-server-keeps-nothing-of-it \
        {after a secret chat, juliet's archive with romeo holds the ordinary hello and no OTR body} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            variable START
            set rfull [full $ROMEO]
            ake
            await message <New> [list -acc $ROMEO -jid [full $JULIET]] {
                tacky message send -acc $JULIET -chat $rfull -body "not for the archive"
            }
            set ::test::otr_int::archived [archived $JULIET $ROMEO]
            list [expr {"hello, $ROMEO" in $::test::otr_int::archived}] \
                [llength [lsearch -all -glob $::test::otr_int::archived {?OTR*}]]
        } -result {1 0}

    # Not on Openfire: as above.
    test otr-int-off-the-record-on-the-wire-and-in-both-archives \
        {with OMEMO on for each other: every OTR stanza either side wrote or got carries the hints and no-push, nothing leaks a receipt, marker, chat state or read point, and neither account's archive keeps any of it} \
        {*}$common -constraints {withServer notPlainOpenfire} -body {
            variable ROMEO
            variable JULIET
            set rfull [full $ROMEO]
            set jfull [full $JULIET]
            foreach {acc peer} [list $JULIET $ROMEO $ROMEO $JULIET] {
                catch {[tacky client $acc] omemo set_enabled -jid $peer -value 1}
                [tacky client $acc] conn console_backlog 4000
            }
            ake
            set got [await message <New> [list -acc $ROMEO -jid $jfull] {
                tacky message send -acc $JULIET -chat $rfull -body "off the record"
            }]
            await message <New> [list -acc $JULIET -jid $rfull] {
                tacky message send -acc $ROMEO -chat $jfull -body "and off the server"
            }
            # romeo reads it, types and answers a question: none of it may
            # leave as a marker, a read point or a chat state.
            tacky message mark_displayed -acc $ROMEO -chat $jfull -id [row_id $ROMEO $jfull [dict get $got -message timestamp]]
            catch {tacky message chat_state -acc $ROMEO -chat $jfull -state composing}
            await otr <Smp> [list -acc $ROMEO -jid $jfull -phase asked] {
                tacky otr smp_start -acc $JULIET -jid $rfull -secret "verona" -question "where?"
            }
            await otr <Smp> [list -acc $JULIET -jid $rfull -phase succeeded] {
                tacky otr smp_respond -acc $ROMEO -jid $jfull -secret "verona"
            }
            await otr <State> [list -acc $ROMEO -jid $jfull -state finished] {
                tacky otr end -acc $JULIET -jid $rfull
            }
            # Let any late write (a deferred read point) go out.
            after 1500 {set ::test::otr_int::tick 1}
            vwait ::test::otr_int::tick
            set bad {}
            set counts {}
            foreach acc [list $JULIET $ROMEO] {
                set wire [otr_wire $acc]
                foreach dir {out in} {
                    dict set counts $acc $dir [llength [lsearch -all -index 0 -exact $wire $dir]]
                }
                foreach e $wire {
                    lassign $e dir xml
                    set b [breaches $xml $dir]
                    if {[llength $b]} { lappend bad [list $acc $dir $b $xml] }
                }
                # Nothing of the secret chat in the clear: no marker or
                # receipt to the device, no read point naming it.
                foreach e [[tacky client $acc] conn console 1] {
                    if {![string match out* [dict get $e dir]]} continue
                    set xml [dict get $e xml]
                    set peerFull [expr {$acc eq $JULIET ? $rfull : $jfull}]
                    if {[string match *urn:xmpp:mds:displayed:0* $xml] && [string match *$peerFull* $xml]} {
                        lappend bad [list $acc mds $xml]
                    }
                    if {[string match *$peerFull* $xml] && ![string match {*\?OTR*} $xml]
                            && [string match <message* $xml]} {
                        lappend bad [list $acc clear $xml]
                    }
                }
            }
            set jarch [archived $JULIET $ROMEO]
            set rarch [archived $ROMEO $JULIET]
            set enough [expr {[dict get $counts $JULIET out] >= 5 && [dict get $counts $ROMEO out] >= 4
                && [dict get $counts $JULIET in] >= 4 && [dict get $counts $ROMEO in] >= 5}]
            list $bad $enough \
                [llength [lsearch -all -glob $jarch {?OTR*}]] [llength [lsearch -all -glob $rarch {?OTR*}]] \
                [llength [lsearch -all -glob $jarch {*off the*}]] [llength [lsearch -all -glob $rarch {*off the*}]]
        } -result {{} 1 0 0 0 0}

    test otr-int-announced-by-caps-and-by-the-whitespace-tag \
        {romeo's disco#info to juliet's device lists XEP-0378's urn:xmpp:otr:0 and not https://ns.another.im/otr/0 (gone since 1.4.0); romeo's plaintext with OTR's v3 whitespace tag marks him otr_tagged on juliet's side, beside the request it makes} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set jfull [full $JULIET]
            set var ::test::otr_int::_disco
            set $var ""
            [tacky client $ROMEO] disco info -jid $jfull \
                -command [list apply {{var info} { set $var [list ok $info] }} $var] \
                -onerror [list apply {{var err} { set $var [list error $err] }} $var]
            wait_var $var $::test::otr_int::TIMEOUT
            lassign [set $var] how info
            if {$how ne "ok"} { error "disco#info was refused: $info" }
            set tag "\x20\x09\x20\x20\x09\x09\x09\x09\x20\x09\x20\x09\x20\x09\x20\x20\x20\x20\x09\x09\x20\x20\x09\x09"
            set before [[tacky client $JULIET] otr tagged $ROMEO]
            await otr <Request> [list -acc $JULIET -jid [full $ROMEO]] {
                [tacky client $ROMEO] write [j message -to $jfull -type chat -id ws[clock microseconds] {
                    j body -body "speak you OTR?$tag"
                }]
            }
            set entry {}
            foreach e [[tacky client $JULIET] chatlist get] {
                if {[dict get $e jid] eq $ROMEO} { set entry $e }
            }
            list [expr {"urn:xmpp:otr:0" in [dict get $info features]}] \
                [expr {"https://ns.another.im/otr/0" in [dict get $info features]}] $before \
                [[tacky client $JULIET] otr tagged $ROMEO] [dict get $entry otr_tagged]
        } -result {1 0 0 1 1}

    # The user, 2026-11-11, two 0.8.1 desktops with OMEMO history: the
    # secret chat was in neither list, its window showed the contacts'
    # archived OMEMO as day after day of "could not be decrypted", and it
    # waited for the other device for good. With OMEMO history archived:
    # both rows listed among the newest, the secret chat's page empty with
    # no archive query for it, the ordinary chat's page as it was, and the
    # handshake done once romeo accepts. The plain chat's page may hold
    # rows no device of this case can read: romeo and juliet's archive
    # keeps every earlier suite's OMEMO, sealed for devices gone with their
    # stores (a second run of this suite on one server is enough), which
    # the catch-up files as "cannot be read on this device". So the case
    # asks that no row turned unreadable and that its own six are read,
    # not that the page has no unreadable row at all.
    test otr-int-secret-chat-beside-omemo-history \
        {after OMEMO both ways: both secret rows newest, its history empty and never asked of MAM, the plain chat unchanged, then encrypted on accept} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set rfull [full $ROMEO]
            set jfull [full $JULIET]
            omemoHistory
            set plainBefore [history $JULIET $ROMEO]
            [tacky client $JULIET] conn console_backlog 4000
            set req [await otr <Request> [list -acc $ROMEO -jid $jfull] {
                tacky otr start -acc $JULIET -jid $rfull
            }]
            set page [history $JULIET $rfull]
            set plainAfter [history $JULIET $ROMEO]
            set newest [dict get [row $JULIET $ROMEO] last_activity]
            set mine [row $JULIET $rfull]
            set theirs [row $ROMEO $jfull]
            set listed [list [dict get $mine kind] [dict get $mine otr_state] \
                [expr {[dict get $mine last_activity] > $newest}] \
                [dict get $theirs kind] [dict get $theirs otr_state] \
                [expr {[dict get $theirs last_activity] > [dict get [row $ROMEO $JULIET] last_activity]}]]
            await otr <State> [list -acc $JULIET -jid $rfull -state encrypted] {
                await otr <State> [list -acc $ROMEO -jid $jfull -state encrypted] {
                    tacky otr accept -acc $ROMEO -jid $jfull
                }
            }
            list $listed [llength $page] [mamQueries $JULIET $rfull] \
                [expr {[llength $plainAfter] == [llength $plainBefore]}] \
                [expr {[unreadable $plainAfter] - [unreadable $plainBefore]}] [ownOmemo $plainBefore] \
                [llength [[tacky client $JULIET] message messagestore rows $rfull]] \
                [dict get [tacky otr state -acc $ROMEO -jid $jfull] state]
        } -result {{secret awaiting 1 secret pending 1} 0 0 1 0 6 0 encrypted}

    # Nobody answers: romeo's device holds the request and nobody accepts.
    # juliet gives up after AWAIT_TTL_MS with an error, not "waiting" for
    # good.
    test otr-int-unanswered-start-gives-up \
        {romeo never accepts: juliet's start ends in otr <Error> "no answer from the device" and state plaintext} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set rfull [full $ROMEO]
            set was $::tacky::xmpp::client::otr::AWAIT_TTL_MS
            set ::tacky::xmpp::client::otr::AWAIT_TTL_MS 3000
            try {
                set err [await otr <Error> [list -acc $JULIET -jid $rfull] {
                    tacky otr start -acc $JULIET -jid $rfull
                }]
            } finally {
                set ::tacky::xmpp::client::otr::AWAIT_TTL_MS $was
            }
            list [dict get $err -text] [dict get [tacky otr state -acc $JULIET -jid $rfull] state] \
                [dict get [tacky otr state -acc $ROMEO -jid [full $JULIET]] state]
        } -result {{no answer from the device} plaintext pending}
}
