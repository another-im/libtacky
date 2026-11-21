# XEP-0501 Pubsub Stories (stories.tcl, since 1.2.0; its entry procs read
# the XEP's example in test_stubs_social): our own story published after
# its upload and retracted when it expires, a contact's told and kept until
# it expires, listing, viewed state and deleting.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

set acc user@test.example.com
set SN urn:xmpp:pubsub-social-feed:stories:0
set PS http://jabber.org/protocol/pubsub
set PSE http://jabber.org/protocol/pubsub#event

set common [tacky_env -mock conn -account $acc -capture-emit 1 -extra-setup {
    $::_client conn configure -bound-jid user@test.example.com/res
    $::_client conn fire_ready 0
    $::_client conn clear
    $::_client roster StoreItem [j item -jid alice@test.example.com -subscription both]
    set ::st_answered {}
    array unset ::st_expire
}]

proc st_last {} { lindex [$::_client conn get_written] end }
proc st_answer {{type result} {script {}}} {
    set iq [st_last]
    set from [xsearch $iq -get @to]
    $::_client conn feed [uplevel 1 [list j iq -type $type -id [xsearch $iq -get @id] -from $from $script]]
    update
    st_disco
}
proc st_refuse {condition} {
    st_answer error [list j error -type cancel [list j $condition -ns urn:ietf:params:xml:ns:xmpp-stanzas]]
}
proc st_call {method args} {
    set ::st_r NONE
    if {[catch {$::_client stories $method {*}$args \
            -command {apply {{r} { set ::st_r [list ok $r] }}} \
            -onerror {apply {{m} { set ::st_r [list error $m] }}}} e]} {
        set ::st_r [list error $e]
    }
    update
    return $::st_r
}
proc st_events {name} {
    lmap e $::_emitted {
        if {[lindex $e 0] ne "stories" || [lindex $e 1] ne $name} continue
        dict remove [lrange $e 2 end] -acc
    }
}
proc st_wire {node} {
    set wrap [j stream -ns jabber:client { j #as-is $node }]
    lindex [dict get [::tacky::core::xml::parse [::tacky::core::xml::write $wrap]] children] 0
}
# A story item as a node holds it, published $ago seconds ago.
proc st_item {id ago {caption Beach} {links 1}} {
    set stamp [clock format [expr {[clock seconds] - $ago}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    set entry [stories::entry_node [dict create url https://up.example/$id.jpg mime image/jpeg \
        caption $caption published $stamp updated $stamp]]
    if {$links == 2} {
        dict lappend entry children [j link -rel enclosure -href https://up.example/two.jpg]
    }
    st_wire [j item -id $id { j #as-is $entry }]
}
proc st_notify {from script} {
    $::_client conn feed [st_wire [j message -from $from {
        j event -ns $::PSE { j items -node $::SN $script }
    }]]
    update
    st_disco
}
# Answer every disco#info of a stories node not answered yet (the node's
# item_expire, since 1.3.0): its meta-data names ::st_expire($jid) when set.
set ::st_answered {}
proc st_disco {} {
    foreach iq [$::_client conn get_written] {
        set q [lindex [xsearch $iq query -ns http://jabber.org/protocol/disco#info] 0]
        if {$q eq "" || [xsearch $q -get @node] ne $::SN} continue
        set id [xsearch $iq -get @id]
        if {$id in $::st_answered} continue
        lappend ::st_answered $id
        set to [xsearch $iq -get @to]
        $::_client conn feed [j iq -type result -id $id -from $to {
            j query -ns http://jabber.org/protocol/disco#info -node $::SN {
                j identity -category pubsub -type leaf
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body http://jabber.org/protocol/pubsub#meta-data }
                    j field -var pubsub#type { j value -body $::SN }
                    if {[info exists ::st_expire($to)]} {
                        j field -var pubsub#item_expire { j value -body $::st_expire($to) }
                    }
                }
            }
        }]
        update
    }
}

test stories-the-node-and-its-notify-are-advertised \
    {our caps name the stories namespace and its +notify (XEP-0501 §3), so contacts' stories come} \
    {*}$common -body {
        set vars [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
        list [expr {$::SN in $vars}] [expr {"$::SN+notify" in $vars}]
    } -result {1 1}

test stories-publish-refuses-what-it-cannot-send \
    {no file, or an -expires outside a minute to a week, is refused before anything is written} \
    {*}$common -body {
        set f [file join [::tcltest::temporaryDirectory] story-[pid].jpg]
        set h [open $f w]; puts $h x; close $h
        set n [llength [$::_client conn get_written]]
        set out [list [lindex [st_call publish -acc $acc -path /nonexistent.jpg] 0] \
            [lindex [st_call publish -acc $acc -path $f -expires 10] 0] \
            [lindex [st_call publish -acc $acc -path $f -expires 999999999] 0]]
        file delete $f
        list $out [expr {[llength [$::_client conn get_written]] == $n}]
    } -result {{error error error} 1}

test stories-an-uploaded-story-is-published-and-its-expiry-kept \
    {once uploaded, the story is an entry with one enclosure on our stories node, published with publish-options; its id is answered and its expiry kept in the store} \
    {*}$common -body {
        set ::st_r NONE
        $::_client stories OnUploaded /tmp/beach.jpg {At the beach} 3600 \
            {apply {{r} { set ::st_r [list ok $r] }}} {apply {{m} { set ::st_r [list error $m] }}} \
            https://up.example/beach.jpg
        set pub [st_wire [st_last]]
        st_answer
        set s [stories::parse_entry [lindex [xsearch $pub pubsub publish item entry] 0]]
        set own [[$::_client store] module_get_text [$::_client account_id] stories own]
        set id [lindex $::st_r 1]
        list [xsearch $pub pubsub publish -get @node] [dict get $s url] [dict get $s mime] [dict get $s caption] \
            [lmap f [xsearch $pub pubsub publish-options x field] { xsearch $f -get @var }] \
            [lindex $::st_r 0] [expr {[xsearch $pub pubsub publish item -get @id] eq $id}] \
            [expr {abs([dict get $own $id] - [clock seconds] - 3600) < 5}]
    } -result {urn:xmpp:pubsub-social-feed:stories:0 https://up.example/beach.jpg image/jpeg {At the beach} {FORM_TYPE pubsub#type pubsub#access_model pubsub#item_expire pubsub#persist_items pubsub#max_items} ok 1 1}

test stories-the-node-is-typed-and-expires-as-asked \
    {our story's publish-options give the node XEP-0501 §4.1.1's pubsub#type and pubsub#item_expire from -expires (since 1.3.0); a service refusing them is asked again with access model, persist_items and max_items alone} \
    {*}$common -body {
        set ::st_r NONE
        $::_client stories OnUploaded /tmp/beach.jpg {} 7200 \
            {apply {{r} { set ::st_r [list ok $r] }}} {apply {{m} { set ::st_r [list error $m] }}} \
            https://up.example/beach.jpg
        set first [st_last]
        set opts [lmap f [xsearch $first pubsub publish-options x field] {
            list [xsearch $f -get @var] [xsearch $f value -get body]
        }]
        st_refuse not-acceptable
        set second [st_last]
        st_answer
        list [lrange $opts 1 3] [lmap f [xsearch $second pubsub publish-options x field] { xsearch $f -get @var }] \
            [xsearch $second pubsub publish item -get @id] [lindex $::st_r 0]
    } -match glob -result {{{pubsub#type urn:xmpp:pubsub-social-feed:stories:0} {pubsub#access_model presence} {pubsub#item_expire 7200}} {FORM_TYPE pubsub#access_model pubsub#persist_items pubsub#max_items} * ok}

test stories-a-contacts-node-says-how-long-a-story-lives \
    {a contact's story expires after the item_expire their node's disco#info meta-data names (since 1.3.0), bounded to a week; asked once a session; a node naming none keeps a day} \
    {*}$common -body {
        set ::st_expire(alice@test.example.com) 3600
        st_notify alice@test.example.com { j #as-is [st_item a1 60] }
        st_notify alice@test.example.com { j #as-is [st_item a2 60] }
        set ::st_expire(bob@test.example.com) 99999999
        $::_client roster StoreItem [j item -jid bob@test.example.com -subscription both]
        st_notify bob@test.example.com { j #as-is [st_item b1 60] }
        $::_client roster StoreItem [j item -jid carol@test.example.com -subscription both]
        st_notify carol@test.example.com { j #as-is [st_item c1 60] }
        set asked 0
        foreach iq [$::_client conn get_written] {
            if {[xsearch $iq -get @to] eq "alice@test.example.com"
                    && [xsearch $iq query -ns http://jabber.org/protocol/disco#info -get @node] eq $::SN} { incr asked }
        }
        list $asked [lmap e [st_events <Published>] {
            set st [dict get $e -story]
            list [dict get $st id] [expr {[dict get $st expires] - [dict get $st published]}]
        }]
    } -result {1 {{a1 3600} {a2 3600} {b1 604800} {c1 86400}}}

test stories-a-story-older-than-its-nodes-lifetime-is-left-out \
    {a story published longer ago than its node's item_expire is neither told nor listed (since 1.3.0)} \
    {*}$common -body {
        set ::st_expire(alice@test.example.com) 600
        st_notify alice@test.example.com { j #as-is [st_item a1 1200]; j #as-is [st_item a2 60] }
        st_call list -acc $acc -jid alice@test.example.com
        st_answer result [list j pubsub -ns $::PS [list j items -node $::SN [string cat \
            [list j #as-is [st_item a1 1200]] \n [list j #as-is [st_item a2 60]]]]]
        list [lmap e [st_events <Published>] { dict get [dict get $e -story] id }] \
            [lmap st [lindex $::st_r 1] { dict get $st id }]
    } -result {a2 a2}

test stories-a-story-entry-names-its-author \
    {M7: the published entry carries <author/> with our name and xmpp: URI (RFC 4287 4.1.2)} \
    {*}$common -body {
        $::_client stories OnUploaded /tmp/beach.jpg {At the beach} 3600 {} {} https://up.example/beach.jpg
        set pub [st_wire [st_last]]
        set a [lindex [xsearch $pub pubsub publish item entry author -ns http://www.w3.org/2005/Atom] 0]
        list [xsearch $a name -get body] [xsearch $a uri -get body]
    } -result {user xmpp:user@test.example.com}

test stories-our-story-is-retracted-when-it-expires \
    {a story of ours is retracted (notify) once its expiry passes, here one published long enough ago, and forgotten in the store} \
    {*}$common -body {
        $::_client stories OnPublished [expr {[clock seconds] - 100}] 60 "" old1
        after 50 { set ::st_tick 1 }; vwait ::st_tick
        set ret [st_last]
        st_answer
        list [xsearch $ret pubsub retract -get @node] [xsearch $ret pubsub retract -get @notify] \
            [xsearch $ret pubsub retract item -get @id] \
            [[$::_client store] module_get_text [$::_client account_id] stories own]
    } -result {urn:xmpp:pubsub-social-feed:stories:0 true old1 {}}

test stories-a-contacts-story-is-told-and-kept \
    {a contact's story notification is <Published> with the story; a stranger's, one with two enclosures and one already expired are not told} \
    {*}$common -body {
        st_notify alice@test.example.com {
            j #as-is [st_item a1 60]
            j #as-is [st_item a2 60 Two 2]
            j #as-is [st_item a3 [expr {2 * 86400}]]
        }
        st_notify mallory@evil.example { j #as-is [st_item m1 60] }
        set ev [st_events <Published>]
        set s [dict get [lindex $ev 0] -story]
        list [llength $ev] [dict get [lindex $ev 0] -jid] [dict get $s id] [dict get $s url] \
            [dict get $s caption] [dict get $s viewed] \
            [expr {[dict get $s expires] - [dict get $s published]}]
    } -result {1 alice@test.example.com a1 https://up.example/a1.jpg Beach 0 86400}

test stories-list-answers-the-kept-and-our-own-and-a-retract-drops-one \
    {list without -jid answers the contacts' stories kept and ours read from our node, newest first; a retract notification is <Retracted> and drops it; mark_viewed marks it} \
    {*}$common -body {
        st_notify alice@test.example.com { j #as-is [st_item a1 120]; j #as-is [st_item a2 60] }
        st_call mark_viewed -acc $acc -jid alice@test.example.com -id a1
        st_call list -acc $acc
        set get [st_last]
        st_answer result [list j pubsub -ns $::PS [list j items -node $::SN [list j #as-is [st_item o1 30]]]]
        set first $::st_r
        st_notify alice@test.example.com { j retract -id a2 }
        st_call list -acc $acc
        st_answer
        list [xsearch $get -get @to] [lmap s [lindex $first 1] { list [dict get $s jid] [dict get $s id] [dict get $s viewed] }] \
            [st_events <Retracted>] [lmap s [lindex $::st_r 1] { dict get $s id }]
    } -result {user@test.example.com {{user@test.example.com o1 0} {alice@test.example.com a2 0} {alice@test.example.com a1 1}} {{-jid alice@test.example.com -id a2}} a1}

test stories-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused read of someone's stories is an error <MethodError> naming the method and the account; it was only logged} \
    {*}$common -body {
        set ::st_r NONE
        set me [method_errors {
            $::_client stories list -acc $acc -jid alice@test.example.com \
                -command {apply {{r} { set ::st_r [list ok $r] }}}
            update
            st_refuse forbidden
        }]
        set e [lindex $me 0]
        list $::st_r [llength $me] [dict get $e -module] [dict get $e -method] [dict get $e -acc]
    } -result [list NONE 1 stories list $acc]

test stories-list-of-one-person-reads-their-node \
    {list -jid reads that person's stories node, leaves out the expired, and a node not there is none} \
    {*}$common -body {
        st_call list -acc $acc -jid alice@test.example.com
        set get [st_last]
        st_answer result [list j pubsub -ns $::PS [list j items -node $::SN [string cat \
            [list j #as-is [st_item a1 60]] \n [list j #as-is [st_item a0 [expr {3 * 86400}]]]]]]
        set r $::st_r
        st_call list -acc $acc -jid bob@test.example.com
        st_refuse item-not-found
        list [xsearch $get -get @to] [xsearch $get pubsub items -get @node] \
            [lmap s [lindex $r 1] { dict get $s id }] $::st_r
    } -result {alice@test.example.com urn:xmpp:pubsub-social-feed:stories:0 a1 {ok {}}}

test stories-delete-retracts-and-a-story-gone-already-is-done \
    {delete retracts our story with notify; one the server no longer has (item-not-found) is done all the same} \
    {*}$common -body {
        st_call delete -acc $acc -id s1
        set ret [st_last]
        st_answer
        set r1 $::st_r
        st_call delete -acc $acc -id s2
        st_refuse item-not-found
        list [xsearch $ret pubsub retract item -get @id] [xsearch $ret pubsub retract -get @notify] $r1 $::st_r
    } -result {s1 true {ok {}} {ok {}}}

test stories-replies-and-events-are-typed-on-the-wire \
    {list answers a list of Story and <Published> carries one, so tacky::core::wire types them} \
    -body {
        lmap key {stories/list stories/<Published>} { ::tacky::core::wire::jsonify has_schema $key }
    } -result {1 1}

test stories-a-story-stamped-in-the-future-lives-a-day-from-now \
    {a story whose <published/> lies in the future (the publisher's clock, or its wish to stay on top) is read as published now: it expires within a day, not a day after the stamp (audit W1-4)} \
    {*}$common -body {
        st_notify alice@test.example.com { j #as-is [st_item f1 [expr {-365 * 86400}]] }
        set s [dict get [lindex [st_events <Published>] 0] -story]
        list [expr {[dict get $s published] <= [clock seconds]}] \
            [expr {[dict get $s expires] <= [clock seconds] + 86400}]
    } -result {1 1}

test stories-a-kept-story-that-expires-is-told-retracted \
    {a contact's story kept here is told as <Retracted> once its expiry comes (since 1.3.0), and is gone from the list} \
    {*}$common -body {
        set ::st_expire(alice@test.example.com) 60
        st_notify alice@test.example.com { j #as-is [st_item a1 59]; j #as-is [st_item a2 10] }
        set before [st_events <Retracted>]
        set until [expr {[clock milliseconds] + 5000}]
        while {![llength [st_events <Retracted>]] && [clock milliseconds] < $until} {
            after 50 { set ::st_tick 1 }; vwait ::st_tick
        }
        set kept [dict keys [set [$::_client.stories info vars Seen]]]
        list $before [st_events <Retracted>] $kept
    } -result {{} {{-jid alice@test.example.com -id a1}} {{alice@test.example.com a2}}}

test stories-a-story-that-expired-while-away-is-told-at-ready \
    {a kept story whose expiry passed while the account was away (read from the store) is told as <Retracted> at the next <Ready> (since 1.3.0) and dropped from the store} \
    {*}$common -body {
        set now [clock seconds]
        set old [dict create [list alice@test.example.com a9] [dict create id a9 jid alice@test.example.com \
            url https://up.example/a9.jpg mime image/jpeg caption {} published [expr {$now - 90000}] \
            expires [expr {$now - 3600}] viewed 0]]
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] stories seen $old]]
        set [$::_client.stories info vars Loaded] 0
        set [$::_client.stories info vars Seen] {}
        $::_client stories OnReady
        list [st_events <Retracted>] \
            [[$::_client store] module_get_text [$::_client account_id] stories seen]
    } -result {{{-jid alice@test.example.com -id a9}} {}}


# R13-XEP-4: the writer wrote every view and the reader kept the first 512
# in document order, then counted what it dropped itself as missing from
# the list: two devices over the cap published to each other for good.
proc st_views {n {prefix v} {base 3600}} {
    set now [clock seconds]
    set out {}
    for {set i 0} {$i < $n} {incr i} {
        dict set out [list alice@test.example.com $prefix$i] [expr {$now + $base + $i}]
    }
    return $out
}
proc st_viewed_xml {views} {
    ::tacky::core::xml::write [j stories -ns https://ns.another.im/stories-viewed/0 {
        dict for {key at} $views {
            lassign $key jid id
            j story -jid $jid -id $id -expires $at
        }
    }]
}
proc st_snapshot_size {} {
    set n [::tacky::core::xml::parse [lindex [$::_client.stories ViewedItem] 1]]
    llength [xsearch $n story]
}

test stories-a-viewed-list-over-the-cap-does-not-go-up-again \
    {a list of 600 views applied over the same 600 here is answered with no publish (since 1.3.0, R13-XEP-4): the reader bounds the list as the writer does, the 512 latest to expire, and what the bound dropped is not "ours, missing from theirs"; the list written holds at most 512} \
    {*}$common -body {
        $::_client.stories Load
        set views [st_views 600]
        set [$::_client.stories info vars Viewed] $views
        set extra [$::_client.stories ApplyViewedItem 10 [st_viewed_xml $views] user@test.example.com/other]
        list $extra [st_snapshot_size] [dict size [set [$::_client.stories info vars Viewed]]]
    } -result {0 512 512}

test stories-two-devices-over-the-cap-agree-after-one-round \
    {device A holds 600 views, B 512 of them and one of its own: B takes A's list, sends its own up once, A takes that with no answer, and B then takes A's again with none (R13-XEP-4)} \
    {*}$common -body {
        $::_client.stories Load
        set a [st_views 600]
        # A: what this device would hold as the other side, written as A's
        # writer bounds it.
        set aList [dict create]
        foreach key [lrange [lsort -command {apply {{x y} {
            expr {[dict get $::st_a $y] - [dict get $::st_a $x]}
        }}} [dict keys [set ::st_a $a]]] 0 511] { dict set aList $key [dict get $a $key] }
        set b [dict filter $a script {key at} { expr {[string range [lindex $key 1] 1 end] < 512} }]
        dict set b [list alice@test.example.com b1] [expr {[clock seconds] + 7200}]
        set [$::_client.stories info vars Viewed] $b
        set first [$::_client.stories ApplyViewedItem 10 [st_viewed_xml $aList] user@test.example.com/a]
        set bList [lindex [$::_client.stories ViewedItem] 1]
        # A takes B's list: its own 600 joined with b1, bounded: the same
        # set B now holds, so A publishes nothing. Played here as this
        # device again, holding A's views.
        set kept [set [$::_client.stories info vars Viewed]]
        set [$::_client.stories info vars Viewed] $a
        set back [$::_client.stories ApplyViewedItem 12 $bList user@test.example.com/b]
        set aNow [set [$::_client.stories info vars Viewed]]
        set [$::_client.stories info vars Viewed] $kept
        set again [$::_client.stories ApplyViewedItem 14 [lindex [$::_client.stories ViewedItem] 1] user@test.example.com/a]
        list $first $back $again [expr {[lsort [dict keys $aNow]] eq [lsort [dict keys $kept]]}]
    } -result {1 0 0 1}

test stories-a-retract-while-the-lifetime-is-asked-is-not-overtaken \
    {a story told while its node's lifetime is still being asked, then retracted before the answer, is neither kept nor told <Published> once the answer comes; the retract is told at once (R13-XEP-9)} \
    {*}$common -body {
        $::_client conn feed [st_wire [j message -from alice@test.example.com {
            j event -ns $::PSE { j items -node $::SN { j #as-is [st_item a1 60] } }
        }]]
        update
        $::_client conn feed [st_wire [j message -from alice@test.example.com {
            j event -ns $::PSE { j items -node $::SN { j retract -id a1 } }
        }]]
        update
        set early [list [st_events <Published>] [st_events <Retracted>]]
        st_disco
        list $early [lmap e $::_emitted {
                if {[lindex $e 0] ne "stories"} continue
                lindex $e 1
            }] [dict keys [set [$::_client.stories info vars Seen]]]
    } -result {{{} {{-jid alice@test.example.com -id a1}}} <Retracted> {}}

test stories-one-contacts-burst-leaves-the-others-kept \
    {a contact's burst of 600 stories in one notification keeps that contact's 64 newest and every other contact's kept story; an older story of theirs the burst pushes out is told <Retracted>, and the 536 never kept are not told at all (R13-XEP-10)} \
    {*}$common -body {
        $::_client roster StoreItem [j item -jid bob@test.example.com -subscription both]
        st_notify bob@test.example.com { j #as-is [st_item b1 7200] }
        st_notify alice@test.example.com { j #as-is [st_item old 3600] }
        set ::st_burst {}
        for {set i 0} {$i < 600} {incr i} { lappend ::st_burst [st_item n$i [expr {1 + $i}]] }
        st_notify alice@test.example.com { foreach it $::st_burst { j #as-is $it } }
        set seen [dict keys [set [$::_client.stories info vars Seen]]]
        set alice [lmap k $seen { if {[lindex $k 0] ne "alice@test.example.com"} continue; lindex $k 1 }]
        list [expr {[list bob@test.example.com b1] in $seen}] [llength $alice] \
            [expr {"n0" in $alice && "n63" in $alice && "n64" ni $alice}] \
            [st_events <Retracted>] [llength [st_events <Published>]]
    } -result {1 64 1 {{-jid alice@test.example.com -id old}} 66}

test stories-an-own-story-from-another-device-is-retracted-here-when-it-expires \
    {a story of ours told from another device is kept as ours, its expiry its published time and our node's item_expire, and retracted from here when that comes (R13-XEP-14); its retraction by the other device first drops it here with nothing sent} \
    {*}$common -body {
        set ::st_expire(user@test.example.com) 60
        st_notify user@test.example.com { j #as-is [st_item o1 59]; j #as-is [st_item o2 30] }
        set own [dict keys [set [$::_client.stories info vars Own]]]
        st_notify user@test.example.com { j retract -id o2 }
        set until [expr {[clock milliseconds] + 5000}]
        set ret ""
        while {$ret eq "" && [clock milliseconds] < $until} {
            after 50 { set ::st_tick 1 }; vwait ::st_tick
            foreach iq [$::_client conn get_written] {
                if {[xsearch $iq pubsub retract -get @node] eq $::SN} { set ret $iq }
            }
        }
        set retracts [lmap iq [$::_client conn get_written] {
            set id [xsearch $iq pubsub retract item -get @id]
            if {$id eq ""} continue
            set id
        }]
        list $own $retracts [llength [st_events <Published>]]
    } -result {{o1 o2} o1 2}
