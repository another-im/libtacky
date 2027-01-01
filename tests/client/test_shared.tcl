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

# -- an old copy the server will not take away -----------------------------

# What a stranger reads under $key in the node of $aud, "" for nothing.
proc shared_read {aud key} {
    set p [::drafts_srv item $::acc $::BASE/$aud $key]
    if {$p eq ""} { return "" }
    return [xsearch $p value -get body]
}

# `shared $what` with $args, settled: ok, or the error's code and words.
proc shared_do {what args} {
    set ::shared_r none
    $::_client shared $what {*}$args -command {apply {{r} { set ::shared_r ok }}} \
        -onerror {apply {{m} {
            set ::shared_r [list [lindex [dict getdef [::tacky::xmpp::refusal::current] code {}] end] $m]
        }}}
    shared_settle
    return $::shared_r
}

# The key moved from open to presence while the server refuses to take the
# old item away: what the publish answered.
proc shared_left_open {} {
    shared_up
    shared_do publish -key cover -value ONE -audience open
    ::drafts_srv refuse $::BASE/open resource-constraint
    return [shared_do publish -key cover -value TWO -audience presence]
}

# The module as the next start makes it, over the same store, signed in.
proc shared_restart {} {
    tacky_shared create ::shared_again -client $::_client
    ::shared_again OnReady
    shared_settle
    ::shared_again destroy
}

test shared-an-old-copy-left-is-an-error {a move to a smaller audience whose old item the server will not take away answers an error that says so, with <Failed>; the new item is published and held} \
    {*}$shared_env -body {
        tacky listen shared <Failed> {apply {{ev} { lappend ::shared_events [list failed [dict get $ev -op] [dict get $ev -key]] }}}
        set r [shared_left_open]
        list [lindex $r 0] [string match "*old item may still be read in open*" [lindex $r 1]] \
            [shared_read open cover] [shared_read presence cover] \
            [dict get [$::_client shared get -jid $acc -key cover] value] [lsearch -all -inline $::shared_events failed*]
    } -result {OLD_COPY 1 ONE TWO TWO {{failed retract_old cover}}}

test shared-an-old-copy-left-goes-at-the-next-publish {the next publish of the key has the old item taken away, and answers an error until it is} \
    {*}$shared_env -body {
        shared_left_open
        set out [list [lindex [shared_do publish -key cover -value THREE -audience presence] 0] [shared_read open cover]]
        ::drafts_srv accept $BASE/open
        lappend out [shared_do publish -key cover -value FOUR -audience presence] [shared_read open cover] [shared_read presence cover]
    } -result {OLD_COPY ONE ok {} FOUR}

test shared-retract-succeeds-only-with-no-copy-left {retract takes every copy away: an error while the server keeps one, and success once none is left} \
    {*}$shared_env -body {
        shared_left_open
        set r [shared_do retract -key cover]
        set out [list [lindex $r 0] [string match "*may still be read in open: *" [lindex $r 1]] \
            [shared_read open cover] [shared_read presence cover] \
            [dict get [$::_client shared get -jid $acc -key cover] exists]]
        ::drafts_srv accept $BASE/open
        lappend out [shared_do retract -key cover] [shared_read open cover] [$::_client shared Meta old]
    } -result {OLD_COPY 1 ONE {} 0 ok {} {}}

test shared-an-old-copy-left-goes-at-the-next-start {the old audience is remembered over a restart: the next start takes the old item away, and never shows it as ours; a start at which the server refuses again leaves it for the one after} \
    {*}$shared_env -body {
        shared_left_open
        shared_restart
        set out [list [shared_read open cover] [dict get [$::_client shared get -jid $acc -key cover] value]]
        ::drafts_srv accept $BASE/open
        shared_restart
        lappend out [shared_read open cover] [shared_read presence cover] \
            [dict get [$::_client shared get -jid $acc -key cover] value] [$::_client shared Meta old]
    } -result {ONE TWO {} TWO TWO {}}

test shared-a-half-done-retract-is-finished-at-the-next-start {a retract that left the old copy is finished at the next start, and the old item does not come back as ours} \
    {*}$shared_env -body {
        shared_left_open
        shared_do retract -key cover
        shared_restart
        set out [list [shared_read open cover] [dict get [$::_client shared get -jid $acc -key cover] exists]]
        ::drafts_srv accept $BASE/open
        shared_restart
        lappend out [shared_read open cover] [dict get [$::_client shared get -jid $acc -key cover] exists]
    } -result {ONE 0 {} 0}

