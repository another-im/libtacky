# Tests for items shared with contacts (shareditems.tcl, docs/protocol/sync-0.md
# section 5): our item published in its audience's node with the access
# model in publish-options, bytes first in the data node under their
# SHA-256; a key moved to another audience retracted from the old one; a
# contact's item taken from an event (a stranger's not), its bytes fetched
# only while shown and kept only when their hash holds; a retraction and a
# purge taking items away; the arguments refused before anything is sent.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set BASE https://ns.another.im/shared/0

set shared_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::shared_events {}
    tacky listen shared <Update> {apply {{ev} {
        lappend ::shared_events [list [dict get $ev -jid] [dict get $ev -key] [dict get $ev -deleted]]
    }}}
    tacky listen shared <Blob> {apply {{ev} {
        lappend ::shared_events [list blob [dict get $ev -jid] [dict get $ev -hash]]
    }}}
} -extra-cleanup {
    ::drafts_h::cleanup
    unset -nocomplain ::shared_events ::shared_r
}]

proc shared_up {} {
    ::drafts_h::up $::_client $::acc laptop
    $::_client conn fire_state connected
    $::_client roster StoreItem [j item -jid juliet@example.net -name Juliet -subscription both]
}
proc shared_settle {} { for {set i 0} {$i < 4} {incr i} { update; ::drafts_h::settle $::acc } }
proc shared_hex {bytes} { binary encode hex [::tacky::crypto::digest sha-256 $bytes] }

# The publish-options' access model of the last publish to $node.
proc shared_access {node} {
    set out ""
    foreach st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] ne $node} continue
        foreach f [xsearch $st pubsub publish-options x field] {
            if {[xsearch $f -get @var] eq "pubsub#access_model"} { set out [xsearch $f value -get body] }
        }
    }
    return $out
}

