# Tests for the chat list's tags (tags.tcl, synced through pte_seal.tcl): the three fixed
# built-in tags and the custom ones made, changed and removed here; the
# filters refused and the ones kept; the active tag on this device; `match`
# over the account's chat rows; and the custom list synced through the
# account's private PEP node sealed and signed as a draft is: published on
# every change, never in clear, a newer list from another own device
# applied, an older or unsigned one not, and nothing published without an
# OMEMO identity.
# protocols: omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS_TAGS https://ns.another.im/tags/0
set NS_SEALED https://ns.another.im/drafts/1

proc tags_log {record} { lappend ::tags_log [dict get $record -text] }

set tags_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::tags_log {}
    set ::tags_savedLogproc [jlog cget -logproc]
    set ::tags_savedLevel [jlog cget -defaultlevel]
    jlog configure -logproc tags_log -defaultlevel debug
    set ::tag_events {}
    tacky listen tags <Changed> {apply {{ev} {
        lappend ::tag_events [list [lmap t [dict get $ev -tags] {dict get $t id}] [dict get $ev -active]]
    }}}
} -extra-cleanup {
    jlog configure -logproc $::tags_savedLogproc -defaultlevel $::tags_savedLevel
    ::drafts_h::cleanup
    catch {::tags_probe2 destroy}
    catch {::tags_srv2 destroy}
    unset -nocomplain ::tag_events ::tags_log ::tags_savedLogproc ::tags_savedLevel
}]

# The ids of every tag, in order.
proc tag_ids {} { lmap t [tacky tags list] {dict get $t id} }

# The tag with $id, "" for none.
proc tag_get {id} {
    foreach t [tacky tags list] { if {[dict get $t id] eq $id} { return $t } }
    return ""
}

# -- the rows `match` looks at (test_chatlist.tcl's helpers) -------------

proc tags_roster {jid args} {
    array set opts {name "" groups {}}
    array set opts $args
    $::_client roster StoreItem [j item -jid $jid -name $opts(name) -subscription both {
        foreach g $opts(groups) { j group -body $g }
    }]
}

proc tags_bookmark {jid} {
    $::_client bookmarks Put [dict create jid $jid name $jid autojoin 1 nick "" password "" extensions_xml ""]
}

proc tags_message {chat_jid {ts ""}} {
    if {$ts eq ""} { set ts [clock microseconds] }
    $::_client message messagestore store [list [dict create chat_jid $chat_jid \
        timestamp $ts from_jid $chat_jid/someone body hello server_id "" own_id "" \
        raw_xml "" server_status ""]]
}

# The chat JIDs `match` answers for $id on this account, sorted.
proc tags_match {id} {
    lsort [lmap m [tacky tags match -id $id] {dict get $m jid}]
}

# The custom list the fake server holds for the account, "" for none: the
# sealed envelope, or whatever was put there.
proc tags_stored {} { ::drafts_srv item $::acc $::NS_TAGS current }

# Whether $text appears anywhere in what went over the wire.
proc tags_on_wire {text} {
    foreach st [$::_client conn get_written] {
        if {[string first $text [::tacky::core::xml::write $st]] >= 0} { return 1 }
    }
    return 0
}

# The <tags/> another device publishes for the custom tags $tags (each
# {id name filter ?ts?}, ts the tag's own stamp, none as a version before
# 1.3.0-rc3 writes it) and the removals $removed (id -> stamp), sealed to
# this client and to that device $o and signed by it, stamped $ts.
proc tags_from_other {o ts tags {removed {}}} {
    set xml [::tacky::core::xml::write [j tags -ns $::NS_TAGS {
        dict for {id at} $removed { j removed -id $id -ts $at }
        foreach t $tags {
            lassign $t id name filter at
            j tag -id $id -name $name -ts $at {
                dict for {k v} $filter {
                    if {$k in {groups accounts}} {
                        foreach one $v { j [string range $k 0 end-1] -body $one }
                    } else {
                        j $k -body $v
                    }
                }
            }
        }
    }]]
    return [::drafts_h::pteFromOther $::_client $o $::NS_TAGS current $ts $xml]
}

# -- a second account ---------------------------------------------------------

set acc2 other@example.net

# The second account's client, with a fake PEP service of its own (the
# first one's answers by iq id, which two clients may share).
proc tags_second {} {
    tacky account add -acc $::acc2
    set c2 [tacky client $::acc2]
    # Driven as an enabled account's client, dialling nothing.
    $c2 configure -enabled 1
    if {[info commands ::tags_srv2] eq ""} { omemo_fake_server create ::tags_srv2 }
    if {[info commands ::tags_probe2] eq ""} { drafts_probe create ::tags_probe2 -client $c2 }
    return $c2
}

proc tags_settle2 {} {
    for {set i 0} {$i < 12} {incr i} {
        update
        if {[::tags_srv2 answer ::tags_probe2 $::acc2] == 0} {
            update
            if {[::tags_srv2 answer ::tags_probe2 $::acc2] == 0} return
        }
    }
}

# The second account up with an OMEMO identity, as drafts_h::up does the first.
proc tags_up2 {c2} {
    $c2 conn configure -bound-jid $::acc2/desk
    $c2 conn fire_ready 0
    tags_settle2
}

# $client's session up with no answer from the server but to its tags read,
# which finds nothing: no OMEMO identity comes of it.
proc tags_up_bare {client acc} {
    $client conn configure -bound-jid $acc/desk
    $client conn fire_ready 0
    update
    foreach st [$client conn get_written] {
        if {[xsearch $st pubsub items -get @node] eq $::NS_TAGS} {
            $client conn feed [j iq -type error -id [xsearch $st -get @id] {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
    }
    update
}

# How many publishes to the tags node $client wrote.
proc tags_publishes {client} {
    set n 0
    foreach st [$client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] eq $::NS_TAGS} { incr n }
    }
    return $n
}

# The agents the tags module tells to publish.
proc tags_agents {} { set [tacky tags info vars Agents] }

# A sealed list from another device whose text is $xml as it stands.
proc tags_raw_from_other {o ts xml} {
    ::drafts_h::pteFromOther $::_client $o $::NS_TAGS current $ts $xml
}

# -- the built-ins and the list ----------------------------------------------

test tags-builtins-first {the list starts with the three fixed tags, their filters as documented, and nothing is active but all} \
    {*}$tags_env -body {
        set tags [tacky tags list]
        list [tag_ids] [lmap t $tags {dict get $t builtin}] \
            [lmap t $tags {dict get $t filter}] [lmap t $tags {dict get $t name}] \
            [tacky tags active]
    } -result {{all unread groupchats} {1 1 1} {{} {unread 1} {kind muc}} {{All chats} Unread {Group chats}} all}

test tags-set-makes-a-custom-tag {set without an id makes a tag after the built-ins, with an id of its own, and says so} \
    {*}$tags_env -body {
        set made [tacky tags set -name " Work " -filter {kind chat jid *@example.com}]
        set id [dict get $made id]
        list [regexp {^t[0-9a-f]{8}$} $id] [dict get $made name] [dict get $made filter] \
            [dict get $made builtin] [tag_ids] $::tag_events
    } -match glob -result {1 Work {jid *@example.com kind chat} 0 {all unread groupchats t*} {{{all unread groupchats t*} all}}}

test tags-set-changes-a-custom-tag {set with an id replaces the name and the filters whole, in place} \
    {*}$tags_env -body {
        set a [dict get [tacky tags set -name A -filter {}] id]
        set b [dict get [tacky tags set -name B -filter {unread 1}] id]
        tacky tags set -id $a -name Alpha -filter {muted 0}
        list [tag_ids] [dict get [tag_get $a] name] [dict get [tag_get $a] filter] \
            [dict get [tag_get $b] filter]
    } -match glob -result {{all unread groupchats t* t*} Alpha {muted 0} {unread 1}}

test tags-builtins-are-fixed {a built-in cannot be changed or removed, and an unknown id is no tag} \
    {*}$tags_env -body {
        list [catch {tacky tags set -id all -name Mine -filter {}} e1] $e1 \
            [catch {tacky tags remove -id unread} e2] $e2 \
            [catch {tacky tags set -id tdeadbeef -name X -filter {}} e3] $e3 \
            [catch {tacky tags remove -id tdeadbeef} e4] $e4
    } -result {1 {a built-in tag cannot be changed: all} 1 {a built-in tag cannot be removed: unread} 1 {no such tag: tdeadbeef} 1 {no such tag: tdeadbeef}}

test tags-set-refuses-what-nothing-applies {an empty name, a kind that is neither, a non-boolean, and a key this version does not know are refused} \
    {*}$tags_env -body {
        list [catch {tacky tags set -name "  " -filter {}} e1] $e1 \
            [catch {tacky tags set -name X -filter {kind room}} e2] $e2 \
            [catch {tacky tags set -name X -filter {unread maybe}} e3] $e3 \
            [catch {tacky tags set -name X -filter {colour red}} e4] $e4 \
            [catch {tacky tags set -name X -filter notadict} e5] $e5 \
            [tag_ids]
    } -result {1 {tags set needs -name} 1 {tags set: kind must be chat or muc, got "room"} 1 {tags set: unread must be a boolean, got "maybe"} 1 {tags set: unknown filter key "colour"} 1 {tags set: -filter is not a dict} {all unread groupchats}}

test tags-set-keeps-filters-canonical {the booleans are kept as 0 and 1, an empty value is no criterion, the lists are trimmed and unique, and the accounts bare} \
    {*}$tags_env -body {
        set t [tacky tags set -name X -filter {unread true muted false kind "" jid " " \
            groups {" Friends " Friends "" Work} accounts {ME@Example.com/res me@example.com}}]
        dict get $t filter
    } -result {accounts me@example.com groups {Friends Work} muted 0 unread 1}

test tags-remove-drops-the-tag {remove takes a custom tag out and announces the list without it} \
    {*}$tags_env -body {
        set a [dict get [tacky tags set -name A -filter {}] id]
        set b [dict get [tacky tags set -name B -filter {}] id]
        set ::tag_events {}
        tacky tags remove -id $a
        list [tag_ids] [llength $::tag_events] [expr {$b in [tag_ids]}]
    } -match glob -result {{all unread groupchats t*} 1 1}

# -- the active tag -----------------------------------------------------------

test tags-select-switches-the-active-tag {select makes a tag active on this device, says so with the list, and refuses an id that is no tag} \
    {*}$tags_env -body {
        set a [dict get [tacky tags set -name A -filter {}] id]
        set ::tag_events {}
        tacky tags select -id $a
        tacky tags select -id unread
        list [tacky tags active] [lmap e $::tag_events {lindex $e 1}] \
            [catch {tacky tags select -id nope} err] $err
    } -match glob -result {unread {t* unread} 1 {no such tag: nope}}

test tags-select-is-kept-across-a-restart {the chosen tag is the installation's setting, read back by a fresh tags module} \
    {*}$tags_env -body {
        tacky tags select -id groupchats
        tacky tags set -name A -filter {}
        tacky_tags fresh -owner tacky
        set active [fresh active]
        fresh destroy
        list [tacky setting get -key tags_active] $active \
            [expr {[tacky setting get -key tags_custom] ne ""}]
    } -result {groupchats groupchats 1}

test tags-remove-active-falls-back-to-all {removing the active tag leaves all in front} \
    {*}$tags_env -body {
        set a [dict get [tacky tags set -name A -filter {}] id]
        tacky tags select -id $a
        set before [tacky tags active]
        tacky tags remove -id $a
        list [expr {$before eq $a}] [tacky tags active] [lindex $::tag_events end 1]
    } -result {1 all all}

test tags-custom-list-is-kept-across-a-restart {the custom tags are read back from the installation's settings as they were saved} \
    {*}$tags_env -body {
        set a [dict get [tacky tags set -name "Friends & co" -filter {groups {Friends Family} kind chat}] id]
        set ts [tacky setting get -key tags_ts]
        # A fresh module over the same settings, as the next start makes one.
        tacky_tags fresh -owner tacky
        set got [lmap t [fresh list] {dict get $t id}]
        set tag [lindex [fresh list] end]
        set freshTs [fresh ts]
        fresh destroy
        list $got [dict get $tag name] [dict get $tag filter] [expr {$ts > 0}] [expr {$freshTs == $ts}]
    } -match glob -result {{all unread groupchats t*} {Friends & co} {groups {Friends Family} kind chat} 1 1}

# -- matching -----------------------------------------------------------------

test tags-match-builtins {all is every row, unread the rows with unread messages, groupchats the rooms} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice
        tags_roster bob@example.org name Bob
        tags_bookmark room@muc.example.com
        tags_message bob@example.org
        tags_message room@muc.example.com?join
        list [tags_match all] [tags_match unread] [tags_match groupchats]
    } -result {{alice@example.com bob@example.org room@muc.example.com?join} {bob@example.org room@muc.example.com?join} room@muc.example.com?join}

test tags-match-custom-filters {a custom tag's criteria all hold at once: the JID glob over the bare JID, the roster groups any of, the kind, the mute} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice groups {Friends}
        tags_roster bob@example.org name Bob groups {Work}
        tags_roster carol@example.com name Carol groups {Work Friends}
        tags_bookmark room@muc.example.com
        tacky chats mute -acc $acc -jid bob@example.org
        set byDomain [dict get [tacky tags set -name D -filter {jid *@example.com}] id]
        set work [dict get [tacky tags set -name W -filter {groups {Work}}] id]
        set workChats [dict get [tacky tags set -name WC -filter {groups {Work} jid *@example.com}] id]
        set muted [dict get [tacky tags set -name M -filter {muted 1}] id]
        set loud [dict get [tacky tags set -name L -filter {muted 0 kind chat}] id]
        list [tags_match $byDomain] [tags_match $work] [tags_match $workChats] \
            [tags_match $muted] [tags_match $loud]
    } -result {{alice@example.com carol@example.com} {bob@example.org carol@example.com} carol@example.com {bob@example.org room@muc.example.com?join} {alice@example.com carol@example.com}}

test tags-match-by-account {a tag naming accounts shows nothing of an account it does not name, and -acc narrows to one account} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice
        set mine [dict get [tacky tags set -name Mine -filter [list accounts [list $acc]]] id]
        set other [dict get [tacky tags set -name Other -filter {accounts {other@example.net}}] id]
        list [tags_match $mine] [tags_match $other] \
            [lmap m [tacky tags match -id all -acc $acc] {dict get $m acc}] \
            [catch {tacky tags match -id nope} err] $err
    } -result {alice@example.com {} user@example.com 1 {no such tag: nope}}

