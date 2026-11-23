# Tests for MLS in a MUX text channel, the service as Delivery Service
# (mlschannel.tcl, https://ns.another.im/mls/1, docs/protocol/mls-1.md):
# the channel's group made when the service holds none, a join by
# external commit from the GroupInfo the service serves, the conflict
# path, the whole-tree check before anything is sent (§8: every leaf
# vouched by its OMEMO identity, the external senders the service's), what
# goes out sealed and comes in opened (the service's stamp, the credential
# and the envelope agreeing), the service's external Removes taken up by
# our commit on its hint, an external Add refused, a commit past our
# epoch walking the archive, a welcome, a leave by SelfRemove.
#
# The service is a fake in this process: its MLS half is tacky-mls's own
# service (the service_* ops of tacky::mls::call, what the component runs),
# its XMPP half answers this client's IQs to the channel and fans out
# what it takes as groupchat messages from the channel, in its order, into
# an archive the client's MAM queries read. The other devices are real MLS
# devices of this process, bound to OMEMO identities of the harness
# (drafts_harness.tcl).
# protocols: mls
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::draftsharness

set acc user@example.com
set NS1 https://ns.another.im/mls/1
set NS0 https://ns.another.im/mls/0
set SVC mux.example.com
set CH proj.secret@mux.example.com
set ROOM proj@mux.example.com

testConstraint mls [expr {![catch {package require tacky::mls}]}]

set mlsc_env [tacky_env -mock conn -account $acc -extra-setup {
    set ::mlsc_peers {}
    array unset ::mlsc_dev
    ds_reset
} -extra-cleanup {
    foreach d $::mlsc_peers { catch {tacky::mls::call free $d} }
    catch {tacky::mls::call service_free $::ds(svc)}
    ::drafts_h::cleanup
    unset -nocomplain ::mlsc_peers
}]

proc mls {args} { tacky::mls::call {*}$args }

proc mlsc_until {script} {
    set end [expr {[clock milliseconds] + 10000}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { error "never: $script" }
        update
        ds_run
        after 2
    }
}

proc mlsc_settle {} {
    for {set i 0} {$i < 30} {incr i} { update; ds_run; after 1 }
    ::drafts_h::settle $::acc
    for {set i 0} {$i < 10} {incr i} { update; ds_run; after 1 }
}

# -- the fake service ----------------------------------------------------------
#
# ::ds: svc (the tacky::mls service), key, sender (its external sender as
# published), group (the channel's group id), state (0 until a group is
# made), epoch, gi (the GroupInfo it serves), archive ({id stanza ...}),
# answered (iq ids), held (the external proposals it holds), refuse (a
# condition the next commit gets instead of a verdict), mam (1: MAM queries
# answered from the archive).

proc ds_reset {} {
    catch {tacky::mls::call service_free $::ds(svc)}
    array unset ::ds
    lassign [mls service_new mux:$::SVC] ::ds(svc)
    lassign [mls service_signature_key $::ds(svc)] ::ds(key)
    lassign [mls external_sender mux:$::SVC $::ds(key)] ::ds(sender)
    set ::ds(group) [string repeat G 32]
    set ::ds(state) 0
    set ::ds(epoch) 0
    set ::ds(gi) ""
    set ::ds(archive) {}
    set ::ds(answered) {}
    set ::ds(held) {}
    set ::ds(refuse) {}
    set ::ds(seq) 0
    set ::ds(commits) {}
    set ::ds(removes) {}
}

proc ds_info {} {
    j query -ns http://jabber.org/protocol/disco#info {
        j identity -category conference -type text -name secret
        j feature -var https://ns.another.im/mux/0
        j feature -var $::NS1
        j feature -var urn:xmpp:mam:2
        j x -ns jabber:x:data -type result {
            j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/mux/0#info }
            j field -var mls { j value -body 1 }
            j field -var mls#group-id { j value -body [binary encode base64 $::ds(group)] }
            j field -var mls#ciphersuite { j value -body MLS_128_DHKEMX25519_AES128GCM_SHA256_Ed25519 }
            j field -var mls#epoch { j value -body $::ds(epoch) }
            j field -var mls#external-sender { j value -body [binary encode base64 $::ds(sender)] }
            j field -var mls#max-devices { j value -body 300 }
            j field -var history { j value -body since-join }
            j field -var history-from-members { j value -body 1 }
        }
    }
}