proc shared_event {from node items {retracts {}}} {
    $::_client conn feed [j message -from $from -type headline {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node $node {
                foreach {id payload} $items { j item -id $id { j #as-is $payload } }
                foreach id $retracts { j retract -id $id }
            }
        }
    }]
    update idletasks
}

proc shared_payload {value {blobs {}} {ts 5}} {
    j shared -ns $::BASE -ts $ts -type application/json {
        j value -body $value
        foreach {h n} $blobs { j blob -hash $h -bytes $n -type image/png }
    }
}

test shared-publish-goes-to-its-audience {publish sends the item to the audience node with its access model, keeps it, tells it, and answers the item} \
    {*}$shared_env -body {
        shared_up
        $::_client shared publish -key profile-style -value {{"accent":"#c9a0dc"}} -audience open \
            -command {apply {{r} { set ::shared_r $r }}}
        shared_settle
        set stored [::drafts_srv item $acc $BASE/open profile-style]
        list [shared_access $BASE/open] [xsearch $stored value -get body] \
            [dict get $::shared_r exists] [dict get $::shared_r audience] \
            [dict get [$::_client shared get -jid $acc -key profile-style] value] $::shared_events
    } -result [list open {{"accent":"#c9a0dc"}} 1 open {{"accent":"#c9a0dc"}} [list [list $acc profile-style 0]]]

test shared-default-audience-is-presence {without -audience the item goes to contacts subscribed to our presence} \
    {*}$shared_env -body {
        shared_up
        $::_client shared publish -key cover -value {{}}
        shared_settle
        shared_access $BASE/presence
    } -result presence

test shared-blob-then-item {put_blob publishes the bytes under their SHA-256 in the audience's data node; an item naming them carries their size and type} \
    {*}$shared_env -body {
        shared_up
        set bytes [string repeat \x89PNG 100]
        $::_client shared put_blob -data $bytes -type image/png -audience presence \
            -command {apply {{r} { set ::shared_r $r }}}
        shared_settle
        set h [dict get $::shared_r hash]
        $::_client shared publish -key cover -value "{\"image\":\"$h\"}" -blobs [list $h]
        shared_settle
        set data [::drafts_srv item $acc "$BASE/presence#data" $h]
        set item [::drafts_srv item $acc $BASE/presence cover]
        list [expr {$h eq [shared_hex $bytes]}] \
            [expr {[binary decode base64 [xsearch $data -get body]] eq $bytes}] \
            [xsearch $item blob -get @bytes] [xsearch $item blob -get @type] \
            [expr {[$::_client shared blob -hash $h] eq $bytes}]
    } -result {1 1 400 image/png 1}

test shared-a-full-pep-is-storage-full {a put_blob and a publish the server refuses with resource-constraint (its quota of the account's PEP) fail with words starting `storage full`; another refusal names its condition} \
    {*}$shared_env -body {
        shared_up
        set out {}
        foreach {node cond} [list "$BASE/whitelist#data" resource-constraint "$BASE/whitelist#data" forbidden] {
            ::drafts_srv refuse $node $cond
            set ::shared_r ""
            $::_client shared put_blob -data abc -audience whitelist \
                -command {apply {{r} { set ::shared_r [list ok $r] }}} \
                -onerror {apply {{m} { set ::shared_r [list error $m] }}}
            shared_settle
            lappend out $::shared_r
            ::drafts_srv accept $node
        }
        $::_client shared put_blob -data abc -audience whitelist -command {apply {{r} { set ::shared_r $r }}}
        shared_settle
        set h [dict get $::shared_r hash]
        ::drafts_srv refuse $BASE/whitelist resource-constraint
        $::_client shared publish -key saved.0123456789abcdef.0 -value "{}" -audience whitelist -blobs [list $h] \
            -command {apply {{r} { set ::shared_r [list ok] }}} \
            -onerror {apply {{m} { set ::shared_r [list error $m] }}}
        shared_settle
        lappend out $::shared_r
    } -result {{error {shared put_blob: storage full: the server refused the bytes over the account's quota (resource-constraint)}} {error {shared put_blob: the server refused the bytes: forbidden}} {error {shared publish: storage full: the server refused the item over the account's quota (resource-constraint)}}}

test shared-publish-refuses-unknown-blob {an item naming bytes not put here is refused before anything is sent} \
    {*}$shared_env -body {
        shared_up
        catch {$::_client shared publish -key cover -value x -blobs [list [string repeat a 64]]} m o
        lindex [dict get $o -errorcode] 2
    } -result NO_BLOB

test shared-refuses-bad-arguments {a bad key, audience, value, a blob too large or of a type not taken are refused} \
    {*}$shared_env -body {
        shared_up
        set out {}
        foreach call [list {-key Bad -value x} {-key ok -value x -audience friends} \
                [list -key ok -value [string repeat x 16385]]] {
            catch {$::_client shared publish {*}$call} m o
            lappend out [lindex [dict get $o -errorcode] 2]
        }
        catch {$::_client shared put_blob -data [string repeat x 73729]} m o
        lappend out [lindex [dict get $o -errorcode] 2]
        catch {$::_client shared put_blob -data x -type image/svg+xml} m o
        lappend out [lindex [dict get $o -errorcode] 2]
    } -result {BAD_KEY BAD_AUDIENCE BAD_VALUE TOO_LARGE TYPE}

test shared-moving-audience-retracts-old {a key published to another audience is retracted from the old one} \
    {*}$shared_env -body {
        shared_up
        $::_client shared publish -key profile-style -value a -audience open
        shared_settle
        $::_client shared publish -key profile-style -value b -audience presence
        shared_settle
        list [::drafts_srv item $acc $BASE/open profile-style] \
            [xsearch [::drafts_srv item $acc $BASE/presence profile-style] value -get body] \
            [dict get [$::_client shared get -jid $acc -key profile-style] audience]
    } -result {{} b presence}

test shared-moving-audience-retracts-old-when-the-event-comes-first {the server's event for the item at its new audience comes before the publish is answered: the old item is retracted all the same} \
    {*}$shared_env -body {
        shared_up
        $::_client shared publish -key cover -value a -audience open
        shared_settle
        $::_client conn clear
        $::_client shared publish -key cover -value b -audience presence
        foreach st [$::_client conn get_written] {
            set item [lindex [xsearch $st pubsub publish item] 0]
            if {$item ne ""} break
        }
        shared_event $acc $BASE/presence [list cover [lindex [dict get $item children] 0]]
        set early [dict get [$::_client shared get -jid $acc -key cover] audience]
        shared_settle
        list $early [::drafts_srv item $acc $BASE/open cover] \
            [xsearch [::drafts_srv item $acc $BASE/presence cover] value -get body]
    } -result {presence {} b}

test shared-retract {retract takes our item away and tells it} \
    {*}$shared_env -body {
        shared_up
        $::_client shared publish -key cover -value a
        shared_settle
        set ::shared_events {}
        $::_client shared retract -key cover
        shared_settle
        list [::drafts_srv item $acc $BASE/presence cover] [dict get [$::_client shared get -jid $acc -key cover] exists] \
            $::shared_events
    } -result [list {} 0 [list [list $acc cover 1]]]

test shared-retract-of-an-item-already-gone-is-done-whatever-the-text {a retraction the server refuses item-not-found, with a <text/> of its own first as ejabberd writes it, is done: the item leaves the cache and is told, no failure} \
    {*}$shared_env -body {
        shared_up
        $::_client shared publish -key cover -value a
        shared_settle
        set ::shared_events {}
        set ::shared_r {}
        $::_client conn clear
        $::_client shared retract -key cover -command {apply {{r} {lappend ::shared_r ok}}} \
            -onerror {apply {{e} {lappend ::shared_r [list error $e]}}}
        set id ""
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub retract -get @node] ne ""} { set id [xsearch $st -get @id] }
        }
        $::_client conn feed [j iq -type error -id $id -from $acc {
            j error -type cancel {
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Node not found"
                j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }]
        update
        list $::shared_r [dict get [$::_client shared get -jid $acc -key cover] exists] $::shared_events
    } -result [list ok 0 [list [list $acc cover 1]]]