# -- the sync -----------------------------------------------------------------

test tags-change-is-published-sealed {a change goes to the tags node as one private item, sealed to this device and a trusted own device and signed, never in clear} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        $::_client conn clear
        tacky tags set -name "Secret club" -filter {jid *@club.example}
        ::drafts_h::settle $acc
        set item [tags_stored]
        set me [::drafts_h::self $::_client]
        set opened [::drafts_h::open $NS_TAGS $item $other]
        list [dict get [::drafts_h::inner $item] ns] [tags_on_wire "Secret club"] [tags_on_wire "club.example"] \
            [expr {[::drafts_h::rids $item] eq [lsort -integer [list [dict get $me dev] 777]]}] \
            [string match "*<tags xmlns=?https://ns.another.im/tags/0?>*Secret club*<jid>*@club.example</jid>*" $opened] \
            [expr {[::drafts_h::stamp $item] == [tacky setting get -key tags_ts]}]
    } -result {https://ns.another.im/sealed/1 0 0 1 1 1}

test tags-publish-is-private {the item goes with XEP-0223's publish-options: whitelist, persistent, one item} \
    {*}$tags_env -body {
        ::drafts_h::up $::_client $acc laptop
        $::_client conn clear
        tacky tags set -name A -filter {}
        set found ""
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish -get @node] eq $NS_TAGS} { set found $st }
        }
        set fields {}
        xsearch $found pubsub publish-options x field -script f {
            lappend fields [xsearch $f -get @var] [xsearch $f value -get body]
        }
        list [xsearch $found pubsub publish item -get @id] \
            [dict get $fields pubsub#access_model] [dict get $fields pubsub#persist_items] \
            [dict get $fields pubsub#max_items]
    } -result {current whitelist true 1}

test tags-newer-list-from-another-device-is-applied {a newer list another own device sealed to this one and signed replaces the custom tags here and is announced} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set mine [dict get [tacky tags set -name Mine -filter {}] id]
        set ::tag_events {}
        set ts [expr {[tacky setting get -key tags_ts] + 5000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other $ts [list {tphone001 Phone {kind muc groups {A B}}} [list $mine Ours {}] {tphone002 Work {jid *@work.example unread 1}}]]
        set phone [tag_get tphone001]
        list [expr {[tag_ids] eq [list all unread groupchats tphone001 $mine tphone002]}] [dict get $phone name] [dict get $phone filter] \
            [dict get [tag_get tphone002] filter] [dict get [tag_get $mine] name] [llength $::tag_events] \
            [expr {[tacky setting get -key tags_ts] == $ts}]
    } -result {1 Phone {groups {A B} kind muc} {jid *@work.example unread 1} Ours 1 1}

test tags-list-from-an-own-device-not-verified-is-ignored {a newer list signed by an own device that blind trust alone takes (one the server may have added to our device list) is ignored, said at debug, and changes nothing; once the user verified that device, the same list applies} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set mine [dict get [tacky tags set -name Mine -filter {}] id]
        set before [tacky setting get -key tags_ts]
        set ::tag_events {}
        set item [tags_from_other $other [expr {$before + 5000000}] {{tphone001 Planted {}}}]
        ::drafts_h::event $::_client $acc $NS_TAGS current $item
        set ignored [list [expr {[tag_ids] eq [list all unread groupchats $mine]}] [llength $::tag_events] \
            [expr {[tacky setting get -key tags_ts] == $before}] \
            [llength [lsearch -all -glob $::tags_log "pte_seal: a tags list on the server was ignored: signed by a device of ours the user has not verified"]]]
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::event $::_client $acc $NS_TAGS current $item
        # Applied, merged: ours stays beside it.
        list $ignored [expr {[tag_ids] eq [list all unread groupchats $mine tphone001]}]
    } -result {{1 0 1 1} 1}

test tags-older-list-from-another-device-is-ignored {a list stamped no newer than ours changes nothing} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set mine [dict get [tacky tags set -name Mine -filter {}] id]
        set ::tag_events {}
        set ts [expr {[tacky setting get -key tags_ts] - 1}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other $ts {{tphone001 Phone {}}}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other [tacky setting get -key tags_ts] {{tphone001 Phone {}}}]
        list [tag_ids] $::tag_events
    } -match glob -result {{all unread groupchats t*} {}}

test tags-unsigned-list-is-refused {a sealed list without a signature -- the server's own, say -- is refused and logged, never applied} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [::drafts_h::unsigned [tags_from_other $other $ts {{tphone001 Planted {}}}]]
        list [tag_ids] [llength [lsearch -all -glob $::tags_log "pte_seal: a tags list on the server was refused: not signed"]]
    } -result {{all unread groupchats} 1}

test tags-unknown-filter-from-another-device-is-kept {a criterion a newer client wrote is kept through this device's edits and ignored by match} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        tags_roster alice@example.com name Alice
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other $ts {{tphone001 Future {kind chat starred 1}}}]
        set before [dict get [tag_get tphone001] filter]
        tacky tags set -name Other -filter {}
        ::drafts_h::settle $acc
        set opened [::drafts_h::open $NS_TAGS [tags_stored] $other]
        list $before [tags_match tphone001] [string match "*<starred>1</starred>*" $opened]
    } -result {{kind chat starred 1} alice@example.com 1}

test tags-server-list-is-read-on-ready {connecting reads the node, and a newer list there is the one in front} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        # Put there by another device while this one was away: the next
        # session's read finds it.
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_srv put $acc $NS_TAGS current [tags_from_other $other $ts {{tphone001 Phone {unread 1}}}]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        list [tag_ids] [expr {[tacky setting get -key tags_ts] == $ts}] [dict get [tag_get tphone001] filter]
    } -result {{all unread groupchats tphone001} 1 {unread 1}}

test tags-local-list-goes-up-when-the-server-has-an-older-one {connecting with a newer list here than the node holds publishes ours} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        tacky tags set -name New -filter {}
        ::drafts_h::settle $acc
        # The node fell behind (a server restored from a backup, say): the
        # next session's read sees an older list there and sends ours.
        ::drafts_srv put $acc $NS_TAGS current [tags_from_other $other 1000000 {{tphone001 Old {}}}]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        set opened [::drafts_h::open $NS_TAGS [tags_stored] $other]
        list [tag_ids] [string match "*New*" $opened] [string match "*Old*" $opened]
    } -match glob -result {{all unread groupchats t*} 1 0}

test tags-stay-local-without-an-identity {without an OMEMO identity nothing is published, said once, and the list is kept here} \
    {*}$tags_env -body {
        $::_client conn configure -bound-jid $acc/laptop
        $::_client conn fire_ready 0
        update
        # The node read answered as a server with nothing there would.
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $NS_TAGS} {
                $::_client conn feed [j iq -type error -id [xsearch $st -get @id] {
                    j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
        }
        update
        $::_client conn clear
        tacky tags set -name A -filter {}
        tacky tags set -name B -filter {}
        update
        set published 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub publish -get @node] eq $NS_TAGS} { incr published }
        }
        list [llength [tag_ids]] $published \
            [llength [lsearch -all -glob $::tags_log "pte_seal: tags stay on this device: no OMEMO identity*"]]
    } -result {5 0 1}

# -- the audit of 5 October: editing, matching and the sync's edges ----------

test tags-ids-are-unique {every tag made gets an id no other tag has} \
    {*}$tags_env -body {
        set ids {}
        for {set i 0} {$i < 60} {incr i} {
            lappend ids [dict get [tacky tags set -name T$i -filter {}] id]
        }
        list [llength $ids] [llength [lsort -unique $ids]] \
            [llength [lsearch -all -regexp -not $ids {^t[0-9a-f]{8}$}]]
    } -result {60 60 0}

test tags-changed-event-carries-the-schema-fields {<Changed> carries every tag as `list` answers it, each with exactly id, name, filter and builtin, and the active id} \
    {*}$tags_env -body {
        set ::tags_full {}
        tacky listen tags <Changed> {apply {{ev} { set ::tags_full $ev }}}
        set made [tacky tags set -name W -filter {kind chat}]
        set out [list [lsort [dict keys $::tags_full]] \
            [expr {[dict get $::tags_full -tags] eq [tacky tags list]}] \
            [lsort -unique [lmap t [dict get $::tags_full -tags] {lsort [dict keys $t]}]] \
            [dict get $::tags_full -active]]
        unset ::tags_full
        set out
    } -result {{-active -tags} 1 {{builtin filter id name}} all}

test tags-unknown-filter-survives-an-edit-of-its-own-tag {a criterion a newer client wrote stays when this device edits that very tag, whether the host sends the filter back as list gave it or leaves the key out; a host still cannot add one} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other $ts {{tphone001 Future {kind chat starred 1}}}]
        # The host round-trips the filter list gave it, renaming the tag.
        set back [dict get [tacky tags set -id tphone001 -name Renamed \
            -filter [dict get [tag_get tphone001] filter]] filter]
        # The host's own form, which knows nothing of starred.
        set own [dict get [tacky tags set -id tphone001 -name Renamed -filter {kind muc}] filter]
        # A value of its own for the key is not the host's to give.
        set kept [dict get [tacky tags set -id tphone001 -name R -filter {starred 0}] filter]
        list $back $own $kept \
            [catch {tacky tags set -name New -filter {starred 1}} err] $err
    } -result {{kind chat starred 1} {kind muc starred 1} {starred 1} 1 {tags set: unknown filter key "starred"}}

test tags-accounts-that-are-no-jid-match-nothing {an account entry that is no JID is kept and names no account: the tag shows nothing, never every account's chats} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice
        set t [tacky tags set -name Typo -filter {accounts {{not a jid}}}]
        set mixed [tacky tags set -name Mixed -filter [list accounts [list "a@b@c" [string toupper $acc]]]]
        list [dict get $t filter] [tags_match [dict get $t id]] \
            [dict get $mixed filter] [tags_match [dict get $mixed id]]
    } -result {{accounts {{not a jid}}} {} {accounts {a@b@c user@example.com}} alice@example.com}

test tags-match-jid-glob-edges {the JID glob: * and ? as wildcards over the whole bare JID, any case, a room without its ?join; [ ] and \ stand for themselves, so an escaped JID matches itself} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice
        tags_roster bob@example.org name Bob
        tags_roster {a\40b@gw.example} name Escaped
        tags_roster {[x]@odd.example} name Bracket
        tags_bookmark room@conference.example.com
        set out {}
        foreach glob {alice@* *@conference.* ?ob@example.org *@EXAMPLE.COM \
                      room@conference.example.com *?join example.com \
                      {a\40b@*} {[ab]*} {[x]@*}} {
            set id [dict get [tacky tags set -name G -filter [list jid $glob]] id]
            lappend out [tags_match $id]
        }
        set out
    } -result {alice@example.com room@conference.example.com?join bob@example.org alice@example.com room@conference.example.com?join {} {} {{a\40b@gw.example}} {} {{[x]@odd.example}}}

test tags-match-group-edges {groups: any one of the listed, compared exactly (case and inner spaces); a contact in none, an unrostered chat and a room never match; trimmed when set} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice groups {{My Friends}}
        tags_roster bob@example.org name Bob groups {Work}
        tags_roster carol@example.com name Carol
        tags_bookmark room@muc.example.com
        tags_message stranger@else.example
        set out {}
        foreach groups {{{My Friends}} {{ My Friends }} {work} {Work {My Friends}} {Nobody} {MyFriends}} {
            set id [dict get [tacky tags set -name G -filter [list groups $groups]] id]
            lappend out [tags_match $id]
        }
        set out
    } -result {alice@example.com alice@example.com {} {alice@example.com bob@example.org} {} {}}

