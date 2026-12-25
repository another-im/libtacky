# A call of the host's that waits on an archive's page, and the store failing
# on that page: the call is answered with an error, once.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set room room@conf.example.com
# The store fails the next $::fail pages it is given, and the next $::blind
# reads of a chat's rows.
set common [tacky_env -mock conn -account $acc -extra-setup {
    [$::_client cget -owner] setting set -key messages_from_strangers -value 1
    $::_client conn configure -bound-jid $::acc/res
    set ::fail 0
    set ::blind 0
    set ::said {}
    mock_rename ::tacky_messagestore store store.real
    mock_proc ::tacky_messagestore store {args} {
        if {$::fail > 0} { incr ::fail -1; error "database is locked" }
        $self store.real {*}$args
    }
    mock_rename ::tacky_messagestore get get.real
    mock_proc ::tacky_messagestore get {args} {
        if {$::fail == 0 && $::blind > 0} { incr ::blind -1; error "disk I/O error" }
        uplevel 1 [list $self get.real {*}$args]
    }
    mock_rename ::tacky_messagestore search search.real
    mock_proc ::tacky_messagestore search {args} {
        if {$::fail == 0 && $::blind > 0} { incr ::blind -1; error "disk I/O error" }
        $self search.real {*}$args
    }
    $::_client conn fire_ready 1
    update
} -extra-cleanup {
    foreach m {store get search} {
        mock_rename ::tacky_messagestore $m {}
        mock_rename ::tacky_messagestore $m.real $m
    }
    ::tacky_messagestore TakeFaults
}]

proc result {sid body {chat alice@example.com}} {
    j result -ns urn:xmpp:mam:2 -id $sid {
        j forwarded -ns urn:xmpp:forward:0 {
            j delay -ns urn:xmpp:delay -stamp 2024-01-01T00:00:0[string index $sid end]Z
            if {$chat eq $::room} {
                j message -type groupchat -id o-$sid -from $chat/nick { j body -body $body }
            } else {
                j message -type chat -id o-$sid -from $chat/phone -to $::acc { j body -body $body }
            }
        }
    }
}
proc heard {what args} {
    lappend ::said [list $what {*}[lmap a $args {
        if {![catch {dict get $a messages} rows]} { set a $rows }
        if {[catch {lmap m $a { dict get $m content body }} words]} { string cat $a } else { string cat $words }
    }]]
}
set waits {-command {heard rows} -onerror {heard error}}
# The archive's answer to the last query, over the stream as a server's: what
# a failed stanza wrote is taken back (client StoreFailed).
proc page {iq results {complete true}} {
    set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
    set from [if {[xsearch $iq -get @to] ne ""} {xsearch $iq -get @to} else {string cat $::acc}]
    set ids [lmap r $results { xsearch $r -get @id }]
    foreach r $results {
        dict set r attrs queryid $qid
        catch { $::_client conn feed [j message -from $from -to $::acc/res { j #as-is $r }] }
    }
    catch { $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from $from -to $::acc/res {
        j fin -ns urn:xmpp:mam:2 -complete $complete {
            j set -ns http://jabber.org/protocol/rsm { j first -body [lindex $ids 0]; j last -body [lindex $ids end] }
        }
    }] }
    update
}
proc answer {args} {
    set ::asked [tacky_mam_last]
    page $::asked $args
}
set LOST "The messages could not be saved on this device"

foreach {what call} {
    history       {message history -chat alice@example.com}
    a-tagged-one  {message history -chat alice@example.com -tag t}
    a-room's      {message history -chat room@conf.example.com?join}
    a-jump        {message goto -chat alice@example.com -date 1704067200000000 -source remote}
    a-search      {message search -chat alice@example.com -query one -field withtext -source remote}
} {
test page-unsaved-$what \
    {the store locked for the page: the call hears an error, once, and nothing when the page's answer comes again; asked again it has the rows} \
    {*}$common -body [string map [list @CALL@ $call @CHAT@ [if {$what eq "a-room's"} {string cat $room} else {string cat alice@example.com}]] {
        $::_client @CALL@ {*}$::waits
        set ::fail 1
        answer [result s1 one @CHAT@]
        set out [list $::said]
        lappend out [$::_client ackHeld]
        page $::asked [list [result s1 one @CHAT@]]
        lappend out [llength $::said]
        set ::said {}
        $::_client @CALL@ {*}$::waits
        answer [result s1 one @CHAT@]
        lappend out $::said
    }] -result [list [list [list error $LOST]] 1 1 {{rows one}}]
}

test page-unsaved-rows-here {rows are here above the hole the page was to fill: they are the answer, as when the archive fails} \
    {*}$common -body {
        $::_client message messagestore store [list [dict create chat_jid alice@example.com \
            timestamp 1704067100000000 from_jid alice@example.com body here server_id s0]]
        $::_client message messagestore hole add alice@example.com older 1704067100000000
        $::_client message history -chat alice@example.com -before 1704067300000000 {*}$::waits
        set ::fail 1
        answer [result s1 one]
        set ::said
    } -result {{rows here}}

test page-unsaved-search-both {a search of both answers with what is stored} \
    {*}$common -body {
        $::_client message search -chat alice@example.com -query one -field withtext -source both {*}$::waits
        set ::fail 1
        answer [result s1 one]
        set ::said
    } -result {{rows {}}}

test page-unsaved-fetch {one message by its id: 0, not stored} \
    {*}$common -body {
        $::_client message fetch -jid alice@example.com -id s1 -command {heard fetched}
        # The archive knows the field `ids`.
        foreach st [$::_client conn get_written] {
            if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] ne "" && [xsearch $st -get @to] in [list "" $::acc]} { set ask $st }
        }
        $::_client conn feed [j iq -type result -id [xsearch $ask -get @id] -from $::acc {
            j query -ns http://jabber.org/protocol/disco#info { j feature -var urn:xmpp:mam:2#extended }
        }]
        update
        set ::fail 1
        answer [result s1 one]
        set ::said
    } -result {{fetched 0}}