test shared-contact-event-is-taken {a roster contact's item is kept and told; a stranger's is not} \
    {*}$shared_env -body {
        shared_up
        shared_event juliet@example.net $BASE/presence [list profile-style [shared_payload {{"accent":"#fff"}}]]
        shared_event mallory@example.org $BASE/presence [list profile-style [shared_payload evil]]
        update
        list [dict get [$::_client shared get -jid juliet@example.net -key profile-style] value] \
            [dict get [$::_client shared get -jid mallory@example.org -key profile-style] exists] \
            [lsearch -all -inline $::shared_events {juliet@example.net profile-style 0}]
    } -result {{{"accent":"#fff"}} 0 {{juliet@example.net profile-style 0}}}

test shared-contact-node-read-whole-once {the first event of a contact's node has it read whole, once a session} \
    {*}$shared_env -body {
        shared_up
        $::_client conn clear
        shared_event juliet@example.net $BASE/presence [list a [shared_payload 1]]
        shared_event juliet@example.net $BASE/presence [list b [shared_payload 2]]
        set n 0
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq "$BASE/presence" && [xsearch $st -get @to] eq "juliet@example.net"} { incr n }
        }
        set n
    } -result 1

test shared-bytes-fetched-while-visible {a contact's bytes are fetched only once the host shows the contact, kept when their hash holds} \
    {*}$shared_env -body {
        shared_up
        set bytes [string repeat Q 300]
        set h [shared_hex $bytes]
        ::drafts_srv put juliet@example.net "$BASE/presence#data" $h \
            [j data -ns "$BASE#data" -body [binary encode base64 $bytes]]
        ::drafts_srv put juliet@example.net $BASE/presence cover [shared_payload x [list $h 300]]
        $::_client conn clear
        shared_event juliet@example.net $BASE/presence [list cover [shared_payload x [list $h 300]]]
        shared_settle
        set before [$::_client shared blob -hash $h]
        $::_client shared visible -jid juliet@example.net
        shared_settle
        list [string length $before] [expr {[$::_client shared blob -hash $h] eq $bytes}] \
            [lsearch -all -inline $::shared_events {blob *}]
    } -result [list 0 1 [list [list blob juliet@example.net [shared_hex [string repeat Q 300]]]]]

# The data items asked of our own node $node: their ids, in order.
proc shared_asked {node} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st pubsub items -get @node] ne $node} continue
        lappend out {*}[xsearch $st pubsub items item -gather @id]
    }
    return $out
}

test shared-our-saved-parts-are-fetched-only-when-asked {a device signing in with our own saved.* items on the server reads and tells them but fetches none of their bytes, while a picture.* item's are fetched; fetch then asks exactly the hashes not held, checks them, tells each as <Blob> and answers fetched and missing (a part the server lacks, one whose bytes are not its hash, one no item names); asked again, a held hash is not fetched twice} \
    {*}$shared_env -body {
        if {[info commands ::drafts_srv] eq ""} { omemo_fake_server create ::drafts_srv }
        set wl $BASE/whitelist
        set p0 [string repeat A 500]; set h0 [shared_hex $p0]
        set p1 [string repeat B 500]; set h1 [shared_hex $p1]
        set gone [string repeat c 64]
        set lie [string repeat d 64]
        set pic [string repeat P 300]; set hp [shared_hex $pic]
        foreach {h bytes} [list $h0 $p0 $h1 $p1 $lie forged $hp $pic] {
            ::drafts_srv put $acc "$wl#data" $h [j data -ns "$BASE#data" -body [binary encode base64 $bytes]]
        }
        ::drafts_srv put $acc $wl saved.0123456789abcdef.0 [shared_payload "{}" [list $h0 500 $h1 500 $gone 500 $lie 6]]
        ::drafts_srv put $acc $wl picture.89abcdef01234567 [shared_payload "{}" [list $hp 300]]
        shared_up
        shared_settle
        set own [::drafts_h::settle $acc]
        set atSignIn [shared_asked "$wl#data"]
        set told [lsort [lmap e $::shared_events { if {[lindex $e 0] eq "blob"} continue; lindex $e 1 }]]
        $::_client conn clear
        set ::shared_events {}
        $::_client shared fetch -hashes [list $h0 [string toupper $h1] $gone $lie $hp [string repeat e 64] $h0] \
            -command {apply {{r} { set ::shared_r $r }}}
        shared_settle
        set asked [shared_asked "$wl#data"]
        set r $::shared_r
        set blobs [lmap e $::shared_events { if {[lindex $e 0] ne "blob"} continue; lindex $e 2 }]
        $::_client conn clear
        $::_client shared fetch -hashes [list $h0 $h1] -command {apply {{r} { set ::shared_r $r }}}
        shared_settle
        list [expr {$atSignIn eq [list $hp]}] $told \
            [expr {[lsort $asked] eq [lsort [list $h0 $h1 $gone $lie]]}] \
            [expr {[lsort [dict get $r fetched]] eq [lsort [list $h0 $h1 $hp]]}] \
            [expr {[lsort [dict get $r missing]] eq [lsort [list $gone $lie [string repeat e 64]]]}] \
            [expr {[lsort $blobs] eq [lsort [list $h0 $h1]]}] \
            [expr {[$::_client shared blob -hash $h0] eq $p0}] [$::_client shared blob -hash $lie] \
            [shared_asked "$wl#data"] [expr {[lsort [dict get $::shared_r fetched]] eq [lsort [list $h0 $h1]]}]
    } -result [list 1 {picture.89abcdef01234567 saved.0123456789abcdef.0} 1 1 1 1 1 {} {} 1]