proc ds_result {iq {node ""}} {
    $::_client conn feed [j iq -type result -from [xsearch $iq -get @to] -to $::acc/phone \
        -id [xsearch $iq -get @id] { if {$node ne ""} { j #as-is $node } }]
}

proc ds_error {iq cond {extra ""}} {
    $::_client conn feed [j iq -type error -from [xsearch $iq -get @to] -to $::acc/phone \
        -id [xsearch $iq -get @id] {
            j error -type cancel {
                j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
                if {$extra ne ""} { j #as-is $extra }
            }
        }]
}

# Fan $kind (commit, proposal, app) out from $from: archived, and fed to
# this client live unless $live is 0.
proc ds_fanout {kind epoch from bytes {live 1} {extra {}}} {
    set id s[incr ::ds(seq)]
    set m [j message -type groupchat -from $::CH -to $::acc/phone -id f$id {
        j mls -ns $::NS1 -type $kind -epoch $epoch -from $from -body [binary encode base64 $bytes]
        j store -ns urn:xmpp:hints
        foreach e $extra { j #as-is $e }
        j stanza-id -ns urn:xmpp:sid:0 -by $::CH -id $id
    }]
    lappend ::ds(archive) $id $m
    if {$live} { $::_client conn feed $m }
    return $id
}

# The service's own external Remove of $leaf, held and fanned out.
proc ds_remove {leaf {live 1}} {
    lassign [mls service_remove $::ds(svc) $::ds(group) $leaf] p
    lappend ::ds(held) $leaf
    ds_fanout proposal $::ds(epoch) mux:$::SVC $p $live
}

# Take a commit (as the component would: epoch, the check, the held
# Removes taken up); 1 when taken.
proc ds_take {bytes infoB from {live 1}} {
    if {[catch {mls service_check $::ds(svc) $bytes} v]} { return [list 0 bad-request] }
    if {[lindex $v 0] ne "commit"} { return [list 0 bad-request] }
    set removed [lindex $v 3]
    foreach l $::ds(held) {
        if {$l ni $removed} { return [list 0 not-allowed] }
    }
    set ::ds(held) {}
    set at $::ds(epoch)
    set ::ds(epoch) [lindex $v 1]
    if {$infoB ne ""} {
        mls service_track $::ds(svc) $infoB
        set ::ds(gi) $infoB
    }
    lappend ::ds(commits) $from
    ds_fanout commit $at $from $bytes $live
    list 1 ""
}

# Answer this client's IQs to the channel, and the MAM queries of it.
proc ds_run {} {
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] ne "iq" || [xsearch $st -get @type] ni {get set}} continue
        if {[xsearch $st -get @to] ne $::CH} continue
        set id [xsearch $st -get @id]
        if {$id in $::ds(answered)} continue
        lappend ::ds(answered) $id
        set p [lindex [dict get $st children] 0]
        set tag [dict get $p tag]
        switch -- $tag {
            query {
                if {[dict get $p ns] eq "urn:xmpp:mam:2"} { ds_mam $st $p; continue }
                ds_result $st [ds_info]
            }
            group-info {
                if {!$::ds(state)} { ds_error $st item-not-found; continue }
                ds_result $st [j group-info -ns $::NS1 -epoch $::ds(epoch) -tree inline \
                    -body [binary encode base64 $::ds(gi)]]
            }
            commit {
                set epoch [xsearch $p -get @epoch]
                set msg [xsearch $p message -get body]
                set gi [binary decode base64 [xsearch $p group-info -get body]]
                if {$::ds(refuse) ne ""} {
                    set cond [lindex $::ds(refuse) 0]
                    set ::ds(refuse) [lrange $::ds(refuse) 1 end]
                    ds_error $st $cond [j epoch -ns $::NS1 -body $::ds(epoch)]
                    continue
                }
                if {!$::ds(state)} {
                    if {$epoch ne "0" || $msg ne ""} { ds_error $st item-not-found; continue }
                    mls service_track $::ds(svc) $gi
                    set ::ds(gi) $gi
                    set ::ds(state) 1
                    ds_result $st [j commit -ns $::NS1 -epoch 0]
                    continue
                }
                if {$epoch ne $::ds(epoch)} {
                    ds_error $st conflict [j epoch -ns $::NS1 -body $::ds(epoch)]
                    continue
                }
                lassign [ds_take [binary decode base64 $msg] $gi $::acc] ok cond
                if {!$ok} { ds_error $st $cond; continue }
                ds_result $st [j commit -ns $::NS1 -epoch $::ds(epoch)]
            }
            proposal {
                set msg [binary decode base64 [xsearch $p message -get body]]
                if {[catch {mls service_check $::ds(svc) $msg}]} { ds_error $st bad-request; continue }
                ds_result $st
                ds_fanout proposal $::ds(epoch) $::acc $msg
            }
            remove {
                lappend ::ds(removes) [list [xsearch $p -get @leaf] [xsearch $p reason -get body]]
                ds_result $st
            }
            default { ds_error $st feature-not-implemented }
        }
    }
}

# A MAM query of the channel: what the archive holds after its <after/>.
proc ds_mam {iq q} {
    set qid [xsearch $q -get @queryid]
    set after [lindex [xsearch $q set after -get body] 0]
    set out {}
    set on [expr {$after eq ""}]
    foreach {id m} $::ds(archive) {
        if {$on} { lappend out $id $m }
        if {$id eq $after} { set on 1 }
    }
    foreach {id m} $out {
        dict unset m attrs to
        $::_client conn feed [j message -to $::acc/phone -from $::CH {
            j result -ns urn:xmpp:mam:2 -queryid $qid -id $id {
                j forwarded -ns urn:xmpp:forward:0 {
                    j delay -ns urn:xmpp:delay -stamp 2026-11-23T10:00:00Z
                    j #as-is $m
                }
            }
        }]
    }
    set first [lindex $out 0]
    set last [lindex $out end-1]
    ds_result $iq [j fin -ns urn:xmpp:mam:2 -complete true {
        j set -ns http://jabber.org/protocol/rsm {
            if {$first ne ""} { j first -body $first; j last -body $last }
        }
    }]
}

# -- peers ----------------------------------------------------------------------

proc mlsc_other {dev} {
    set o [::drafts_h::other $::acc $dev]
    catch {$::_client omemo FetchDevicelist $::acc legacy}
    mlsc_settle
    catch {$::_client omemo FetchBundle $::acc $dev legacy}
    mlsc_settle
    return $o
}

# An MLS device of $acc bound to the OMEMO device $o (signed by $signer's
# identity, $o's own by default).
proc mlsc_peer {o {signer ""}} {
    if {$signer eq ""} { set signer $o }
    lassign [mls new ""] d
    lappend ::mlsc_peers $d
    set dev [dict get $o dev]
    mlsc_until {[$::_client omemo Fingerprint $::acc $dev] ne ""}
    set key [lindex [mls signature_key $d] 0]
    set sig [[dict get $signer h] sign [binary format a*ca*ca*ca* $::NS0 0 $::acc 0 $dev 0 $key]]
    mls set_identity $d "$::acc/$dev/[binary encode base64 $sig]"
    set ::mlsc_dev($d) [list $::acc $dev]
    return $d
}

# The peer $d makes the channel's group at the service (epoch 0).
proc mlsc_peer_creates {d} {
    mls create_ds_raw $d $::ds(group) $::ds(sender)
    lassign [mls group_info $d $::ds(group)] gi
    mls service_track $::ds(svc) $gi
    set ::ds(gi) $gi
    set ::ds(state) 1
}

# The peer $d joins by external commit from what the service serves.
proc mlsc_peer_joins {d {live 1}} {
    lassign [mls join_external $d $::ds(gi) $::ds(group)] commit
    lassign [mls group_info $d $::ds(group)] gi
    ds_take $commit $gi $::acc $live
}

# Every peer in $peers applies the archive's last commit (or $bytes).
proc mlsc_follow {peers {bytes ""}} {
    if {$bytes eq ""} { set bytes [mlsc_last commit] }
    foreach d $peers { catch {mls process $d $bytes} }
}

# The bytes of the archive's last message of $kind.
proc mlsc_last {kind} {
    set out ""
    foreach {id m} $::ds(archive) {
        set x [lindex [xsearch $m mls -ns $::NS1] 0]
        if {[xsearch $x -get @type] eq $kind} { set out [binary decode base64 [xsearch $x -get body]] }
    }
    return $out
}

# A sealed message of the peer $d: a body in a XEP-0420 envelope from
# $from (the peer's own JID by default) to the channel.
proc mlsc_text {d text {from ""}} {
    if {$from eq ""} { set from [lindex $::mlsc_dev($d) 0] }
    set env [::tacky::xmpp::sce::wrap [list [j body -ns jabber:client -body $text]] -to $::CH -from $from]
    lindex [mls encrypt $d $::ds(group) [::tacky::xmpp::sce::serialize $env]] 0
}

proc mlsc_up {} {
    ::drafts_h::up $::_client $::acc phone
    update
}

proc mlsc_written {tag ns} {
    set out {}
    foreach w [$::_client conn get_written] {
        if {[xsearch $w -get @to] ne $::CH} continue
        set p [lindex [dict get $w children] 0]
        if {$p ne "" && [dict get $p tag] eq $tag && [dict get $p ns] eq $ns} { lappend out $w }
    }
    return $out
}

proc mlsc_apps {} {
    set out {}
    foreach w [$::_client conn get_written] {
        if {[dict get $w tag] ne "message" || [xsearch $w -get @to] ne $::CH} continue
        set m [lindex [xsearch $w mls -ns $::NS1] 0]
        if {$m ne "" && [xsearch $m -get @type] eq "app"} { lappend out $w }
    }
    return $out
}

proc mlsc_status {} { $::_client mls channel_status -jid $::CH }

proc mlsc_rows {} {
    dict get [$::_client message messagestore get latest $::CH?join] messages
}

# ---- making and joining --------------------------------------------------------

test mlsc-a-channel-with-no-group-gets-ours {the first device to join a channel whose service holds no group makes it: an epoch-0 commit carrying only its GroupInfo, then the channel is ready with this device its one member} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        set c [lindex [mlsc_written commit $NS1] 0]
        set p [lindex [dict get $c children] 0]
        set st [mlsc_status]
        dict set st joined_at [expr {[dict get $st joined_at] > 0}]
        list [xsearch $p -get @epoch] [llength [xsearch $p message]] [llength [xsearch $p group-info]] \
            $::ds(state) $st
    } -result [list 0 0 1 1 [list jid $CH state ready epoch 0 devices 1 people 1 unvouched 0 joined_epoch 0 joined_at 1 max_devices 300 history since-join history_from_members 1 error {}]]