test shared-a-move-cut-off-before-its-answer {the stream goes, or the program ends, before a move is answered: where the server had taken the new item the next start takes the old one away; where it had not, the item stays as it was} \
    {*}$shared_env -body {
        shared_up
        shared_do publish -key there -value ONE -audience open
        shared_do publish -key not -value ONE -audience open
        ::drafts_srv hold $BASE/presence
        $::_client shared publish -key there -value TWO -audience presence -command {apply {{r} {}}} -onerror {apply {{m} {}}}
        $::_client shared publish -key not -value TWO -audience presence -command {apply {{r} {}}} -onerror {apply {{m} {}}}
        ::drafts_srv put $acc $BASE/presence there [shared_payload TWO {} [expr {[tacky::clock microseconds] + 1}]]
        ::drafts_srv swallow ::drafts_probe_c
        ::drafts_srv unhold $BASE/presence
        shared_restart
        list [shared_read open there] [shared_read presence there] \
            [shared_read open not] [dict get [$::_client shared get -jid $acc -key not] audience] [$::_client shared Meta old]
    } -result {{} TWO ONE open {}}

test shared-a-refused-move-leaves-the-item {a move the server refuses takes nothing away, then or at the next start} \
    {*}$shared_env -body {
        shared_up
        shared_do publish -key cover -value ONE -audience open
        ::drafts_srv refuse $BASE/presence forbidden
        set out [list [string match "*refused it*" [lindex [shared_do publish -key cover -value TWO -audience presence] 1]] [$::_client shared Meta old]]
        shared_restart
        lappend out [shared_read open cover] [dict get [$::_client shared get -jid $acc -key cover] audience]
    } -result {1 {} ONE open}

test shared-what-another-device-published-since-is-no-old-copy {an item another device of ours published to the old audience since is not taken away at the next start} \
    {*}$shared_env -body {
        shared_left_open
        ::drafts_srv accept $BASE/open
        ::drafts_srv put $acc $BASE/open cover [shared_payload NEW {} [expr {[tacky::clock microseconds] + 1000000}]]
        shared_restart
        list [shared_read open cover] [dict get [$::_client shared get -jid $acc -key cover] value] [$::_client shared Meta old]
    } -result {NEW NEW {}}

test shared-an-old-copy-is-not-taken-from-a-node-not-read {a start at which the old audience's node could not be read takes nothing from it and remembers it} \
    {*}$shared_env -body {
        shared_left_open
        ::drafts_srv accept $BASE/open
        ::drafts_srv refuse_read $BASE/open internal-server-error
        shared_restart
        set out [list [shared_read open cover]]
        ::drafts_srv accept $BASE/open
        shared_restart
        lappend out [shared_read open cover]
    } -result {ONE {}}

test shared-retract-takes-a-copy-another-device-left {a copy this device did not leave, found as the nodes are read, goes with the key's retraction} \
    {*}$shared_env -body {
        shared_up
        ::drafts_srv put $acc $BASE/open cover [shared_payload OLD {} 5]
        ::drafts_srv put $acc $BASE/presence cover [shared_payload NEW {} 6]
        $::_client shared OnReady
        shared_settle
        list [dict get [$::_client shared get -jid $acc -key cover] value] [shared_do retract -key cover] \
            [shared_read open cover] [shared_read presence cover]
    } -result {NEW ok {} {}}

test shared-a-move-is-newer-whatever-the-clock {the clock set back between two publishes: the second still has the higher ts, by which every reader takes it for the newer} \
    {*}$shared_env -body {
        shared_up
        tacky::clock freeze 2000000000000000
        shared_do publish -key cover -value ONE -audience open
        set one [dict get [$::_client shared get -jid $acc -key cover] ts]
        tacky::clock freeze 1900000000000000
        shared_do publish -key cover -value TWO -audience presence
        expr {[dict get [$::_client shared get -jid $acc -key cover] ts] > $one}
    } -result 1