test shared-fetch-always-settles {a fetch whose request the stream refuses (down at the call) answers its hashes missing at once; one whose request is dropped on its way (the session's end) answers them missing too; either way a later fetch asks again} \
    {*}$shared_env -body {
        if {[info commands ::drafts_srv] eq ""} { omemo_fake_server create ::drafts_srv }
        set wl $BASE/whitelist
        set p0 [string repeat S 400]; set h0 [shared_hex $p0]
        ::drafts_srv put $acc "$wl#data" $h0 [j data -ns "$BASE#data" -body [binary encode base64 $p0]]
        ::drafts_srv put $acc $wl saved.3333333333333333.0 [shared_payload "{}" [list $h0 400]]
        shared_up
        shared_settle
        # Down at the call: the write throws.
        mock_rename ::iq request request.real
        mock_proc ::iq request {args} { error "not connected" }
        try {
            set ::shared_r NONE
            $::_client shared fetch -hashes [list $h0] -command {apply {{r} { set ::shared_r $r }}}
            set down $::shared_r
        } finally {
            mock_rename ::iq request {}
            mock_rename ::iq request.real request
        }
        # Dropped on its way: the session ends before the answer.
        set ::shared_r NONE
        $::_client conn clear
        $::_client shared fetch -hashes [list $h0] -command {apply {{r} { set ::shared_r $r }}}
        set sent [shared_asked "$wl#data"]
        $::_client iq failAll "the stream went"
        $::_client shared OnDisconnect
        set dropped $::shared_r
        # Asked again later, and had.
        $::_client conn clear
        $::_client shared fetch -hashes [list $h0] -command {apply {{r} { set ::shared_r $r }}}
        shared_settle
        list [expr {$down eq [dict create fetched {} missing [list $h0]]}] \
            [expr {$sent eq [list $h0]}] [expr {$dropped eq [dict create fetched {} missing [list $h0]]}] \
            [expr {[shared_asked "$wl#data"] eq [list $h0]}] [expr {[dict get $::shared_r fetched] eq [list $h0]}]
    } -result {1 1 1 1 1}

test shared-fetch-refuses-bad-hashes {fetch refuses a hash that is no SHA-256 and more than 64 hashes, before anything is sent} \
    {*}$shared_env -body {
        shared_up
        $::_client conn clear
        set out {}
        foreach hs [list [list nothex] [lrepeat 65 [string repeat a 64]]] {
            catch {$::_client shared fetch -hashes $hs} m o
            lappend out [lindex [dict get $o -errorcode] 2]
        }
        lappend out [llength [$::_client conn get_written]]
    } -result {BAD_VALUE BAD_VALUE 0}

# put_blob of $bytes to $aud: {ok HASH} or {error WORDS CODE}.
proc shared_put {bytes aud} {
    set ::shared_r ""
    if {[catch {$::_client shared put_blob -data $bytes -audience $aud \
            -command {apply {{r} { set ::shared_r [list ok [dict get $r hash]] }}} \
            -onerror {apply {{m} { set ::shared_r [list error $m] }}}} m o]} {
        return [list error $m [lindex [dict get $o -errorcode] 2]]
    }
    shared_settle
    return $::shared_r
}
proc shared_data_puts {aud} {
    llength [lmap st [$::_client conn get_written] {
        if {[xsearch $st pubsub publish -get @node] ne "$::BASE/$aud#data"} continue; set st
    }]
}

test shared-a-data-node-holds-at-most-900-items {put_blob takes the 900th distinct item of an audience's data node and refuses the 901st with the quota's words (storage full, the node's item limit) and NODE_FULL, nothing sent; a hash already there costs nothing; what our items name counts (one from another device's event too), a publish sweeps the parts no item names, a retraction frees its parts, the count is read from the store (so a reload keeps it), and every audience counts apart} \
    {*}$shared_env -body {
        shared_up
        set seeded [lmap i [lrange [lsearch -all [lrepeat 1000 x] x] 0 897] { format %064x $i }]
        $::_client shared PutMeta blobs [dict create whitelist $seeded]
        # Another device's item of ours names one more: 899.
        set other [string repeat f 64]
        shared_event $acc $BASE/whitelist [list saved.0000000000000000.0 [shared_payload "{}" [list $other 10]]]
        shared_settle
        set out [list [llength [$::_client shared DataHashes whitelist]]]
        $::_client conn clear
        lappend out [lindex [shared_put nine-hundredth whitelist] 0] [shared_data_puts whitelist]
        $::_client conn clear
        set refused [shared_put one-too-many whitelist]
        lappend out [lindex $refused 0] [string match "shared put_blob: storage full: *item limit*" [lindex $refused 1]] \
            [lindex $refused 2] [shared_data_puts whitelist]
        lappend out [lindex [shared_put nine-hundredth whitelist] 0] [lindex [shared_put x-presence presence] 0]
        # A retraction of our item frees what it named.
        set h [shared_hex nine-hundredth]
        $::_client shared publish -key saved.1111111111111111.0 -value "{}" -audience whitelist -blobs [list $h]
        shared_settle
        # The publish swept the parts no item names (the seeded ones).
        lappend out [llength [$::_client shared DataHashes whitelist]]
        $::_client shared retract -key saved.1111111111111111.0
        shared_settle
        lappend out [llength [$::_client shared DataHashes whitelist]] [lindex [shared_put one-too-many whitelist] 0]
    } -result {899 ok 1 error 1 NODE_FULL 0 ok ok 2 1 ok}

test shared-puts-side-by-side-hold-the-data-node-limit {put_blobs sent side by side with the data node at 890 take a place each before anything goes out: exactly 10 go out and the rest are refused NODE_FULL with nothing sent; a pending or held hash put again costs nothing; a refused put frees its place; the session's end frees what is on its way} \
    {*}$shared_env -body {
        shared_up
        set seeded [lmap i [lrange [lsearch -all [lrepeat 1000 x] x] 0 889] { format %064x $i }]
        $::_client shared PutMeta blobs [dict create whitelist $seeded]
        $::_client conn clear
        set codes {}
        for {set i 0} {$i < 14} {incr i} {
            if {[catch {$::_client shared put_blob -data part-$i -audience whitelist \
                    -command {apply {{r} {}}} -onerror {apply {{m} {}}}} m o]} {
                lappend codes [lindex [dict get $o -errorcode] 2]
            } else {
                lappend codes sent
            }
        }
        set out [list [llength [lsearch -all $codes sent]] [llength [lsearch -all $codes NODE_FULL]]]
        # Put again while on its way, and once held: no place taken.
        lappend out [catch {$::_client shared put_blob -data part-0 -audience whitelist -command {apply {{r} {}}}}]
        shared_settle
        lappend out [shared_data_puts whitelist] [llength [$::_client shared DataHashes whitelist]] \
            [catch {$::_client shared put_blob -data part-1 -audience whitelist -command {apply {{r} {}}}}]
        shared_settle
        # A refused put frees its place.
        set m [$::_client shared Meta blobs]
        dict set m whitelist [lrange [dict get $m whitelist] 0 898]
        $::_client shared PutMeta blobs $m
        ::drafts_srv refuse "$BASE/whitelist#data" internal-server-error
        lappend out [lindex [shared_put refused-one whitelist] 0] [llength [$::_client shared DataHashes whitelist]]
        ::drafts_srv accept "$BASE/whitelist#data"
        # On its way when the session ends: freed.
        $::_client shared put_blob -data lost-one -audience whitelist -command {apply {{r} {}}}
        set during [llength [$::_client shared DataHashes whitelist]]
        $::_client shared OnDisconnect
        lappend out $during [llength [$::_client shared DataHashes whitelist]]
    } -result {10 4 0 11 900 0 error 899 900 899}

test shared-a-blob-no-item-names-is-swept-at-a-later-sign-in {a blob put here that no item names is retracted at a sign-in at least STALE_PUT_S after it went up, and leaves the count; one put recently, or one an item names, stays} \
    {*}$shared_env -body {
        shared_up
        foreach b {old-one new-one named-one} { shared_put $b whitelist }
        set hn [shared_hex named-one]
        $::_client shared publish -key saved.2222222222222222.0 -value "{}" -audience whitelist -blobs [list $hn]
        shared_settle
        # The publish swept the unnamed ones; put two again.
        shared_put old-one whitelist
        shared_put new-one whitelist
        set puts [$::_client shared Meta puts]
        dict set puts [shared_hex old-one] [expr {[tacky::clock seconds] - 7200}]
        $::_client shared PutMeta puts $puts
        $::_client conn clear
        $::_client shared OnReady
        shared_settle
        set retracted [lmap st [$::_client conn get_written] {
            set id [xsearch $st pubsub retract item -get @id]
            if {$id eq ""} continue; set id
        }]
        list [expr {$retracted eq [list [shared_hex old-one]]}] \
            [lsort [$::_client shared DataHashes whitelist]] 
    } -result [list 1 [lsort [list [shared_hex new-one] [shared_hex named-one]]]]

# A whitelist item of ours naming one blob, and two blobs put here that
# no item names, one put two hours ago; the stream's writes cleared.
proc shared_stale_setup {} {
    shared_up
    shared_put named-one whitelist
    $::_client shared publish -key saved.4444444444444444.0 -value "{}" -audience whitelist \
        -blobs [list [shared_hex named-one]]
    shared_settle
    shared_put old-one whitelist
    shared_put new-one whitelist
    set puts [$::_client shared Meta puts]
    dict set puts [shared_hex old-one] [expr {[tacky::clock seconds] - 7200}]
    $::_client shared PutMeta puts $puts
    $::_client conn clear
}
proc shared_retracted {} {
    lmap st [$::_client conn get_written] {
        set id [xsearch $st pubsub retract item -get @id]
        if {$id eq ""} continue; set id
    }
}

test shared-stale-blobs-are-swept-only-after-a-whole-read {the unnamed blobs put here long ago are retracted at a sign-in only when every read of our own item nodes this session was whole: a read error, the stream going mid-read, one audience read and another failed, a short page, or an item node the server lost while this device published there, retract nothing; a whole read retracts the stale unnamed blob and keeps the named and the fresh one} \
    {*}$shared_env -body {
        shared_stale_setup
        set out {}
        set wl $BASE/whitelist
        # A read error on the whitelist node.
        ::drafts_srv refuse_read $wl internal-server-error
        $::_client shared OnReady
        shared_settle
        lappend out [llength [shared_retracted]]
        ::drafts_srv accept $wl
        # One audience failed, the others read.
        $::_client conn clear
        ::drafts_srv refuse_read $BASE/presence remote-server-timeout
        $::_client shared OnReady
        shared_settle
        lappend out [llength [shared_retracted]]
        ::drafts_srv accept $BASE/presence
        # The stream goes while the reads are on their way.
        $::_client conn clear
        $::_client shared OnReady
        $::_client iq failAll "the stream went"
        $::_client shared OnDown
        shared_settle
        lappend out [llength [shared_retracted]]
        # The server lost our whitelist node, where this device published.
        $::_client conn clear
        ::drafts_srv refuse_read $wl item-not-found
        $::_client shared OnReady
        shared_settle
        lappend out [llength [shared_retracted]]
        ::drafts_srv accept $wl
        # The rows the lost node dropped come back with a whole read.
        $::_client conn clear
        $::_client shared OnReady
        shared_settle
        lappend out [expr {[shared_retracted] eq [list [shared_hex old-one]]}] \
            [lsort [$::_client shared DataHashes whitelist]]
    } -result [list 0 0 0 0 1 [lsort [list [shared_hex named-one] [shared_hex new-one]]]]

test shared-a-short-page-is-no-whole-read {a read of our item node answered with fewer items than the count the server gave keeps the items it did not show and sweeps nothing} \
    {*}$shared_env -body {
        shared_stale_setup
        set wl $BASE/whitelist
        $::_client shared OnReady
        # Answer the whitelist read by hand: no items, count 1.
        set q ""
        foreach st [$::_client conn get_written] {
            if {[xsearch $st pubsub items -get @node] eq $wl} { set q $st }
        }
        ::drafts_srv mute $wl
        $::_client conn feed [j iq -type result -id [xsearch $q -get @id] {
            j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node $wl
                j set -ns http://jabber.org/protocol/rsm { j count -body 1 }
            }
        }]
        shared_settle
        list [llength [shared_retracted]] [expr {[$::_client shared Item $acc saved.4444444444444444.0] ne ""}]
    } -result {0 1}