test mlsc-joins-by-an-external-commit-from-the-served-group-info {a channel whose group another device made is joined by an external commit built from the GroupInfo the service serves, after every leaf checked against its OMEMO identity; the commit names the epoch it was built in and hands the service the GroupInfo after it} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        set c [lindex [mlsc_written commit $NS1] 0]
        set p [lindex [dict get $c children] 0]
        mlsc_follow [list $peer]
        set view [mls inspect_group_info [binary decode base64 [xsearch $p group-info -get body]]]
        list [xsearch $p -get @epoch] [llength [xsearch $p message]] [lindex $view 1] \
            [dict get [mlsc_status] devices] [dict get [mlsc_status] epoch] \
            [lsort [lmap m [$::_client mls channel_members -jid $CH] { dict get $m vouched }]] \
            [lindex [mls epoch $peer $::ds(group)] 0]
    } -result {0 1 1 2 1 {1 1} 1}

test mlsc-a-join-refused-for-its-epoch-is-made-again {the service's conflict (another commit came first) drops the group the external commit built here, and the join is made again from the newer GroupInfo} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        set ::ds(refuse) {conflict}
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        list [llength [mlsc_written commit $NS1]] [dict get [mlsc_status] devices]
    } -result {2 2}

test mlsc-a-group-naming-another-external-sender-is-not-joined {a served group whose external_senders is not exactly the service's published one is not joined (§8): the channel says error, nothing is committed} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        lassign [mls service_new mux:rogue.example.com] rogue
        lassign [mls service_signature_key $rogue] rkey
        mls create_ds $peer $::ds(group) mux:rogue.example.com $rkey
        lassign [mls group_info $peer $::ds(group)] gi
        mls service_track $::ds(svc) $gi
        set ::ds(gi) $gi
        set ::ds(state) 1
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "failed"}
        mls service_free $rogue
        list [llength [mlsc_written commit $NS1]] [string match "*external sender*" [dict get [mlsc_status] error]]
    } -result {0 1}

