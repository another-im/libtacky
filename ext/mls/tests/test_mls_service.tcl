# The DS's service half through the Tcl binding (what the MUX component's
# component/mls.tcl calls): the key kept across a restart, a group created
# from its creator's GroupInfo, a handshake's framing read first, a commit
# staged and adopted with the committer's GroupInfo (or refused and dropped),
# a proposal staged and held, an external Remove held, the state saved and
# loaded by a second service, an external commit taking a SelfRemove up.
#   tclsh9.0 test_mls_service.tcl DIR
lappend auto_path [lindex $argv 0]
package require tacky::mls

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc mls {args} { tacky::mls::call {*}$args }
proc refused {args} {
    if {[catch {mls {*}$args} e]} { return $e }
    return ""
}

set g [binary decode hex [string repeat 5a 32]]
lassign [mls service_new mux:mux.example.org] svc
lassign [mls service_secret $svc] secret
lassign [mls service_restore $secret] svc2
check "a restored service has the same key" {[mls service_signature_key $svc] eq [mls service_signature_key $svc2]}
lassign [mls service_external_sender $svc] es
check "the external sender is the key and the identity" {[string range $es 1 32] eq [lindex [mls service_signature_key $svc] 0] && [string range $es 36 end] eq "mux:mux.example.org"}

lassign [mls new romeo@example.org/1/sig] r
lassign [mls new juliet@example.org/2/sig] j
lassign [mls new nurse@example.org/3/sig] n
mls create_ds $r $g mux:mux.example.org [lindex [mls service_signature_key $svc] 0]
check "the service creates the group from its first GroupInfo" {[mls service_create $svc [lindex [mls group_info $r $g] 0]] eq [list $g 0 1]}
check "a second creation of that group is refused" {[string match "*conflict:*" [refused service_create $svc [lindex [mls group_info $r $g] 0]]]}
check "a GroupInfo naming another group than the channel's is refused" {[string match "*not-acceptable:*" [refused service_create $svc2 [lindex [mls group_info $r $g] 0] {} other-group]]}
check "and has it" {[mls service_has $svc $g] eq 1 && [mls service_has $svc nope] eq 0}
lassign [mls service_new mux:mux.example.org] other
check "a group naming another service is not taken" {[string match "*not-acceptable:*" [refused service_create $other [lindex [mls group_info $r $g] 0]]]}
mls service_free $other

lassign [mls service_group_info $svc $g] info tree inline
check "the GroupInfo is served with its tree inline" {$inline eq 1 && [string length $tree] > 0}
lassign [mls join_external $j $info $g] ext
check "the framing of an external commit" {[lrange [mls service_peek $ext] 1 3] eq {0 commit new_member_commit}}
set v [mls service_stage $svc $ext]
set np [lindex $v 8]
check "staged: commit to epoch 1, external, juliet added" {[lrange $v 0 2] eq {commit 1 1} && [lindex $v 6] eq 2 && [lindex $v [expr {9 + 6 * $np}]] eq "juliet@example.org/2/sig"}
check "its proposals: the ExternalInit, inline" {[lsearch -exact [lrange $v 9 [expr {8 + 6 * $np}]] external_init] >= 0}
check "its path credential is the joiner's" {[lindex $v 7] eq "juliet@example.org/2/sig"}
check "a GroupInfo of another epoch is refused" {[string match "invalid-group-info:*" [refused service_accept $svc $g $info]]}
check "and the state stays" {[mls service_epoch $svc $g] eq 0}
mls service_stage $svc $ext
check "the joiner's GroupInfo is adopted" {[mls service_accept $svc $g [lindex [mls group_info $j $g] 0]] eq 1}
mls process $r $ext

lassign [mls commit $r $g 0] stale
lassign [mls commit $j $g 0] win
mls service_stage $svc $win
mls merge $j $g
mls service_accept $svc $g [lindex [mls group_info $j $g] 0]
mls discard $r $g
mls process $r $win
check "a commit of a past epoch is a conflict" {[string match "*conflict:*" [refused service_stage $svc $stale]]}
check "garbage is invalid" {[string match "*invalid:*" [refused service_stage $svc garbage]]}

set jleaf [lindex [mls own_leaf $j $g] 0]
lassign [mls self_remove $j $g] leave
check "a SelfRemove staged with its kind and sender" {[mls service_stage $svc $leave] eq [list proposal self_remove member $jleaf {} {}]}
mls service_accept $svc $g
check "and held" {[mls service_held $svc $g] eq [list self_remove member $jleaf {}]}
mls process $r $leave

# The nurse joins by external commit taking the SelfRemove up: nobody online.
lassign [mls service_group_info $svc $g] info
lassign [mls join_external $n $info $g {} $leave] ext
set v [mls service_stage $svc $ext]
check "the joiner's commit takes the SelfRemove up" {[lindex $v 5] eq $jleaf && [lindex $v 2] eq 1}
mls service_accept $svc $g [lindex [mls group_info $n $g] 0]
mls process $r $ext
check "juliet is out" {[lindex [mls process $j $ext] 2] eq 0}

set nleaf [lindex [mls own_leaf $n $g] 0]
lassign [mls service_hold_remove $svc $g $nleaf] rm
check "an external Remove, held" {[mls service_held $svc $g] eq [list remove external 0 $nleaf]}
lassign [mls service_save $svc $g] state
lassign [mls service_restore $secret] svc3
check "another instance loads the state at its epoch" {[mls service_load $svc3 $state] eq [list $g 3]}
check "with the Remove held" {[mls service_held $svc3 $g] eq [list remove external 0 $nleaf]}
mls process $r $rm
lassign [mls commit_pending $r $g] commit
check "the commit with the Remove checks there" {[lindex [mls service_stage $svc3 $commit] 5] eq $nleaf}
mls service_discard $svc3 $g
mls service_forget $svc3 $g
check "a forgotten group is gone" {[mls service_has $svc3 $g] eq 0}
foreach s [list $svc $svc2 $svc3] { mls service_free $s }

puts [expr {$fails ? "\n$fails failed" : "\nall ok"}]
exit [expr {$fails ? 1 : 0}]