# libtacky#56 (since 1.3.0): a room's folders, written by a gateway into
# its bookmark (https://ns.another.im/folders/0), are its row's groups, so
# a workspace of a folder takes the folder's groups and channels too.
test tags-match-group-takes-a-room-by-its-folders {groups: a room filed in a folder by its bookmark matches as a contact in that group does; a room in none, and an empty folder, do not} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice groups {Friends}
        set ext [dict create tag extensions ns urn:xmpp:bookmarks:1 attrs {} body "" tail "" children [list \
            [dict create tag folders ns https://ns.another.im/folders/0 attrs {} body "" tail "" children [list \
                [dict create tag folder ns https://ns.another.im/folders/0 attrs {} body Friends tail "" children {}] \
                [dict create tag folder ns https://ns.another.im/folders/0 attrs {} body " Reading " tail "" children {}] \
                [dict create tag folder ns https://ns.another.im/folders/0 attrs {} body "" tail "" children {}] \
                [dict create tag folder ns https://ns.another.im/folders/0 attrs {} body Friends tail "" children {}]]]]]
        $::_client bookmarks Put [dict create jid club@muc.example.com name Club autojoin 1 \
            nick "" password "" extensions $ext]
        tags_bookmark other@muc.example.com
        set friends [dict get [tacky tags set -name F -filter {groups Friends}] id]
        set reading [dict get [tacky tags set -name R -filter {groups Reading}] id]
        set row [lsearch -inline -index 1 [lmap e [$::_client chatlist get] {list [dict get $e groups] [dict get $e jid]}] club@muc.example.com?join]
        list [tags_match $friends] [tags_match $reading] [lindex $row 0] \
            [dict get [lsearch -inline -index 1 [$::_client bookmarks get] club@muc.example.com] groups]
    } -result {{alice@example.com club@muc.example.com?join} club@muc.example.com?join {Friends Reading} {Friends Reading}}

test tags-match-every-criterion-required {criteria are ANDed: one row passing all but one is left out; unread 0 is the chats with none} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice groups {Work}
        tags_roster bob@example.com name Bob groups {Work}
        tags_message bob@example.com
        tacky chats mute -acc $acc -jid alice@example.com
        set read [dict get [tacky tags set -name R -filter {unread 0 groups Work}] id]
        set all4 [dict get [tacky tags set -name A -filter {unread 1 groups Work kind chat jid bob@*}] id]
        set none [dict get [tacky tags set -name N -filter {unread 1 groups Work kind chat jid bob@* muted 1}] id]
        list [tags_match $read] [tags_match $all4] [tags_match $none]
    } -result {alice@example.com bob@example.com {}}

# Since 1.2.14: a chat marked unread (chatlist mark_unread) is one of the
# Unread tag's, as the hosts' own Unread filters count it, and none of an
# `unread 0` tag's.
test tags-match-unread-counts-a-chat-marked-unread {unread 1 holds for a chat marked unread with no unread message, unread 0 for neither} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice
        tags_roster bob@example.com name Bob
        tags_roster carol@example.com name Carol
        tags_message bob@example.com
        $::_client chatlist mark_unread -jid alice@example.com -on 1
        set read [dict get [tacky tags set -name R -filter {unread 0}] id]
        list [tags_match unread] [tags_match $read]
    } -result {{alice@example.com bob@example.com} carol@example.com}

test tags-match-over-two-accounts {match answers every signed-in account's rows, each with its account; accounts narrows to the ones named} \
    {*}$tags_env -body {
        set c2 [tags_second]
        tags_roster alice@example.com name Alice
        $c2 roster StoreItem [j item -jid dave@example.net -name Dave -subscription both]
        set second [dict get [tacky tags set -name S -filter [list accounts [list $acc2]]] id]
        list [lsort [lmap m [tacky tags match -id all] {list [dict get $m acc] [dict get $m jid]}]] \
            [lmap m [tacky tags match -id $second] {dict get $m jid}] \
            [lmap m [tacky tags match -id $second -acc $acc] {dict get $m jid}]
    } -result {{{other@example.net dave@example.net} {user@example.com alice@example.com}} dave@example.net {}}

test tags-local-change-after-a-future-stamp-stays-newer {a list from a device whose clock runs ahead is applied, and a change here afterwards still stamps past it} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set ts [expr {[clock microseconds] + 3600 * 1000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current [tags_from_other $other $ts {{tphone001 Ahead {}}}]
        tacky tags set -name Here -filter {}
        list [expr {[tacky setting get -key tags_ts] > $ts}] [llength [tag_ids]]
    } -result {1 5}

test tags-active-tag-removed-elsewhere-then-all-chosen {choosing all while the kept tag was removed on another device replaces it, so the tag's return does not put it back in front} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set base [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current [tags_from_other $other $base {{tphone001 Phone {}}}]
        tacky tags select -id tphone001
        ::drafts_h::event $::_client $acc $NS_TAGS current [tags_from_other $other [expr {$base + 1}] {} [dict create tphone001 [expr {$base + 1}]]]
        set fallback [tacky tags active]
        tacky tags select -id all
        ::drafts_h::event $::_client $acc $NS_TAGS current [tags_from_other $other [expr {$base + 2}] {{tphone001 Phone {}}}]
        list $fallback [tacky tags active] [lindex $::tag_events end 1]
    } -result {all all all}

test tags-malformed-remote-list-is-not-read {a signed, newer item whose text is no tags list, or no XML, is logged and changes nothing} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set mine [dict get [tacky tags set -name Mine -filter {}] id]
        set ::tag_events {}
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_raw_from_other $other $ts {<draft xmlns='https://ns.another.im/drafts/0'>hi</draft>}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_raw_from_other $other [incr ts] {<tags xmlns='https://ns.another.im/tags/0'><tag id='x' name=}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_raw_from_other $other [incr ts] {<tags xmlns='urn:other:0'/>}]
        list [expr {[tag_ids] eq [list all unread groupchats $mine]}] $::tag_events \
            [llength [lsearch -all -glob $::tags_log "pte_seal: a tags list on the server was not read: *"]]
    } -result {1 {} 3}

test tags-remote-list-junk-is-left-out {from another device: a tag with no id, no name, a built-in's id or an id seen before is left out; a value that is none of a known key's is dropped, an account that is no JID kept} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current [tags_raw_from_other $other $ts \
            "<tags xmlns='$NS_TAGS'>
               <tag name='NoId'/>
               <tag id='tnoname1' name='  '/>
               <tag id='all' name='Hijack'><unread>1</unread></tag>
               <tag id='tgood001' name='Good'><kind>room</kind><unread>maybe</unread><muted>yes</muted><account>bad jid</account><group> G </group><group>G</group></tag>
               <tag id='tgood001' name='Twice'/>
               <foo id='tother01' name='Not a tag'/>
             </tags>"]
        list [tag_ids] [dict get [tag_get all] name] [dict get [tag_get tgood001] name] \
            [dict get [tag_get tgood001] filter]
    } -result {{all unread groupchats tgood001} {All chats} Good {accounts {{bad jid}} groups G muted 1}}

test tags-large-remote-list-is-applied-whole {a list of many tags with long names from another own device is applied whole and published on as it came} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set tags {}
        for {set i 0} {$i < 200} {incr i} {
            lappend tags [list [format tbig%05d $i] [string repeat N 300]$i [list jid *@d$i.example]]
        }
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current [tags_from_other $other $ts $tags]
        list [llength [tag_ids]] [dict get [tag_get tbig00199] filter]
    } -result {203 {jid *@d199.example}}

test tags-applied-list-fans-out-without-ping-pong {a newer list read from one account's node goes to the other account's node, never back to its own; the echoes of either publish change nothing and publish nothing} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set c2 [tags_second]
        tags_up2 $c2
        $::_client conn clear
        $c2 conn clear
        set ::tag_events {}
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        set item [tags_from_other $other $ts {{tphone001 Phone {kind chat}}}]
        ::drafts_h::event $::_client $acc $NS_TAGS current $item
        ::drafts_h::settle $acc
        tags_settle2
        set first [list [tags_publishes $::_client] [tags_publishes $c2]]
        set stored2 [::tags_srv2 item $acc2 $NS_TAGS current]
        set opened [::drafts_h::open $NS_TAGS $stored2 [::drafts_h::self $c2]]
        # The server tells each account of its node's item: the one that
        # came in, and the one the fan-out put on the second.
        $::_client conn clear
        $c2 conn clear
        ::drafts_h::event $::_client $acc $NS_TAGS current $item
        ::drafts_h::event $c2 $acc2 $NS_TAGS current $stored2
        ::drafts_h::settle $acc
        tags_settle2
        list $first [expr {[::drafts_h::stamp $stored2] == $ts}] [string match "*tphone001*Phone*" $opened] \
            [tags_publishes $::_client] [tags_publishes $c2] [llength $::tag_events] \
            [expr {[tacky tags applyRemote $ts [lindex [tacky tags snapshot] 1] {}]}]
    } -result {{0 1} 1 1 0 0 1 0}

test tags-two-accounts-one-without-an-identity {a change is published sealed on the account with an OMEMO identity; the one without publishes nothing, says so once, and fails nothing} \
    {*}$tags_env -body {
        ::drafts_h::up $::_client $acc laptop
        set c2 [tags_second]
        tags_up_bare $c2 $acc2
        $::_client conn clear
        $c2 conn clear
        tacky tags set -name A -filter {}
        tacky tags set -name B -filter {}
        ::drafts_h::settle $acc
        update
        list [tags_publishes $::_client] [tags_publishes $c2] \
            [expr {[tags_stored] ne ""}] [llength [tag_ids]] \
            [llength [lsearch -all -glob $::tags_log "pte_seal: tags stay on this device: no OMEMO identity*"]]
    } -result {2 0 1 5 1}

test tags-account-removed-mid-sync {an account removed while its node read is still out leaves the module: later changes and remote lists go to the remaining account alone, without an error} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set c2 [tags_second]
        # Its session up and the node asked for, never answered.
        $c2 conn configure -bound-jid $acc2/desk
        $c2 conn fire_ready 0
        update
        set before [llength [tags_agents]]
        tacky account remove -acc $acc2
        set after [llength [tags_agents]]
        $::_client conn clear
        tacky tags set -name A -filter {}
        set ts [expr {[clock seconds] * 1000000 + 60000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current [tags_from_other $other $ts {{tphone001 Phone {}}}]
        ::drafts_h::settle $acc
        # A's change, then the merge the node's list lacks (A beside Phone).
        list $before $after [tags_publishes $::_client] [llength [tag_ids]] [lindex [tag_ids] end] \
            [llength [lsearch -all -glob $::tags_log "*invalid command*"]]
    } -result {2 1 2 5 tphone001 0}

# -- chosen chats: included and excluded (Telegram's folder editor) -------------

test tags-chats-and-exclude-are-kept-canonical {chats and exclude are lists of bare JIDs, lowercased, a room's ?join and a resource taken off, trimmed and unique} \
    {*}$tags_env -body {
        set t [tacky tags set -name X -filter {chats {" Alice@Example.com/phone " alice@example.com room@muc.example.com?join ""} \
            exclude {Bob@Example.org}}]
        dict get $t filter
    } -result {chats {alice@example.com room@muc.example.com} exclude bob@example.org}

test tags-match-chosen-chats-alone {a tag of chosen chats and no selector shows those chats alone, a room by its bare JID; with no chats and no selector it is every chat} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice
        tags_roster bob@example.org name Bob
        tags_bookmark room@muc.example.com
        set two [dict get [tacky tags set -name T -filter {chats {Bob@example.org room@muc.example.com}}] id]
        set gone [dict get [tacky tags set -name G -filter {chats {nobody@example.com}}] id]
        list [tags_match $two] [tags_match $gone]
    } -result {{bob@example.org room@muc.example.com?join} {}}

test tags-match-chosen-chats-beside-selectors {a chosen chat is shown beside the chats the selectors pick, though it fits none of them} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice
        tags_roster bob@example.org name Bob
        tags_bookmark room@muc.example.com
        set id [dict get [tacky tags set -name R -filter {kind muc chats {alice@example.com}}] id]
        tags_match $id
    } -result {alice@example.com room@muc.example.com?join}

test tags-match-exclude-wins {an excluded chat is never shown, whether the selectors pick it or it is chosen; unread and muted leave out a chosen chat too} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice
        tags_roster bob@example.org name Bob
        tags_roster carol@example.com name Carol
        tags_message carol@example.com
        tacky chats mute -acc $acc -jid bob@example.org
        set privates [dict get [tacky tags set -name P -filter {kind chat exclude {alice@example.com}}] id]
        set both [dict get [tacky tags set -name B -filter {chats {alice@example.com} exclude {alice@example.com}}] id]
        set loud [dict get [tacky tags set -name L -filter {chats {alice@example.com bob@example.org} muted 0}] id]
        set unread [dict get [tacky tags set -name U -filter {chats {alice@example.com carol@example.com} unread 1}] id]
        set notThem [dict get [tacky tags set -name N -filter {exclude {bob@example.org}}] id]
        list [tags_match $privates] [tags_match $both] [tags_match $loud] [tags_match $unread] [tags_match $notThem]
    } -result {{bob@example.org carol@example.com} {} alice@example.com carol@example.com {alice@example.com carol@example.com}}

test tags-chosen-chats-round-trip {chats and exclude are written one <chat/> and <exclude/> per JID, read back so by a fresh module and from another device} \
    {*}$tags_env -body {
        tacky tags set -name C -filter {chats {a@example.com b@example.com} exclude {c@example.com}}
        set xml [tacky setting get -key tags_custom]
        tacky_tags fresh -owner tacky
        set filter [dict get [lindex [fresh list] end] filter]
        fresh destroy
        list [regexp {<chat>a@example.com</chat><chat>b@example.com</chat><exclude>c@example.com</exclude>} $xml] $filter
    } -result {1 {chats {a@example.com b@example.com} exclude c@example.com}}

# -- the account a chosen chat was picked on (since 1.3.0) --------------------

test tags-pick-accounts-are-kept-canonical {chat_accounts and exclude_accounts are {chat: accounts}, chats and accounts bare and lowercased; a chat with no account left is on every account} \
    {*}$tags_env -body {
        set t [tacky tags set -name X -filter [list \
            chats {alice@example.com bob@example.org room@muc.example.com} \
            chat_accounts [list Alice@Example.com/phone [list User@Example.com/desk user@example.com Other@example.net] \
                room@muc.example.com?join [list $acc] bob@example.org {}] \
            exclude {carol@example.com} exclude_accounts [list carol@example.com [list $acc2]]]]
        dict get $t filter
    } -result {chat_accounts {alice@example.com {user@example.com other@example.net} room@muc.example.com user@example.com} chats {alice@example.com bob@example.org room@muc.example.com} exclude carol@example.com exclude_accounts {carol@example.com other@example.net}}

test tags-pick-accounts-refused-when-wrong {strict set refuses an account list that is no dict or names a chat its list does not list} \
    {*}$tags_env -body {
        list [catch {tacky tags set -name X -filter {chats {a@example.com} chat_accounts {a@example.com}}} e1] $e1 \
            [catch {tacky tags set -name X -filter {chats {a@example.com} chat_accounts {b@example.com user@example.com}}} e2] $e2 \
            [catch {tacky tags set -name X -filter {exclude_accounts {b@example.com user@example.com}}} e3] $e3 \
            [tag_ids]
    } -result {1 {tags set: chat_accounts must be a dict of chat to accounts} 1 {tags set: chat_accounts names b@example.com, which chats does not list} 1 {tags set: exclude_accounts names b@example.com, which exclude does not list} {all unread groupchats}}

test tags-match-pick-accounts {a chosen or excluded chat with accounts holds only on those accounts' rows; without, on every account} \
    {*}$tags_env -body {
        set row [dict create jid alice@example.com kind chat unread 0]
        set room [dict create jid room@muc.example.com?join kind muc unread 0]
        set chosen [list chats {alice@example.com room@muc.example.com} \
            chat_accounts [list alice@example.com [list $acc]]]
        set besides [list kind muc chats {alice@example.com} chat_accounts [list alice@example.com [list $acc2]]]
        set excluded [list exclude {room@muc.example.com} exclude_accounts [list room@muc.example.com [list $acc2]]]
        list \
            [::tacky_tags::Matches $chosen $acc $row] [::tacky_tags::Matches $chosen USER@example.com/x $row] \
            [::tacky_tags::Matches $chosen $acc2 $row] \
            [::tacky_tags::Matches $chosen $acc $room] [::tacky_tags::Matches $chosen $acc2 $room] \
            [::tacky_tags::Matches $besides $acc $row] [::tacky_tags::Matches $besides $acc2 $row] \
            [::tacky_tags::Matches $besides $acc $room] \
            [::tacky_tags::Matches $excluded $acc $room] [::tacky_tags::Matches $excluded $acc2 $room]
    } -result {1 1 0 1 1 0 1 1 1 0}

