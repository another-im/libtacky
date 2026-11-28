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

# As mlsc_until, the fake PEP service (drafts_harness) answering too: for a
# wait on a key fetch made by the channel itself.
proc mlsc_until_pep {script} {
    set end [expr {[clock milliseconds] + 10000}]
    while {![uplevel 1 [list expr $script]]} {
        if {[clock milliseconds] > $end} { error "never: $script" }
        update
        ds_run
        catch {::drafts_srv answer ::drafts_probe_c $::acc}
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
    # The channel's participants (bare JIDs), as the service answers them.
    set ::ds(members) [list $::acc]
    set ::ds(subs) {}
    set ::ds(joins) {}
    set ::ds(token) ""
    set ::ds(requires) [list $::NS1]
    set ::ds(purged) 0
    set ::ds(commit_at) {}
    set ::ds(mls) 1
    # The participant list's page cap (0: one page, no RSM, as before the
    # paging), whether a page after the first is left unanswered (the
    # service slow), when each <remove/> came, and the conditions the next
    # group-info gets (type wait) instead of the group.
    set ::ds(page) 0
    set ::ds(hold_after) 0
    set ::ds(remove_at) {}
    set ::ds(refuse_info) {}
    # 1: the channel hides itself from whoever is not in its room yet, as
    # the component does (its disco#info answers item-not-found until the
    # room's native join); its preview answers strangers.
    set ::ds(hidden) 0
}

proc ds_info {} {
    if {!$::ds(mls)} {
        return [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category conference -type text -name secret
            j feature -var https://ns.another.im/mux/0
        }]
    }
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
        j x -ns jabber:x:data -type result {
            j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/mux/0#channel }
            j field -var kind { j value -body text }
            j field -var room { j value -body $::ROOM }
            j field -var requires -type list-multi { foreach r $::ds(requires) { j value -body $r } }
        }
    }
}

proc ds_result {iq {node ""}} {
    $::_client conn feed [j iq -type result -from [xsearch $iq -get @to] -to $::acc/phone \
        -id [xsearch $iq -get @id] { if {$node ne ""} { j #as-is $node } }]
}

proc ds_error {iq cond {extra ""} {type cancel}} {
    $::_client conn feed [j iq -type error -from [xsearch $iq -get @to] -to $::acc/phone \
        -id [xsearch $iq -get @id] {
            j error -type $type {
                j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
                if {$extra ne ""} { j #as-is $extra }
            }
        }]
}

# Fan $kind (commit, proposal, app) out from $from: archived, and fed to
# this client live unless $live is 0, the way mls-1 §6.1 delivers it: the
# MUC/Sub `messages` item to the member's bare JID.
proc ds_fanout {kind epoch from bytes {live 1} {extra {}}} {
    set id s[incr ::ds(seq)]
    set m [j message -type groupchat -from $::CH -id f$id {
        j mls -ns $::NS1 -type $kind -epoch $epoch -from $from -body [binary encode base64 $bytes]
        j store -ns urn:xmpp:hints
        foreach e $extra { j #as-is $e }
        j stanza-id -ns urn:xmpp:sid:0 -by $::CH -id $id
    }]
    lappend ::ds(archive) $id $m
    if {$live} { $::_client conn feed [ds_wrap $m] }
    return $id
}

proc ds_wrap {m} {
    j message -from $::CH -to $::acc {
        j event -ns http://jabber.org/protocol/pubsub#event {
            j items -node urn:xmpp:mucsub:nodes:messages {
                j item -id [xsearch $m stanza-id -get @id] { j #as-is $m }
            }
        }
    }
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
        set to [xsearch $st -get @to]
        if {$to ni [list $::CH $::ROOM]} continue
        set id [xsearch $st -get @id]
        if {$id in $::ds(answered)} continue
        set p [lindex [dict get $st children] 0]
        set tag [dict get $p tag]
        if {$tag eq "participants" && $::ds(hold_after) && [xsearch $p set after -get body] ne ""} continue
        lappend ::ds(answered) $id
        if {$to eq $::ROOM} {
            ds_room $st $p $tag
            continue
        }
        switch -- $tag {
            participants {
                # The whole list, or (page > 0) the page after <after/>
                # with RSM's <last/> and <count/>, as the component answers.
                set after [lindex [xsearch $p set after -get body] 0]
                set rows {}
                set n 0
                foreach jid $::ds(members) {
                    lappend rows occ[incr n] $jid
                }
                set from 0
                if {$after ne ""} {
                    set from [expr {[lsearch -exact $rows $after] / 2 + 1}]
                }
                set page [expr {$::ds(page) > 0 ? $::ds(page) : [llength $rows] / 2}]
                set out [lrange $rows [expr {2 * $from}] [expr {2 * ($from + $page) - 1}]]
                ds_result $st [j participants -ns https://ns.another.im/mux/0 {
                    foreach {occ jid} $out {
                        j participant -occupant-id $occ -nick [lindex [split $jid @] 0] -jid $jid
                    }
                    if {$::ds(page) > 0} {
                        j set -ns http://jabber.org/protocol/rsm {
                            if {[llength $out]} {
                                j first -body [lindex $out 0]
                                j last -body [lindex $out end-1]
                            }
                            j count -body [llength $::ds(members)]
                        }
                    }
                }]
            }
            query {
                if {[dict get $p ns] eq "urn:xmpp:mam:2"} { ds_mam $st $p; continue }
                if {$::ds(hidden)} { ds_error $st item-not-found; continue }
                ds_result $st [ds_info]
            }
            preview {
                ds_result $st [j preview -ns https://ns.another.im/mux/0 {
                    j x -ns jabber:x:data -type result {
                        j field -var FORM_TYPE -type hidden { j value -body https://ns.another.im/mux/0#room-info }
                        j field -var name { j value -body proj }
                        j field -var scope { j value -body $::CH }
                    }
                }]
            }
            group-info {
                if {[llength $::ds(refuse_info)]} {
                    set cond [lindex $::ds(refuse_info) 0]
                    set ::ds(refuse_info) [lrange $::ds(refuse_info) 1 end]
                    ds_error $st $cond "" wait
                    continue
                }
                if {!$::ds(state)} { ds_error $st item-not-found; continue }
                ds_result $st [j group-info -ns $::NS1 -epoch $::ds(epoch) -tree inline \
                    -body [binary encode base64 $::ds(gi)]]
            }
            commit {
                lappend ::ds(commit_at) [clock milliseconds]
                set epoch [xsearch $p -get @epoch]
                set msg [xsearch $p message -get body]
                set gi [binary decode base64 [xsearch $p group-info -get body]]
                if {$::ds(refuse) ne ""} {
                    set cond [lindex $::ds(refuse) 0]
                    set ::ds(refuse) [lrange $::ds(refuse) 1 end]
                    # "COND|TEXT": refused for its rate (type wait) with the service's words.
                    if {[string first | $cond] > 0} {
                        lassign [split $cond |] cond text
                        ds_error $st $cond [j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body $text] wait
                        continue
                    }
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
                lappend ::ds(remove_at) [clock milliseconds]
                ds_result $st
            }
            default { ds_error $st feature-not-implemented }
        }
    }
}

# The room's IQs: the native join (with a token), its channel node, a
# subscription change, an invite token.
proc ds_room {iq p tag} {
    switch -- $tag {
        join {
            set ::ds(hidden) 0
            lappend ::ds(joins) [list [xsearch $p token -get body] [xsearch $p subscribe -get {@channel @level}]]
            ds_result $iq [j joined -ns https://ns.another.im/mux/0 {
                j nick -ns http://jabber.org/protocol/nick -body me
                j occupant-id -ns urn:xmpp:occupant-id:0 -id occ1
            }]
        }
        pubsub {
            ds_result $iq [j pubsub -ns http://jabber.org/protocol/pubsub {
                j items -node urn:xmpp:spaces:0 {
                    j item -id $::CH {
                        j conference -ns urn:xmpp:bookmarks:1 -name secret {
                            j extensions {
                                j channel -ns https://ns.another.im/mux/0 -kind text
                                j requires -ns https://ns.another.im/mux/0 { j feature -var $::NS1 }
                            }
                        }
                    }
                }
            }]
        }
        update-subscription - subscribe {
            lappend ::ds(subs) [xsearch $p subscribe -get {@channel @level}]
            ds_result $iq
        }
        request {
            set ::ds(token) TOK[incr ::ds(seq)]
            ds_result $iq [j token -ns urn:xmpp:muc-token-invite:0 -body $::ds(token)]
        }
        default { ds_result $iq }
    }
}

# A MAM query of the channel: what the archive holds after its <after/>.
proc ds_mam {iq q} {
    set qid [xsearch $q -get @queryid]
    set after [lindex [xsearch $q set after -get body] 0]
    # The archive no longer holds the id asked after (retention).
    if {$::ds(purged) && $after ne ""} { ds_error $iq item-not-found; return }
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
        dict set st authenticator [string length [dict get $st authenticator]]
        list [xsearch $p -get @epoch] [llength [xsearch $p message]] [llength [xsearch $p group-info]] \
            $::ds(state) $st
    } -result [list 0 0 1 1 [list jid $CH state ready epoch 0 devices 1 people 1 unvouched 0 joined_epoch 0 joined_at 1 max_devices 300 history since-join history_from_members 1 error {} untrusted 0 authenticator 64 lock {}]]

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
        # The <remove/> keeps the service's rate after the join's commit (§10a).
        mlsc_until {[llength $::ds(removes)] == 1}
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

# The replay and own-echo memories key a ciphertext by its SHA-256: the
# native digest, never tcllib's pure-Tcl sha2::sha256 (0.8 ms a KiB on a
# desktop, several on a phone, on every message sent, reflected and
# received); the keys are the same lowercase hex, so the echo still finds
# what we sealed.
test mlsc-the-ciphertext-hash-is-the-native-digest {sealing and a member's message hash their ciphertexts without tcllib's sha2::sha256, and the member's message opens} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_follow [list $peer]
        set ::mlsc_tcl_sha 0
        catch {package require sha256}
        rename ::sha2::sha256 ::sha2::sha256__counted
        proc ::sha2::sha256 {args} { incr ::mlsc_tcl_sha; tailcall ::sha2::sha256__counted {*}$args }
        try {
            $::_client write [j message -to $CH -type groupchat -id m1 {
                j body -body "sealed for the channel"
                j origin-id -ns urn:xmpp:sid:0 -id m1
            }]
            mlsc_settle
            set ct [mlsc_text $peer "hello from the laptop"]
            ds_fanout app [lindex [mls epoch $peer $::ds(group)] 0] $acc $ct 1 \
                [list [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ-laptop]]
            mlsc_settle
        } finally {
            rename ::sha2::sha256 {}
            rename ::sha2::sha256__counted ::sha2::sha256
        }
        list $::mlsc_tcl_sha [dict get [lindex [mlsc_rows] end] content body]
    } -result {0 {hello from the laptop}}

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

test mlsc-a-welcome-is-dropped {mls/1 has no Welcomes (mls-1 §4, nobody is added without knowing it): one that comes for this device is dropped, and the device stays out of the group} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls Publish
        mlsc_settle
        set kp ""
        foreach w [$::_client conn get_written] {
            set it [lindex [xsearch $w pubsub publish item] 0]
            if {$it eq "" || [xsearch $w pubsub publish -get @node] ne $NS0} continue
            if {[xsearch $it device -get @last] eq "1"} continue
            set kp [binary decode base64 [lindex [xsearch $it device kp -get body] 0]]
            break
        }
        lassign [mls commit_ds $peer $::ds(group) 1 $kp] commit welcome gi
        mls merge $peer $::ds(group)
        $::_client conn feed [j message -type normal -from $CH -to $acc {
            j mls -ns $NS1 -type welcome -epoch 1 -device [$::_client omemo device_id] -body [binary encode base64 $welcome]
            j store -ns urn:xmpp:hints
        }]
        mlsc_settle
        list [dict get [mlsc_status] state] [dict get [mlsc_status] devices] [llength [mlsc_written commit $NS1]]
    } -result {off 0 0}