test mlsc-an-unvouched-leaf-holds-every-send-and-is-reported {a leaf whose credential another device signed (a ghost device in the served tree) makes the channel compromised once joined: nothing is sent to the group, and the service is asked to remove that leaf as unvouched, once} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set o777 [mlsc_other 777]
        set o778 [mlsc_other 778]
        set peer [mlsc_peer $o777]
        set ghost [mlsc_peer $o778 $o777]
        mlsc_peer_creates $peer
        mlsc_peer_joins $ghost 0
        mlsc_follow [list $peer]
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "compromised"}
        $::_client write [j message -to $CH -type groupchat -id g1 { j body -body "not to a ghost" }]
        mlsc_settle
        list [llength [mlsc_apps]] [dict get [mlsc_status] unvouched] $::ds(removes) \
            [lsort [lmap m [$::_client mls channel_members -jid $CH] { dict get $m vouched }]]
    } -result {0 1 {{1 unvouched}} {0 1 1}}

# ---- what goes and what comes ----------------------------------------------------

test mlsc-seals-what-goes-and-opens-what-comes {a message to the channel goes as an MLS application message with its epoch, EME and <store/>, no body anywhere; the service's echo is our own row; a member's message is opened into the channel's chat with its text, encryption mls and the sender's fingerprint} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_follow [list $peer]
        $::_client write [j message -to $CH -type groupchat -id m1 {
            j body -body "sealed for the channel"
            j origin-id -ns urn:xmpp:sid:0 -id m1
        }]
        mlsc_settle
        set sent [lindex [mlsc_apps] 0]
        set m [lindex [xsearch $sent mls -ns $NS1] 0]
        lassign [mls process $peer [binary decode base64 [xsearch $m -get body]]] kind sender plain
        set envl [::tacky::xmpp::sce::unwrap $plain -from $acc -to $CH -groupchat 1]
        set ct [mlsc_text $peer "hello from the laptop"]
        ds_fanout app [lindex [mls epoch $peer $::ds(group)] 0] $acc $ct 1 \
            [list [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-laptop]]
        mlsc_settle
        set row [lindex [mlsc_rows] end]
        # The archive's copy of the same message (a walk, a page read again)
        # opens to the same content, never to one that does not open.
        set copy [lindex $::ds(archive) end]
        dict unset copy attrs to
        set again [$::_client mls decryptForwarded $copy 1]
        set againOk [expr {![dict exists $again omemo_unreadable] && [xsearch $again body -get body] eq "hello from the laptop"}]
        list [xsearch $m -get @epoch] [llength [xsearch $sent body]] \
            [xsearch $sent encryption -ns urn:xmpp:eme:0 -get @namespace] \
            [llength [xsearch $sent store -ns urn:xmpp:hints]] \
            [xsearch [lindex [dict get $envl content] 0] -get body] \
            [dict get $row content body] [dict get $row encryption] \
            [expr {[dict get $row sender_fp] eq [$::_client omemo Fingerprint $acc 777]}] $againOk
    } -result {1 0 https://ns.another.im/mls/1 1 {sealed for the channel} {hello from the laptop} mls 1 1}

test mlsc-a-message-the-service-gives-to-another-jid-is-not-shown {the service's stamped from, the credential's JID and the envelope's from must agree: a member's message stamped as another JID's, or with an envelope from another JID, makes no row} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_follow [list $peer]
        set e [lindex [mls epoch $peer $::ds(group)] 0]
        ds_fanout app $e mallory@example.com [mlsc_text $peer "stamped as mallory"]
        ds_fanout app $e $acc [mlsc_text $peer "enveloped as mallory" mallory@example.com]
        mlsc_settle
        llength [lmap r [mlsc_rows] { if {[dict get $r encryption] ne "mls"} continue; set r }]
    } -result 0

# ---- the service's proposals and commits ---------------------------------------------

test mlsc-an-external-remove-is-taken-up-on-the-hint {the service's external Remove is kept, and on its commit-needed hint this device commits it (its commit keeps the held proposal), the leaf gone once the service takes it (an external Add is refused by tacky-mls itself: tests/ds.rs q2)} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set o777 [mlsc_other 777]
        set o779 [mlsc_other 779]
        set peer [mlsc_peer $o777]
        set other [mlsc_peer $o779]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_follow [list $peer]
        mlsc_peer_joins $other
        mlsc_follow [list $peer]
        mlsc_settle
        set before [dict get [mlsc_status] devices]
        set leaf [lindex [mls own_leaf $other $::ds(group)] 0]
        ds_remove $leaf
        mlsc_settle
        $::_client conn feed [j message -type groupchat -from $CH -to $acc/phone {
            j mls -ns $NS1 -type commit-needed -epoch $::ds(epoch)
        }]
        mlsc_until {[llength [mlsc_written commit $NS1]] >= 2}
        mlsc_settle
        list $before [dict get [mlsc_status] devices] [lindex $::ds(commits) end] $::ds(held)
    } -result [list 3 2 $acc {}]

test mlsc-a-commit-past-our-epoch-walks-the-archive {a commit of an epoch past ours (one between was missed) is not applied as it comes: the archive is walked from what was applied, and the missed commit and this one are applied in its order} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set o777 [mlsc_other 777]
        set o779 [mlsc_other 779]
        set peer [mlsc_peer $o777]
        set other [mlsc_peer $o779]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_follow [list $peer]
        mlsc_settle
        # Missed: the other device's join, archived but not delivered.
        mlsc_peer_joins $other 0
        mlsc_follow [list $peer]
        # Then the peer's self-update, delivered.
        lassign [mls commit_ds $peer $::ds(group) 0] c2 w2 gi2
        mls merge $peer $::ds(group)
        mls process $other $c2
        ds_take $c2 $gi2 $acc 1
        mlsc_until {[dict get [mlsc_status] epoch] == 3}
        list [dict get [mlsc_status] devices] [dict get [mlsc_status] state]
    } -result {3 ready}