test shared-bytes-the-server-keeps-are-asked-away-again {bytes no item names whose retraction the server refused are retracted after the next publish} \
    {*}$shared_env -body {
        shared_up
        set h [lindex [shared_put old-picture open] 1]
        shared_do publish -key cover -value ONE -audience open -blobs [list $h]
        ::drafts_srv refuse "$BASE/open#data" resource-constraint
        shared_do publish -key cover -value TWO -audience presence
        set left [expr {[::drafts_srv item $acc "$BASE/open#data" $h] ne ""}]
        ::drafts_srv accept "$BASE/open#data"
        shared_do publish -key cover -value THREE -audience presence
        list $left [::drafts_srv item $acc "$BASE/open#data" $h]
    } -result {1 {}}

# -- the review of #204: answers that never come, and one after another ------

# The audiences whose node a retraction of `cover` went to.
proc shared_gone_from {} {
    set out {}
    foreach st [$::_client conn get_written] {
        set node [xsearch $st pubsub retract -get @node]
        if {$node ne "" && [xsearch $st pubsub retract item -get @id] eq "cover"} { lappend out [lindex [split $node /] end] }
    }
    return $out
}
proc shared_note {} { $::_client shared Meta old }
# `shared $what` asked and not waited for; its answer goes to ::shared_bg.
proc shared_ask {what args} {
    $::_client shared $what {*}$args -command {apply {{r} { lappend ::shared_bg ok }}} \
        -onerror {apply {{m} { lappend ::shared_bg error }}}
}
# A move from open to presence that the server took, its answer lost: the iq
# layer's own timeout.
proc shared_timed_out {} {
    set ::shared_bg {}
    shared_up
    shared_do publish -key cover -value ONE -audience open
    ::drafts_srv hold $::BASE/presence
    $::_client iq configure -default-timeout 100
    shared_ask publish -key cover -value TWO -audience presence
    shared_settle
    ::drafts_srv put $::acc $::BASE/presence cover [shared_payload TWO {} [expr {[tacky::clock microseconds] + 1}]]
    ::drafts_srv swallow ::drafts_probe_c
    after 300 { set ::shared_waited 1 }
    vwait ::shared_waited
    ::drafts_srv unhold $::BASE/presence
    $::_client iq configure -default-timeout 60000
}

test shared-a-retract-refused-is-a-plain-error {a retract of the item itself refused: an error with no OLD_COPY, and the item stays} \
    {*}$shared_env -body {
        shared_up
        shared_do publish -key cover -value ONE -audience open
        ::drafts_srv refuse $BASE/open resource-constraint
        set r [shared_do retract -key cover]
        list [expr {"OLD_COPY" in [lindex $r 0]}] [string match "Could not retract cover from $BASE/open: *" [lindex $r 1]] \
            [dict get [$::_client shared get -jid $acc -key cover] value]
    } -result {0 1 ONE}

test shared-a-move-timed-out-keeps-its-note {a move whose answer never came may have been done: the old audience stays noted, and the next start takes the old item away} \
    {*}$shared_env -body {
        shared_timed_out
        set out [list $::shared_bg [dict keys [dict getdef [shared_note] cover {}]]]
        shared_restart
        lappend out [shared_read open cover] [shared_read presence cover] [shared_note]
    } -result {error open {} TWO {}}

test shared-a-retract-after-a-move-timed-out {a retract after a move whose answer never came takes the new copy too} \
    {*}$shared_env -body {
        shared_timed_out
        list [shared_do retract -key cover] [shared_read open cover] [shared_read presence cover]
    } -result {ok {} {}}

test shared-a-refusal-leaves-the-next-moves-note {two moves at once, the first refused, the second done and its answer lost: the next start takes the old item away} \
    {*}$shared_env -body {
        shared_up
        set ::shared_bg {}
        shared_do publish -key cover -value ONE -audience open
        ::drafts_srv refuse $BASE/presence resource-constraint
        ::drafts_probe_c clear
        shared_ask publish -key cover -value TWO -audience presence
        shared_ask publish -key cover -value THREE -audience presence
        set first [lindex [::drafts_probe_c written] 0]
        $::_client conn feed [::drafts_srv Reply $first $acc]
        update
        set out [list $::shared_bg]
        ::drafts_srv put $acc $BASE/presence cover [shared_payload THREE {} [expr {[tacky::clock microseconds] + 1}]]
        ::drafts_srv swallow ::drafts_probe_c
        ::drafts_srv accept $BASE/presence
        shared_restart
        lappend out [shared_read open cover] [shared_read presence cover]
    } -result {error {} THREE}