test mlsc-a-commit-that-adds-is-not-merged {a commit carrying an Add (the service let a member add someone, which mls/1 refuses) is not applied: the channel is compromised with the service's fault said, a notice is filed, and nothing is sent there} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_follow [list $peer]
        set ghost [mlsc_peer [mlsc_other 780]]
        lassign [mls key_package $ghost] gkp
        lassign [mls commit_ds $peer $::ds(group) 1 $gkp] commit welcome gi
        mls merge $peer $::ds(group)
        mls service_check $::ds(svc) $commit
        ds_fanout commit $::ds(epoch) $acc $commit
        incr ::ds(epoch)
        mlsc_settle
        $::_client write [j message -to $CH -type groupchat -id x1 { j body -body "not after that" }]
        mlsc_settle
        list [dict get [mlsc_status] state] [dict get [mlsc_status] epoch] [string match "*adds*" [dict get [mlsc_status] error]] \
            [llength [mlsc_apps]] [lsort -unique [lmap r [mlsc_rows] { dict getdef [dict getdef $r content {}] kind "" }]]
    } -result {compromised 1 1 0 {joined refused}}

test mlsc-a-commit-given-to-another-sender-is-not-merged {a commit whose stamped from is not the committer's credential JID (A7 a) is not applied: compromised, nothing sent} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_follow [list $peer]
        lassign [mls commit_ds $peer $::ds(group) 0] c2 w2 gi2
        mls merge $peer $::ds(group)
        mls service_check $::ds(svc) $c2
        ds_fanout commit $::ds(epoch) mallory@example.com $c2
        mlsc_settle
        list [dict get [mlsc_status] state] [dict get [mlsc_status] epoch] [string match "*another sender*" [dict get [mlsc_status] error]]
    } -result {compromised 1 1}

test mlsc-a-leaf-not-in-the-participant-list-is-unvouched {a leaf whose credential checks but whose JID the channel's participant list does not name (asked again once) is unvouched: compromised, reported; the list naming it makes the channel ready} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        set bobo [::drafts_h::other bob@example.com 555]
        catch {$::_client omemo FetchDevicelist bob@example.com legacy}
        mlsc_settle
        catch {$::_client omemo FetchBundle bob@example.com 555 legacy}
        mlsc_settle
        mlsc_until {[$::_client omemo Fingerprint bob@example.com 555] ne ""}
        lassign [mls new ""] bob
        lappend ::mlsc_peers $bob
        set key [lindex [mls signature_key $bob] 0]
        set sig [[dict get $bobo h] sign [binary format a*ca*ca*ca* $NS0 0 bob@example.com 0 555 0 $key]]
        mls set_identity $bob "bob@example.com/555/[binary encode base64 $sig]"
        mlsc_peer_creates $peer
        mlsc_peer_joins $bob 0
        mlsc_follow [list $peer]
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "compromised"}
        mlsc_until {[llength $::ds(removes)] == 1}
        mlsc_settle
        set before [list [dict get [mlsc_status] unvouched] $::ds(removes)]
        lappend ::ds(members) bob@example.com
        set ::ds(removes) {}
        $::_client mls Ds ReadMembersAgain
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        list {*}$before [dict get [mlsc_status] people]
    } -result {1 {{1 unvouched}} 2}