test shared-bytes-with-wrong-hash-dropped {bytes whose SHA-256 is not the one named are not kept} \
    {*}$shared_env -body {
        shared_up
        set h [string repeat b 64]
        ::drafts_srv put juliet@example.net "$BASE/presence#data" $h \
            [j data -ns "$BASE#data" -body [binary encode base64 forged]]
        ::drafts_srv put juliet@example.net $BASE/presence cover [shared_payload x [list $h 6]]
        $::_client shared visible -jid juliet@example.net
        shared_event juliet@example.net $BASE/presence [list cover [shared_payload x [list $h 6]]]
        shared_settle
        $::_client shared blob -hash $h
    } -result {}

test shared-retract-and-purge-events {a retraction takes the item away; a purge every item of that audience} \
    {*}$shared_env -body {
        shared_up
        shared_event juliet@example.net $BASE/open [list a [shared_payload 1] b [shared_payload 2]]
        shared_event juliet@example.net $BASE/open {} {a}
        set afterRetract [lmap i [$::_client shared list -jid juliet@example.net] {dict get $i key}]
        $::_client conn feed [j message -from juliet@example.net -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event { j purge -node "$::BASE/open" }
        }]
        update
        list $afterRetract [llength [$::_client shared list -jid juliet@example.net]]
    } -result {b 0}