test shared-a-start-does-not-take-what-is-being-published {an item published to the noted audience while the start still reads the nodes is not taken away as the old one} \
    {*}$shared_env -body {
        shared_left_open
        ::drafts_srv accept $BASE/open
        $::_client shared OnReady
        set ::shared_bg {}
        shared_ask publish -key cover -value BACK -audience open
        shared_settle
        list $::shared_bg [shared_read open cover] [shared_read presence cover] \
            [dict get [$::_client shared get -jid $acc -key cover] value] [shared_note]
    } -result {ok BACK {} BACK {}}

test shared-there-and-back-refused {a move and the way back at once, the way back refused: the first is done whole, no copy of the old item is left} \
    {*}$shared_env -body {
        shared_up
        shared_do publish -key cover -value ONE -audience open
        set ::shared_bg {}
        ::drafts_srv refuse $BASE/open resource-constraint cover
        shared_ask publish -key cover -value TWO -audience presence
        shared_ask publish -key cover -value THREE -audience open
        shared_settle
        list $::shared_bg [shared_read open cover] [shared_read presence cover] \
            [dict get [$::_client shared get -jid $acc -key cover] value] [shared_note]
    } -result {{ok error} {} TWO TWO {}}

test shared-publish-asks-nodes-not-read-too {an item in a node that could not be read at the start, which this device knows nothing of, goes with the next publish of the key; refused, it is noted and goes at a later start} \
    {*}$shared_env -body {
        ::drafts_h::up $::_client $acc laptop
        set out {}
        foreach {key cond} {cover "" photo resource-constraint} {
            ::drafts_srv put $acc $BASE/open $key [shared_payload PUBLIC {} 5]
            ::drafts_srv fail_read $BASE/open internal-server-error
            $::_client shared OnReady
            shared_settle
            if {$cond ne ""} { ::drafts_srv refuse $BASE/open $cond }
            lappend out [lindex [shared_do publish -key $key -value PRIVATE -audience presence] 0] [shared_read open $key]
            ::drafts_srv accept $BASE/open
            ::drafts_srv mend_read $BASE/open
            shared_restart
            lappend out [shared_read open $key] [shared_read presence $key] [shared_note]
        }
        set out
    } -result {ok {} {} PRIVATE {} OLD_COPY PUBLIC {} PRIVATE {}}

test shared-a-half-retract-of-a-node-not-read {a retract refused by a node that could not be read is finished at the next start, and the item does not come back} \
    {*}$shared_env -body {
        shared_up
        shared_do publish -key cover -value TWO -audience presence
        ::drafts_srv put $acc $BASE/open cover [shared_payload ONE {} 5]
        ::drafts_srv fail_read $BASE/open internal-server-error
        $::_client shared OnReady
        shared_settle
        ::drafts_srv refuse $BASE/open resource-constraint
        set out [list [lindex [shared_do retract -key cover] 0]]
        ::drafts_srv mend_read $BASE/open
        ::drafts_srv accept $BASE/open
        shared_restart
        lappend out [shared_read open cover] [dict get [$::_client shared get -jid $acc -key cover] exists] [shared_note]
    } -result {OLD_COPY {} 0 {}}

test shared-bytes-are-ours-to-take-until-they-are-gone {the program ends after the retraction of bytes went out and before its answer: a start an hour or more after they were put asks again} \
    {*}$shared_env -body {
        shared_up
        set h [lindex [shared_put old-picture open] 1]
        shared_do publish -key cover -value ONE -audience open -blobs [list $h]
        ::drafts_probe_c clear
        set ::shared_bg {}
        shared_ask publish -key cover -value TWO -audience presence
        $::_client conn feed [::drafts_srv Reply [lindex [::drafts_probe_c written] 0] $acc]
        update
        ::drafts_srv swallow ::drafts_probe_c
        set out [list [expr {[::drafts_srv item $acc "$BASE/open#data" $h] ne ""}]]
        $::_client shared PutMeta puts [list $h 1]
        shared_restart
        lappend out [::drafts_srv item $acc "$BASE/open#data" $h] [$::_client shared Meta blobs]
    } -result {1 {} {open {}}}