test mlsc-a-message-from-a-leaf-not-judged-yet-is-held-then-shown {a member's message that comes before its device's OMEMO key is here is not dropped nor counted unreadable (A7 b): held, then shown once the key is fetched} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_follow [list $peer]
        # A second device of ours, its bundle on the server but its key not
        # fetched here, joins and speaks at once.
        set o2 [::drafts_h::other $acc 790]
        lassign [mls new ""] late
        lappend ::mlsc_peers $late
        set key [lindex [mls signature_key $late] 0]
        set sig [[dict get $o2 h] sign [binary format a*ca*ca*ca* $NS0 0 $acc 0 790 0 $key]]
        mls set_identity $late "$acc/790/[binary encode base64 $sig]"
        set ::mlsc_dev($late) [list $acc 790]
        mlsc_peer_joins $late
        mlsc_follow [list $peer]
        ds_fanout app $::ds(epoch) $acc [mlsc_text $late "before my key"]
        update
        set early [llength [lmap r [mlsc_rows] { if {[dict get $r encryption] ne "mls"} continue; set r }]]
        catch {$::_client omemo FetchDevicelist $acc legacy}
        mlsc_settle
        mlsc_until {[$::_client omemo Fingerprint $acc 790] ne ""}
        $::_client mls Ds SettleHeld
        mlsc_settle
        list $early [lmap r [mlsc_rows] { if {[dict get $r encryption] ne "mls"} continue; dict get $r content body }]
    } -result {0 {{before my key}}}

test mlsc-a-second-own-device-joins-by-external-commit {another device of our own account joins the channel as anyone does, by its own external commit; this device applies it, vouches for it and reads it} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_follow [list $peer]
        set laptop [mlsc_peer [mlsc_other 778]]
        mlsc_peer_joins $laptop
        mlsc_follow [list $peer]
        mlsc_settle
        ds_fanout app $::ds(epoch) $acc [mlsc_text $laptop "from my laptop"]
        mlsc_settle
        list [dict get [mlsc_status] state] [dict get [mlsc_status] devices] \
            [lindex [lmap r [mlsc_rows] { if {[dict get $r encryption] ne "mls"} continue; dict get $r content body }] end]
    } -result {ready 3 {from my laptop}}

test mlsc-the-live-wire-is-the-mucsub-wrapper {mls-1 §6.1: a channel's rows come live as the MUC/Sub messages item to our bare JID; one whose inner message is another JID's is dropped} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_follow [list $peer]
        set ct [mlsc_text $peer "wrapped"]
        set m [j message -type groupchat -from other@mux.example.com {
            j mls -ns $NS1 -type app -epoch $::ds(epoch) -from $acc -body [binary encode base64 $ct]
            j stanza-id -ns urn:xmpp:sid:0 -by other@mux.example.com -id z1
        }]
        $::_client conn feed [ds_wrap $m]
        mlsc_settle
        set none [llength [lmap r [mlsc_rows] { if {[dict get $r encryption] ne "mls"} continue; set r }]]
        ds_fanout app $::ds(epoch) $acc $ct
        mlsc_settle
        list $none [lmap r [mlsc_rows] { if {[dict get $r encryption] ne "mls"} continue; dict get $r content body }]
    } -result {0 wrapped}

test mlsc-an-invitation-is-the-only-way-in {channel_invite makes a token of the room scoped to the channel and sends a XEP-0249 invitation naming the channel; accepting one joins the room with the token, the channel subscribed at all, and then this device's own external commit into the group} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        # The inviting side.
        $::_client mls channel_invite -jid $CH -to bob@example.com -reason "come"
        mlsc_settle
        set inv ""
        foreach w [$::_client conn get_written] {
            if {[dict get $w tag] eq "message" && [xsearch $w x -ns jabber:x:conference] ne ""} { set inv $w }
        }
        set x [lindex [xsearch $inv x -ns jabber:x:conference] 0]
        set sent [list [xsearch $inv -get @to] [xsearch $x -get @jid] [expr {[xsearch $x -get @password] eq $::ds(token)}]]
        # The invited side (this client, invited by bob).
        $::_client conn feed [j message -from bob@example.com/pc -to $acc/phone -id i1 {
            j x -ns jabber:x:conference -jid $::CH -password TOKX -reason come
        }]
        mlsc_settle
        set row [lindex [dict get [$::_client message messagestore get latest bob@example.com] messages] end]
        $::_client muc accept_invite -chat bob@example.com -id [dict get $row id]
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        list $sent [lindex $::ds(joins) end] [dict get [mlsc_status] devices]
    } -result [list [list bob@example.com $CH 1] [list TOKX [list $CH all]] 2]