# The owner requests written to set a node's readers: {configure|affiliations node}.
proc shared_owner_writes {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st -get @type] ne "set"} continue
        foreach what {configure affiliations} {
            set n [xsearch $st pubsub $what -get @node]
            if {$n ne ""} { lappend out [list $what $n] }
        }
    }
    return $out
}

test shared-audience-readers-only-on-a-node-made-here {a whitelist's members are set on the node the first publish makes, never by a later publish (another device may have changed them: a member removed there is not added back), and set_audience still sets them} \
    {*}$shared_env -body {
        shared_up
        $::_client shared set_audience -audience whitelist -members {romeo@example.net}
        shared_settle
        $::_client conn clear
        $::_client shared publish -key profile-style -value a -audience whitelist
        shared_settle
        set first [shared_owner_writes]
        $::_client conn clear
        $::_client shared publish -key profile-style -value b -audience whitelist
        shared_settle
        set again [shared_owner_writes]
        $::_client conn clear
        ::drafts_srv put $acc "$BASE/whitelist#data" h [j data]
        $::_client shared set_audience -audience whitelist -members {romeo@example.net juliet@example.net}
        shared_settle
        list $first $again [lsort -unique [shared_owner_writes]]
    } -result [list [list [list affiliations $BASE/whitelist]] {} [list [list affiliations $BASE/whitelist] [list affiliations "$BASE/whitelist#data"]]]

