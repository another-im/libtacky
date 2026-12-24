# Tests for tacky_blocking (XEP-0191)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set blocking_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

# <Ready> also drives message.tcl's catchup, which needs a bound JID to
# build its own emit -- plain fire_ready with no bound-jid dies there before
# tacky_blocking's own handler even runs.
set blocking_ready_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -bound-jid user@test.example.com/res]

# tacky_avatar also fires on <Ready> (disco#info to our own bare JID, not the
# server domain); filter on -to so the two modules' queries can't be confused
# regardless of module load order.
proc last_blocking_disco_iq {} {
    set found ""
    foreach iq [c.conn get_written] {
        if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $iq -get @to] eq "test.example.com"} {
            set found $iq
        }
    }
    return $found
}

# The last stanza written to the account's server, leaving out what goes to
# another domain since 1.1.9 (the disco#info a gateway's copy asks of a
# blocked JID's domain, and the copy itself).
proc blk_last {} {
    foreach st [lreverse [c.conn get_written]] {
        set to [xsearch $st -get @to]
        set type [xsearch $st -get @type]
        if {$to ne "" && $to ne "test.example.com"
                && (($type eq "get" && [llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]])
                    || ($type eq "set" && [llength [concat [xsearch $st block] [xsearch $st unblock]]]))} continue
        return $st
    }
    return ""
}

proc discoinfo_result {id jid features} {
    j iq -type result -id $id -from $jid {
        j query -ns http://jabber.org/protocol/disco#info {
            foreach f $features { j feature -var $f }
        }
    }
}

proc blocklist_result {id jids} {
    j iq -type result -id $id {
        j blocklist -ns urn:xmpp:blocking {
            foreach j_ $jids { j item -jid $j_ }
        }
    }
}