test tags-match-pick-accounts-over-two-accounts {match: a chat chosen on one account is shown on that account's row alone, the same JID on the other account not} \
    {*}$tags_env -body {
        set c2 [tags_second]
        tags_roster alice@example.com name Alice
        $c2 roster StoreItem [j item -jid alice@example.com -name Alice -subscription both]
        set id [dict get [tacky tags set -name A -filter [list chats {alice@example.com} \
            chat_accounts [list alice@example.com [list $acc2]]]] id]
        set any [dict get [tacky tags set -name B -filter {chats {alice@example.com}}] id]
        list [lmap m [tacky tags match -id $id] {list [dict get $m acc] [dict get $m jid]}] \
            [lsort [lmap m [tacky tags match -id $any] {dict get $m acc}]]
    } -result {{{other@example.net alice@example.com}} {other@example.net user@example.com}}

test tags-pick-accounts-round-trip {a chat with accounts is one <chat acc=''/> per account, read back so by a fresh module; a chat also written without acc is on every account; an older list reads as before} \
    {*}$tags_env -body {
        tacky tags set -name C -filter [list chats {a@example.com b@example.com} \
            chat_accounts [list a@example.com [list $acc $acc2]] \
            exclude {c@example.com} exclude_accounts [list c@example.com [list $acc]]]
        set xml [tacky setting get -key tags_custom]
        tacky_tags fresh -owner tacky
        set filter [dict get [lindex [fresh list] end] filter]
        set mixed [fresh Parse {<tags xmlns='https://ns.another.im/tags/0'><tag id='t00000001' name='M'><chat acc='Me@x.example'>D@x.example</chat><chat>d@x.example</chat><chat acc='me@x.example'>e@x.example</chat><exclude acc='y@x.example'>f@x.example</exclude></tag></tags>}]
        fresh destroy
        list [regexp {<chat acc=.user@example.com.>a@example.com</chat><chat acc=.other@example.net.>a@example.com</chat><chat>b@example.com</chat><exclude acc=.user@example.com.>c@example.com</exclude>} $xml] \
            $filter [dict get [lindex $mixed 0] filter]
    } -result {1 {chat_accounts {a@example.com {user@example.com other@example.net}} chats {a@example.com b@example.com} exclude c@example.com exclude_accounts {c@example.com user@example.com}} {chat_accounts {e@x.example me@x.example} chats {d@x.example e@x.example} exclude f@x.example exclude_accounts {f@x.example y@x.example}}}

# -- bot and channel: People, Bots, Groups, Channels (since 1.2.0-beta5) -------

# Mark a contact as a bot and a room as a channel the way caps.tcl and
# muc.tcl keep them (the account's store), so the rows carry the flags.
proc tags_bot {bare} {
    [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
        [$::_client account_id] caps_bot [list $bare] 1]]
}
proc tags_room_kind {room kind} {
    [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
        [$::_client account_id] muc_kind [list $room] $kind]]
}

test tags-set-bot-and-channel-are-booleans {bot and channel are kept as 0 and 1 like unread, and a value that is no boolean is refused} \
    {*}$tags_env -body {
        set t [tacky tags set -name X -filter {kind chat bot false channel yes}]
        list [dict get $t filter] \
            [catch {tacky tags set -name X -filter {bot maybe}} e1] $e1 \
            [catch {tacky tags set -name X -filter {channel 2x}} e2] $e2
    } -result {{bot 0 channel 1 kind chat} 1 {tags set: bot must be a boolean, got "maybe"} 1 {tags set: channel must be a boolean, got "2x"}}

test tags-match-people-bots-groups-channels {the editor's four kinds: People {kind chat bot 0}, Bots {kind chat bot 1}, Groups {kind muc channel 0}, Channels {kind muc channel 1}; a row without the flag is neither} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice
        tags_roster weather@gw.example.com name Weather
        tags_bot weather@gw.example.com
        tags_bookmark news@gw.example.com
        tags_bookmark chat@gw.example.com
        tags_bookmark plain@muc.example.com
        tags_room_kind news@gw.example.com channel
        tags_room_kind chat@gw.example.com supergroup
        set people [dict get [tacky tags set -name People -filter {kind chat bot 0}] id]
        set bots [dict get [tacky tags set -name Bots -filter {kind chat bot 1}] id]
        set groups [dict get [tacky tags set -name Groups -filter {kind muc channel 0}] id]
        set channels [dict get [tacky tags set -name Channels -filter {kind muc channel 1}] id]
        set rows [dict create jid a@example.com kind chat unread 0]
        list [tags_match $people] [tags_match $bots] [tags_match $groups] [tags_match $channels] \
            [::tacky_tags::Matches {bot 0 channel 0} $::acc $rows] \
            [::tacky_tags::Matches {bot 1} $::acc $rows]
    } -result {alice@example.com weather@gw.example.com {chat@gw.example.com?join plain@muc.example.com?join} news@gw.example.com?join 1 0}

test tags-match-bot-and-channel-are-selectors {bot and channel pick chats like kind: a chosen chat is shown whatever they say, and with them a tag of chosen chats is not those alone} \
    {*}$tags_env -body {
        tags_roster alice@example.com name Alice
        tags_roster weather@gw.example.com name Weather
        tags_bot weather@gw.example.com
        tags_bookmark news@gw.example.com
        tags_room_kind news@gw.example.com channel
        set bots [dict get [tacky tags set -name B -filter {bot 1 chats {alice@example.com}}] id]
        set notChannels [dict get [tacky tags set -name N -filter {channel 0 chats {news@gw.example.com}}] id]
        list [tags_match $bots] [tags_match $notChannels]
    } -result {{alice@example.com weather@gw.example.com} {alice@example.com news@gw.example.com?join weather@gw.example.com}}

test tags-bot-and-channel-on-the-wire {bot and channel go in the synced list as <bot/> and <channel/> with 0 or 1, are read back by a fresh module, and from another device a value that is no boolean is dropped} \
    {*}$tags_env -body {
        tacky tags set -name B -filter {kind chat bot 1}
        tacky tags set -name G -filter {kind muc channel 0}
        set xml [tacky setting get -key tags_custom]
        tacky_tags fresh -owner tacky
        set filters [lmap t [lrange [fresh list] end-1 end] {dict get $t filter}]
        set junk [fresh Parse {<tags xmlns='https://ns.another.im/tags/0'><tag id='t00000001' name='J'><bot>perhaps</bot><channel>1</channel></tag></tags>}]
        fresh destroy
        list [regexp {<bot>1</bot><kind>chat</kind>} $xml] [regexp {<channel>0</channel><kind>muc</kind>} $xml] \
            $filters [dict get [lindex $junk 0] filter]
    } -result {1 1 {{bot 1 kind chat} {channel 0 kind muc}} {channel 1}}

# -- the order of the custom tags ---------------------------------------------

test tags-order-moves-custom-tags {order puts the named custom tags first in the order given, the rest after as they were; says so and keeps it across a restart} \
    {*}$tags_env -body {
        set a [dict get [tacky tags set -name A -filter {}] id]
        set b [dict get [tacky tags set -name B -filter {}] id]
        set c [dict get [tacky tags set -name C -filter {}] id]
        set ::tag_events {}
        set got [lmap t [tacky tags order -ids [list $c $a]] {dict get $t name}]
        tacky_tags fresh -owner tacky
        set kept [lmap t [fresh list] {dict get $t name}]
        fresh destroy
        list $got $kept [llength $::tag_events]
    } -result {{{All chats} Unread {Group chats} C A B} {{All chats} Unread {Group chats} C A B} 1}

test tags-order-refuses-what-it-cannot-move {a built-in or an unknown id is refused and nothing moves; the same order again announces nothing} \
    {*}$tags_env -body {
        set a [dict get [tacky tags set -name A -filter {}] id]
        set b [dict get [tacky tags set -name B -filter {}] id]
        set ::tag_events {}
        list [catch {tacky tags order -ids [list all $a]} e1] $e1 \
            [catch {tacky tags order -ids [list $b tnothere]} e2] $e2 \
            [catch {tacky tags order} e3] $e3 \
            [lmap t [tacky tags order -ids [list $a $b]] {dict get $t name}] [llength $::tag_events]
    } -result {1 {a built-in tag cannot be moved: all} 1 {no such tag: tnothere} 1 {tags order needs -ids} {{All chats} Unread {Group chats} A B} 0}

# -- workspaces (since 1.3.0-rc1) ---------------------------------------------

test tags-ws-keys-kept-canonical {the workspace keys are kept canonical: symbol, colour and notify as given, the lists lowercased and unique, a domain without its @} \
    {*}$tags_env -body {
        dict get [tacky tags set -name W -filter [list symbol " ♥ " color Teal notify mentions \
            skip_accounts {Bob@Work.example bob@work.example} types {People groups people} \
            skip_types {bots} domains {@Corp.example *.corp.example} skip_domains {gw.example}]] filter
    } -result {color teal domains {corp.example *.corp.example} notify mentions skip_accounts bob@work.example skip_domains gw.example skip_types bots symbol ♥ types {people groups}}

test tags-ws-keys-refused-when-wrong {strict set refuses a kind, colour, notification, domain or symbol it does not know} \
    {*}$tags_env -body {
        lmap f {{types {people gateways}} {color mauve} {notify loud} {domains {a@b.example}} {symbol {two words}}} {
            list [catch {tacky tags set -name X -filter $f} e] $e
        }
    } -result {{1 {tags set: types takes people, bots, groups, channels, rooms, secret, got "gateways"}} {1 {tags set: color takes blue, green, teal, purple, pink, red, orange, grey, got "mauve"}} {1 {tags set: notify takes all, mentions, none, got "loud"}} {1 {tags set: domains takes domains, got "a@b.example"}} {1 {tags set: symbol must be one glyph, got "two words"}}}

