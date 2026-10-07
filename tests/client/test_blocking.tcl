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
        set fetchIq [lindex [c.conn get_written] end]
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
        set iq [lindex [c.conn get_written] end]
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
        set iq [lindex [c.conn get_written] end]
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
            -id [xsearch [lindex [c.conn get_written] end] -get @id]]
        update idletasks
        set fetchIq [lindex [c.conn get_written] end]
        c.conn feed [blocklist_result [xsearch $fetchIq -get @id] \
            {alice@example.com}]
        update idletasks
        list [c blocking list] [dict get $changed -list]
    } -result {alice@example.com alice@example.com}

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
            -id [xsearch [lindex [c.conn get_written] end] -get @id] {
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
            -id [xsearch [lindex [c.conn get_written] end] -get @id]]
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
        set ack [lindex [c.conn get_written] end]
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
        set ack [lindex [c.conn get_written] end]
        list [xsearch $ack -get @type] \
            [xsearch $ack error * -get tag] \
            [c blocking list]
    } -result {error service-unavailable {}}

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
        set ack [lindex [c.conn get_written] end]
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
        set ack [lindex [c.conn get_written] end]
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
        set fetchIq [lindex [c.conn get_written] end]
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
        xsearch [lindex [c.conn get_written] end] unblock -ns urn:xmpp:blocking item -gather @jid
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
        set ack [lindex [c.conn get_written] end]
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
        set ack [lindex [c.conn get_written] end]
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
        set ack [lindex [c.conn get_written] end]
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
        set ack [lindex [c.conn get_written] end]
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