test blocking-reads-the-servers-disco-from-caps \
    {<Ready> asks the server's disco#info once, caps' own query, and blocking asks none of its own} \
    {*}$blocking_ready_common \
    -body {
        set n 0
        foreach iq [c.conn get_written] {
            if {[xsearch $iq query -ns http://jabber.org/protocol/disco#info] ne ""
                    && [xsearch $iq -get @to] eq "test.example.com"} { incr n }
        }
        set iq [last_blocking_disco_iq]
        list $n [xsearch $iq -get @type] [xsearch $iq -get @to]
    } -result {1 get test.example.com}

test blocking-supported-false-before-confirmed \
    {supported is false until the server actually answers with the feature} \
    {*}$blocking_common \
    -body {
        c blocking supported
    } -result 0

test blocking-refresh-after-support-confirmed \
    {a confirmed server fetches the blocklist and populates the cache} \
    {*}$blocking_ready_common \
    -body {
        set discoIq [last_blocking_disco_iq]
        c.conn feed [discoinfo_result [xsearch $discoIq -get @id] \
            test.example.com {urn:xmpp:blocking}]
        update idletasks
        set fetchIq [blk_last]
        c.conn feed [blocklist_result [xsearch $fetchIq -get @id] \
            {alice@example.com bob@example.com}]
        update idletasks
        list [c blocking supported] [c blocking list]
    } -result {1 {alice@example.com bob@example.com}}

test blocking-not-refreshed-when-unsupported \
    {no blocklist fetch happens when the server never confirms the feature} \
    {*}$blocking_ready_common \
    -body {
        set discoIq [last_blocking_disco_iq]
        c.conn clear
        c.conn feed [discoinfo_result [xsearch $discoIq -get @id] \
            test.example.com {}]
        update idletasks
        list [c blocking supported] [llength [c.conn get_written]]
    } -result {0 0}

test blocking-block-sends-item-jids \
    {block sends one <item> per JID as given, case-folded where JIDs fold: a full JID stays full (3.1)} \
    {*}$blocking_common \
    -body {
        c.conn clear
        c blocking block -jid {Alice@Example.com/phone bob@example.com spam.example}
        set iq [blk_last]
        list [xsearch $iq -get @type] \
            [xsearch $iq block -ns urn:xmpp:blocking item -gather @jid]
    } -result {set {alice@example.com/phone bob@example.com spam.example}}

test blocking-block-refuses-a-non-jid {block with something that is no JID is a caller error, and nothing is sent} \
    {*}$blocking_common \
    -body {
        c.conn clear
        list [catch {c blocking block -jid {a@b@c}} err] $err [llength [c.conn get_written]]
    } -result {1 {blocking block: "a@b@c" is not a JID} 0}

test blocking-block-requires-a-jid {block with no -jid at all is a caller error} \
    {*}$blocking_common \
    -body {
        catch {c blocking block} err
        set err
    } -match glob -result {*-jid*}

test blocking-unblock-empty-means-all \
    {unblock with no -jid sends an empty <unblock/> (unblock everyone)} \
    {*}$blocking_common \
    -body {
        c.conn clear
        c blocking unblock_all
        set iq [blk_last]
        list [xsearch $iq -get @type] \
            [llength [xsearch $iq unblock -ns urn:xmpp:blocking item]]
    } -result {set 0}

test blocking-operation-result-refreshes-list \
    {a successful block re-fetches the blocklist rather than guessing the merge} \
    {*}$blocking_common \
    -body {
        set changed {}
        tacky listen blocking <Changed> {apply {{ev} { set ::changed $ev }}}
        c.conn clear
        c blocking block -jid alice@example.com
        c.conn feed [j iq -type result \
            -id [xsearch [blk_last] -get @id]]
        update idletasks
        set fetchIq [blk_last]
        c.conn feed [blocklist_result [xsearch $fetchIq -get @id] \
            {alice@example.com}]
        update idletasks
        list [c blocking list] [dict get $changed -list]
    } -result {alice@example.com alice@example.com}

test blocking-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a rejected block is an error <MethodError> naming the method, never silence} \
    {*}$blocking_common \
    -body {
        set ::ok 0
        set me [method_errors {
            c blocking block -jid alice@example.com -command {apply {{_} { set ::ok 1 }}}
            c.conn feed [j iq -type error -id [xsearch [blk_last] -get @id] {
                j error -type auth { j not-authorized -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            update idletasks
        }]
        set e [lindex $me 0]
        list $::ok [llength $me] [dict get $e -module] [dict get $e -method] [expr {[dict get $e -acc] ne ""}]
    } -result {0 1 blocking block 1}

test blocking-operation-error-calls-onerror \
    {a rejected block reports through -onerror, not -command} \
    {*}$blocking_common \
    -body {
        set ok 0
        set err ""
        c blocking block -jid alice@example.com \
            -command {apply {{_} { set ::ok 1 }}} \
            -onerror {apply {{msg} { set ::err $msg }}}
        c.conn feed [j iq -type error \
            -id [xsearch [blk_last] -get @id] {
            j error -type auth {
                j not-authorized -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update idletasks
        list $ok [expr {$err ne ""}]
    } -result {0 1}

test blocking-operation-result-answers-a-request \
    {a completed block calls -command with one (empty) result, the shape the JSON dispatcher's prefix needs} \
    {*}$blocking_common \
    -body {
        set ::got {}
        c blocking block -jid alice@example.com \
            -command {apply {{args} { set ::got [list called [llength $args]] }}}
        c.conn feed [j iq -type result \
            -id [xsearch [blk_last] -get @id]]
        update idletasks
        set ::got
    } -result {called 1}

test blocking-push-block-acks-and-updates-list \
    {an authorized <block/> push is acked and folded into the cached list} \
    {*}$blocking_common \
    -body {
        set changed {}
        tacky listen blocking <Changed> {apply {{ev} { set ::changed $ev }}}
        c configure -jid user@test.example.com/res
        c.conn clear
        c.conn feed [j iq -type set -id push1 -from user@test.example.com {
            j block -ns urn:xmpp:blocking {
                j item -jid alice@example.com
            }
        }]
        update idletasks
        set ack [blk_last]
        list [xsearch $ack -get @type] [xsearch $ack -get @id] \
            [c blocking list] [dict get $changed -list]
    } -result {result push1 alice@example.com alice@example.com}

test blocking-push-unblock-empty-clears-list \
    {an <unblock/> push with no items clears the whole cached list} \
    {*}$blocking_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j iq -type set -id b1 -from user@test.example.com {
            j block -ns urn:xmpp:blocking {
                j item -jid alice@example.com
                j item -jid bob@example.com
            }
        }]
        update idletasks
        c.conn feed [j iq -type set -id u1 -from user@test.example.com {
            j unblock -ns urn:xmpp:blocking
        }]
        update idletasks
        c blocking list
    } -result {}

test blocking-push-in-the-other-idn-spelling-is-the-same-entry \
    {a block in a U-label of a JID already listed under its A-label adds nothing, and an unblock in it takes the entry off} \
    {*}$blocking_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j iq -type set -id b1 -from user@test.example.com {
            j block -ns urn:xmpp:blocking {
                j item -jid alice@xn--mnchen-3ya.de
                j item -jid bob@example.com
            }
        }]
        c.conn feed [j iq -type set -id b2 -from user@test.example.com {
            j block -ns urn:xmpp:blocking { j item -jid alice@münchen.de }
        }]
        set afterBlock [c blocking list]
        c.conn feed [j iq -type set -id u1 -from user@test.example.com {
            j unblock -ns urn:xmpp:blocking { j item -jid alice@münchen.de }
        }]
        list $afterBlock [c blocking list]
    } -result {{alice@xn--mnchen-3ya.de bob@example.com} bob@example.com}

test blocking-push-from-stranger-rejected \
    {a push from anyone but our own account or server is refused, not applied} \
    {*}$blocking_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j iq -type set -id evil1 -from attacker@evil.example {
            j block -ns urn:xmpp:blocking {
                j item -jid alice@example.com
            }
        }]
        update idletasks
        set ack [blk_last]
        list [xsearch $ack -get @type] \
            [xsearch $ack error * -get tag] \
            [c blocking list]
    } -result {error service-unavailable {}}