# Our whitelist with both its nodes on the server, and the affiliations
# other devices gave them.
proc shared_whitelist {items data} {
    shared_up
    foreach {node affs} [list $::BASE/whitelist $items "$::BASE/whitelist#data" $data] {
        ::drafts_srv put $::acc $node x [j data]
        ::drafts_srv affiliate $::acc $node $affs
    }
    $::_client conn clear
}
proc shared_ask {what args} {
    set ::shared_r none
    $::_client shared $what -audience whitelist {*}$args \
        -command {apply {{r} { set ::shared_r $r }}} -onerror {apply {{m} { set ::shared_r "error: $m" }}}
    shared_settle
    return $::shared_r
}
proc shared_affs {} {
    list [::drafts_srv affiliations $::acc $::BASE/whitelist] \
        [::drafts_srv affiliations $::acc "$::BASE/whitelist#data"]
}

test shared-set-audience-takes-away-another-devices-readers {set_audience goes by the server's list of both nodes: a reader another device let in loses the items and the bytes, whatever let them read, one chosen stays, and the account itself is never written; an outcast stays one} \
    {*}$shared_env -body {
        shared_whitelist {romeo@example.net member juliet@example.net member paris@example.net outcast} \
            {romeo@example.net member tybalt@example.net publisher nurse@example.net owner}
        set r [shared_ask set_audience -members [list juliet@example.net $acc]]
        set own [lmap st [$::_client conn get_written] {
            if {$acc ni [xsearch $st pubsub affiliations affiliation -gather @jid]} continue
            set st
        }]
        set first [shared_affs]
        list [dict get $r members] [dict get $r source] $first $own \
            [dict get [shared_ask set_audience -members {}] members] [shared_affs]
    } -result {juliet@example.net server {{juliet@example.net member paris@example.net outcast} {juliet@example.net member}} {} {} {{paris@example.net outcast} {}}}

test shared-set-audience-keeps-a-chosen-owner {a chosen reader who owns the node or publishes to it stays what they are} \
    {*}$shared_env -body {
        shared_whitelist {nurse@example.net owner} {nurse@example.net publisher}
        shared_ask set_audience -members nurse@example.net
        shared_affs
    } -result {{nurse@example.net owner} {nurse@example.net publisher}}

