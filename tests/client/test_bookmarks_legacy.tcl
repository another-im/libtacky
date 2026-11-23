# Tests for tacky_bookmarks' fallback store: XEP-0048 bookmarks in XEP-0049
# private XML storage, chosen when the account's server announces neither
# XEP-0402 nor PEP with publish-options. Which store is used, the fetch on
# connect, the whole <storage/> written back on every change with what
# other clients put there kept, autojoin from it, a XEP-0402 server never
# asked for private XML, and the switch when the server changes between
# sessions.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set bl_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

set NS_PRIVATE jabber:iq:private
set NS_LEGACY storage:bookmarks
set NS_PUBSUB http://jabber.org/protocol/pubsub
set NS_INFO http://jabber.org/protocol/disco#info
set NS_PO http://jabber.org/protocol/pubsub#publish-options

# The iqs written since the last `c.conn clear` whose first child is in $ns
# (and, with $type, of that type).
proc bl_iqs {ns {type ""}} {
    lmap s [c.conn get_written] {
        if {[dict get $s tag] ne "iq"} continue
        if {$type ne "" && [xsearch $s -get @type] ne $type} continue
        set kids [dict get $s children]
        if {![llength $kids] || [dict get [lindex $kids 0] ns] ne $ns} continue
        set s
    }
}

# The iqs written since the last `c.conn clear` that ask or change the
# XEP-0402 node (other modules ask PEP for their own nodes beside).
proc bl_pep {} {
    lmap s [bl_iqs $::NS_PUBSUB] {
        set nodes [concat [xsearch $s pubsub items -gather @node] \
            [xsearch $s pubsub publish -gather @node] \
            [xsearch $s pubsub retract -gather @node]]
        if {"urn:xmpp:bookmarks:1" ni $nodes} continue
        set s
    }
}

# Answer the iq $req with $type and the child $script builds.
proc bl_answer_iq {req type script} {
    set attrs [list -type $type -id [xsearch $req -get @id]]
    set to [xsearch $req -get @to]
    if {$to ne ""} { lappend attrs -from $to }
    c.conn feed [uplevel 1 [list j iq {*}$attrs $script]]
}

# Answer the last iq written in $ns with $type and the child $script builds.
proc bl_answer {ns type script} {
    set req [lindex [bl_iqs $ns] end]
    if {$req eq ""} { error "no iq in $ns was written" }
    uplevel 1 [list bl_answer_iq $req $type $script]
}

# A fresh session, the account's disco#info answering with $features (and
# a PEP identity when $pep): a list of {var ...}, or "nopep" for a server
# that answers service-unavailable.
proc bl_connect {pep features} {
    c.conn clear
    c.conn configure -bound-jid user@test.example.com/res
    c.conn fire_ready 0
    bl_info $pep $features
}