# Until 1.2.0 the parser read `test.example.com?x@evil.example` as the bare
# domain test.example.com with a ?query, which the server arm above took for
# our server's push: a remote user named so could empty the list with an
# <unblock/> (the review of 2026-11-07, H1).
test blocking-push-from-a-lookalike-of-our-server-is-rejected \
    {a push from a user whose localpart holds a ? (test.example.com?x at evil.example) is a stranger's, refused service-unavailable and not applied; one addressed from our bare domain with a ?query is no wire address and gets no answer at all} \
    {*}$blocking_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j iq -type set -id ok1 -from test.example.com {
            j block -ns urn:xmpp:blocking { j item -jid alice@example.com }
        }]
        update idletasks
        c.conn clear
        c.conn feed [j iq -type set -id evil2 -from test.example.com?x@evil.example {
            j unblock -ns urn:xmpp:blocking
        }]
        update idletasks
        set ack [blk_last]
        set out [list [xsearch $ack -get @type] [xsearch $ack error * -get tag] [c blocking list]]
        c.conn clear
        c.conn feed [j iq -type set -id evil3 -from test.example.com?x {
            j unblock -ns urn:xmpp:blocking
        }]
        update idletasks
        lappend out [llength [c.conn get_written]] [c blocking list]
    } -result {error service-unavailable alice@example.com 0 alice@example.com}

test blocking-push-from-an-idn-own-domain-is-applied \
    {with our own domain written as an A-label, a push from the domain is the server's and is applied} \
    {*}$blocking_common \
    -body {
        c configure -jid user@xn--mnchen-3ya.de/res
        c.conn feed [j iq -type set -id idn1 -from xn--mnchen-3ya.de {
            j block -ns urn:xmpp:blocking {
                j item -jid alice@example.com
            }
        }]
        update idletasks
        set ack [blk_last]
        list [xsearch $ack -get @type] [c blocking list]
    } -result {result alice@example.com}

test blocking-push-invalid-item-rejected \
    {an <item/> with no jid attribute is a bad-request, not silently accepted} \
    {*}$blocking_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j iq -type set -id bad1 -from user@test.example.com {
            j block -ns urn:xmpp:blocking {
                j item
            }
        }]
        update idletasks
        set ack [blk_last]
        list [xsearch $ack -get @type] \
            [xsearch $ack error * -get tag] \
            [c blocking list]
    } -result {error bad-request {}}

# -- entries as the server holds them ---------------------------------------