test tags-ws-appearance-kept {a workspace's appearance (since 1.3.0): theme, accent, shape and wallpaper kept canonical, an image wallpaper by its aesgcm:// URL; none of them a criterion} \
    {*}$tags_env -body {
        set url aesgcm://storage.example.com/f/1/w.jpg#[string repeat ab 12][string repeat cd 32]
        set f [dict get [tacky tags set -name W -filter [list theme Dark accent #C9A0DC shape Rounded \
            wallpaper "image $url" chats {a@x.example}]] filter]
        list [dict get $f theme] [dict get $f accent] [dict get $f shape] \
            [expr {[dict get $f wallpaper] eq "image $url"}] \
            [dict get [tacky tags set -name V -filter {wallpaper plain theme auto}] filter]
    } -result {dark #c9a0dc rounded 1 {theme auto wallpaper plain}}

test tags-ws-appearance-refused-when-wrong {strict set refuses a theme, accent, shape or wallpaper it does not know, a picture that is no aesgcm:// URL among them} \
    {*}$tags_env -body {
        lmap f {{theme sepia} {accent red} {shape hexagon} {wallpaper tiles} {wallpaper {image https://x.example/w.jpg}}} {
            catch {tacky tags set -name X -filter $f}
        }
    } -result {1 1 1 1 1}

test tags-ws-appearance-from-another-device {the appearance comes with another device's newer list; a value out of its set is left out, the rest kept} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set ts [expr {[clock microseconds] + 5000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other $ts {{tphone002 Home {theme light accent #80cbc4 shape square wallpaper tiles}}}]
        dict get [tag_get tphone002] filter
    } -result {accent #80cbc4 shape square theme light}

test tags-ws-chat-type {ChatType: secret, rooms, channels, groups, bots, people} \
    {*}$tags_env -body {
        lmap e {
            {jid a@x kind secret} {jid a@x/e2e-1 kind mtproto} {jid r.dev@m2 kind muc mux_room r@m2}
            {jid c@x kind muc channel 1} {jid g@x kind muc} {jid g@x?join kind mix}
            {jid b@x kind chat bot 1} {jid p@x kind chat} {jid p@x}
        } { ::tacky_tags::ChatType $e }
    } -result {secret secret rooms channels groups groups bots people people}

test tags-ws-match-precedence {an account left out or not taken first, then a chat left out by hand, then one added by hand, then kinds and domains} \
    {*}$tags_env -body {
        set f [list accounts [list $acc] exclude {left@corp.example} chats {bot@gw.example} \
            types {people} skip_types {bots} domains {corp.example} skip_domains {spam.corp.example}]
        set skip [list skip_accounts [list $acc] chats {bot@gw.example}]
        set rows {
            {jid alice@corp.example kind chat}
            {jid left@corp.example kind chat}
            {jid bot@gw.example kind chat bot 1}
            {jid bot2@corp.example kind chat bot 1}
            {jid eve@other.example kind chat}
            {jid room@corp.example?join kind muc}
            {jid x@spam.corp.example kind chat}
        }
        list [lmap r $rows {::tacky_tags::Matches $f $acc $r}] \
            [::tacky_tags::Matches $f $acc2 {jid alice@corp.example kind chat}] \
            [::tacky_tags::Matches $skip $acc {jid bot@gw.example kind chat}] \
            [::tacky_tags::Matches $skip $acc2 {jid bot@gw.example kind chat}]
    } -result {{1 0 1 0 0 0 0} 0 0 1}

test tags-ws-match-domains-and-types {a domain takes its subdomains with *.; several kinds are any of them; types is a selector, so chats added by hand show beside it} \
    {*}$tags_env -body {
        set sub {domains {*.corp.example}}
        set two {types {groups channels}}
        set beside {types {groups} chats {alice@x.example}}
        list [lmap j {corp.example a@corp.example a@eu.corp.example a@notcorp.example} {::tacky_tags::Matches $sub $acc [list jid $j kind chat]}] \
            [lmap e {{jid g@x kind muc} {jid c@x kind muc channel 1} {jid p@x kind chat}} {::tacky_tags::Matches $two $acc $e}] \
            [lmap e {{jid alice@x.example kind chat} {jid g@x kind muc} {jid bob@x kind chat}} {::tacky_tags::Matches $beside $acc $e}]
    } -result {{1 1 1 0} {1 1 0} {1 1 0}}

# An older version's own workspace (`auto` room or account, made by its
# `ensure` before 1.3.0-rc7) arriving with that device's newer list: the
# list here with the tag added. Answers its id.
proc ws_plant_auto {key name {children ""}} {
    set id t[string range [::sha1::sha1 -hex $key] 0 7]
    set ts [expr {[tacky tags ts] + 10}]
    set xml [lindex [tacky tags snapshot] 1]
    set tag "<tag id='$id' name='$name' ts='$ts'><auto>$key</auto>$children</tag>"
    if {[string match */> $xml] && ![string match *</tags> $xml]} {
        set xml "[string range $xml 0 end-2]>$tag</tags>"
    } else {
        set xml "[string range $xml 0 end-7]$tag</tags>"
    }
    tacky tags applyRemote $ts $xml ""
    return $id
}

test tags-ws-set-keeps-auto {an older version's auto workspace keeps its auto through set, which ignores one from the host; no verb makes or dismisses one any more} \
    {*}$tags_env -body {
        set id [ws_plant_auto "account $acc" user "<account>$acc</account>"]
        set edited [tacky tags set -id $id -name Mine -filter {symbol ★ auto {account forged@x.example}}]
        list [expr {$id eq "t[string range [::sha1::sha1 -hex {account user@example.com}] 0 7]"}] \
            [dict get $edited filter] \
            [catch {tacky tags ensure -auto "account $acc" -name n}] [catch {tacky workspaces ensure -auto "account $acc" -name n}] \
            [catch {tacky tags dismiss -auto "account $acc"}] [catch {tacky workspaces dismiss -auto "account $acc"}] \
            [catch {tacky workspaces auto -rooms 1}]
    } -result {1 {symbol ★ auto {account user@example.com}} 1 1 1 1 1}

test tags-ws-removed-auto-is-gone {an older version's auto workspace removed is gone, stamped, with -gone 0 too: an older device does not make it again} \
    {*}$tags_env -body {
        set a [ws_plant_auto "account $acc" a "<account>$acc</account>"]
        set r [ws_plant_auto "room $acc room@mux.example" R "<account>$acc</account><chat>room@mux.example</chat>"]
        tacky tags remove -id $a
        tacky tags remove -id $r -gone 0
        set xml [lindex [tacky tags snapshot] 1]
        list [regexp "<gone ts=.\[0-9\]+.>account $acc</gone>" $xml] [regexp "<gone ts=.\[0-9\]+.>room $acc room@mux.example</gone>" $xml]
    } -result {1 1}

test tags-ws-on-the-wire {the workspace lists go as one element each, values between spaces, the deleted auto keys as <gone/> beside the tags; a fresh module reads both back} \
    {*}$tags_env -body {
        tacky tags set -name W -filter {types {people bots} skip_accounts {a@x.example b@x.example} symbol ⚙ color orange}
        tacky tags remove -id [ws_plant_auto "account $acc" a]
        set xml [tacky setting get -key tags_custom]
        tacky_tags fresh -owner tacky
        set filter [dict get [lindex [fresh list] end] filter]
        set gone [fresh ParseGone $xml]
        fresh destroy
        list [regexp {<gone ts=.[0-9]+.>account user@example.com</gone>} $xml] [regexp {<types>people bots</types>} $xml] \
            [regexp {<skip_accounts>a@x.example b@x.example</skip_accounts>} $xml] $filter $gone
    } -result {1 1 1 {color orange skip_accounts {a@x.example b@x.example} symbol ⚙ types {people bots}} {{account user@example.com}}}

test tags-ws-remote-gone-kept-from-both {a newer list from another device replaces the tags but the deleted auto keys of both sides are kept (an older device drops them)} \
    {*}$tags_env -body {
        tacky tags remove -id [ws_plant_auto "account $acc" a]
        tacky_tags fresh -owner tacky
        set ts [expr {[fresh ts] + 10}]
        fresh applyRemote $ts {<tags xmlns='https://ns.another.im/tags/0'><gone>room user@example.com r@m.example</gone><tag id='t00000001' name='T'/></tags>} ""
        set names [lmap t [fresh list] {dict get $t name}]
        set gone [fresh ParseGone [lindex [fresh snapshot] 1]]
        fresh destroy
        list $names $gone
    } -result {{{All chats} Unread {Group chats} T} {{account user@example.com} {room user@example.com r@m.example}}}

test tags-ws-notify-and-rules-from-another-device {a workspace's notification setting, symbol, colour and rules changed on another own device reach this one with its newer list, and a notify change there moves this one's too} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set ts [expr {[clock microseconds] + 5000000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other $ts {{tphone001 Work {notify mentions symbol ⚙ color orange types {people groups} skip_domains gw.example}}}]
        set first [dict get [tag_get tphone001] filter]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other [expr {$ts + 1000}] {{tphone001 Work {notify none symbol ⚙ color orange types {people groups} skip_domains gw.example}}}]
        list $first [dict get [tag_get tphone001] filter notify]
    } -result {{color orange notify mentions skip_domains gw.example symbol ⚙ types {people groups}} none}

test tags-ws-workspaces-module-is-the-same-list {module workspaces (since 1.3.0-rc1, the successor of the deprecated tags) answers on the same list: made there, listed by tags; told as workspaces <Changed>} \
    {*}$tags_env -body {
        set ::ws_events 0
        tacky listen workspaces <Changed> {apply {{ev} {incr ::ws_events}}}
        set id [dict get [tacky workspaces set -name Work -filter {notify none}] id]
        tacky workspaces set -id $id -name Work2 -filter {notify none}
        list [expr {[dict get [tag_get $id] filter notify] eq "none"}] \
            [expr {[lmap t [tacky workspaces list] {dict get $t id}] eq [tag_ids]}] \
            [expr {$::ws_events >= 2}]
    } -result {1 1 1}

# -- a workspace's pins (since 1.3.0-rc1) -------------------------------------

# The jids of a pins list.
proc tags_pin_jids {pins} { lmap p $pins {dict get $p jid} }

test tags-ws-pins-per-workspace {pin, unpin and move change one workspace's pins alone: another workspace and the account's own list (chatlist pinned) stay as they were} \
    {*}$tags_env -body {
        tags_roster alice@example.com
        tags_roster bob@example.com
        tags_roster carol@example.com
        set a [dict get [tacky workspaces set -name A -filter {}] id]
        set b [dict get [tacky workspaces set -name B -filter {}] id]
        tacky workspaces pin -id $a -acc $acc -jid alice@example.com
        tacky workspaces pin -id $a -acc $acc -jid Bob@Example.com
        tacky workspaces pin -id $a -acc $acc -jid carol@example.com
        set again [tacky workspaces pin -id $a -acc $acc -jid alice@example.com]
        set moved [tacky workspaces move -id $a -acc $acc -jid carol@example.com -place 1]
        set ends [tacky workspaces move -id $a -acc $acc -jid carol@example.com -place 99]
        set ::tag_events {}
        set off [tacky workspaces unpin -id $a -acc $acc -jid alice@example.com]
        set none [tacky workspaces unpin -id $a -acc $acc -jid nobody@example.com]
        list [tags_pin_jids $again] [tags_pin_jids $moved] [tags_pin_jids $ends] [tags_pin_jids $off] \
            [llength $::tag_events] [expr {$none eq $off}] \
            [dict get [tag_get $a] filter pins] [dict exists [tag_get $b] filter pins] \
            [$::_client chatlist Pins]
    } -result {{alice@example.com bob@example.com carol@example.com} {carol@example.com alice@example.com bob@example.com} {alice@example.com bob@example.com carol@example.com} {bob@example.com carol@example.com} 1 1 {{acc user@example.com jid bob@example.com} {acc user@example.com jid carol@example.com}} 0 {}}

test tags-ws-pins-from-the-account-list {a workspace with no pins of its own takes the account list's pins of the chats it shows, in their order, at its first change; another workspace keeps showing the account list's, which is not written} \
    {*}$tags_env -body {
        tags_roster alice@example.com
        tags_roster bob@example.com
        tags_roster carol@example.org
        $::_client chatlist pin -jid carol@example.org
        $::_client chatlist pin -jid alice@example.com
        $::_client chatlist pin -jid bob@example.com
        set com [dict get [tacky workspaces set -name Com -filter {domains {example.com}}] id]
        set all [dict get [tacky workspaces set -name All -filter {}] id]
        set same [tacky workspaces pin -id $all -acc $acc -jid bob@example.com]
        set after [tacky workspaces unpin -id $com -acc $acc -jid bob@example.com]
        list [tags_pin_jids $same] [dict exists [tag_get $all] filter pins] [tags_pin_jids $after] \
            [tags_pin_jids [dict get [tag_get $com] filter pins]] [$::_client chatlist Pins]
    } -result {{carol@example.org alice@example.com bob@example.com} 0 alice@example.com alice@example.com {carol@example.org alice@example.com bob@example.com}}

test tags-ws-pins-kept-through-set {set ignores pins from the host and keeps the workspace's own; a new one takes none from the host} \
    {*}$tags_env -body {
        set a [dict get [tacky workspaces set -name A -filter {}] id]
        tacky workspaces pin -id $a -acc $acc -jid alice@example.com
        set edited [tacky workspaces set -id $a -name A2 -filter [list symbol ★ pins [list [list acc $acc jid forged@example.com]]]]
        set e [dict get [tacky workspaces set -name B -filter [list pins [list [list acc $acc jid forged@example.com]]]] id]
        list [tags_pin_jids [dict get $edited filter pins]] [dict exists [tag_get $e] filter pins]
    } -result {alice@example.com 0}

test tags-ws-pins-refused {pins of a built-in, of no tag, without an account or a chat JID, a move of a chat not pinned or without a place are refused} \
    {*}$tags_env -body {
        set a [dict get [tacky workspaces set -name A -filter {}] id]
        lmap args [list [list -id all -acc $acc -jid a@x.example] [list -id tnothere -acc $acc -jid a@x.example] \
            [list -id $a -jid a@x.example] [list -id $a -acc $acc -jid urn:xmpp:x] [list -id $a -acc $acc -jid a@x.example -move 1] \
            [list -id $a -acc $acc -jid a@x.example -place x]] {
            set verb [expr {[dict exists $args -move] || [dict exists $args -place] ? "move" : "pin"}]
            if {[dict exists $args -move]} { dict set args -place [dict get $args -move]; dict unset args -move }
            list [catch {tacky workspaces $verb {*}$args} e] $e
        }
    } -result {{1 {a built-in tag has no pins: all}} {1 {no such tag: tnothere}} {1 {workspaces pin needs -acc}} {1 {workspaces pin: no chat JID: urn:xmpp:x}} {1 {not pinned in t*: a@x.example}} {1 {workspaces move needs -place, an integer}}} -match glob

test tags-ws-pins-on-the-wire {a workspace's pins go as one <pins/> element, ACC/CHAT between spaces, a nick's blanks and % percent-encoded; an emptied list stays an empty <pins/>; a fresh module reads both back} \
    {*}$tags_env -body {
        set a [dict get [tacky workspaces set -name A -filter {}] id]
        set b [dict get [tacky workspaces set -name B -filter {}] id]
        tacky workspaces pin -id $a -acc $acc -jid room@muc.example?join
        tacky workspaces pin -id $a -acc $acc -jid {room@muc.example/Big 100% Nick}
        tacky workspaces pin -id $b -acc $acc -jid bob@example.com
        tacky workspaces unpin -id $b -acc $acc -jid bob@example.com
        set xml [tacky setting get -key tags_custom]
        tacky_tags fresh -owner tacky
        set back [lmap t [lrange [fresh list] end-1 end] {dict get $t filter}]
        fresh destroy
        list [regexp {<pins>user@example.com/room@muc.example\?join user@example.com/room@muc.example/Big%20100%25%20Nick</pins>} $xml] \
            [regexp {<pins */>|<pins></pins>} $xml] $back
    } -result {1 1 {{pins {{acc user@example.com jid room@muc.example?join} {acc user@example.com jid {room@muc.example/Big 100% Nick}}}} {pins {}}}}

test tags-ws-pins-older-device-keeps-them {a list from a version before 1.3.0-rc1 that kept <pins/> as an unknown key's text is read back as the workspace's pins; a word without an account is left out} \
    {*}$tags_env -body {
        tacky_tags fresh -owner tacky
        fresh applyRemote [expr {[fresh ts] + 10}] {<tags xmlns='https://ns.another.im/tags/0'><tag id='t00000002' name='W'><pins>me@x.example/a@y.example nobody me@x.example/r@m.example?join</pins></tag></tags>} ""
        set f [dict get [lindex [fresh list] end] filter]
        fresh destroy
        set f
    } -result {pins {{acc me@x.example jid a@y.example} {acc me@x.example jid r@m.example?join}}}

# -- a workspace's category rules (since 1.3.0-rc4) ----------------------------

set DESK desk@mux.example.com

test tags-cat-rules-kept-canonical {room_categories is kept one rule per account and room, the JIDs bare and lowercased, the headings trimmed and unique in the order given} \
    {*}$tags_env -body {
        set t [tacky workspaces set -name Desk -filter [list room_categories [list \
            [list acc USER@example.com/res room Desk@MUX.example.com categories {New { In progress } New}] \
            [list acc $acc room $DESK categories {Waiting}]]]]
        dict get $t filter
    } -result {room_categories {{acc user@example.com room desk@mux.example.com categories {New {In progress} Waiting}}}}

test tags-cat-rules-refused-when-wrong {strict set refuses a rule that is no dict, names no account or room, or no heading} \
    {*}$tags_env -body {
        lmap rules [list {notadict} [list [list room $DESK categories New]] \
            [list [list acc $acc room $DESK categories {}]] [list [list acc $acc room {} categories New]]] {
            list [catch {tacky workspaces set -name D -filter [list room_categories $rules]} e] $e
        }
    } -result {{1 {tags set: a room_categories rule is {acc A room R categories {C ..}}}} {1 {tags set: a room_categories rule is {acc A room R categories {C ..}}}} {1 {tags set: a room_categories rule needs an account, a room and a heading}} {1 {tags set: a room_categories rule needs an account, a room and a heading}}}

test tags-cat-match {a channel of the rule's room on its account under one of its headings is shown as a chosen chat; another heading, none, another room or account is not; a workspace of rules alone shows nothing else; exclude, unread and muted still hold; a selector beside the rules adds its chats} \
    {*}$tags_env -body {
        set rules [list [list acc $acc room $DESK categories {New {In progress}}]]
        set f [list room_categories $rules]
        set rows [list \
            [list jid t1@mux.example.com?join kind muc mux_room $DESK mux_category New] \
            [list jid t2@mux.example.com?join kind muc mux_room $DESK mux_category {In progress}] \
            [list jid t3@mux.example.com?join kind muc mux_room $DESK mux_category Archive] \
            [list jid t4@mux.example.com?join kind muc mux_room $DESK mux_category ""] \
            [list jid t5@mux.example.com?join kind muc mux_room $DESK] \
            [list jid $DESK?join kind muc mux_room $DESK mux_category Text] \
            [list jid o1@mux.example.com?join kind muc mux_room other@mux.example.com mux_category New] \
            {jid alice@example.com kind chat}]
        set excl [list room_categories $rules exclude {t1@mux.example.com}]
        set unread [list room_categories $rules unread 1]
        set beside [list room_categories $rules types {people}]
        list [lmap r $rows {::tacky_tags::Matches $f $acc $r}] \
            [::tacky_tags::Matches $f $acc2 [lindex $rows 0]] \
            [::tacky_tags::Matches $excl $acc [lindex $rows 0]] \
            [::tacky_tags::Matches $unread $acc [dict merge [lindex $rows 0] {unread 0}]] \
            [::tacky_tags::Matches $unread $acc [dict merge [lindex $rows 0] {unread 2}]] \
            [lmap r [lrange $rows 0 end] {::tacky_tags::Matches $beside $acc $r}]
    } -result {{1 1 0 0 0 0 0 0} 0 0 0 1 {1 1 0 0 0 0 0 1}}

test tags-cat-on-the-wire {the rules go as one <room_categories/> element, ACC/ROOM/HEADING between spaces, a heading's blanks and % percent-encoded; a fresh module reads them back} \
    {*}$tags_env -body {
        tacky workspaces set -name Desk -filter [list room_categories [list \
            [list acc $acc room $DESK categories {New {In progress} 100%}]]]
        set xml [tacky setting get -key tags_custom]
        tacky_tags fresh -owner tacky
        set back [dict get [lindex [fresh list] end] filter]
        fresh destroy
        list [regexp {<room_categories>user@example.com/desk@mux.example.com/New user@example.com/desk@mux.example.com/In%20progress user@example.com/desk@mux.example.com/100%25</room_categories>} $xml] $back
    } -result {1 {room_categories {{acc user@example.com room desk@mux.example.com categories {New {In progress} 100%}}}}}

test tags-cat-older-device-keeps-them {a list from a version before 1.3.0-rc4 that kept <room_categories/> as an unknown key's text (and no stamps) is read back as the rules, merged into ours; a word without three parts is left out} \
    {*}$tags_env -body {
        tacky_tags fresh -owner tacky
        fresh applyRemote [expr {[fresh ts] + 10}] {<tags xmlns='https://ns.another.im/tags/0'><tag id='t00000003' name='Desk'><room_categories>Me@x.example/Desk@m.example/New nothing me@x.example/desk@m.example me@x.example/desk@m.example/In%20progress</room_categories></tag></tags>} ""
        set f [dict get [lindex [fresh list] end] filter]
        set xml [fresh Serialize]
        fresh destroy
        list $f [regexp {<room_categories>me@x.example/desk@m.example/New me@x.example/desk@m.example/In%20progress</room_categories>} $xml]
    } -result {{room_categories {{acc me@x.example room desk@m.example categories {New {In progress}}}}} 1}

test tags-cat-match-follows-the-row {match answers a rule's channel while its row's heading is one of the rule's, and no more once the channel is moved to another (mux ChannelOf, the row's mux_category)} \
    {*}$tags_env -body {
        tags_bookmark t1@mux.example.com
        tags_bookmark t2@mux.example.com
        $::_client mux KeepChannel t1@mux.example.com [list room $DESK kind text category New]
        $::_client mux KeepChannel t2@mux.example.com [list room $DESK kind text category Archive]
        set id [dict get [tacky workspaces set -name Desk -filter [list room_categories [list \
            [list acc $acc room $DESK categories {New}]]]] id]
        set before [tags_match $id]
        $::_client mux KeepChannel t1@mux.example.com [list room $DESK kind text category Archive]
        $::_client mux KeepChannel t2@mux.example.com [list room $DESK kind text category New]
        list $before [tags_match $id]
    } -result {t1@mux.example.com?join t2@mux.example.com?join}

# -- merging two devices' lists (since 1.3.0-rc3; tester, 2026-11-24) ---------

test tags-change-made-away-keeps-another-devices-tags {a change made here while away (or before the node's read came back) does not drop the workspaces another device made meanwhile: the node's list, older than ours, is merged, and the merge goes up} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        set mine [dict get [tacky tags set -name Mine -filter {}] id]
        ::drafts_h::settle $acc
        set ts [expr {[tacky setting get -key tags_ts] + 1000}]
        ::drafts_srv put $acc $NS_TAGS current [tags_from_other $other $ts [list [list $mine Mine {}] {tphone001 Work {unread 1}}]]
        $::_client conn fire_disconnect gone
        after 5
        set here [dict get [tacky tags set -name Here -filter {}] id]
        $::_client conn fire_ready 0
        ::drafts_h::settle $acc
        set opened [::drafts_h::open $NS_TAGS [tags_stored] $other]
        list [lmap t [tacky tags list] {dict get $t name}] \
            [string match "*Mine*Work*Here*" $opened] \
            [expr {[::drafts_h::stamp [tags_stored]] == [tacky setting get -key tags_ts]}]
    } -result {{{All chats} Unread {Group chats} Mine Work Here} 1 1}

test tags-older-list-adds-what-it-has-and-never-undoes-a-newer-change {an older list from another device brings the tags only it has; a tag both have keeps the version changed last, whichever list it came in} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set mine [dict get [tacky tags set -name Mine -filter {}] id]
        set at [tacky setting get -key tags_ts]
        tacky tags set -id $mine -name Renamed -filter {}
        # Older than our list, its Mine older than our rename, its Old
        # never seen here.
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other [expr {$at + 1}] [list [list $mine Mine {} $at] {tphone001 Old {}}]]
        set first [list [lmap t [tacky tags list] {dict get $t name}]]
        # What the older list brought is a change here: stamped past ours.
        lappend first [expr {[tacky setting get -key tags_ts] > $at + 1}]
        # Newer, but its Mine is the version of before our rename: ours stays.
        set ts [expr {[tacky setting get -key tags_ts] + 1000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other $ts [list [list $mine Mine {} $at] {tphone001 Old {} 1}]]
        lappend first [dict get [tag_get $mine] name]
        # A rename there after ours wins.
        set ts2 [expr {[tacky setting get -key tags_ts] + 1000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other $ts2 [list [list $mine There {} $ts2] {tphone001 Old {} 1}]]
        lappend first [dict get [tag_get $mine] name]
    } -result {{{All chats} Unread {Group chats} Renamed Old} 1 Renamed There}

test tags-removal-travels-and-a-later-change-outlives-it {a tag removed here leaves its id and stamp in the list that goes up; one removed on another device goes here; a removal older than our last change to the tag does not take it} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set a [dict get [tacky tags set -name A -filter {}] id]
        set b [dict get [tacky tags set -name B -filter {}] id]
        set c [dict get [tacky tags set -name C -filter {}] id]
        tacky tags remove -id $a
        ::drafts_h::settle $acc
        set opened [::drafts_h::open $NS_TAGS [tags_stored] $other]
        set sent [regexp "<removed id=.$a. ts=.\[0-9\]+./>" $opened]
        set atB [tacky setting get -key tags_ts]
        tacky tags set -id $c -name C2 -filter {}
        set atC [tacky setting get -key tags_ts]
        # There B removed after it was made, C removed before our rename.
        set ts [expr {$atC + 1000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current \
            [tags_from_other $other $ts {} [dict create $b [expr {$atB + 1}] $c [expr {$atC - 1}]]]
        list $sent [lmap t [tacky tags list] {dict get $t name}]
    } -result {1 {{All chats} Unread {Group chats} C2}}

test tags-merge-converges-without-ping-pong {two lists each with a tag the other lacks: the merge goes up once, stamped past both; the node's echo of it and the other device's same merge change nothing and publish nothing} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        set mine [dict get [tacky tags set -name Mine -filter {}] id]
        ::drafts_h::settle $acc
        set at [tacky setting get -key tags_ts]
        $::_client conn clear
        set ts [expr {$at + 1000}]
        ::drafts_h::event $::_client $acc $NS_TAGS current [tags_from_other $other $ts [list {tphone001 Phone {} 5}]]
        ::drafts_h::settle $acc
        set up [tags_publishes $::_client]
        set merged [tacky setting get -key tags_ts]
        set stored [tags_stored]
        $::_client conn clear
        set ::tag_events {}
        ::drafts_h::event $::_client $acc $NS_TAGS current $stored
        set xml [::drafts_h::open $NS_TAGS $stored $other]
        set again [expr {[tacky tags applyRemote [expr {$merged + 7}] $xml [lindex [tags_agents] 0]]}]
        ::drafts_h::settle $acc
        list $up [expr {$merged > $ts}] [tags_publishes $::_client] $again [llength $::tag_events] \
            [expr {[tag_ids] eq [list all unread groupchats $mine tphone001]}]
    } -result {1 1 0 0 0 1}

test tags-stamps-are-kept-across-a-restart {each tag's stamp and the removals are saved with the list and read back by a fresh module} \
    {*}$tags_env -body {
        set a [dict get [tacky tags set -name A -filter {}] id]
        set b [dict get [tacky tags set -name B -filter {}] id]
        tacky tags remove -id $a
        set before [lindex [tacky tags snapshot] 1]
        tacky_tags fresh -owner tacky
        set after [lindex [fresh snapshot] 1]
        fresh destroy
        list [expr {$before eq $after}] [regexp "<tag id=.$b. name=.B. ts=.\[0-9\]+." $before] [regexp "<removed id=.$a." $before]
    } -result {1 1 1}

test tags-merge-keeps-a-gone-auto-workspace-gone {an auto workspace deleted for good here and made again on an older device before it heard of that (its list newer) stays deleted; the merge drops it and is sent up} \
    {*}$tags_env -body {
        tacky tags remove -id [ws_plant_auto "account $acc" a]
        tacky_tags fresh -owner tacky
        set ts [expr {[fresh ts] + 10}]
        set behind [fresh applyRemote $ts "<tags xmlns='https://ns.another.im/tags/0'><tag id='t00000001' name='T' ts='$ts'/><tag id='t00000002' name='A' ts='$ts'><auto>account $acc</auto></tag></tags>" ""]
        set names [lmap t [fresh list] {dict get $t name}]
        fresh destroy
        list $behind $names
    } -result {1 {{All chats} Unread {Group chats} T}}

test tags-removal-of-a-builtin-is-not-read {a <removed/> naming a built-in tag is left out: built-ins are never synced} \
    {*}$tags_env -body {
        tacky tags set -name W -filter {}
        tacky_tags fresh -owner tacky
        set ts [expr {[fresh ts] + 10}]
        fresh applyRemote $ts "<tags xmlns='https://ns.another.im/tags/0'><removed id='all' ts='$ts'/><removed id='unread' ts='$ts'/><tag id='t00000001' name='T' ts='$ts'/></tags>" ""
        set xml [lindex [fresh snapshot] 1]
        set names [lmap t [fresh list] {dict get $t name}]
        fresh destroy
        list [regexp {<removed} $xml] $names
    } -result {0 {{All chats} Unread {Group chats} W T}}

test tags-late-echo-of-our-own-older-publish-sends-nothing {the node's event for one of our publishes that a later change of ours already followed is merged (nothing changes) and sends nothing up} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 777]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::settle $acc
        tacky tags set -name A -filter {}
        ::drafts_h::settle $acc
        set first [tags_stored]
        tacky tags set -name B -filter {}
        ::drafts_h::settle $acc
        $::_client conn clear
        set ::tag_events {}
        ::drafts_h::event $::_client $acc $NS_TAGS current $first
        ::drafts_h::settle $acc
        list [tags_publishes $::_client] [llength $::tag_events] [llength [tag_ids]]
    } -result {0 0 5}

# -- the Default workspace (since 1.3.0-rc5) ---------------------------------

# Default's id, the same on every device.
proc ws_default_id {} { return t[string range [::sha1::sha1 -hex default] 0 7] }

# Workspace $id's name.
proc ws_name {id} {
    foreach t [tacky workspaces list] {
        if {[dict get $t id] eq $id} { return [dict get $t name] }
    }
}

test ws-default-made-by-the-first-workspaces-verb {a host of workspaces finds Default, every chat of every account, in front; the tags verbs alone make none; a list never written stays unwritten} \
    {*}$tags_env -body {
        set before [tag_ids]
        set list [tacky workspaces list]
        set d [lindex $list 3]
        list $before [lmap t $list {dict get $t id}] [dict get $d name] [dict get $d filter] \
            [expr {[dict get $d id] eq [ws_default_id]}] [expr {[tacky workspaces active] eq [ws_default_id]}] \
            [tacky setting get -key workspaces_default] [lindex [tacky tags snapshot] 0] \
            [regexp "<tag id=.[ws_default_id]. name=.Chats. ts=.1.><auto>default</auto></tag>" [lindex [tacky tags snapshot] 1]] \
            [llength [tacky workspaces list]]
    } -match glob -result {{all unread groupchats} {all unread groupchats t*} Chats {auto default} 1 1 1 0 1 4}

test ws-default-migrates-everything {an installation with workspaces gets Default first, in front where all was, stamped 1 and sent up with the list; the user's stay} \
    {*}$tags_env -body {
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::settle $acc
        set a [dict get [tacky tags set -name A -filter {}] id]
        set b [dict get [tacky tags set -name B -filter {kind muc}] id]
        ::drafts_h::settle $acc
        set ts [tacky tags ts]
        $::_client conn clear
        tacky workspaces active
        ::drafts_h::settle $acc
        set xml [lindex [tacky tags snapshot] 1]
        list [expr {[tag_ids] eq [list all unread groupchats [ws_default_id] $a $b]}] \
            [expr {[tacky tags active] eq [ws_default_id]}] [expr {[tacky tags ts] > $ts}] \
            [regexp "<tag id=.[ws_default_id]. name=.Chats. ts=.1.>" $xml] [tags_publishes $::_client]
    } -result {1 1 1 1 1}

test ws-default-chosen-workspace-stays-in-front {a workspace chosen before the migration stays in front} \
    {*}$tags_env -body {
        set a [dict get [tacky tags set -name A -filter {}] id]
        tacky tags select -id $a
        tacky workspaces list
        expr {[tacky workspaces active] eq $a}
    } -result 1

test ws-default-last-workspace-stays {the user removes Default while another workspace is there, never the last one; the one in front falls to the first left} \
    {*}$tags_env -body {
        tacky workspaces list
        set d [ws_default_id]
        set lone [list [catch {tacky workspaces remove -id $d} e] $e]
        set w [dict get [tacky workspaces set -name W -filter {}] id]
        tacky workspaces remove -id $d
        set front [expr {[tacky workspaces active] eq $w}]
        set last [list [catch {tacky workspaces remove -id $w} e] [string match "the last workspace cannot be removed: *" $e]]
        set viaTags [catch {tacky tags remove -id $w}]
        list $lone $front $last $viaTags [expr {[tag_ids] eq [list all unread groupchats $w]}]
    } -match glob -result {{1 {the last workspace cannot be removed: t*}} 1 {1 1} 1 1}

test ws-default-removed-is-not-gone {a removed Default is kept away by its removal's stamp, never listed as a gone auto workspace} \
    {*}$tags_env -body {
        tacky workspaces list
        tacky workspaces set -name W -filter {}
        tacky workspaces remove -id [ws_default_id]
        set xml [lindex [tacky tags snapshot] 1]
        list [regexp {<gone>} $xml] [regexp "<removed id=.[ws_default_id]. ts=.\[0-9\]+./>" $xml]
    } -result {0 1}

test ws-default-back-when-a-room-goes {the last workspace taken away by its cause (a room left, migrate) leaves Default in its place, stamped as a change} \
    {*}$tags_env -body {
        tacky workspaces list
        set r [ws_plant_auto "room $acc desk@mux.example" Desk "<account>$acc</account><chat>desk@mux.example</chat>"]
        tacky workspaces remove -id [ws_default_id]
        tacky workspaces remove -id $r -gone 0
        set left [tag_ids]
        set stamp [regexp "<tag id=.[ws_default_id]. name=.Chats. ts=.1.>" [lindex [tacky tags snapshot] 1]]
        set r2 [ws_plant_auto "room $acc desk2@mux.example" Desk2 "<account>$acc</account><chat>desk2@mux.example</chat>"]
        tacky workspaces remove -id [ws_default_id]
        tacky workspaces migrate -remove [list $r2]
        list [expr {$left eq [list all unread groupchats [ws_default_id]]}] $stamp \
            [expr {[tag_ids] eq [list all unread groupchats [ws_default_id]]}] \
            [expr {[tacky workspaces active] eq [ws_default_id]}]
    } -result {1 0 1 1}

test ws-default-auto-is-not-a-host-key {set keeps Default's own key; migrate passes Default over} \
    {*}$tags_env -body {
        tacky workspaces list
        set d [ws_default_id]
        set m [tacky workspaces migrate -remove [list $d] -keep [list $d]]
        set t [tacky workspaces set -id $d -name Home -filter {symbol ★ color purple}]
        list $m [dict get $t name] [lsort -stride 2 [dict get $t filter]]
    } -result {{removed {} kept {}} Home {auto default color purple symbol ★}}

test ws-default-another-devices-rename-wins {a Default renamed on another device wins over the one made here, whatever the lists' order} \
    {*}$tags_env -body {
        tacky workspaces list
        set d [ws_default_id]
        set ts [expr {[clock microseconds] - 60000000}]
        tacky tags applyRemote $ts "<tags xmlns='https://ns.another.im/tags/0'><tag id='$d' name='Home' ts='$ts'><auto>default</auto></tag><tag id='t00000001' name='W' ts='$ts'/></tags>" ""
        list [lmap t [tacky workspaces list] {dict get $t name}]
    } -result {{{All chats} Unread {Group chats} Home W}}

test ws-default-removed-elsewhere-stays-removed {Default removed on another device goes here too and is not made again while another workspace is there} \
    {*}$tags_env -body {
        tacky workspaces list
        set d [ws_default_id]
        set ts [expr {[clock microseconds] + 10}]
        tacky tags applyRemote $ts "<tags xmlns='https://ns.another.im/tags/0'><removed id='$d' ts='$ts'/><tag id='t00000001' name='W' ts='$ts'/></tags>" ""
        list [lmap t [tacky workspaces list] {dict get $t name}] [tacky workspaces active]
    } -result {{{All chats} Unread {Group chats} W} t00000001}

test ws-default-back-when-another-device-empties-the-list {a list from another device (an older version) with no workspace left: Default again, stamped past the removals, so it is not taken away by them} \
    {*}$tags_env -body {
        tacky workspaces list
        set d [ws_default_id]
        set ts [expr {[clock microseconds] + 10}]
        tacky tags applyRemote $ts "<tags xmlns='https://ns.another.im/tags/0'><removed id='$d' ts='$ts'/></tags>" ""
        set xml [lindex [tacky tags snapshot] 1]
        regexp "<tag id=.$d. name=.Chats. ts=.(\[0-9\]+).>" $xml -> at
        list [lmap t [tacky workspaces list] {dict get $t name}] [expr {$at > $ts}] [regexp "<removed id=.$d." $xml]
    } -result {{{All chats} Unread {Group chats} Chats} 1 0}

test ws-default-kept-across-a-restart {a fresh module on an installation of workspaces keeps the floor: an empty list read gets Default} \
    {*}$tags_env -body {
        tacky workspaces list
        tacky setting set -key tags_custom -value ""
        tacky_tags fresh -owner tacky
        set names [lmap t [fresh list] {dict get $t name}]
        set err [catch {fresh remove -id [ws_default_id]}]
        fresh destroy
        list $names $err
    } -result {{{All chats} Unread {Group chats} Chats} 1}

test ws-default-first-name-reads-as-chats {Default under its first name, Default, never changed (stamp 1), is Chats, here and in a list from another device; one renamed keeps its name, Default too} \
    {*}$tags_env -body {
        tacky workspaces list
        set d [ws_default_id]
        set ts [expr {[clock microseconds] + 10}]
        tacky tags applyRemote $ts "<tags xmlns='https://ns.another.im/tags/0'><tag id='$d' name='Default' ts='1'><auto>default</auto></tag><tag id='t00000001' name='Default' ts='$ts'/></tags>" ""
        set names [lmap t [tacky workspaces list] {dict get $t name}]
        set stored [regexp "<tag id=.$d. name=.Chats. ts=.1.>" [lindex [tacky tags snapshot] 1]]
        tacky setting set -key tags_custom -value "<tags xmlns='https://ns.another.im/tags/0'><tag id='$d' name='Default' ts='1'><auto>default</auto></tag></tags>"
        tacky_tags fresh -owner tacky
        set restarted [lmap t [fresh list] {dict get $t name}]
        fresh destroy
        set ts [expr {[clock microseconds] + 20}]
        tacky tags applyRemote $ts "<tags xmlns='https://ns.another.im/tags/0'><tag id='$d' name='Home' ts='$ts'><auto>default</auto></tag></tags>" ""
        set home [ws_name $d]
        set ts [expr {[clock microseconds] + 30}]
        tacky tags applyRemote $ts "<tags xmlns='https://ns.another.im/tags/0'><tag id='$d' name='Default' ts='$ts'><auto>default</auto></tag></tags>" ""
        list $names $stored $restarted $home [ws_name $d]
    } -result {{{All chats} Unread {Group chats} Chats Default} 1 {{All chats} Unread {Group chats} Chats} Home Default}

# -- the Workspaces switch, and an older version's own workspaces (since 1.3.0-rc7) --

test ws-switch-reads-from-the-list {never set, the switch reads on while the user has a workspace of their own with a colour or a symbol (not Default, not an older version's own, not a 0.8 tag), off otherwise; set, it is the choice; a bad value or option is refused} \
    {*}$tags_env -body {
        set fresh [tacky workspaces enabled]
        set auto [ws_plant_auto "room $acc r@mux.example" R "<account>$acc</account><chat>r@mux.example</chat>"]
        set onlyAuto [tacky workspaces enabled]
        # 0.8's tags (libtacky 1.2): no colour, no symbol.
        set ts [expr {[tacky tags ts] + 10}]
        set xml [lindex [tacky tags snapshot] 1]
        tacky tags applyRemote $ts "[string range $xml 0 end-7]<tag id='t00000008' name='Work'><kind>chat</kind><jid>*@work.example</jid></tag></tags>" ""
        set tagged [tacky workspaces enabled]
        set w [dict get [tacky workspaces set -name W -filter {color teal}] id]
        set mine [tacky workspaces enabled]
        set off [tacky workspaces enabled -on 0]
        set offNow [tacky workspaces enabled]
        set kept [expr {$w in [tag_ids] && $auto in [tag_ids]}]
        set on [tacky workspaces enabled -on yes]
        list $fresh $onlyAuto $mine $off $offNow $kept $on \
            [catch {tacky workspaces enabled -on maybe}] [catch {tacky workspaces enabled -bogus 1}] $tagged
    } -result {0 0 1 0 0 1 1 1 1 0}

test ws-switch-stays-on-when-the-last-goes {never set and on, the user's removal of the last workspace of their own sets it on (the rail stays); written beside the tags} \
    {*}$tags_env -body {
        set w [dict get [tacky workspaces set -name W -filter {symbol ★}] id]
        set before [regexp {<switch} [lindex [tacky tags snapshot] 1]]
        tacky workspaces remove -id $w
        list $before [tacky workspaces enabled] [regexp {<switch on=.1. ts=.[0-9]+./>} [lindex [tacky tags snapshot] 1]]
    } -result {0 1 1}

test ws-switch-synced {the newer switch wins from another device; an older one does not; a list without one (an older version) keeps ours; a fresh module reads it back} \
    {*}$tags_env -body {
        tacky workspaces enabled -on 1
        set ts [expr {[tacky tags ts] + 10}]
        tacky tags applyRemote $ts "<tags xmlns='https://ns.another.im/tags/0'><switch on='0' ts='$ts'/><tag id='t00000001' name='W' ts='$ts'/></tags>" ""
        set newer [tacky workspaces enabled]
        set ts2 [expr {$ts + 10}]
        tacky tags applyRemote $ts2 "<tags xmlns='https://ns.another.im/tags/0'><switch on='1' ts='5'/><tag id='t00000001' name='W' ts='$ts'/></tags>" ""
        set older [tacky workspaces enabled]
        set ts3 [expr {$ts2 + 10}]
        set lacks [tacky tags applyRemote $ts3 "<tags xmlns='https://ns.another.im/tags/0'><tag id='t00000001' name='W2' ts='$ts3'/></tags>" ""]
        set none [tacky workspaces enabled]
        tacky_tags fresh -owner tacky
        set reread [fresh Switched]
        fresh destroy
        list $newer $older $none $lacks $reread
    } -result {0 0 0 1 0}

test ws-migrate {migrate: an older version's own workspace the host judged untouched goes as deleted; one it keeps, or one to remove that the user changed, becomes an ordinary workspace showing what it showed; one named in neither stays; both kinds' keys are gone; the one in front gives way to Default; the kept ones, made ordinary, do not turn the switch on} \
    {*}$tags_env -body {
        tacky workspaces list
        set lobby desk@mux.example
        set r [ws_plant_auto "room $acc $lobby" desk "<account>$acc</account><chat>$lobby</chat><chat>ch1@mux.example</chat>"]
        set r2 [ws_plant_auto "room $acc r2@mux.example" R2 "<account>$acc</account><chat>ch2@mux.example</chat><symbol>★</symbol>"]
        set a [ws_plant_auto "account $acc" user "<account>$acc</account>"]
        set a2 [ws_plant_auto "account other@example.org" Other ""]
        set n [ws_plant_auto "room other@example.org x@mux.example" X "<account>other@example.org</account>"]
        tacky workspaces select -id $r
        set got [tacky workspaces migrate -remove [list $r $r2 $a] -keep [list $a2 nosuch]]
        set xml [lindex [tacky tags snapshot] 1]
        set gone [lmap k [list "room $acc $lobby" "room $acc r2@mux.example" "account $acc" "account other@example.org"] {
            regexp "<gone ts=.\[0-9\]+.>$k</gone>" $xml
        }]
        list [expr {$got eq [list removed [list $r $a] kept [list $r2 $a2]]}] [lmap t [tacky workspaces list] {dict get $t name}] \
            [dict get [tag_get $r2] filter] [dict get [tag_get $a2] filter] \
            [dict get [tag_get $n] filter auto] $gone [regexp "<gone\[^>\]*>room other" $xml] \
            [expr {[tacky workspaces active] eq [ws_default_id]}] [tacky workspaces enabled]
    } -result {1 {{All chats} Unread {Group chats} Chats R2 Other X} {accounts user@example.com chats {r2@mux.example ch2@mux.example} symbol ★} {accounts other@example.org} {room other@example.org x@mux.example} {1 1 1 1} 0 1 0}

test ws-migrate-holds-against-an-older-device {after migrate an older device's newer list with the untouched one again (its ensure) does not bring it back, and its stale copy of a kept one (still auto) does not take the kept one away} \
    {*}$tags_env -body {
        tacky workspaces list
        set r [ws_plant_auto "room $acc desk@mux.example" desk "<account>$acc</account><chat>desk@mux.example</chat>"]
        set a [ws_plant_auto "account $acc" Me "<account>$acc</account><color>red</color>"]
        tacky workspaces migrate -remove [list $r] -keep [list $a]
        set ts [expr {[tacky tags ts] + 1000}]
        set lacks [tacky tags applyRemote $ts "<tags xmlns='https://ns.another.im/tags/0'><tag id='$r' name='desk' ts='$ts'><auto>room $acc desk@mux.example</auto><account>$acc</account></tag><tag id='$a' name='Me' ts='$ts'><auto>account $acc</auto><account>$acc</account><color>red</color></tag></tags>" ""]
        set t [tag_get $a]
        list $lacks [expr {$r in [tag_ids]}] [dict get $t name] [dict exists $t filter auto] \
            [regexp "<tag id=.$a. name=.Me. ts=.[expr {$ts + 1}]." [lindex [tacky tags snapshot] 1]]
    } -result {1 0 Me 0 1}

test ws-description {a workspace's description: one line, blanks folded, kept through the wire; more than 200 characters refused from a host} \
    {*}$tags_env -body {
        set t [tacky workspaces set -name W -filter [list description "  The team\n  and  friends "]]
        set xml [lindex [tacky tags snapshot] 1]
        tacky_tags fresh -owner tacky
        set reread [dict get [lindex [fresh list] end] filter description]
        fresh destroy
        list [dict get $t filter description] [regexp {<description>The team and friends</description>} $xml] $reread \
            [catch {tacky workspaces set -name X -filter [list description [string repeat x 201]]}]
    } -result {{The team and friends} 1 {The team and friends} 1}

# -- empty workspaces (since 1.3.0-rc7) ---------------------------------------

set DESK desk@mux.example.com

# A room of ours (its bookmark set to join), left (autojoin off), as
# `bookmarks leave` leaves it, the row said again.
proc ws_room_in {room} { tags_bookmark $room; $::_client chatlist get }
proc ws_room_left {room} {
    $::_client bookmarks Put [dict create jid $room name $room autojoin 0 nick "" password "" extensions_xml ""]
    $::_client chatlist OnBookmarkChanged -action set -jid $room
}

proc ws_swept_listen {} {
    set ::ws_swept {}
    tacky listen workspaces <Swept> {apply {{ev} {
        lappend ::ws_swept [lmap w [dict get $ev -removed] {dict get $w name}]
    }}}
}

test ws-sweep-room-left {leaving a MUX room: its workspace (an older version's own, as deleted) and one of that room alone go; one that shows another chat, one of rules, Default stay; the one in front gives way to Default; <Swept> names them} \
    {*}$tags_env -body {
        ws_swept_listen
        tags_message alice@example.com
        ws_room_in $DESK
        set r [ws_plant_auto "room $acc $DESK" Desk "<account>$acc</account><chat>$DESK</chat>"]
        set solo [dict get [tacky workspaces set -name Solo -filter [list chats [list $DESK] symbol ★]] id]
        set mix [dict get [tacky workspaces set -name Mix -filter [list chats [list $DESK alice@example.com]]] id]
        set rules [dict get [tacky workspaces set -name Groups -filter {types groups}] id]
        tacky workspaces select -id $r
        set before [tacky workspaces sweep]
        ws_room_left $DESK
        set removed [tacky workspaces sweep]
        list $before [lmap w $removed {dict get $w name}] [lmap t [tacky workspaces list] {dict get $t name}] \
            [expr {[tacky workspaces active] eq [ws_default_id]}] $::ws_swept \
            [regexp "<gone ts=.\[0-9\]+.>room $acc $DESK</gone>" [lindex [tacky tags snapshot] 1]]
    } -result {{} {Desk Solo} {{All chats} Unread {Group chats} Chats Mix Groups} 1 {{Desk Solo}} 1}

test ws-sweep-by-itself {a chat that stops being one of the list's (closed, a room left) sweeps the list by itself soon after, once for a burst} \
    {*}$tags_env -body {
        ws_swept_listen
        tacky::clock freeze
        tags_message alice@example.com
        ws_room_in $DESK
        ws_room_in r2@mux.example.com
        set a [dict get [tacky workspaces set -name Alice -filter {chats alice@example.com}] id]
        set two [dict get [tacky workspaces set -name Two -filter [list chats [list $DESK r2@mux.example.com]]] id]
        # The new message's own events first (a new message reopens a chat).
        update
        $::_client chatlist get
        $::_client chatlist close -jid alice@example.com
        ws_room_left $DESK
        set early [tag_ids]
        tacky::clock advance 1000
        ws_room_left r2@mux.example.com
        tacky::clock advance 1000
        set mid [llength $::ws_swept]
        tacky::clock advance 1000
        set out [list [expr {$a in $early && $two in $early}] $mid $::ws_swept \
            [expr {$a in [tag_ids] || $two in [tag_ids]}]]
        tacky::clock thaw
        set out
    } -result {1 0 {{Alice Two}} 0}

test ws-sweep-keeps {kept: a young workspace that names no chat, one of rules (a selector, a roster group still there, every chat of an account here), Default, and one naming chats this device has no row for; gone after 24 hours: the young one, a group rule whose group is gone} \
    {*}$tags_env -body {
        tags_roster bob@example.com groups {Team}
        tags_message bob@example.com
        $::_client chatlist get
        set young [dict get [tacky workspaces set -name Young -filter [list accounts [list $acc] groups {Nobody}]] id]
        set team [dict get [tacky workspaces set -name Team -filter [list accounts [list $acc] groups {Team}]] id]
        set dom [dict get [tacky workspaces set -name Dom -filter {domains elsewhere.example}] id]
        set mine [dict get [tacky workspaces set -name Mine -filter [list accounts [list $acc]]] id]
        set far [dict get [tacky workspaces set -name Far -filter {chats carol@far.example}] id]
        set first [tacky workspaces sweep]
        tacky::clock shift 90000000
        set later [lmap w [tacky workspaces sweep] {dict get $w name}]
        tacky::clock shift -90000000
        list $first $later [lmap t [tacky workspaces list] {dict get $t name}]
    } -result {{} Young {{All chats} Unread {Group chats} Chats Team Dom Mine Far}}

test ws-sweep-account-removed {an account removed here takes away the workspace of its chats alone; one of another account here stays} \
    {*}$tags_env -body {
        tacky workspaces list
        set c2 [tags_second]
        tacky::clock freeze
        set w2 [dict get [tacky workspaces set -name Other -filter [list accounts [list $acc2]]] id]
        set w1 [dict get [tacky workspaces set -name Mine -filter [list accounts [list $acc]]] id]
        tacky account remove -acc $acc2
        tacky::clock advance 2000
        set out [lmap t [tacky workspaces list] {dict get $t name}]
        tacky::clock thaw
        set out
    } -result {{All chats} Unread {Group chats} Chats Mine}

test ws-sweep-synced {the sweep's removal goes up as any removal: the id with a <removed/> stamp, no <gone/>; the other device takes it away} \
    {*}$tags_env -body {
        set other [::drafts_h::other $acc 778]
        ::drafts_h::publishKey $acc $other
        ::drafts_h::up $::_client $acc laptop
        ::drafts_h::verify $::_client $acc $other
        ::drafts_h::settle $acc
        tacky workspaces list
        ws_room_in $DESK
        set s [dict get [tacky workspaces set -name Solo -filter [list chats [list $DESK]]] id]
        ::drafts_h::settle $acc
        ws_room_left $DESK
        tacky workspaces sweep
        ::drafts_h::settle $acc
        set opened [::drafts_h::open $NS_TAGS [tags_stored] $other]
        list [regexp "<removed id=.$s. ts=.\[0-9\]+./>" $opened] [regexp {<gone} $opened] \
            [regexp "<tag id=.$s." $opened]
    } -result {1 0 0}

test ws-sweep-not-without-workspaces {an installation that never had a host of workspaces sweeps nothing; sweep takes no arguments} \
    {*}$tags_env -body {
        ws_room_in $DESK
        set t [dict get [tacky tags set -name Solo -filter [list chats [list $DESK]]] id]
        ws_room_left $DESK
        set kept [tacky tags Sweep]
        list $kept [expr {$t in [tag_ids]}] [catch {tacky workspaces sweep -now 1}]
    } -result {{} 1 1}

# -- workspaces that vanished (lane WD, the user, 2026-11-27: "in beta12
# workspaces are disappearing too") ------------------------------------------

test ws-sweep-keeps-a-room-only-another-device-is-in {a chat named by hand whose row here never was one of the list's (a room bookmarked but never joined here, joined on another device) is not taken for gone: its workspace, a room's own too, stays until this session sees the chat go} \
    {*}$tags_env -body {
        ws_room_left $DESK
        $::_client chatlist get
        set solo [dict get [tacky workspaces set -name Solo -filter [list chats [list $DESK]]] id]
        set r [ws_plant_auto "room $acc $DESK" Desk "<account>$acc</account><chat>$DESK</chat>"]
        set first [tacky workspaces sweep]
        tacky::clock shift 90000000
        set later [tacky workspaces sweep]
        tacky::clock shift -90000000
        set kept [expr {$solo in [tag_ids] && $r in [tag_ids]}]
        ws_room_in $DESK
        ws_room_left $DESK
        set went [lmap w [tacky workspaces sweep] {dict get $w name}]
        list $first $later $kept $went
    } -result {{} {} 1 {Solo Desk}}

test ws-auto-removal-stays-away-from-an-older-device {an older version's auto workspace removed (-gone 0, a host's or the sweep's) is recorded as gone, stamped: a version before 1.3.0-rc7 that made it again does not bring it back} \
    {*}$tags_env -body {
        set k "room $acc $DESK"
        set id t[string range [::sha1::sha1 -hex $k] 0 7]
        set tag "<tag id='$id' name='desk' ts='TS'><auto>$k</auto><account>$acc</account><chat>$DESK</chat></tag>"
        set ts [expr {[clock microseconds] + 10}]
        tacky tags applyRemote $ts "<tags xmlns='https://ns.another.im/tags/0'>[string map [list TS $ts] $tag]</tags>" ""
        set came [expr {$id in [tag_ids]}]
        tacky workspaces remove -id $id -gone 0
        set xml [lindex [tacky tags snapshot] 1]
        set gone [regexp "<gone ts=.\[0-9\]+.>$k</gone>" $xml]
        # The older device's start: ensure made it again, its list newer.
        set ts2 [expr {[clock microseconds] + 1000}]
        tacky tags applyRemote $ts2 "<tags xmlns='https://ns.another.im/tags/0'>[string map [list TS $ts2] $tag]</tags>" ""
        list $came $gone [expr {$id in [tag_ids]}]
    } -result {1 1 0}

test ws-sweep-older-auto-is-gone {the sweep of an empty workspace an older version made by itself records it as gone, stamped} \
    {*}$tags_env -body {
        ws_room_in $DESK
        set a [ws_plant_auto "room $acc $DESK" Desk "<account>$acc</account><chat>$DESK</chat>"]
        ws_room_left $DESK
        set out [lmap w [tacky workspaces sweep] {dict get $w name}]
        list $out [regexp "<gone ts=.\[0-9\]+.>room $acc $DESK</gone>" [lindex [tacky tags snapshot] 1]]
    } -result {Desk 1}

# -- a workspace of one MUX room alone (SingleMux) ---------------------------

# The lobby of $DESK and two channels, as rows of the list (bookmarked,
# set to join), known as the room's.
proc ws_mux_room {} {
    foreach c [list $::DESK ch1@mux.example.com ch2@mux.example.com] {
        tags_bookmark $c
        $::_client mux KeepChannel $c [list room $::DESK kind text]
    }
}

test tags-single-mux-room {a workspace whose rules take only the lobby or channels of one MUX room (its list, an address pattern) holds that room, a contact never written with beside it (not on the list) too; one with another chat, category rules, nothing taken, an account's alone, or a row not known as a channel that is not the room's own is not; Shows takes every channel of the room then, a mixed workspace's rules alone} \
    {*}$tags_env -body {
        ws_mux_room
        tags_bookmark other@conf.example.com
        tags_bookmark loose@mux.example.com
        tags_roster alice@example.com
        tags_message alice@example.com
        tags_roster quiet@example.com
        set desk [list $acc $DESK]
        set out [lmap f [list \
            [list chats [list $DESK]] \
            [list chats {ch2@mux.example.com}] \
            {jid ch*@mux.example.com} \
            [list chats [list $DESK alice@example.com]] \
            [list chats [list $DESK quiet@example.com]] \
            [list chats [list $DESK other@conf.example.com]] \
            [list chats [list $DESK loose@mux.example.com]] \
            [list chats [list $DESK] room_categories [list [list acc $acc room $DESK categories New]]] \
            {chats {nobody@example.com}} \
            [list accounts [list $acc] color teal] \
            {auto default} \
            [list auto [list room $acc $DESK]]] {
            expr {[tacky tags SingleMux $f] eq $desk}
        }]
        set ch1 [list jid ch1@mux.example.com?join kind muc groupchat 1 mux_room $DESK]
        set lobby [list jid $DESK?join kind muc groupchat 1]
        set f [list chats [list $DESK]]
        list $out \
            [::tacky_tags::Shows $f $desk $acc $ch1] \
            [::tacky_tags::Shows $f $desk $acc $lobby] \
            [::tacky_tags::Shows $f $desk $acc2 $ch1] \
            [::tacky_tags::Shows $f "" $acc $ch1] \
            [::tacky_tags::Shows $f $desk $acc {jid alice@example.com kind chat groupchat 0}]
    } -result {{1 1 1 0 1 0 0 0 0 0 0 1} 1 1 0 0 0}

test tags-notify-filters-carry-the-room {notifyFilters hands each workspace's room (SingleMux) with its filter and setting, "" for a mixed one} \
    {*}$tags_env -body {
        ws_mux_room
        tags_roster alice@example.com
        tags_message alice@example.com
        tacky tags set -name Desk -filter [list chats [list $DESK] notify none color teal]
        tacky tags set -name Mixed -filter [list chats [list $DESK alice@example.com] notify mentions color teal]
        lmap {f n r} [tacky tags notifyFilters] { list $n $r }
    } -result [list [list none [list $acc $DESK]] {mentions {}}]

test tags-muted-rule-reads-the-expiry {the muted rule takes a row muted for good or until a time still ahead, not one whose muted_until has passed since the row was built (as the hosts read it), nor an unmuted one} \
    {*}$tags_env -body {
        set past [clock format [expr {[clock seconds] - 60}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set ahead [clock format [expr {[clock seconds] + 3600}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        set rows [list \
            {jid a@x kind chat unread 0 muted 1 muted_until never} \
            {jid b@x kind chat unread 0 muted 1 muted_until {}} \
            [list jid c@x kind chat unread 0 muted 1 muted_until $ahead] \
            [list jid d@x kind chat unread 0 muted 1 muted_until $past] \
            {jid e@x kind chat unread 0 muted 0 muted_until {}}]
        list [lmap r $rows {::tacky_tags::Matches {muted 1} $acc $r}] \
            [lmap r $rows {::tacky_tags::Matches {muted 0} $acc $r}]
    } -result {{1 1 1 0 0} {0 0 0 1 1}}