test mlsc-a-welcome-for-this-device-joins {a welcome for this device (an offline invitee a member added from its key package), from a vouched member, joins the channel's group} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls Publish
        mlsc_settle
        # Our device's key package, as the peer would take it from PEP.
        set kp ""
        foreach w [$::_client conn get_written] {
            set it [lindex [xsearch $w pubsub publish item] 0]
            if {$it eq "" || [xsearch $w pubsub publish -get @node] ne $NS0} continue
            if {[xsearch $it device -get @last] eq "1"} continue
            set kp [binary decode base64 [lindex [xsearch $it device kp -get body] 0]]
            break
        }
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] in {ready failed joining}}
        lassign [mls commit_ds $peer $::ds(group) 1 $kp] commit welcome gi
        ds_take $commit $gi $acc 0
        mls merge $peer $::ds(group)
        $::_client conn feed [j message -type normal -from $CH -to $acc {
            j mls -ns $NS1 -type welcome -epoch 1 -device [$::_client omemo handle] -body [binary encode base64 $welcome]
            j store -ns urn:xmpp:hints
        }]
        mlsc_settle
        list [dict get [mlsc_status] state] [dict get [mlsc_status] devices]
    } -result {ready 2}

test mlsc-leave-sends-a-self-remove {leaving the channel's group sends a SelfRemove proposal at the group's epoch and forgets the group here} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        $::_client mls channel_leave -jid $CH
        mlsc_settle
        set p [lindex [mlsc_written proposal $NS1] 0]
        list [xsearch [lindex [dict get $p children] 0] -get @epoch] [dict get [mlsc_status] state] \
            [dict get [mlsc_status] devices]
    } -result {0 left 0}

cleanupTests
