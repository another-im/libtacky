# The service as Delivery Service (https://ns.another.im/mls/1) through the
# one-call FFI and the Tcl binding: a service, a group with it as external
# sender, a join by external commit from the GroupInfo the service holds,
# messages both ways, an external Remove, a SelfRemove, the device side's
# inspection of a served GroupInfo and a commit that keeps held proposals.
#   tclsh9.0 test_mls_ds.tcl DIR
lappend auto_path [lindex $argv 0]
package require tacky::mls

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc mls {args} { tacky::mls::call {*}$args }

set g 7c1d-random-group-id
lassign [mls service_new mux.example.org] svc
lassign [mls service_signature_key $svc] svckey
lassign [mls new alice@example.org/1/sig] a
lassign [mls new bob@example.org/2/sig] b
lassign [mls new carol@example.org/3/sig] c

mls create_ds $a $g mux.example.org $svckey
check "the service tracks the creator's GroupInfo" {[mls service_track $svc [lindex [mls group_info $a $g] 0]] eq [list $g 0]}
lassign [mls key_package_ds $b] kp
lassign [mls add $a $g $kp] commit welcome
check "the service takes the add commit" {[lrange [mls service_check $svc $commit] 0 2] eq {commit 1 0}}
mls merge $a $g
check "bob joins by welcome" {[mls join_ds $b $welcome $g] eq [list $g]}
lassign [mls group_info $a $g] info
mls service_track $svc $info
lassign [mls join_external $c $info $g] ext
set v [mls service_check $svc $ext]
check "an external commit from the served GroupInfo, checked" {[lrange $v 0 2] eq {commit 2 1} && [lindex $v 4] eq "carol@example.org/3/sig"}
check "alice applies it" {[lrange [mls process $a $ext] 0 2] eq {commit 2 1}}
lassign [mls encrypt $c $g "hi from carol"] m
check "carol speaks, alice reads" {[lindex [mls process $a $m] 2] eq "hi from carol"}
lassign [mls encrypt $a $g "hi carol"] m
check "alice speaks, carol reads" {[lindex [mls process $c $m] 2] eq "hi carol"}

set carol_leaf [lindex [mls own_leaf $c $g] 0]
lassign [mls service_remove $svc $g $carol_leaf] prop
check "an external Remove, held as such" {[mls process $a $prop] eq [list proposal remove external:0 $carol_leaf]}
# Every member must hold the proposal: a commit names it by reference
# (one that missed it fails with MissingProposal), so the DS fans it out.
check "carol holds it too" {[lindex [mls process $c $prop] 1] eq "remove"}
lassign [mls commit_pending $a $g] commit
check "the service sees the leaf removed" {[lindex [mls service_check $svc $commit] 3] eq $carol_leaf}
mls merge $a $g
check "carol hears she is out" {[lrange [mls process $c $commit] 0 2] eq {commit 3 0}}

# SelfRemove: Bob joins by external commit, then leaves.
lassign [mls group_info $a $g] info
mls service_track $svc $info
lassign [mls join_external $b $info $g] ext
mls service_check $svc $ext
mls process $a $ext
lassign [mls self_remove $b $g] leave
mls service_check $svc $leave
catch {mls process $b $leave}
check "a SelfRemove, held" {[lrange [mls process $a $leave] 0 1] eq {proposal self_remove}}
lassign [mls commit_pending $a $g] commit
mls service_check $svc $commit
mls merge $a $g
check "bob is out" {[lindex [mls process $b $commit] 2] eq "0"}

# The device side: what a served GroupInfo holds, checked; the group's
# external_senders against the service's published entry; a commit that
# keeps a held Remove and adds by key package at once.
lassign [mls group_info $a $g] info
mls service_track $svc $info
set view [mls inspect_group_info $info]
lassign [mls external_sender mux.example.org $svckey] published
check "a GroupInfo inspected: group, epoch" {[lrange $view 0 1] eq [list $g [lindex [mls epoch $a $g] 0]]}
check "its signer is alice's leaf" {[lindex $view 2] eq [lindex [mls own_leaf $a $g] 0]}
check "one external sender, the published one" {[lindex $view 3] == 1 && [lindex $view 4] eq $published}
check "the group holds the same" {[mls external_senders $a $g] eq [list $published]}
lassign [mls new erin@example.org/5/sig] e
lassign [mls join_external $e $info $g] ext
mls service_check $svc $ext
check "an external commit says so" {[lindex [mls process $a $ext] 4] eq 1}
lassign [mls new dave@example.org/4/sig] d
lassign [mls key_package $d] kpd
set el [lindex [mls own_leaf $e $g] 0]
lassign [mls service_remove $svc $g $el] prop
mls process $a $prop
check "a held Remove counted" {[mls pending_proposals $a $g] eq 1}
lassign [mls commit_ds $a $g 1 $kpd] commit welcome
set v [mls service_check $svc $commit]
check "commit_ds took the Remove up and added dave" {[lindex $v 3] eq $el && [lindex $v 4] eq "dave@example.org/4/sig"}
mls merge $a $g
check "dave joins by its welcome" {[mls join_ds $d $welcome $g] eq [list $g]}
lassign [mls export_secret $a $g frame-key ctx 32] ka
lassign [mls export_secret $d $g frame-key ctx 32] kd
check "the exporter agrees" {$ka eq $kd && [string length $ka] == 32}

puts [expr {$fails ? "\n$fails failed" : "\nall ok"}]
exit [expr {$fails ? 1 : 0}]