test blocking-list-keeps-full-and-domain-entries \
    {a blocklist's full-JID and domain entries are kept as they are, and an unparsable one is skipped, not thrown on} \
    {*}$blocking_ready_common \
    -body {
        c.conn feed [discoinfo_result [xsearch [last_blocking_disco_iq] -get @id] \
            test.example.com {urn:xmpp:blocking}]
        update idletasks
        set fetchIq [blk_last]
        c.conn feed [blocklist_result [xsearch $fetchIq -get @id] \
            {Spammer@Evil.example/bot a@b@c spamhost}]
        update idletasks
        c blocking list
    } -result {spamhost spammer@evil.example/bot}

test blocking-unblock-keeps-a-full-jid \
    {unblocking a full-JID entry names that entry, not its bare JID, which the server would not match} \
    {*}$blocking_common \
    -body {
        c.conn clear
        c blocking unblock -jid spammer@evil.example/bot
        xsearch [blk_last] unblock -ns urn:xmpp:blocking item -gather @jid
    } -result {spammer@evil.example/bot}

test blocking-push-from-own-other-resource-rejected \
    {a push from another session of our own account is not the server's} \
    {*}$blocking_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j iq -type set -id o1 -from user@test.example.com/other {
            j block -ns urn:xmpp:blocking { j item -jid alice@example.com }
        }]
        update idletasks
        set ack [blk_last]
        list [xsearch $ack error * -get tag] [c blocking list]
    } -result {service-unavailable {}}

test blocking-push-unparsable-item-rejected \
    {an item whose jid cannot be parsed is a bad-request, not a thrown push} \
    {*}$blocking_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j iq -type set -id bad2 -from user@test.example.com {
            j block -ns urn:xmpp:blocking { j item -jid a@b@c }
        }]
        update idletasks
        set ack [blk_last]
        list [xsearch $ack -get @type] [xsearch $ack error * -get tag] [c blocking list]
    } -result {error bad-request {}}

# -- pushes must be <block/> or <unblock/> (3.3, 3.4) --------------------------

test blocking-push-of-another-element-is-bad-request \
    {a set whose child is neither block nor unblock is a bad-request and leaves the list alone, where it used to read as unblock-everyone} \
    {*}$blocking_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j iq -type set -id b1 -from user@test.example.com {
            j block -ns urn:xmpp:blocking { j item -jid alice@example.com }
        }]
        update idletasks
        c.conn feed [j iq -type set -id x1 -from user@test.example.com {
            j blocklist -ns urn:xmpp:blocking
        }]
        update idletasks
        set ack [blk_last]
        list [xsearch $ack -get @type] [xsearch $ack error * -get tag] [c blocking list]
    } -result {error bad-request alice@example.com}

test blocking-push-empty-block-is-bad-request \
    {a <block/> push naming nobody is a bad-request (3.2), not a no-op ack} \
    {*}$blocking_common \
    -body {
        c configure -jid user@test.example.com/res
        c.conn feed [j iq -type set -id e1 -from user@test.example.com {
            j block -ns urn:xmpp:blocking
        }]
        update idletasks
        set ack [blk_last]
        list [xsearch $ack -get @type] [xsearch $ack error * -get tag]
    } -result {error bad-request}

# -- urn:xmpp:blocking:errors (3.5) -----------------------------------------------