test shared-set-audience-fails-unless-both-nodes-took-it {an error when the list of either node cannot be read or changed; UNSUPPORTED only where the server lacks it} \
    {*}$shared_env -body {
        set out {}
        shared_whitelist {romeo@example.net member} {romeo@example.net member}
        foreach {node type cond} [list \
            $BASE/whitelist get forbidden "$BASE/whitelist#data" get feature-not-implemented \
            $BASE/whitelist set not-allowed "$BASE/whitelist#data" set not-acceptable] {
            foreach n [list $BASE/whitelist "$BASE/whitelist#data"] { ::drafts_srv affiliate $acc $n {romeo@example.net member} }
            ::drafts_srv refuse_affiliations $node $type $cond
            lappend out [shared_ask set_audience -members {}]
            ::drafts_srv refuse_affiliations $node $type ""
        }
        join $out \n
    } -result {error: shared set_audience: the server did not change who reads: forbidden
error: shared set_audience: UNSUPPORTED: the server did not change who reads: feature-not-implemented
error: shared set_audience: the server did not change who reads: not-allowed
error: shared set_audience: UNSUPPORTED: the server did not change who reads: not-acceptable}

test shared-set-audience-calls-side-by-side-end-as-the-last {two calls made before the server answered either leave the readers of the second} \
    {*}$shared_env -body {
        shared_whitelist {} {}
        $::_client shared set_audience -audience whitelist -members romeo@example.net
        shared_ask set_audience -members {}
        set out [shared_affs]
        $::_client shared set_audience -audience whitelist -members {}
        shared_ask set_audience -members romeo@example.net
        list $out [shared_affs]
    } -result {{{} {}} {{romeo@example.net member} {romeo@example.net member}}}

test shared-audience-is-the-servers-word {audience names the readers of either node as the server has them, not this device's note; where the server does not say, has neither node or cannot be asked, it is this device's choice and says so} \
    {*}$shared_env -body {
        shared_up
        set out [list [shared_ask set_audience -members romeo@example.net] [shared_ask audience]]
        shared_whitelist {juliet@example.net member} {nurse@example.net publisher paris@example.net outcast}
        lappend out [shared_ask audience]
        ::drafts_srv refuse_affiliations "$BASE/whitelist#data" get forbidden
        lappend out [shared_ask audience]
        ::drafts_srv refuse_affiliations "$BASE/whitelist#data" get ""
        $::_client conn fire_state disconnected
        lappend out [shared_ask audience]
        lmap r $out { list [dict get $r members] [dict get $r source] }
    } -result {{romeo@example.net device} {romeo@example.net device} {{juliet@example.net nurse@example.net} server} {romeo@example.net device} {romeo@example.net device}}

test shared-roster-audience-is-the-servers-word {the roster audience's groups are read from the nodes' configuration, and set_audience writes the whole list to both} \
    {*}$shared_env -body {
        shared_up
        set ::shared_said {}
        $::_client shared audience -audience roster -command {apply {{r} { lappend ::shared_said $r }}}
        $::_client shared set_audience -audience roster -groups {Friends} -command {apply {{r} { lappend ::shared_said $r }}}
        for {set i 0} {$i < 6} {incr i} {
            update
            foreach st [$::_client conn get_written] {
                set c [lindex [xsearch $st pubsub configure] 0]
                if {$c eq ""} continue
                set id [xsearch $st -get @id]
                if {[info exists ::shared_seen($id)]} continue
                set ::shared_seen($id) [list [xsearch $st -get @type] [xsearch $c -get @node] \
                    [xsearch $c x field @var pubsub#roster_groups_allowed value -gather body]]
                if {[xsearch $st -get @type] eq "set"} {
                    $::_client conn feed [j iq -type result -id $id -from $acc]
                    continue
                }
                $::_client conn feed [j iq -type result -id $id -from $acc {
                    j pubsub -ns http://jabber.org/protocol/pubsub#owner {
                        j configure -node [xsearch $c -get @node] {
                            j x -ns jabber:x:data -type form {
                                j field -var pubsub#access_model -type list-single { j value -body roster }
                                j field -var pubsub#roster_groups_allowed -type list-multi {
                                    j value -body Family
                                    j value -body Work
                                }
                            }
                        }
                    }
                }]
            }
        }
        set sets [lsort [lmap {id v} [array get ::shared_seen] {
            if {[lindex $v 0] ne "set"} continue
            lrange $v 1 end
        }]]
        list [lmap r $::shared_said { list [dict get $r groups] [dict get $r source] }] $sets
    } -cleanup {
        unset -nocomplain ::shared_seen ::shared_said
        ::drafts_h::cleanup
    } -result [list {{{Family Work} server} {Friends server}} \
        [list [list $BASE/roster Friends] [list "$BASE/roster#data" Friends]]]

cleanupTests