foreach {what call} {
    history      {message history -chat alice@example.com}
    a-jump       {message goto -chat alice@example.com -date 1704067200000000 -source remote}
    search-both  {message search -chat alice@example.com -query one -field withtext -source both}
} {
test page-unsaved-nor-read-$what {the store cannot be read either: the error all the same, once} \
    {*}$common -body [string map [list @CALL@ $call] {
        $::_client @CALL@ {*}$::waits
        set ::fail 1
        set ::blind 1
        answer [result s1 one]
        update
        set ::said
    }] -result [list [list error $LOST]]
}

test page-unsaved-cancelled {a call cancelled before its page came was answered by that} \
    {*}$common -body {
        $::_client message history -chat alice@example.com -tag t {*}$::waits
        $::_client message cancel -tag t
        set ::fail 1
        answer [result s1 one]
        set ::said
    } -result {{error cancelled}}

test page-unsaved-the-host's-own-error {the page is stored and told, and the host's command fails with the store's words: it is not told again} \
    {*}$common -body {
        proc ::fails {args} { heard rows {*}$args; error "database is locked" }
        $::_client message history -chat alice@example.com -command ::fails -onerror {heard error}
        answer [result s1 one]
        update
        set ::said
    } -cleanup "rename ::fails {}; [dict get $common -cleanup]" -result {{rows one}}

foreach {what call} {
    history   {message history -chat alice@example.com}
    a-jump    {message goto -chat alice@example.com -date 1704067200000000 -source remote}
    a-search  {message search -chat alice@example.com -query one -field withtext -source remote}
} {
test page-unsaved-the-host's-own-onerror-$what {the archive refuses, and the host's -onerror fails with the store's words: it is not told again} \
    {*}$common -body [string map [list @CALL@ $call] {
        proc ::fails {args} { heard error; error "database is locked" }
        $::_client @CALL@ -command {heard rows} -onerror ::fails
        catch { tacky_mam_fail [tacky_mam_last] }
        update
        set ::said
    }] -cleanup "rename ::fails {}; [dict get $common -cleanup]" -result error
}

foreach {what call} {
    search   {message search -chat alice@example.com -query one -source local}
    history  {message history -chat alice@example.com -limit 1}
    a-jump   {message goto -chat alice@example.com -date 1704067100000000}
} {
test page-unsaved-another-call-inside-$what {a call answered from the store while the page is filed, before the store fails on it: the page's own call still hears its error} \
    {*}$common -body [string map [list @CALL@ $call] {
        $::_client message messagestore store [list [dict create chat_jid alice@example.com \
            timestamp 1704067100000000 from_jid alice@example.com body one server_id s0]]
        $::_client message history -chat bob@example.com {*}$::waits
        mock_rename ::tacky_messagestore store {}
        mock_proc ::tacky_messagestore store {args} {
            if {$::fail > 0} {
                incr ::fail -1
                $::_client @CALL@ -command {heard inside}
                error "database is locked"
            }
            $self store.real {*}$args
        }
        set ::fail 1
        answer [result s1 two bob@example.com]
        set ::said
    }] -result [list {inside one} [list error $LOST]]
}

test page-unsaved-the-contact's-archive {a page of the archive the chat's contact keeps} \
    {*}$common -body {
        $::_client message gwhistory back alice@example.com "" 50 {} {string cat 1} \
            [$::_client mam telling {heard rows}] {heard error}
        set ::fail 1
        answer [result s1 one]
        set ::said
    } -result [list [list error $LOST]]

cleanupTests