# Answer every disco#info asked of the account's bare JID since the last
# `c.conn clear` (pubsub.tcl's is one of them).
proc bl_info {pep features} {
    foreach req [bl_iqs $::NS_INFO] {
        if {[xsearch $req -get @to] ne "user@test.example.com"} continue
        if {$pep eq "nopep"} {
            bl_answer_iq $req error {
                j error -type cancel {
                    j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                }
            }
            continue
        }
        set query [j query -ns $::NS_INFO {
            if {$pep} { j identity -category pubsub -type pep }
            j identity -category account -type registered
            foreach f $features { j feature -var $f }
        }]
        bl_answer_iq $req result [list j #as-is $query]
    }
}

# The server's <storage/> as $script builds its children.
proc bl_fetched {script} {
    bl_answer $::NS_PRIVATE result [list j query -ns $::NS_PRIVATE \
        [list j storage -ns $::NS_LEGACY $script]]
}

# A typical legacy store: two rooms, one with a foreign child, beside a
# <url/> and another client's element.
set bl_store {
    j conference -jid Lobby@muc.example.com -name Lobby -autojoin true {
        j nick -body juliet
        j password -body s3cret
    }
    j conference -jid quiet@muc.example.com -autojoin false {
        j nick -body jc
        j pinned -ns urn:example:pin
    }
    j url -name Home -url https://example.com/
    j note -ns urn:example:notes -body keep
}

# The last private XML write's <storage/>, or "".
proc bl_written_storage {} {
    set iq [lindex [bl_iqs $::NS_PRIVATE set] end]
    if {$iq eq ""} { return "" }
    lindex [xsearch $iq query storage] 0
}

# Every child of a <storage/> as {tag key...}: a conference as
# {conference jid name autojoin nick password {foreign child tags}}.
proc bl_shape {storage} {
    lmap c [dict get $storage children] {
        set tag [dict get $c tag]
        if {$tag ne "conference"} {
            list $tag [dict get $c ns] [dict get $c attrs] [dict get $c body]
        } else {
            set attrs [dict get $c attrs]
            set nick ""; set password ""; set foreign {}
            foreach k [dict get $c children] {
                switch -- [dict get $k tag] {
                    nick { set nick [dict get $k body] }
                    password { set password [dict get $k body] }
                    default { lappend foreign [list [dict get $k tag] [dict get $k ns]] }
                }
            }
            list conference [dict get $attrs jid] [dict getdef $attrs name ""] \
                [dict get $attrs autojoin] $nick $password $foreign
        }
    }
}

proc bl_rows {} {
    lmap r [c bookmarks Rows] {
        list [dict get $r jid] [dict get $r name] [dict get $r autojoin] \
            [dict get $r nick] [dict get $r password]
    }
}

# A legacy session with $::bl_store fetched, the writes so far cleared.
proc bl_legacy_session {} {
    bl_connect 0 {}
    bl_fetched $::bl_store
    c.conn clear
}

# -- which store ----------------------------------------------------------------

test bookmarks-legacy-chosen-from-features \
    {the store is read off the account's disco#info: XEP-0402 or PEP with publish-options is pep, anything less is legacy, an answer that says neither keeps the last} \
    {*}$bl_common \
    -body {
        set out [list [c bookmarks storage]]
        foreach {pep features} [list \
            1 [list $NS_PO] \
            nopep {} \
            0 [list urn:xmpp:bookmarks:1#compat] \
            1 {} \
            0 [list urn:xmpp:bookmarks:1#compat-pep] \
            0 {} \
            0 [list urn:xmpp:bookmarks-conversion:0] \
        ] {
            bl_connect $pep $features
            lappend out [c bookmarks storage]
            c.conn fire_disconnect gone
        }
        # A timeout: no answer either way, the last choice stands.
        c.conn clear
        c.conn fire_ready 0
        foreach req [bl_iqs $NS_INFO] {
            if {[xsearch $req -get @to] ne "user@test.example.com"} continue
            bl_answer_iq $req error {
                j error -type wait {
                    j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas
                }
            }
        }
        lappend out [c bookmarks storage]
    } -result {unknown pep legacy pep legacy pep legacy pep pep}

# -- the fetch ------------------------------------------------------------------

test bookmarks-legacy-fetch-waits-for-the-features-and-reads-private-xml \
    {a new account asks nothing until the features are known; without PEP bookmarks it asks jabber:iq:private for storage:bookmarks} \
    {*}$bl_common \
    -body {
        c.conn configure -bound-jid user@test.example.com/res
        c.conn fire_ready 0
        set before [list [llength [bl_pep]] [llength [bl_iqs $NS_PRIVATE]]]
        bl_info nopep {}
        set req [lindex [bl_iqs $NS_PRIVATE] end]
        list $before [llength [bl_pep]] [xsearch $req -get @type] \
            [xsearch $req query storage -get ns] \
            [llength [dict get [lindex [xsearch $req query storage] 0] children]]
    } -result {{0 0} 0 get storage:bookmarks 0}

test bookmarks-legacy-fetch-parsed \
    {the fetched conferences become the rows: jid, name, autojoin, nick and password; the foreign child is kept as the row's extensions; <Changed> clear} \
    {*}$bl_common \
    -body {
        set ::actions {}
        tacky listen bookmarks <Changed> \
            {apply {{ev} { lappend ::actions [dict get $ev -action] }}}
        bl_connect 0 {}
        bl_fetched $bl_store
        set quiet [c bookmarks Row quiet@muc.example.com]
        list [bl_rows] $::actions \
            [xsearch [dict get $quiet extensions] pinned -get ns] \
            [c bookmarks get]
    } -result {{{lobby@muc.example.com Lobby 1 juliet s3cret} {quiet@muc.example.com {} 0 jc {}}} clear urn:example:pin {{jid lobby@muc.example.com name Lobby autojoin 1 nick juliet password s3cret pinned 0 listed {} notification unspecified room_state joining room_reason {} room_error {}} {jid quiet@muc.example.com name {} autojoin 0 nick jc password {} pinned 0 listed {} notification unspecified room_state idle room_reason {} room_error {}}}}

test bookmarks-legacy-autojoin-joins-the-rooms \
    {an autojoin room of the legacy store is joined with its nick and password, one without autojoin is not} \
    {*}$bl_common \
    -body {
        bl_connect 0 {}
        bl_fetched $bl_store
        muc_room_there lobby@muc.example.com
        # The rooms' joins: directed presence (the session's own initial
        # presence, written at the fresh ready, has no `to`).
        set joins [lmap p [c.conn get_written] {
            if {[dict get $p tag] ne "presence" || [xsearch $p -get @to] eq ""} continue
            list [xsearch $p -get @to] \
                [xsearch $p x -ns http://jabber.org/protocol/muc password -get body]
        }]
        set joins
    } -result {{lobby@muc.example.com/juliet s3cret}}

test bookmarks-legacy-empty-or-missing-storage \
    {an empty <storage/> and an item-not-found are both an empty list; any other refusal leaves the rows and answers -onerror} \
    {*}$bl_common \
    -body {
        bl_connect 0 {}
        bl_fetched {}
        set empty [bl_rows]
        c bookmarks Put [dict create jid kept@muc.example.com name "" autojoin 0 \
            nick me password "" extensions ""]
        c bookmarks request
        bl_answer $NS_PRIVATE error {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set missing [bl_rows]
        c bookmarks Put [dict create jid kept@muc.example.com name "" autojoin 0 \
            nick me password "" extensions ""]
        set ::err ""
        c bookmarks request -onerror {apply {{m} { set ::err $m }}}
        bl_answer $NS_PRIVATE error {
            j error -type cancel { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        list $empty $missing [llength [bl_rows]] $::err
    } -result {{} {} 1 {Could not fetch bookmarks: forbidden}}

# -- changes write the whole storage --------------------------------------------

test bookmarks-legacy-add-rewrites-the-whole-storage \
    {item adds the room locally and writes every conference back with the <url/>, the foreign element and the foreign child intact; nothing goes to PEP} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        c bookmarks item -jid new@muc.example.com -name New -autojoin 0 -nick romeo
        list [llength [bl_pep]] [bl_shape [bl_written_storage]]
    } -result {0 {{conference lobby@muc.example.com Lobby true juliet s3cret {}} {conference new@muc.example.com New false romeo {} {}} {conference quiet@muc.example.com {} false jc {} {{pinned urn:example:pin}}} {url {} {name Home url https://example.com/} {}} {note urn:example:notes {} keep}}}

test bookmarks-legacy-edit-and-remove-rewrite \
    {an edit and a removal each rewrite the whole storage, the foreign parts kept} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        c bookmarks item -jid quiet@muc.example.com -name Quiet -password pw
        set edited [bl_shape [bl_written_storage]]
        c.conn clear
        c bookmarks remove -jid lobby@muc.example.com -leave 0
        list $edited [bl_shape [bl_written_storage]] [llength [bl_pep]]
    } -result {{{conference lobby@muc.example.com Lobby true juliet s3cret {}} {conference quiet@muc.example.com Quiet false jc pw {{pinned urn:example:pin}}} {url {} {name Home url https://example.com/} {}} {note urn:example:notes {} keep}} {{conference quiet@muc.example.com Quiet false jc pw {{pinned urn:example:pin}}} {url {} {name Home url https://example.com/} {}} {note urn:example:notes {} keep}} 0}

test bookmarks-legacy-write-answers \
    {the write's answer reaches -command, a refusal -onerror} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        set ::got {}
        c bookmarks item -jid a@muc.example.com -command {apply {{r} { lappend ::got ok $r }}} \
            -onerror {apply {{m} { lappend ::got err $m }}}
        bl_answer $NS_PRIVATE result {}
        c bookmarks remove -jid a@muc.example.com -leave 0 \
            -command {apply {{r} { lappend ::got ok $r }}} \
            -onerror {apply {{m} { lappend ::got err $m }}}
        bl_answer $NS_PRIVATE error {
            j error -type cancel { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set ::got
    } -result {ok {} err {Could not remove bookmark for a@muc.example.com: not-acceptable}}

test bookmarks-legacy-set-nick-all-writes-once \
    {set_nick_all changes every row and writes the storage once} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        c bookmarks set_nick_all -nick Romeo
        list [llength [bl_iqs $NS_PRIVATE set]] \
            [lmap c [bl_shape [bl_written_storage]] { lindex $c 4 }]
    } -result {1 {Romeo Romeo {} {}}}

test bookmarks-legacy-notification-setting-rides-the-conference \
    {a XEP-0492 setting is written as a child of the conference, beside the foreign one, and read back} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        c bookmarks set_notification -jid quiet@muc.example.com -value never
        set conf [lindex [dict get [bl_written_storage] children] 1]
        list [lmap k [dict get $conf children] { dict get $k tag }] \
            [c bookmarks get_notification -jid quiet@muc.example.com]
    } -result {{nick pinned notify} never}

test bookmarks-legacy-pin-rides-the-conference \
    {a XEP-0469 pin is written as a child of the conference beside the foreign one (XEP-0402's compat mapping), read back, and an unpin takes it out alone} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        c bookmarks pin -jid quiet@muc.example.com -pinned 1
        set conf [lindex [dict get [bl_written_storage] children] 1]
        set a [lmap k [dict get $conf children] { list [dict get $k tag] [dict get $k ns] }]
        set p [dict get [lindex [c bookmarks get] 1] pinned]
        c bookmarks pin -jid quiet@muc.example.com -pinned 0
        set conf [lindex [dict get [bl_written_storage] children] 1]
        list $a $p [lmap k [dict get $conf children] { dict get $k tag }] \
            [dict get [lindex [c bookmarks get] 1] pinned]
    } -result {{{nick {}} {pinned urn:example:pin} {pinned urn:xmpp:bookmarks-pinning:0}} 1 {nick pinned} 0}

test bookmarks-legacy-change-before-the-fetch-waits \
    {a change made before the session's fetch lands is laid over the fetched list and written once, with the server's other rooms kept} \
    {*}$bl_common \
    -body {
        bl_connect 0 {}
        c bookmarks item -jid early@muc.example.com -nick me
        c bookmarks remove -jid quiet@muc.example.com -leave 0
        set before [llength [bl_iqs $NS_PRIVATE set]]
        bl_fetched $bl_store
        list $before [llength [bl_iqs $NS_PRIVATE set]] \
            [lmap c [bl_shape [bl_written_storage]] { lrange $c 0 1 }] \
            [lmap r [bl_rows] { lindex $r 0 }]
    } -result {0 1 {{conference early@muc.example.com} {conference lobby@muc.example.com} {url {}} {note urn:example:notes}} {early@muc.example.com lobby@muc.example.com}}

# -- XEP-0402 servers ------------------------------------------------------------

test bookmarks-xep0402-server-never-asks-private-xml \
    {with PEP and publish-options the list is fetched, added to and removed from in PEP; with #compat alone it is still fetched from PEP; jabber:iq:private is never asked or written} \
    {*}$bl_common \
    -body {
        set out {}
        bl_connect 1 [list $NS_PO]
        c bookmarks item -jid r@muc.example.com -nick me
        c bookmarks remove -jid r@muc.example.com -leave 0
        # The server takes both writes (one it never answered goes again);
        # the retract goes once the room's publish has its answer.
        bl_answer_iq [lindex [bl_pep] end] result {}
        lappend out [llength [bl_iqs $NS_PRIVATE]] \
            [lmap iq [bl_pep] { dict get [lindex [dict get [lindex [dict get $iq children] 0] children] 0] tag }]
        bl_answer_iq [lindex [bl_pep] end] result {}
        c.conn fire_disconnect gone
        bl_connect 0 [list urn:xmpp:bookmarks:1#compat]
        lappend out [llength [bl_iqs $NS_PRIVATE]] \
            [lmap iq [bl_pep] { dict get [lindex [dict get [lindex [dict get $iq children] 0] children] 0] tag }]
        set out
    } -result {0 {items publish retract} 0 items}

# -- the switch between sessions -----------------------------------------------

test bookmarks-legacy-to-pep-at-reconnect \
    {an account on private XML whose server gains PEP bookmarks waits for the features, then fetches from PEP alone, and the PEP list replaces the legacy rows} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        c.conn fire_disconnect gone
        c.conn fire_ready 0
        set early [list [llength [bl_pep]] [llength [bl_iqs $NS_PRIVATE]]]
        bl_info 1 [list $NS_PO]
        bl_answer_iq [lindex [bl_pep] end] result {
            j pubsub -ns $::NS_PUBSUB {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id pep@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -autojoin false
                    }
                }
            }
        }
        list $early [llength [bl_iqs $NS_PRIVATE]] [c bookmarks storage] \
            [lmap r [bl_rows] { lindex $r 0 }]
    } -result {{0 0} 0 pep pep@muc.example.com}

test bookmarks-pep-to-legacy-at-reconnect \
    {an account last on PEP fetches from PEP at once; when the server has lost PEP bookmarks the list is fetched from private XML, and the late PEP answer is ignored} \
    {*}$bl_common \
    -body {
        bl_connect 1 [list $NS_PO]
        c.conn fire_disconnect gone
        c.conn clear
        c.conn fire_ready 0
        set pepReq [lindex [bl_pep] end]
        bl_info 0 {}
        bl_fetched $bl_store
        c.conn feed [j iq -type result -id [xsearch $pepReq -get @id] {
            j pubsub -ns $::NS_PUBSUB {
                j items -node urn:xmpp:bookmarks:1 {
                    j item -id stale@muc.example.com {
                        j conference -ns urn:xmpp:bookmarks:1 -autojoin false
                    }
                }
            }
        }]
        list [expr {$pepReq ne ""}] [c bookmarks storage] \
            [lmap r [bl_rows] { lindex $r 0 }]
    } -result {1 legacy {lobby@muc.example.com quiet@muc.example.com}}

test bookmarks-storage-kept-across-restart \
    {the choice is kept in the account's store, for the next start} \
    {*}$bl_common \
    -body {
        bl_connect 0 {}
        list [c bookmarks storage] \
            [[c store] module_get_text [c account_id] bookmarks storage]
    } -result {legacy legacy}

test bookmarks-legacy-write-cut-off-is-written-with-the-next-fetch \
    {a private XML write the server never answered is laid over the next session's fetch and written back, and its answer settles it} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        c bookmarks item -jid new@muc.example.com -name New -nick romeo
        c.conn fire_disconnect gone
        bl_connect 0 {}
        bl_fetched $bl_store
        set written [lmap c [xsearch [bl_written_storage] conference] { xsearch $c -get @jid }]
        bl_answer $NS_PRIVATE result {}
        list [lmap r [bl_rows] { lindex $r 0 }] $written \
            [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
    } -result {{lobby@muc.example.com new@muc.example.com quiet@muc.example.com} {lobby@muc.example.com new@muc.example.com quiet@muc.example.com} {}}

# -- a write refused for good (interop #29 c1753, 0048-2) ----------------------

test bookmarks-legacy-write-over-the-limit-is-dropped-not-kept-pending \
    {a private XML write the stream refuses as over the server's limit reaches -onerror, leaves nothing pending, takes the new room back out, and the next session writes nothing of it} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        set ::bl_err {}
        set ::bl_changed {}
        tacky listen bookmarks <Changed> {apply {{ev} {
            lappend ::bl_changed [dict get $ev -action] [dict getdef $ev -jid ""]
        }}}
        c.conn set_max_bytes 200
        set raised [catch {c bookmarks item -jid big@muc.example.com -name Big \
            -onerror {apply {{m} {lappend ::bl_err $m}}}} msg]
        update idletasks
        c.conn set_max_bytes ""
        set pending [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
        set rows [lmap r [bl_rows] { lindex $r 0 }]
        c.conn fire_disconnect gone
        bl_connect 0 {}
        bl_fetched $bl_store
        update idletasks
        list $raised [llength $::bl_err] [string match "*policy-violation*" [lindex $::bl_err 0]] \
            $pending $rows $::bl_changed [llength [bl_iqs $NS_PRIVATE set]] \
            [lmap r [bl_rows] { lindex $r 0 }]
    } -result {0 1 1 {} {lobby@muc.example.com quiet@muc.example.com} {add big@muc.example.com remove big@muc.example.com clear {}} 0 {lobby@muc.example.com quiet@muc.example.com}}

test bookmarks-legacy-update-refused-puts-the-row-back {a refused change of a room puts back the row it had, and says so} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        c.conn set_max_bytes 200
        c bookmarks item -jid quiet@muc.example.com -name Renamed -onerror {apply {{m} {}}}
        update idletasks
        c.conn set_max_bytes ""
        list [lsearch -inline -index 0 [bl_rows] quiet@muc.example.com] \
            [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
    } -result {{quiet@muc.example.com {} 0 jc {}} {}}

# interop #34 batch 8 (0048-2, still open): the write was refused not at
# the call but when a stream flushed its queue (sm <Refused>: the next
# stream's limit smaller, or the server ending the stream over it). The iq
# was answered only by its timeout, a `wait` the bookmark took for "try
# again": the row stayed and the write stayed pending for every later
# stream.
test bookmarks-legacy-write-refused-at-the-flush-is-dropped-and-put-back \
    {a private XML write the stream drops unsent at its flush reaches -onerror at once, takes the new room back out (the host told), and leaves nothing pending} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        set ::bl_err {}
        set ::bl_changed {}
        tacky listen bookmarks <Changed> {apply {{ev} {
            lappend ::bl_changed [dict get $ev -action] [dict getdef $ev -jid ""]
        }}}
        c.conn clear
        c bookmarks item -jid big@muc.example.com -name Big \
            -onerror {apply {{m} {lappend ::bl_err $m}}}
        update idletasks
        set set [lindex [bl_iqs $NS_PRIVATE set] end]
        set before [list [llength $::bl_err] [lmap r [bl_rows] { lindex $r 0 }]]
        c emit sm <Refused> -stanzas [list $set] -too_large 1 \
            -error "a stanza of 631973 bytes, over the server's 262144" -condition ""
        update idletasks
        list $before [llength $::bl_err] [string match "*policy-violation*" [lindex $::bl_err 0]] \
            [lmap r [bl_rows] { lindex $r 0 }] $::bl_changed \
            [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
    } -result {{0 {big@muc.example.com lobby@muc.example.com quiet@muc.example.com}} 1 1 {lobby@muc.example.com quiet@muc.example.com} {add big@muc.example.com remove big@muc.example.com} {}}

test bookmarks-legacy-write-dropped-when-the-server-ended-the-stream-is-left-to-its-timeout \
    {a write the server ended the stream over for another reason (system-shutdown: it may have been applied) is not answered as refused: no -onerror, the row and the pending write stay for the next stream} \
    {*}$bl_common \
    -body {
        bl_legacy_session
        set ::bl_err {}
        c.conn clear
        c bookmarks item -jid big@muc.example.com -name Big \
            -onerror {apply {{m} {lappend ::bl_err $m}}}
        update idletasks
        set set [lindex [bl_iqs $NS_PRIVATE set] end]
        c emit sm <Refused> -stanzas [list $set] -too_large 0 \
            -error "the server is shutting down" -condition system-shutdown
        update idletasks
        list [llength $::bl_err] [lmap r [bl_rows] { lindex $r 0 }] \
            [expr {[[c bookmarks S] module_get_text [c account_id] bookmarks pending] ne ""}]
    } -result {0 {big@muc.example.com lobby@muc.example.com quiet@muc.example.com} 1}

# The run's own shape (interop #34 0048-2, H1): 5000 conferences in the
# store and a 5001st added, the whole <storage/> over the 256 KiB a server
# without XEP-0478 <limits/> is assumed to take, refused at the call.
test bookmarks-legacy-5001st-over-the-assumed-limit-is-taken-back \
    {with 5000 conferences read from private XML, adding a 5001st is refused before it is sent (over 256 KiB), reaches -onerror, and the 5001st is no row afterwards; the 5000 stay} \
    {*}$bl_common \
    -body {
        bl_connect 0 {}
        bl_fetched {
            for {set i 0} {$i < 5000} {incr i} {
                j conference -jid m$i@muc.example.com -name m$i -autojoin false { j nick -body n$i }
            }
        }
        update idletasks
        c.conn clear
        set ::bl_err {}
        c.conn set_max_bytes 262144
        c bookmarks item -jid x5001@muc.example.com -name X -autojoin 0 \
            -onerror {apply {{m} {lappend ::bl_err $m}}}
        update idletasks
        c.conn set_max_bytes ""
        set rows [lmap r [bl_rows] { lindex $r 0 }]
        list [llength $rows] [expr {"x5001@muc.example.com" in $rows}] [llength $::bl_err] \
            [llength [bl_iqs $NS_PRIVATE set]] \
            [[c bookmarks S] module_get_text [c account_id] bookmarks pending]
    } -result {5000 0 1 0 {}}