test shared-bytes-another-device-put-go-with-their-item {the bytes of an item another device of ours put go once the item is moved away, at a start an hour or more after, unless another item there names them; not at once, as that device may have just put them for its next item} \
    {*}$shared_env -body {
        shared_up
        foreach b {one two} {
            set $b [shared_hex $b]
            ::drafts_srv put $acc "$BASE/open#data" [set $b] [j data -ns $BASE#data -body [binary encode base64 $b]]
        }
        ::drafts_srv put $acc $BASE/open cover [shared_payload ONE [list $one 3 $two 3]]
        ::drafts_srv put $acc $BASE/open other [shared_payload ONE [list $two 3]]
        $::_client shared OnReady
        shared_settle
        set there {lmap h [list $one $two] { expr {[::drafts_srv item $acc "$BASE/open#data" $h] ne ""} }}
        set out [list [shared_do publish -key cover -value TWO -audience presence] [eval $there]]
        shared_restart
        lappend out [eval $there]
        $::_client shared PutMeta puts [list $one 1 $two 1]
        shared_restart
        lappend out [eval $there]
    } -result {ok {1 1} {1 1} {0 1}}

test shared-bytes-of-a-publish-unanswered-stay {the bytes of a publish whose answer never came are not swept after the next publish of another key: the item may name them} \
    {*}$shared_env -body {
        shared_up
        set h [lindex [shared_put picture presence] 1]
        $::_client iq configure -default-timeout 100
        ::drafts_srv hold $BASE/presence
        ::drafts_probe_c clear
        set ::shared_bg {}
        shared_ask publish -key cover -value ONE -audience presence -blobs [list $h]
        ::drafts_srv Reply [lindex [::drafts_probe_c written] 0] $acc
        ::drafts_srv swallow ::drafts_probe_c
        after 300 { set ::shared_waited 1 }
        vwait ::shared_waited
        $::_client iq configure -default-timeout 60000
        ::drafts_srv unhold $BASE/presence
        set out [list $::shared_bg [shared_do publish -key other -value x -audience open] [shared_read presence cover] \
            [expr {[::drafts_srv item $acc "$BASE/presence#data" $h] ne ""}]]
        shared_restart
        lappend out [expr {[::drafts_srv item $acc "$BASE/presence#data" $h] ne ""}]
    } -result {error ok ONE 1 1}

test shared-a-newer-item-is-not-taken-with-our-clock-ahead {our clock ten minutes ahead, a node not read and its retraction refused: an item another device published there since stays at the next start} \
    {*}$shared_env -body {
        shared_up
        set now [tacky::clock microseconds]
        mock_rename ::tacky_serverclock verdictOffset verdictOffset.real
        mock_proc ::tacky_serverclock verdictOffset {} { return -600000000 }
        try {
            shared_do publish -key cover -value TWO -audience presence
            ::drafts_srv fail_read $BASE/open internal-server-error
            $::_client shared OnReady
            shared_settle
            tacky::clock freeze [expr {$now + 600000000}]
            ::drafts_srv refuse $BASE/open resource-constraint
            set out [list [lindex [shared_do retract -key cover] 0]]
            ::drafts_srv accept $BASE/open
            ::drafts_srv mend_read $BASE/open
            ::drafts_srv put $acc $BASE/open cover [shared_payload THEIRS {} [expr {$now + 300000000}]]
            shared_restart
            lappend out [shared_read open cover] [dict get [$::_client shared get -jid $acc -key cover] value]
        } finally {
            mock_rename ::tacky_serverclock verdictOffset {}
            mock_rename ::tacky_serverclock verdictOffset.real verdictOffset
        }
    } -result {OLD_COPY THEIRS THEIRS}

test shared-a-resumed-stream-knows-its-nodes {after an interruption the nodes read stay known: a publish retracts nothing it knows to be absent, and a move the one old item; after the session's end it asks the rest again} \
    {*}$shared_env -body {
        shared_up
        $::_client shared OnReady
        shared_settle
        shared_do publish -key cover -value ONE -audience open
        $::_client bus publish <Interrupted>
        set out {}
        foreach aud {open presence} {
            $::_client conn clear
            lappend out [shared_do publish -key cover -value TWO -audience $aud] [shared_gone_from]
        }
        $::_client shared OnDisconnect
        $::_client conn clear
        lappend out [shared_do publish -key cover -value THREE -audience presence] [shared_gone_from]
    } -result {ok {} ok open ok {open roster whitelist}}

test shared-a-node-forbidden-holds-no-copy {a node this account may neither read nor write, where nothing of ours was ever published, is no old copy; one where it was is} \
    {*}$shared_env -body {
        shared_up
        ::drafts_srv refuse $BASE/whitelist forbidden
        ::drafts_srv refuse_read $BASE/whitelist forbidden
        $::_client shared OnReady
        shared_settle
        set out [list [shared_do publish -key cover -value ONE -audience open] [shared_do retract -key cover] [shared_note]]
        ::drafts_srv accept $BASE/whitelist
        shared_do publish -key cover -value ONE -audience whitelist
        ::drafts_srv refuse $BASE/whitelist forbidden
        lappend out [lindex [shared_do publish -key cover -value TWO -audience presence] 0]
    } -result {ok ok {} OLD_COPY}

test shared-an-error-in-an-answer-does-not-block-the-key {an error thrown as an answer is handled ends that publish with an error, and the ones after it go on} \
    {*}$shared_env -body {
        shared_up
        set ::shared_bg {}
        mock_rename ::tacky_shared AudienceAfterPublish AudienceAfterPublish.real
        mock_proc ::tacky_shared AudienceAfterPublish {aud node} { error "send refused" }
        try {
            shared_ask publish -key cover -value ONE -audience roster
            shared_ask publish -key cover -value TWO -audience presence
            shared_ask retract -key cover
            shared_settle
        } finally {
            mock_rename ::tacky_shared AudienceAfterPublish {}
            mock_rename ::tacky_shared AudienceAfterPublish.real AudienceAfterPublish
        }
        list [lsort $::shared_bg] [shared_read roster cover] [shared_read presence cover]
    } -result {{error ok ok} {} {}}

test shared-bytes-of-a-publish-waiting-stay {bytes named by a publish that waits for another of its key are not swept after the first} \
    {*}$shared_env -body {
        shared_up
        set h [lindex [shared_put picture presence] 1]
        set ::shared_bg {}
        shared_ask publish -key cover -value ONE -audience presence
        shared_ask publish -key cover -value TWO -audience presence -blobs [list $h]
        shared_settle
        list $::shared_bg [shared_read presence cover] [expr {[::drafts_srv item $acc "$BASE/presence#data" $h] ne ""}] \
            [expr {[$::_client shared blob -hash $h] ne ""}]
    } -result {{ok ok} TWO 1 1}

test shared-newer-than-every-copy {the clock set back: the new item is above an old copy the server keeps, and not above the held item alone} \
    {*}$shared_env -body {
        shared_up
        tacky::clock freeze 2000000000000000
        shared_do publish -key cover -value ONE -audience open
        ::drafts_srv refuse $BASE/open resource-constraint
        shared_do publish -key cover -value TWO -audience presence
        shared_do retract -key cover
        tacky::clock freeze 1900000000000000
        shared_do publish -key cover -value THREE -audience presence
        foreach aud {open presence} { lappend ts [xsearch [::drafts_srv item $acc $BASE/$aud cover] -get @ts] }
        expr {[lindex $ts 1] > [lindex $ts 0]}
    } -result 1

test shared-a-retract-right-after-a-publish {a publish to the roster, which first asks for the node, and a retract at once: both are done, in that order} \
    {*}$shared_env -body {
        shared_up
        set ::shared_bg {}
        shared_ask publish -key cover -value ONE -audience roster
        shared_ask retract -key cover
        shared_settle
        list $::shared_bg [shared_read roster cover] [dict get [$::_client shared get -jid $acc -key cover] exists]
    } -result {{ok ok} {} 0}

test shared-a-waiting-publish-that-raises-is-answered {a publish that waited and raises as its turn comes answers its -onerror, and the one after it goes on} \
    {*}$shared_env -body {
        shared_up
        set ::shared_bg {}
        mock_rename ::tacky_shared Probe Probe.real
        mock_proc ::tacky_shared Probe {aud node cmd} {
            if {$aud eq "open"} { error "cannot" }
            $self Probe.real $aud $node $cmd
        }
        try {
            foreach {v aud} {ONE presence TWO open THREE presence} { shared_ask publish -key cover -value $v -audience $aud }
            shared_settle
        } finally {
            mock_rename ::tacky_shared Probe {}
            mock_rename ::tacky_shared Probe.real Probe
        }
        list [lsort $::shared_bg] [shared_read presence cover] [shared_note]
    } -result {{error ok ok} THREE {}}

# Every order of two requests (SHARED_MODEL=3: of three, minutes) after a key stands in `open`, against a server
# that takes, refuses, or takes or loses without an answer each publish and
# each retraction, or after which the program ends; asked one after the
# other or at once; with the server's events and without. What must hold:
#   told ok: after a publish the item asked for is the only copy, after a
#     retract there is none (judged at once, for the last asked);
#   refused: nothing of it is ever seen;
#   after the next start, with the server well again: one copy at most, the
#     one held here, no note left; none only if a retract was asked; and the
#     next publish is right.
namespace eval ::shared_model {
    variable Did {}
    variable Seen {}
    variable Now ""
    variable WELL {V0 {ok ok} V1 {ok ok} V2 {ok ok} V3 {ok ok} V4 {ok ok} R1 {ok ok} R2 {ok ok} R3 {ok ok}}
    proc copies {} {
        set out {}
        foreach aud {open presence roster whitelist} {
            set p [::drafts_srv item $::acc $::BASE/$aud m]
            if {$p ne ""} { lappend out $aud [xsearch $p value -get body] }
        }
        return $out
    }
    proc failure {id cond} {
        j iq -type error -id $id -from $::acc { j error -type wait { j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas } }
    }
    # What the client wrote answered by PLAN: request -> {publish take},
    # what comes of the publish of it and of the retractions after that;
    # each ok, refused, took (and no answer), lost, or end-took, end-lost:
    # the program ends there. 1 when it did.
    proc serve {plan events} {
        variable Seen
        variable Now
        while {1} {
            set new {}
            foreach s [$::_client conn get_written] {
                if {[dict get $s tag] ne "iq" || [xsearch $s -get @type] ni {get set}} continue
                set id [xsearch $s -get @id]
                if {[dict exists $Seen $id]} continue
                dict set Seen $id 1
                lappend new $s
            }
            if {![llength $new]} { return 0 }
            foreach s $new {
                set id [xsearch $s -get @id]
                set what ""
                if {[xsearch $s pubsub publish item -get @id] eq "m"} {
                    set Now [xsearch $s pubsub publish item shared value -get body]
                    set what [lindex [dict get $plan $Now] 0]
                } elseif {[xsearch $s pubsub retract item -get @id] eq "m"} {
                    set what [lindex [dict get $plan [Under]] 1]
                }
                if {$what eq "refused"} { $::_client conn feed [failure $id resource-constraint]; continue }
                set reply [expr {$what in {lost end-lost} ? "" : [::drafts_srv Reply $s $::acc]}]
                if {$what in {end-took end-lost}} { return 1 }
                if {$events && $what ne "" && $reply ne "" && [xsearch $reply -get @type] eq "result"} { tell $s }
                if {$what in {took lost}} { set reply [failure $id remote-server-timeout] }
                if {$reply ne ""} { $::_client conn feed $reply }
            }
        }
    }
    # The request whose retraction is out: the retract under way, or the
    # publish answered last.
    proc Under {} {
        variable Now
        set op [lindex [dict getdef [set [$::_client shared info vars Ops]] m {}] 0]
        set n [expr {[lindex $op 2] eq "" ? [lindex [lindex $op 1] 2 end] : ""}]
        if {[string is integer -strict $n] } { return R$n }
        return $Now
    }
    proc tell {s} {
        set pub [lindex [xsearch $s pubsub publish] 0]
        set node [xsearch $s pubsub [expr {$pub ne "" ? "publish" : "retract"}] -get @node]
        $::_client conn feed [j message -from $::acc -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event {
                j items -node $node {
                    if {$pub ne ""} { foreach it [xsearch $pub item] { j #as-is $it } } else { j retract -id m }
                }
            }
        }]
    }
    proc told {n how args} { variable Did; dict set Did $n $how }
    proc ask {n what} {
        set args [expr {$what eq "retract" ? [list retract] : [list publish -value V$n -audience $what]}]
        $::_client shared {*}$args -key m -command [list ::shared_model::told $n ok] \
            -onerror [list ::shared_model::told $n error]
    }
    # The program started again: what the module keeps in memory gone.
    proc again {} {
        variable Seen
        variable WELL
        foreach v {Copies Ops OwnReads LastTs PutsInFlight BlobsLeaving ReadNodes Lost Adopted} {
            set [$::_client shared info vars $v] {}
        }
        foreach s [$::_client conn get_written] { dict set Seen [xsearch $s -get @id] 1 }
        $::_client shared OnReady
        serve $WELL 1
    }
    # One run: "" or what was wrong.
    proc run {ops together events} {
        variable Did
        variable Now
        variable WELL
        foreach aud {open presence roster whitelist} { ::drafts_srv drop $::acc $::BASE/$aud }
        $::_client shared PutItem $::acc m ""
        $::_client shared PutMeta old {}
        again
        $::_client conn clear
        set Did {}
        set Now V0
        ask 0 open
        serve $WELL $events
        set plan $WELL
        set ended 0
        set n 0
        foreach op $ops {
            incr n
            lassign $op what p t
            dict set plan [expr {$what eq "retract" ? "R" : "V"}]$n [list $p $t]
            if {$together && $n < [llength $ops]} continue
            for {set i [expr {$together ? 1 : $n}]} {$i <= $n} {incr i} { ask $i [lindex $ops $i-1 0] }
            set ended [serve $plan $events]
            if {$ended} break
        }
        set have [copies]
        set last [llength $ops]
        set what [lindex $ops end 0]
        set want [expr {$what eq "retract" ? {} : [list $what V$last]}]
        if {!$ended} {
            if {[dict size $Did] != $last + 1} { return "not answered: $Did" }
            if {[dict get $Did $last] eq "ok" && $have ne $want} { return "told ok, and there is $have" }
        }
        again
        set have [copies]
        set held [$::_client shared get -jid $::acc -key m]
        set mine [expr {[dict get $held exists] ? [list [dict get $held audience] [dict get $held value]] : {}}]
        if {[llength $have] > 2} { return "after a start: $have" }
        if {$mine ne $have} { return "after a start: here $mine, there $have" }
        if {[$::_client shared Meta old] ne ""} { return "after a start: noted [$::_client shared Meta old]" }
        if {![llength $have] && "retract" ni [lmap op $ops {lindex $op 0}]} { return "lost" }
        if {[dict getdef $Did $last ""] eq "ok" && $have ne $want} { return "told ok, after a start $have" }
        set n 0
        foreach op $ops {
            incr n
            if {[lindex $op 1] eq "refused" && [lindex $have 1] eq "V$n"} { return "refused, and there is $have" }
        }
        ask 4 presence
        serve $WELL $events
        if {[dict getdef $Did 4 ""] ne "ok" || [copies] ne {presence V4}} {
            return "then a publish: [dict getdef $Did 4 {}] [copies]"
        }
        return ""
    }
    proc all {} {
        set long [expr {[info exists ::env(SHARED_MODEL)] && $::env(SHARED_MODEL) == 3}]
        set ends [expr {$long ? {ok refused took lost} : {ok refused took lost end-took end-lost}}]
        set ops {}
        foreach aud {open presence} {
            foreach p $ends {
                # (what comes of the retractions tells only of one published)
                foreach t [expr {$p eq "ok" ? $ends : "ok"}] { lappend ops [list $aud $p $t] }
            }
        }
        foreach t $ends { lappend ops [list retract "" $t] }
        set orders {}
        foreach one $ops { foreach two $ops { lappend orders [list $one $two] } }
        if {$long} { set orders [concat {*}[lmap o $orders { lmap three $ops { list {*}$o $three } }]] }
        set bad {}
        set n 0
        foreach order $orders {
            foreach together {0 1} {
                foreach events {0 1} {
                    incr n
                    set r [run $order $together $events]
                    if {$r ne ""} { lappend bad "[join $order { | }], together $together events $events: $r" }
                }
            }
        }
        return [list $n $bad]
    }
}

test shared-every-order-of-two {every order of two requests, and of what becomes of them: what is told is so, one copy at most is left after the next start, and nothing is lost} \
    {*}$shared_env -body {
        shared_up
        shared_settle
        lassign [::shared_model::all] n bad
        if {[llength $bad]} { return "[llength $bad] of $n:\n[join [lrange $bad 0 40] \n]" }
        expr {$n >= 3136}
    } -result 1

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