test mlsc-b7-an-invitation-to-a-hidden-channel-joins-it {the service hides a channel from whoever is not in its room yet (its disco#info answers item-not-found): accepting the invitation still asks the service (preview), joins the room room.chan's JID names with the token and the channel subscribed, and then the group; before, it was joined as a XEP-0045 room and refused} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        set ::ds(hidden) 1
        $::_client conn feed [j message -from bob@example.com/pc -to $acc/phone -id i1 {
            j x -ns jabber:x:conference -jid $::CH -password TOKX -reason come
        }]
        mlsc_settle
        set row [lindex [dict get [$::_client message messagestore get latest bob@example.com] messages] end]
        $::_client muc accept_invite -chat bob@example.com -id [dict get $row id]
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        set presences 0
        foreach w [$::_client conn get_written] {
            if {[dict get $w tag] eq "presence" && [string match $::CH/* [xsearch $w -get @to]]} { incr presences }
        }
        list [lindex $::ds(joins) end] [dict get [mlsc_status] devices] $presences
    } -result [list [list TOKX [list $CH all]] 2 0]

test mlsc-mc-a-room-join-of-an-mls-channel-joins-its-group {a XEP-0045 join of an MLS channel (a bookmark's autojoin, a host's Join on the channel's row) joins its group instead: no presence, no muc <Error> a host would read as a nick refused, the bookmark's room state not error (lane MC, 2026-11-27: "change your nickname" on js and iOS)} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        $::_client mux KeepChannel $CH [dict create room $ROOM kind text requires [list $NS1] mls 1]
        set ::mc_errors {}
        $::_client bus subscribe ::mc_probe muc:<Error> [list apply {{args} { lappend ::mc_errors [dict get $args -error] }}]
        $::_client muc join -jid $CH -nick me
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        set presences 0
        foreach w [$::_client conn get_written] {
            if {[dict get $w tag] eq "presence" && [string match $::CH/* [xsearch $w -get @to]]} { incr presences }
        }
        # Joined: a room join again (the bookmark's autojoin at the next
        # connect) commits nothing; nor after a leave.
        set n [llength [mlsc_written commit $NS1]]
        $::_client muc join -jid $CH -nick me
        mlsc_settle
        set again [expr {[llength [mlsc_written commit $NS1]] - $n}]
        $::_client mls channel_leave -jid $CH
        mlsc_settle
        $::_client muc join -jid $CH -nick me
        mlsc_settle
        catch {$::_client bus unsubscribe ::mc_probe}
        list $presences $::mc_errors [expr {[$::_client bookmarks RoomState $CH] ne "error"}] $again \
            [dict get [mlsc_status] state] [expr {[llength [mlsc_written commit $NS1]] - $n}]
    } -result {0 {} 1 0 left 0}

test mlsc-fxb-a-joined-channel-keeps-its-row {an MLS channel this device made and joined (no bookmark, no history) is a row whatever event re-says it: chatlist's single-row path (EmitEntry, which a ChannelStatus, a presence or the bookmarks' sync runs) says <Item>, never <Remove> -- the maker of a new channel lost its row at once and could not get in until a restart (lane FX-B, 2026-11-27)} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        $::_client mux KeepChannel $CH [dict create room $ROOM kind text requires [list $NS1] mls 1]
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        set ::fxb_said {}
        $::_client bus subscribe ::fxb_probe chatlist:<Remove> [list apply {{args} { lappend ::fxb_said remove [dict get $args -jid] }}]
        $::_client bus subscribe ::fxb_probe chatlist:<Item> [list apply {{args} { lappend ::fxb_said item [dict get $args -jid] }}]
        $::_client chatlist EmitEntry $CH?join
        catch {$::_client bus unsubscribe ::fxb_probe}
        set entry [$::_client chatlist EntryFor $CH?join]
        set listed [expr {"$CH?join" in [lmap e [$::_client chatlist get] { dict get $e jid }]}]
        list $::fxb_said [dict getdef $entry mux_mls ""] $listed
    } -result [list [list item $CH?join] 1 1]

test mlsc-fxb-a-join-that-leaves-us-ready-is-said {another device's join moves the group's epoch and devices while this device stays ready: a <ChannelStatus> says the new epoch and devices (a host kept the old ones, its sheet one device short, until a restart; lane FX-B)} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set o777 [mlsc_other 777]
        set peer [mlsc_peer $o777]
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_settle
        set ::fxb_st {}
        $::_client bus subscribe ::fxb_probe mls:<ChannelStatus> [list apply {{args} {
            lappend ::fxb_st [list [dict get $args -state] [dict get $args -epoch] [dict get $args -devices]]
        }}]
        mlsc_peer_joins $peer
        mlsc_until {[dict get [mlsc_status] devices] == 2}
        mlsc_settle
        catch {$::_client bus unsubscribe ::fxb_probe}
        lindex $::fxb_st end
    } -result {ready 1 2}

test mlsc-mc-a-join-refused-with-mls-requires-joins-the-group {a channel not known as MLS yet (a fresh device) joined as a room: the service's not-acceptable with <requires/> naming only MLS, which we have, joins the group instead, and no muc <Error> reaches the host (lane MC)} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set ::mc_errors {}
        $::_client bus subscribe ::mc_probe muc:<Error> [list apply {{args} { lappend ::mc_errors [dict get $args -error] }}]
        $::_client muc join -jid $CH -nick me
        mlsc_settle
        set sent ""
        foreach w [$::_client conn get_written] {
            if {[dict get $w tag] eq "presence" && [string match $::CH/* [xsearch $w -get @to]]} { set sent $w }
        }
        if {$sent eq ""} { error "no join presence went out" }
        $::_client conn feed [j presence -type error -from [xsearch $sent -get @to] -to $acc/phone -id [xsearch $sent -get @id] {
            j x -ns http://jabber.org/protocol/muc
            j error -type cancel -by $::CH {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "This channel needs an app with MLS"
                j requires -ns https://ns.another.im/mux/0 { j feature -var https://ns.another.im/mls/1 }
            }
        }]
        mlsc_settle
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        catch {$::_client bus unsubscribe ::mc_probe}
        list $::mc_errors [expr {[$::_client bookmarks RoomState $CH] ne "error"}]
    } -result {{} 1}

test mlsc-b7-a-join-whose-info-is-refused-fails-and-says-why {channel_join of a channel whose disco#info is refused ends failed with the condition in its error, not joining for good} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set ::ds(hidden) 1
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "failed"}
        list [string match "*item-not-found*" [dict get [mlsc_status] error]] [llength [mlsc_written commit $NS1]]
    } -result {1 0}

test mlsc-leave-sends-a-self-remove {leaving the channel's group sends a SelfRemove proposal at the group's epoch and forgets the group here} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        $::_client mls channel_leave -jid $CH
        # The SelfRemove keeps the service's rate after the join's commit (§10a).
        mlsc_until {[llength [mlsc_written proposal $NS1]] == 1}
        set p [lindex [mlsc_written proposal $NS1] 0]
        list [xsearch [lindex [dict get $p children] 0] -get @epoch] [dict get [mlsc_status] state] \
            [dict get [mlsc_status] devices]
    } -result {0 left 0}


# A voice channel's frame key (mls-1 §12.1) as a member seals it.
proc mlsc_frame_key {d identity index} {
    set fk [j frame-key -ns https://ns.another.im/mux/voice/0 -channel $::CH -identity $identity -index $index \
        -body [binary encode base64 [string repeat K 32]]]
    set env [::tacky::xmpp::sce::wrap [list $fk] -to $::CH -from [lindex $::mlsc_dev($d) 0]]
    lindex [mls encrypt $d $::ds(group) [::tacky::xmpp::sce::serialize $env]] 0
}
tacky::type::method tacky_muxvoice OnFrameKey {jid identity index key} { lappend ::mlsc_keys [list $jid $identity $index] }

test mlsc-a-frame-key-is-taken-only-for-its-senders-occupant-id {a voice channel's frame key goes to muxvoice (no row) only when the participant list gives the occupant id it names to the sender's credential JID: one naming another member's occupant id, or one the list does not know, is dropped} \
    -constraints mls {*}$mlsc_env -body {
        set ::mlsc_keys {}
        set ::ds(members) [list $acc bob@example.com]
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] in {ready compromised}}
        mlsc_follow [list $peer]
        mlsc_settle
        # occ1 is ours (acc), occ2 bob's, occ9 nobody's.
        foreach occ {occ1 occ2 occ9} { ds_fanout app $::ds(epoch) $acc [mlsc_frame_key $peer $occ 3] }
        mlsc_settle
        list $::mlsc_keys [llength [lmap r [mlsc_rows] { if {[dict get $r encryption] ne "mls"} continue; set r }]]
    } -result [list [list [list $CH occ1 3]] 0]

tacky::type::method tacky_muxvoice OnGroupChange {jid added removed} { lappend ::mlsc_changes [list $jid $added $removed] }

test mlsc-a-device-joining-again-is-one-added-for-the-voice-keys {interop #57 ("Waiting for keys"): a device that leaves a voice channel's group and joins it again by external commit takes its old leaf's place under the same credential and signature key, so the leaves read the same before and after; the external commit still tells muxvoice one added (its members send their key again), and a commit that changes no leaf tells nothing} \
    -constraints mls {*}$mlsc_env -body {
        set ::mlsc_changes {}
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] in {ready compromised}}
        mlsc_follow [list $peer]
        mlsc_settle
        set ::mlsc_changes {}
        set dso [$::_client mls Ds]
        set g [$dso GroupId $CH]
        set before [lmap {i id k} [tacky::mls::call leaves [$::_client mls Device] $g] { set id }]
        $dso GroupChanged $CH $before 1
        $dso GroupChanged $CH $before 0
        set ::mlsc_changes
    } -result [list [list $CH 1 0]]


# -- the A7 review's client fixes ----------------------------------------------------

proc mlsc_ready_with {peers} {
    $::_client mls channel_join -jid $::CH
    mlsc_until {[dict get [mlsc_status] state] in {ready untrusted compromised}}
    mlsc_follow $peers
    mlsc_settle
}

proc mlsc_removes_asked {} { llength $::ds(removes) }

# An MLS device of another account, $jid's OMEMO device $dev, its bundle
# on its server; its key fetched here when $fetch is 1 (else left for the
# channel's own fetch).
proc mlsc_foreign {jid dev {fetch 1}} {
    set o [::drafts_h::other $jid $dev]
    if {$fetch} {
        catch {$::_client omemo FetchDevicelist $jid legacy}
        mlsc_settle
        catch {$::_client omemo FetchBundle $jid $dev legacy}
        mlsc_settle
        mlsc_until {[$::_client omemo Fingerprint $jid $dev] ne ""}
    }
    lassign [mls new ""] d
    lappend ::mlsc_peers $d
    set key [lindex [mls signature_key $d] 0]
    set sig [[dict get $o h] sign [binary format a*ca*ca*ca* $::NS0 0 $jid 0 $dev 0 $key]]
    mls set_identity $d "$jid/$dev/[binary encode base64 $sig]"
    set ::mlsc_dev($d) [list $jid $dev]
    return $d
}

# An MLS device of bob@example.com (OMEMO device 555), its key pinned here.
proc mlsc_bob {} {
    set bobo [::drafts_h::other bob@example.com 555]
    catch {$::_client omemo FetchDevicelist bob@example.com legacy}
    mlsc_settle
    catch {$::_client omemo FetchBundle bob@example.com 555 legacy}
    mlsc_settle
    mlsc_until {[$::_client omemo Fingerprint bob@example.com 555] ne ""}
    lassign [mls new ""] bob
    lappend ::mlsc_peers $bob
    set key [lindex [mls signature_key $bob] 0]
    set sig [[dict get $bobo h] sign [binary format a*ca*ca*ca* $::NS0 0 bob@example.com 0 555 0 $key]]
    mls set_identity $bob "bob@example.com/555/[binary encode base64 $sig]"
    set ::mlsc_dev($bob) [list bob@example.com 555]
    return $bob
}

test mlsc-a7-h2-a-device-our-own-policy-declines-is-never-reported {a device whose credential checks but which this device's own trust policy declines (the user marked it untrusted) holds our sends (state untrusted) and is never asked out; its messages are shown, marked untrusted_sender} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        set lap [mlsc_peer [mlsc_other 778]]
        mlsc_peer_creates $peer
        mlsc_peer_joins $lap 0
        mlsc_follow [list $peer]
        $::_client omemo trust -jid $acc -device 778 -state untrusted
        mlsc_ready_with [list $peer $lap]
        $::_client write [j message -to $CH -type groupchat -id u1 { j body -body "held" }]
        mlsc_settle
        ds_fanout app $::ds(epoch) $acc [mlsc_text $lap "from the distrusted laptop"]
        mlsc_settle
        set row [lindex [mlsc_rows] end]
        list [dict get [mlsc_status] state] [dict get [mlsc_status] untrusted] [mlsc_removes_asked] [llength [mlsc_apps]] \
            [dict get $row content body] [dict getdef $row untrusted_sender 0]
    } -result {untrusted 1 0 0 {from the distrusted laptop} 1}

test mlsc-a7-h3-a-disabled-row-locks-a-channel-we-were-in {the service's <mls type=disabled/> on a channel this device joined does not turn it plaintext: locked, the group kept, nothing sent, until channel_unlock; then it is off} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        mlsc_ready_with {}
        set m [j message -type groupchat -from $CH -id d1 {
            j mls -ns $NS1 -type disabled -by owner@example.com
            j stanza-id -ns urn:xmpp:sid:0 -by $::CH -id dis1
        }]
        $::_client conn feed [ds_wrap $m]
        mlsc_settle
        set locked [list [dict get [mlsc_status] state] [dict get [mlsc_status] lock] [$::_client mls IsChannel $CH] \
            [lindex [mls has [$::_client mls Device] $::ds(group)] 0]]
        $::_client write [j message -to $CH -type groupchat -id l1 { j body -body "not in clear" }]
        mlsc_settle
        set sentClear [llength [lmap w [$::_client conn get_written] {
            if {[dict get $w tag] ne "message" || [xsearch $w -get @id] ne "l1"} continue; set w }]]
        $::_client mls channel_unlock -jid $CH
        mlsc_settle
        list $locked $sentClear [dict get [mlsc_status] state] [catch {$::_client mls channel_unlock -jid $CH}]
    } -result {{locked off 1 1} 0 off 1}

test mlsc-a7-h3-a-replaced-group-id-locks-until-the-user-takes-it {disco#info naming another group id for a channel this device was in: locked (regroup), the old group kept; channel_unlock joins the new group} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        mlsc_ready_with {}
        set ::ds(group) [string repeat H 32]
        set ::ds(state) 0
        set ::ds(epoch) 0
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "locked"}
        set lk [dict get [mlsc_status] lock]
        $::_client mls channel_unlock -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        list $lk [dict get [mlsc_status] devices]
    } -result {regroup 1}

test mlsc-a7-m1-a-commit-row-without-a-stamp-is-a-service-fault {a commit row the service fanned out without its stamped from is refused unapplied (compromised), never taken as nothing to check} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        mlsc_ready_with [list $peer]
        lassign [mls commit_ds $peer $::ds(group) 0] c2 w2 gi2
        mls merge $peer $::ds(group)
        mls service_check $::ds(svc) $c2
        set id s[incr ::ds(seq)]
        set m [j message -type groupchat -from $CH -id f$id {
            j mls -ns $::NS1 -type commit -epoch $::ds(epoch) -body [binary encode base64 $c2]
            j stanza-id -ns urn:xmpp:sid:0 -by $::CH -id $id
        }]
        $::_client conn feed [ds_wrap $m]
        mlsc_settle
        list [dict get [mlsc_status] state] [dict get [mlsc_status] epoch]
    } -result {compromised 1}

test mlsc-a7-m3-the-nick-comes-from-the-vouched-jid {a row's nick comes from the sender's vouched JID through the participant list; an occupant id the list gives another JID is ignored} \
    -constraints mls {*}$mlsc_env -body {
        set ::ds(members) [list $acc bob@example.com carol@example.com]
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        set bob [mlsc_bob]
        mlsc_peer_creates $peer
        mlsc_peer_joins $bob 0
        mlsc_follow [list $peer]
        mlsc_ready_with [list $peer $bob]
        # occ3 is carol's: the service stamps bob's row with it.
        ds_fanout app $::ds(epoch) bob@example.com [mlsc_text $bob "bob's, not carol's"] 1 \
            [list [j occupant-id -ns urn:xmpp:occupant-id:0 -id occ3]]
        mlsc_settle
        set row [lindex [mlsc_rows] end]
        list [dict get $row content body] [dict get $row from_jid] [dict get $row occupant_id]
    } -result [list "bob's, not carol's" $CH/bob {}]

test mlsc-a7-m4-a-purged-walk-position-joins-again {the archive no longer holding the id the walk goes on after (retention) is a dead end: the device joins the group again by a fresh external commit} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        mlsc_ready_with [list $peer]
        set before [llength $::ds(commits)]
        # The id the walk goes on after is purged from the archive.
        [$::_client mls Ds] Set $CH after s-purged
        set ::ds(purged) 1
        # A commit past our epoch (one missed): a walk, which fails.
        lassign [mls commit_ds $peer $::ds(group) 0] c2 w2 gi2
        mls merge $peer $::ds(group)
        ds_take $c2 $gi2 $acc 0
        lassign [mls commit_ds $peer $::ds(group) 0] c3 w3 gi3
        mls merge $peer $::ds(group)
        ds_take $c3 $gi3 $acc 1
        mlsc_settle
        set ::ds(purged) 0
        mlsc_until {[llength $::ds(commits)] > $before + 2 && [dict get [mlsc_status] state] eq "ready"}
        list [dict get [mlsc_status] epoch] [lindex $::ds(commits) end]
    } -result [list 4 $acc]

test mlsc-a7-m5-a-voice-key-due-while-verifying-goes-once-ready {a frame key due while the group is verifying (a newcomer being judged) is queued, not lost, and sent once the group is ready} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        mlsc_ready_with {}
        set dsc [$::_client mls Ds]
        $dsc Set $CH state verifying
        $dsc SendFrameKey $CH occ1 2 [string repeat k 32]
        set during [llength [mlsc_apps]]
        $dsc Recount $CH
        list $during [llength [mlsc_apps]] [dict get [mlsc_status] state]
    } -result {0 1 ready}

test mlsc-a7-a-removed-device-stays-out {a device the group put out stays removed: the room's channel list does not join it again (no rejoin loop); channel_join does} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        mlsc_ready_with [list $peer]
        set leaf [lindex [mls own_leaf [$::_client mls Device] $::ds(group)] 0]
        ds_remove $leaf
        mls process $peer [mlsc_last proposal]
        lassign [mls commit_pending $peer $::ds(group)] c2
        mls merge $peer $::ds(group)
        set ::ds(held) {}
        ds_take $c2 "" $acc
        mlsc_settle
        set n [llength [mlsc_written commit $NS1]]
        [$::_client mls Ds] OnRoomChannels $ROOM [list [dict create jid $CH kind text mls 1]]
        mlsc_settle
        list [dict get [mlsc_status] state] [expr {[llength [mlsc_written commit $NS1]] - $n}] \
            [lsort -unique [lmap r [mlsc_rows] { dict getdef [dict getdef $r content {}] kind "" }]]
    } -result {removed 0 {joined removed}}

test mlsc-a7-l7-a-row-of-another-group-makes-no-rejoin {a commit row of another group id (an old group under the channel) is skipped: no rejoin, the group stays} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        mlsc_ready_with {}
        set n [llength [mlsc_written commit $NS1]]
        lassign [mls new ""] other
        lappend ::mlsc_peers $other
        mls create_ds_raw $other [string repeat Z 32] $::ds(sender)
        lassign [mls commit_ds $other [string repeat Z 32] 0] cz
        ds_fanout commit $::ds(epoch) $acc $cz
        mlsc_settle
        list [dict get [mlsc_status] state] [expr {[llength [mlsc_written commit $NS1]] - $n}]
    } -result {ready 0}

test mlsc-a7-l4-a-replay-under-another-id-is-one-row {the same ciphertext fanned out again under another archive id is not a second row} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        mlsc_ready_with [list $peer]
        set ct [mlsc_text $peer "once"]
        ds_fanout app $::ds(epoch) $acc $ct
        ds_fanout app $::ds(epoch) $acc $ct
        mlsc_settle
        llength [lmap r [mlsc_rows] { if {[dict getdef [dict getdef $r content {}] body ""] ne "once"} continue; set r }]
    } -result 1

test mlsc-a7-unknown-requirements-are-not-joined {a channel requiring a feature this client lacks besides MLS is not joined: failed, nothing committed} \
    -constraints mls {*}$mlsc_env -body {
        set ::ds(requires) [list $NS1 urn:x:nobody-has-this]
        mlsc_up
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "failed"}
        list [string match "*urn:x:nobody-has-this*" [dict get [mlsc_status] error]] [llength [mlsc_written commit $NS1]]
    } -result {1 0}

test mlsc-a7-a-conflict-is-tried-again-after-the-services-rate {a join refused for its epoch is made again no sooner than 2 s later (the service counts every attempt, mls-1 §10a)} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        set ::ds(refuse) {conflict}
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        expr {[lindex $::ds(commit_at) 1] - [lindex $::ds(commit_at) 0] >= 2000}
    } -result 1

test mlsc-rfv-a-refused-join-keeps-the-services-words {a join the service refuses for its rate (resource-constraint, type wait, "Too many joins; try again in a minute") goes again after the back-off (the pace queue's); meanwhile VoiceRefusal says the service's words (a voice call whose wait gives up says them); once a join goes through they are gone and the waiting call hears 1} \
    -constraints mls {*}$mlsc_env -body {
        set back $::tacky_mls_channel::RATE_BACKOFF_MS
        set ::tacky_mls_channel::RATE_BACKOFF_MS 1500
        try {
            mlsc_up
            set peer [mlsc_peer [mlsc_other 777]]
            mlsc_peer_creates $peer
            set ::ds(refuse) [list "resource-constraint|Too many joins; try again in a minute"]
            set ::mlsc_ready {}
            set before [$::_client mls VoiceRefusal $CH]
            $::_client mls VoiceGroup $CH [list apply {{ok} { lappend ::mlsc_ready $ok }}]
            mlsc_until {[$::_client mls VoiceRefusal $CH] ne ""}
            set during [list [$::_client mls VoiceRefusal $CH] [dict get [mlsc_status] state] $::mlsc_ready]
            mlsc_until {[dict get [mlsc_status] state] eq "ready" && [llength $::mlsc_ready]}
            list $before {*}$during [llength [mlsc_written commit $NS1]] [$::_client mls VoiceRefusal $CH] $::mlsc_ready
        } finally {
            set ::tacky_mls_channel::RATE_BACKOFF_MS $back
        }
    } -result {{} {Too many joins; try again in a minute} joining {} 2 {} 1}

# ---- the REVIEW-01 fixes (J2-N1, J2-N2, J2-N7) ------------------------------------------

test mlsc-r1-n2-a-key-fetch-that-fails-is-no-fact {a leaf whose device's OMEMO bundle cannot be fetched (its server away: remote-server-timeout) is not unvouched: the channel is verifying, our sends are held and nothing is asked of the service; the fetch is made again later, and once the server answers the leaf checks, the channel is ready and the held message goes} \
    -constraints mls {*}$mlsc_env -body {
        set retry $::tacky_mls::PIN_RETRY_MS
        set ::tacky_mls::PIN_RETRY_MS 200
        try {
            mlsc_up
            set peer [mlsc_peer [mlsc_other 777]]
            set bob [mlsc_foreign bob@slow.example.org 555 0]
            lappend ::ds(members) bob@slow.example.org
            ::drafts_srv unreachable slow.example.org
            mlsc_peer_creates $peer
            mlsc_peer_joins $bob 0
            mlsc_follow [list $peer]
            $::_client mls channel_join -jid $CH
            mlsc_until_pep {[dict get [mlsc_status] state] in {verifying ready compromised}}
            mlsc_settle
            $::_client write [j message -to $CH -type groupchat -id s1 { j body -body "for bob too" }]
            mlsc_settle
            set before [list [dict get [mlsc_status] state] [mlsc_removes_asked] [llength [mlsc_apps]]]
            ::drafts_srv reachable slow.example.org
            mlsc_until_pep {[dict get [mlsc_status] state] eq "ready"}
            mlsc_settle
            list {*}$before [dict get [mlsc_status] state] [mlsc_removes_asked] [llength [mlsc_apps]] \
                [dict get [mlsc_status] people]
        } finally {
            set ::tacky_mls::PIN_RETRY_MS $retry
            catch {::drafts_srv reachable slow.example.org}
        }
    } -result {verifying 0 0 ready 0 1 2}

test mlsc-a-leaf-off-the-list-as-held-is-judged-on-the-list-read-again {a member's device in the group whose bundle this device fetched but whose JID's device list it last read before the device was on it (a member that is no contact sends no +notify) is not gone: the list is read again first and the channel is ready, nothing asked out; one the list read again does not name is gone, asked out} \
    -constraints mls {*}$mlsc_env -body {
        set reread $::tacky_mls::LIST_REREAD_MS
        try {
            mlsc_up
            set peer [mlsc_peer [mlsc_other 777]]
            set old [mlsc_foreign bob@example.com 555]
            # bob's new device: on bob's list at the server, its bundle
            # fetched here, the list this device holds the one without it.
            set new [mlsc_foreign bob@example.com 556 0]
            catch {$::_client omemo FetchBundle bob@example.com 556 legacy}
            mlsc_settle
            mlsc_until {[$::_client omemo Fingerprint bob@example.com 556] ne ""}
            set held [lsort [lmap d [$::_client omemo Devices bob@example.com] { if {![dict get $d active]} continue; dict get $d device }]]
            lappend ::ds(members) bob@example.com
            mlsc_peer_creates $peer
            mlsc_peer_joins $old 0
            mlsc_follow [list $peer]
            mlsc_peer_joins $new 0
            mlsc_follow [list $peer $old]
            $::_client mls channel_join -jid $CH
            mlsc_until_pep {[dict get [mlsc_status] state] in {ready compromised}}
            mlsc_settle
            set before [list $held [dict get [mlsc_status] state] [mlsc_removes_asked]]
            # bob's list loses the device and this device reads it so; read
            # again (past LIST_REREAD_MS), it still does not name it: gone.
            ::drafts_srv put bob@example.com [::xmpp::client::omemo::devicesNode legacy] current \
                [::xmpp::client::omemo::deviceListToNode legacy [list 555]]
            catch {$::_client omemo FetchDevicelist bob@example.com legacy}
            mlsc_settle
            set ::tacky_mls::LIST_REREAD_MS 2000
            after 2100
            $::_client mls Ds Recount $CH
            mlsc_until_pep {[mlsc_removes_asked] == 1}
            list {*}$before [dict get [mlsc_status] state] [lindex $::ds(removes) 0 1]
        } finally {
            set ::tacky_mls::LIST_REREAD_MS $reread
        }
    } -result {555 ready 0 compromised gone}

# Interop #57 (run 201129, since 1.3.0-rc7): a member who is no contact
# signs in a new device; only its bundle was fetched here, so the gate held
# our sends for a device the Review sheet could not offer (not active).
test mlsc-an-untrusted-member-device-off-the-list-held-is-listed {with blind trust off, a member's device whose bundle alone was fetched here (its member no contact, its list never read) holds our sends as untrusted and has its member's device list read, so the device is active and offered for a decision; trusting it releases the channel} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        $::_client omemo set_blind_trust -value 0
        set peer [mlsc_peer [mlsc_other 777]]
        $::_client omemo trust -jid $acc -device 777 -state trusted
        set carol [mlsc_foreign carol@example.com 900 0]
        catch {$::_client omemo FetchBundle carol@example.com 900 legacy}
        mlsc_settle
        mlsc_until {[$::_client omemo Fingerprint carol@example.com 900] ne ""}
        set active {apply {{} { lmap d [$::_client omemo Devices carol@example.com] {
            if {![dict get $d active]} continue; dict get $d device } }}}
        set before [{*}$active]
        lappend ::ds(members) carol@example.com
        mlsc_peer_creates $peer
        mlsc_peer_joins $carol 0
        mlsc_follow [list $peer]
        $::_client mls channel_join -jid $CH
        mlsc_until_pep {[dict get [mlsc_status] state] in {untrusted ready compromised}}
        mlsc_until_pep {[llength [{*}$active]] > 0}
        set mid [list [dict get [mlsc_status] state] [{*}$active]]
        $::_client omemo trust -jid carol@example.com -device 900 -state trusted
        mlsc_settle
        list $before {*}$mid [dict get [mlsc_status] state] [mlsc_removes_asked]
    } -result {{} untrusted 900 ready 0}

test mlsc-blind-trust-off-judges-the-channel-again {a channel ready under blind trust with a member's undecided device in it turns untrusted (our sends held) the moment blind trust is switched off, and ready again when it is switched back on} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        set bob [mlsc_foreign bob@example.com 555]
        lappend ::ds(members) bob@example.com
        mlsc_peer_creates $peer
        mlsc_peer_joins $bob 0
        mlsc_follow [list $peer]
        mlsc_ready_with [list $peer $bob]
        mlsc_until_pep {[dict get [mlsc_status] state] in {ready compromised}}
        set a [dict get [mlsc_status] state]
        $::_client omemo set_blind_trust -value 0
        mlsc_settle
        set b [list [dict get [mlsc_status] state] [dict get [mlsc_status] untrusted]]
        $::_client omemo set_blind_trust -value 1
        mlsc_settle
        list $a {*}$b [dict get [mlsc_status] state]
    } -result {ready untrusted 2 ready}

test mlsc-r1-n1-the-participant-list-is-read-whole {the participant list is read page by page (the service caps a page at 250): a member whose JID is on a later page is a member; while a page is still to come the leaf is unknown (verifying, nothing asked), never unvouched} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        set bob [mlsc_foreign bob@example.com 555]
        set ::ds(members) [list $acc carol@example.com dave@example.com bob@example.com]
        set ::ds(page) 2
        set ::ds(hold_after) 1
        mlsc_peer_creates $peer
        mlsc_peer_joins $bob 0
        mlsc_follow [list $peer]
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] in {verifying ready compromised}}
        mlsc_settle
        set held [list [dict get [mlsc_status] state] [mlsc_removes_asked]]
        set ::ds(hold_after) 0
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        set pages [llength [mlsc_written participants https://ns.another.im/mux/0]]
        list {*}$held [dict get [mlsc_status] state] [mlsc_removes_asked] [dict get [mlsc_status] people] \
            [expr {$pages >= 2}]
    } -result {verifying 0 ready 0 2 1}

test mlsc-r1-n7-the-removes-asked-keep-the-services-rate {two unvouched leaves are asked out one <remove/> at a time, 2 s apart at least (mls-1 §10a: one handshake per 2 s), not in a burst} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set o777 [mlsc_other 777]
        set peer [mlsc_peer $o777]
        set ghost1 [mlsc_peer [mlsc_other 778] $o777]
        set ghost2 [mlsc_peer [mlsc_other 779] $o777]
        mlsc_peer_creates $peer
        mlsc_peer_joins $ghost1 0
        mlsc_follow [list $peer]
        mlsc_peer_joins $ghost2 0
        mlsc_follow [list $peer $ghost1]
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "compromised"}
        mlsc_until {[llength $::ds(removes)] == 2}
        list [lsort [lmap r $::ds(removes) { lindex $r 1 }]] \
            [expr {[lindex $::ds(remove_at) 1] - [lindex $::ds(remove_at) 0] >= 1900}]
    } -result {{unvouched unvouched} 1}

test mlsc-r1-n7-a-group-info-refused-for-the-rate-is-asked-again {the service's resource-constraint (type wait) on our group-info is no dead end: the read is made again after a back-off and the join goes through} \
    -constraints mls {*}$mlsc_env -body {
        set back $::tacky_mls_channel::RATE_BACKOFF_MS
        set ::tacky_mls_channel::RATE_BACKOFF_MS 300
        try {
            mlsc_up
            set peer [mlsc_peer [mlsc_other 777]]
            mlsc_peer_creates $peer
            set ::ds(refuse_info) {resource-constraint resource-constraint}
            $::_client mls channel_join -jid $CH
            mlsc_until {[dict get [mlsc_status] state] in {ready failed}}
            list [dict get [mlsc_status] state] [llength [mlsc_written group-info $NS1]]
        } finally { set ::tacky_mls_channel::RATE_BACKOFF_MS $back }
    } -result {ready 3}

test mlsc-r1-n7-group-info-reads-stay-under-six-a-minute {at most six group-info reads go to one service in a minute (mls-1 §10a); the seventh waits for the minute} \
    -constraints mls {*}$mlsc_env -body {
        set win $::tacky_mls_channel::RATE_WINDOW_MS
        set ::tacky_mls_channel::RATE_WINDOW_MS 600
        try {
            mlsc_up
            set dsobj [$::_client mls Ds]
            for {set i 0} {$i < 7} {incr i} {
                $dsobj Paced info info $CH [j group-info -ns $NS1] [list apply {{args} {}}]
            }
            update
            set at_once [llength [mlsc_written group-info $NS1]]
            mlsc_until {[llength [mlsc_written group-info $NS1]] == 7}
            list $at_once 7
        } finally { set ::tacky_mls_channel::RATE_WINDOW_MS $win }
    } -result {6 7}

cleanupTests

# ---- files ------------------------------------------------------------------------

test mlsc-a-file-goes-up-encrypted-its-key-only-inside {a file sent to a channel goes up encrypted with file_never_plain off, and out as an MLS application message with nothing of its url, key, share or thumbnail beside the ciphertext; inside, the aesgcm:// body and the XEP-0447 share with its XEP-0448 key and the thumbnail's bytes, no OOB} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        set peer [mlsc_peer [mlsc_other 777]]
        mlsc_peer_creates $peer
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_follow [list $peer]
        tacky setting set -key file_never_plain -value 0
        set key [string repeat 0a 12][string repeat 1b 32]
        set url aesgcm://up.example/GET/pic.png#$key
        set dir [file join /tmp mlsc_files_[pid]]
        file mkdir $dir
        set f [open $dir/pic.png w]; puts -nonewline $f data; close $f
        set ::mlsc_uploads {}
        mock_rename ::tacky_file upload upload.real
        mock_proc ::tacky_file upload {args} { lappend ::mlsc_uploads $args }
        try {
            set encrypt [tacky message upload_encrypt -acc $acc -chat $CH?join]
            tacky message send_file -acc $acc -chat $CH?join -path $dir/pic.png \
                -thumb "data:image/png;base64,[binary encode base64 [binary decode hex 89504e470d0a1a0a0000000d49484452]]"
            set up [lindex $::mlsc_uploads 0]
            {*}[dict get $up -command] $url
            mlsc_settle
        } finally {
            mock_rename ::tacky_file upload {}
            mock_rename ::tacky_file upload.real upload
            tacky setting set -key file_never_plain -value ""
            file delete -force $dir
        }
        set sent [lindex [mlsc_apps] end]
        set xml [::tacky::core::xml::write $sent]
        set m [lindex [xsearch $sent mls -ns $NS1] 0]
        lassign [mls process $peer [binary decode base64 [xsearch $m -get body]]] kind sender plain
        set c [dict get [::tacky::xmpp::sce::unwrap $plain -from $acc -to $CH -groupchat 1] content]
        set kids [lmap n $c { dict get $n tag }]
        set body [lindex [lmap n $c { if {[dict get $n tag] ne "body"} continue; dict get $n body }] 0]
        set fs [lindex [lmap n $c { if {[dict get $n tag] ne "file-sharing"} continue; set n }] 0]
        list $encrypt [dict get $up -encrypt] \
            [expr {[string first aesgcm $xml] >= 0 || [string first $key $xml] >= 0 || [string first up.example $xml] >= 0}] \
            [expr {$body eq $url}] [llength [xsearch $fs sources encrypted -ns urn:xmpp:esfs:0]] \
            [expr {"data" in $kids}] [expr {"x" in $kids}]
    } -result {1 1 0 1 1 1 0}

# ---- the daily self-update, the module's timers ---------------------------

tacky::type::method tacky_mls TestDs {} { return $Ds }

# The daily empty commit (PCS self-update, mls-1 Order) comes while
# connected too: a device that stays connected (or resumes by XEP-0198, no
# <Ready>) refreshes its leaf once a day.
foreach dcase {connected-a-day control-a-new-session} {
    test mlsc-a-day-connected-makes-the-daily-update-$dcase "($dcase) 25 h after the channel is ready, with no new session (or, the control, with one), this device has committed once more (its empty self-update)" \
        -constraints mls {*}$mlsc_env -body [string map [list @CASE@ $dcase] {
            # Frozen first: the module's hourly timer runs on this clock.
            if {![tacky::clock frozen]} { tacky::clock freeze }
            mlsc_up
            $::_client mls channel_join -jid $CH
            mlsc_until {[dict get [mlsc_status] state] eq "ready"}
            mlsc_settle
            set n0 [llength [mlsc_written commit $NS1]]
            # An hour at a time, the service answering in between.
            for {set h 0} {$h < 25} {incr h} {
                tacky::clock advance 3600000
                mlsc_settle
            }
            if {"@CASE@" eq "control-a-new-session"} { [$::_client mls TestDs] OnReady }
            mlsc_settle
            expr {[llength [mlsc_written commit $NS1]] - $n0}
        }] -result 1
}

# Interop #57 (run 113654, since 1.3.0-rc7): MLS turned on names its
# occupant by nick, and our own as ours, never by the occupant id alone.
proc mlsc_enabled {by} {
    set id s[incr ::ds(seq)]
    set m [j message -type groupchat -from $::CH -id f$id {
        j mls -ns $::NS1 -type enabled -by $by
        j stanza-id -ns urn:xmpp:sid:0 -by $::CH -id $id
    }]
    $::_client conn feed [ds_wrap $m]
}

test mlsc-turned-on-names-the-nick-and-ours {an `enabled` notice carries, beside the service's occupant id `by`, that occupant's `nick` from the participant list and `own` whether it is us; an occupant the list read so far does not name is read again first; one nobody names is filed with no nick} \
    -constraints mls {*}$mlsc_env -body {
        mlsc_up
        $::_client mls channel_join -jid $CH
        mlsc_until {[dict get [mlsc_status] state] eq "ready"}
        mlsc_settle
        # bob joins the room after our list was read: occ2 is new to us.
        set ::ds(members) [list $::acc bob@example.com]
        foreach by {occ2 occ1 occ9} {
            mlsc_enabled $by
            mlsc_settle
        }
        lmap r [mlsc_rows] {
            set c [dict getdef $r content {}]
            if {[dict getdef $c kind ""] ne "enabled"} continue
            list [dict get $c by] [dict get $c nick] [dict get $c own]
        }
    } -result {{occ2 bob 0} {occ1 user 1} {occ9 {} 0}}

tacky::type::method tacky_mls TestSelf {} { return $self }

# The module's own timers (the hourly tick, a voice call's wait for its
# channel's group, ...) and its per-room globals go with it.
test mlsc-a-module-gone-leaves-no-timer-nor-global {an MLS channel module destroyed while a call waits for its channel's group (WhenReady) leaves no timer of its own (the wait, the hourly tick) and none of its per-room entries in ::_mlsds_nicks or ::_mlsds_pinwait; the wait's 20 s passing later runs nothing of it} \
    -constraints mls {*}$mlsc_env -body {
        if {![tacky::clock frozen]} { tacky::clock freeze }
        mlsc_up
        mlsc_settle
        set mds [tacky_mls_channel ::mlsc_test_ds -client $::_client -mls [$::_client mls TestSelf]]
        # Joining already (no disco#info asked, whose answer would come to
        # a module that is gone).
        $mds Set $CH state joining
        $mds WhenReady $CH [list apply {{ok} { lappend ::mlsc_ready $ok }}]
        $mds OnNicks room@mux.example.com {participants {{occupant_id o1 nick Ann}}}
        set ::_mlsds_pinwait($mds,$CH) {i t 0 0}
        set ::mlsc_ready {}
        set before [llength [dict keys $::tacky::clock::Timers]]
        $mds destroy
        set after [llength [dict keys $::tacky::clock::Timers]]
        set left [llength [concat [array names ::_mlsds_nicks $mds,*] [array names ::_mlsds_pinwait $mds,*]]]
        tacky::clock advance 25000
        mlsc_settle
        list [expr {$before - $after}] $left $::mlsc_ready
    } -result {2 0 {}}