test blocking-error-is-recognised {BlockedError is 1 for an error carrying <blocked xmlns='urn:xmpp:blocking:errors'/>, 0 for any other} -body {
    list [::tacky_blocking::BlockedError [j message -type error {
            j error -type cancel {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j blocked -ns urn:xmpp:blocking:errors
            }
        }]] \
        [::tacky_blocking::BlockedError [j message -type error {
            j error -type cancel { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]] \
        [::tacky_blocking::BlockedError [j message -type chat { j blocked -ns urn:xmpp:blocking:errors }]]
} -result {1 0 0}

set blocking_account [tacky_env -mock conn -account user@example.com]

test blocking-bounce-because-blocked-fails-the-message-as-blocked \
    {a message the server refuses because we block its addressee fails with reason blocked} \
    {*}$blocking_account \
    -body {
        set ::st {}
        tacky listen message <Status> {apply {{ev} { lappend ::st [dict get $ev -server_status] [dict get $ev -fail_reason] }}}
        $::_client conn configure -bound-jid user@example.com/res
        $::_client conn fire_ready 0
        $::_client omemo set_enabled -jid alice@example.com -value 0
        $::_client conn clear
        $::_client message send -chat alice@example.com -body "tere"
        update
        set id ""
        foreach st [$::_client conn get_written] {
            if {[dict exists $st tag] && [dict get $st tag] eq "message"} { set id [xsearch $st -get @id] }
        }
        $::_client conn feed [j message -type error -id $id -from alice@example.com -to user@example.com/res {
            j body -body "tere"
            j error -type cancel {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j blocked -ns urn:xmpp:blocking:errors
            }
        }]
        update idletasks
        lrange $::st end-1 end
    } -result {failed blocked}

# --- XEP-0377 Spam Reporting (blocking report, since 1.1.9) -----------------

# The server's disco#info answered with $features (caps' own query).
proc report_server {features} {
    set discoIq [last_blocking_disco_iq]
    c.conn feed [discoinfo_result [xsearch $discoIq -get @id] test.example.com $features]
    update idletasks
}

# The <report/> of the last block written, read back (reporting::parse),
# with the item's jid; "" for none.
proc report_last {} {
    set iq [blk_last]
    set item [lindex [xsearch $iq block -ns urn:xmpp:blocking item] 0]
    set rep [lindex [xsearch $item report -ns urn:xmpp:reporting:1] 0]
    list [xsearch $iq -get @type] [xsearch $item -get @jid] \
        [expr {$rep eq "" ? "" : [reporting::parse $rep]}]
}

test blocking-report-blocks-with-the-report \
    {with urn:xmpp:reporting:1 at the server, report blocks the JID with a <report/> naming the reason, the stanza ids (by the reported bare JID), the text and no opt-ins, and answers reported once the server took it} \
    {*}$blocking_ready_common \
    -body {
        report_server {urn:xmpp:blocking urn:xmpp:reporting:1}
        set ::rep_answer ""
        c.conn clear
        c blocking report -jid Spam@Example.com -reason spam -text "  buy now  " \
            -ids {s1 s2 s1 ""} -command {apply {{a} { set ::rep_answer $a }}}
        set out [report_last]
        set id [xsearch [blk_last] -get @id]
        c.conn feed [j iq -type result -id $id]
        update idletasks
        lappend out $::rep_answer
    } -result {set spam@example.com {reason spam text {buy now} lang {} ids {{by spam@example.com id s1} {by spam@example.com id s2}} report_origin 0 third_party 0} reported}

test blocking-report-abuse-with-opt-ins \
    {abuse with -report_origin 1 and -third_party 1 carries both opt-ins; a room occupant is blocked as room/nick and its ids are the room's} \
    {*}$blocking_ready_common \
    -body {
        report_server {urn:xmpp:blocking urn:xmpp:reporting:1}
        c.conn clear
        c blocking report -jid room@muc.example.com/troll -reason abuse -ids {r1} \
            -report_origin 1 -third_party 1
        report_last
    } -result {set room@muc.example.com/troll {reason abuse text {} lang {} ids {{by room@muc.example.com id r1}} report_origin 1 third_party 1}}

test blocking-report-without-server-support-blocks-alone \
    {a server whose disco#info does not name urn:xmpp:reporting:1 gets the plain block, and the answer says blocked} \
    {*}$blocking_ready_common \
    -body {
        report_server {urn:xmpp:blocking}
        set ::rep_answer ""
        c.conn clear
        c blocking report -jid spam@example.com -reason spam -text hi -ids {a} \
            -command {apply {{a} { set ::rep_answer $a }}}
        set out [report_last]
        c.conn feed [j iq -type result -id [xsearch [blk_last] -get @id]]
        update idletasks
        lappend out $::rep_answer
    } -result {set spam@example.com {} blocked}

test blocking-report-refuses-bad-arguments \
    {a reason other than spam or abuse, a non-JID or a non-boolean opt-in is a caller error, and nothing is sent} \
    {*}$blocking_common \
    -body {
        c.conn clear
        list [catch {c blocking report -jid spam@example.com -reason rude} e1] $e1 \
            [catch {c blocking report -jid a@b@c -reason spam} e2] $e2 \
            [catch {c blocking report -jid spam@example.com -reason spam -third_party maybe} e3] $e3 \
            [llength [c.conn get_written]]
    } -result {1 {blocking report: -reason must be spam or abuse: rude} 1 {blocking report: "a@b@c" is not a JID} 1 {blocking report: -third_party must be a boolean} 0}

test blocking-report-refused-reaches-onerror \
    {a block the server refuses reaches -onerror with its text, and -command never runs} \
    {*}$blocking_ready_common \
    -body {
        report_server {urn:xmpp:blocking urn:xmpp:reporting:1}
        set ::rep_got {}
        c.conn clear
        c blocking report -jid spam@example.com -reason spam \
            -command {apply {{a} { lappend ::rep_got ok $a }}} \
            -onerror {apply {{m} { lappend ::rep_got err $m }}}
        set id [xsearch [blk_last] -get @id]
        c.conn feed [j iq -type error -id $id {
            j error -type cancel {
                j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "no reports today"
            }
        }]
        update idletasks
        set ::rep_got
    } -result {err {no reports today}}

test blocking-report-caps-ids-and-text \
    {at most 64 ids are named and the text is cut to 2000 characters} \
    {*}$blocking_ready_common \
    -body {
        report_server {urn:xmpp:blocking urn:xmpp:reporting:1}
        c.conn clear
        set ids {}
        for {set i 0} {$i < 70} {incr i} { lappend ids id$i }
        c blocking report -jid spam@example.com -reason spam -ids $ids \
            -text [string repeat x 2500]
        lassign [report_last] _ _ r
        list [llength [dict get $r ids]] [string length [dict get $r text]]
    } -result {64 2000}


# --- a gateway's copy (since 1.1.9) ----------------------------------------

# The last stanza written to $to.
proc gw_to {to} {
    foreach st [lreverse [c.conn get_written]] {
        if {[xsearch $st -get @to] eq $to} { return $st }
    }
    return ""
}
# The account registered with the transport $dom (XEP-0100: its bare
# domain in the roster at subscription both), which a copy needs (audit M3).
proc gw_registered {args} {
    foreach dom $args { c roster StoreItem [j item -jid $dom -subscription both] }
}
# Answer the disco#info asked of $dom: a gateway identity when $gw, and
# $features.
proc gw_disco {dom gw features} {
    set q [gw_to $dom]
    c.conn feed [j iq -type result -id [xsearch $q -get @id] -from $dom {
        j query -ns http://jabber.org/protocol/disco#info {
            if {$gw} {
                j identity -category gateway -type telegram -name GW
            } else {
                j identity -category server -type im
            }
            foreach f $features { j feature -var $f }
        }
    }]
    update idletasks
}

test blocking-gateway-copy-of-a-block \
    {blocking a JID of a gateway that lists urn:xmpp:blocking also sends the same <block/> to the gateway's domain once its disco#info says so; the caller's answer follows the account's server alone} \
    {*}$blocking_ready_common \
    -body {
        gw_registered gw.example.net
        set ::gw_ok 0
        c.conn clear
        c blocking block -jid 123@gw.example.net -command {apply {{_} { set ::gw_ok 1 }}}
        set ask [gw_to gw.example.net]
        set out [list [xsearch $ask -get @type] [llength [xsearch $ask query -ns http://jabber.org/protocol/disco#info]]]
        c.conn feed [j iq -type result -id [xsearch [blk_last] -get @id]]
        update idletasks
        lappend out $::gw_ok
        gw_disco gw.example.net 1 {urn:xmpp:blocking}
        set copy [gw_to gw.example.net]
        lappend out [xsearch $copy -get @type] [xsearch $copy block -ns urn:xmpp:blocking item -gather @jid]
    } -result {get 1 1 set 123@gw.example.net}

test blocking-gateway-copy-of-an-unblock-uses-the-cached-answer \
    {an unblock after a block sends the gateway its <unblock/> at once, from this session's disco#info answer, with no second ask} \
    {*}$blocking_ready_common \
    -body {
        gw_registered gw.example.net
        c blocking block -jid 123@gw.example.net
        gw_disco gw.example.net 1 {urn:xmpp:blocking}
        c.conn clear
        c blocking unblock -jid 123@gw.example.net
        set copy [gw_to gw.example.net]
        list [llength [c.conn get_written]] [xsearch $copy unblock -ns urn:xmpp:blocking item -gather @jid]
    } -result {2 123@gw.example.net}

test blocking-gateway-copy-of-a-report-carries-the-report \
    {a report to a gateway that lists urn:xmpp:reporting:1 carries the same <report/>, ids passed through as given, by the reported JID} \
    {*}$blocking_ready_common \
    -body {
        gw_registered gw.example.net
        c.conn clear
        c blocking report -jid 123@gw.example.net -reason spam -ids {tg-123-77 m1} -text hi
        gw_disco gw.example.net 1 {urn:xmpp:blocking urn:xmpp:reporting:1}
        set copy [gw_to gw.example.net]
        set item [lindex [xsearch $copy block -ns urn:xmpp:blocking item] 0]
        reporting::parse [lindex [xsearch $item report -ns urn:xmpp:reporting:1] 0]
    } -result {reason spam text hi lang {} ids {{by 123@gw.example.net id tg-123-77} {by 123@gw.example.net id m1}} report_origin 0 third_party 0}

test blocking-gateway-copy-needs-the-gateway-and-its-feature \
    {no copy goes to a domain that is no gateway, nor a report to a gateway that does not list urn:xmpp:reporting:1, nor anything for the account's own domain or a bare domain} \
    {*}$blocking_ready_common \
    -body {
        gw_registered other.example gw2.example.net gw3.example.net
        c.conn clear
        c blocking block -jid alice@other.example
        gw_disco other.example 0 {urn:xmpp:blocking}
        c blocking report -jid 5@gw2.example.net -reason spam
        gw_disco gw2.example.net 1 {urn:xmpp:blocking}
        c blocking block -jid {bob@test.example.com gw3.example.net}
        list [llength [xsearch [gw_to other.example] block]] [llength [xsearch [gw_to gw2.example.net] block]] \
            [gw_to gw3.example.net] [llength [lsearch -all -glob [lmap s [c.conn get_written] {xsearch $s -get @to}] test.example.com]]
    } -result {0 0 {} 0}

test blocking-gateway-refusal-is-logged-and-said \
    {a gateway that refuses its copy is said as blocking <GatewayError> with the gateway, the operation, the JIDs and its text} \
    {*}$blocking_ready_common \
    -body {
        gw_registered gw.example.net
        set ::gw_err {}
        tacky listen blocking <GatewayError> {apply {{ev} { set ::gw_err $ev }}}
        c blocking block -jid 123@gw.example.net
        gw_disco gw.example.net 1 {urn:xmpp:blocking}
        set copy [gw_to gw.example.net]
        c.conn feed [j iq -type error -id [xsearch $copy -get @id] -from gw.example.net {
            j error -type cancel {
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "no such chat"
            }
        }]
        update idletasks
        list [dict get $::gw_err -gateway] [dict get $::gw_err -op] [dict get $::gw_err -jids] [dict get $::gw_err -error] \
            [dict get $::gw_err -condition] [dict get $::gw_err -type] [dict get $::gw_err -text]
    } -result {gw.example.net block 123@gw.example.net {no such chat} item-not-found cancel {no such chat}}

test blocking-gateway-copy-only-to-a-registered-gateway \
    {a domain the account is not registered with (no bare-domain roster item at to or both) is neither asked its disco#info nor sent a block, an unblock or a report with its text, whatever it would say (audit M3)} \
    {*}$blocking_ready_common \
    -body {
        c roster StoreItem [j item -jid gw4.example.net -subscription from]
        c.conn clear
        c blocking block -jid 1@evil.example
        c blocking report -jid 2@evil.example -reason abuse -text "my words"
        c blocking unblock -jid 1@evil.example
        c blocking block -jid 3@gw4.example.net
        set out {}
        foreach st [c.conn get_written] {
            set to [xsearch $st -get @to]
            if {$to ne "" && $to ne "test.example.com"} { lappend out $to }
        }
        set out
    } -result {}
