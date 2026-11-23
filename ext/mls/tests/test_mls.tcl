# tacky::mls through Tcl: tclsh9.0 test_mls.tcl DIR (the directory of the
# built extension). Plain asserts, no tcltest.
lappend auto_path [lindex $argv 0]
package require tacky::mls

set fails 0
proc check {name cond} {
    if {[uplevel 1 [list expr $cond]]} { puts "ok   $name" } else { puts "FAIL $name"; incr ::fails }
}
proc mls {args} { tacky::mls::call {*}$args }

set room room@conference.example.org
lassign [mls new alice@example.org/1] a
lassign [mls new bob@example.org/2] b
check "two devices, two handles" {$a ne $b}
check "identity" {[lindex [mls identity $a] 0] eq "alice@example.org/1"}
check "a signature key of 32 bytes" {[string length [lindex [mls signature_key $a] 0]] == 32}

lassign [mls new ""] c
mls set_identity $c "carol@example.org/3/vouched"
check "a key package states the identity set before it was made" {[lindex [mls key_package_identity [lindex [mls key_package $c] 0]] 0] eq "carol@example.org/3/vouched"}
check "and the device's signature key" {[lindex [mls key_package_identity [lindex [mls key_package $c] 0]] 1] eq [lindex [mls signature_key $c] 0]}
check "garbage is no key package" {[catch {mls key_package_identity "nothing"}]}

mls create $a $room
check "the creator is in its group" {[mls has $a $room] eq "1" && [mls has $b $room] eq "0"}
lassign [mls add $a $room [lindex [mls key_package $b] 0]] commit welcome
check "a commit names its group and epoch" {[lrange [mls peek $commit] 0 2] eq [list $room 0 1]}
check "merge moves to the next epoch" {[mls merge $a $room] eq "1"}
check "who made a welcome, and the epoch it joins at" {[lindex [mls welcome_sender $b $welcome $room] 0] eq "alice@example.org/1" && [lindex [mls welcome_sender $b $welcome $room] 2] eq "1"}
check "a welcome for another group is refused" {[catch {mls join $b $welcome other@conference.example.org}] && [mls has $b $room] eq "0"}
check "the welcome names the group" {[mls join $b $welcome $room] eq [list $room]}
check "two members" {[llength [mls members $b $room]] == 4}

lassign [mls encrypt $a $room "hello bob"] msg
check "an application message is no handshake" {[lindex [mls peek $msg] 2] eq "0"}
check "bob reads it, and who said it" {[mls process $b $msg] eq [list application alice@example.org/1 "hello bob"]}
check "a message opens once" {[catch {mls process $b $msg}]}

lassign [mls save $b] state
mls free $b
check "a freed handle is gone" {[catch {mls identity $b}]}
lassign [mls load $state] b
lassign [mls encrypt $b $room [encoding convertto utf-8 "привет"]] msg
check "a device loaded from its state speaks on" {[encoding convertfrom utf-8 [lindex [mls process $a $msg] 2]] eq "привет"}

set rc [catch {mls encrypt $a nowhere x} err opts]
check "a failure raises CRYPTO with the reason" {$rc == 1 && [dict get $opts -errorcode] eq {TACKY tacky::mls 2 CRYPTO} && $err ne ""}
set rc [catch {mls nonsense} err opts]
check "an unknown operation is refused" {$rc == 1}
check "garbage is no message" {[catch {mls process $a "not mls"}]}

lassign [mls remove $a $room bob@example.org/2] commit
mls merge $a $room
check "the removed device hears it is out, and from whom (by no external commit)" {[mls process $b $commit] eq {commit 2 0 alice@example.org/1 0}}
check "and is in the group no more" {[mls has $b $room] eq "0"}

# Key packages by reference; a commit by leaf; an update; a group forgotten.
lassign [mls key_package $c 1] kp ref
check "a key package comes with its reference" {[lindex [mls key_package_ref $kp] 0] eq $ref && [string length $ref] == 32}
lassign [mls commit $a $room 1 $kp] commit welcome
mls merge $a $room
check "a welcome names the packages it is for" {[mls welcome_refs $welcome] eq [list $ref]}
check "the device joins by it" {[lindex [mls join $c $welcome $room] 0] eq $room}
set leaves [mls leaves $a $room]
check "leaves are index, identity and key" {[llength $leaves] == 6 && [lindex $leaves 4] eq "carol@example.org/3/vouched"}
check "own_leaf is one of them" {[lindex [mls own_leaf $c $room] 0] eq [lindex $leaves 3]}
lassign [mls commit $c $room 0] update none
mls merge $c $room
check "an empty commit is an update, no welcome" {$none eq "" && [lindex [mls process $a $update] 0] eq "commit"}
lassign [mls commit $a $room 0 [lindex $leaves 3]] out
mls merge $a $room
check "a commit by leaf removes" {[lrange [mls process $c $out] 0 2] eq {commit 5 0}}
mls delete $c $room
check "a deleted group is gone" {[mls has $c $room] eq "0"}

if {$fails} { puts "\n$fails failed"; exit 1 }
puts "\nall ok"
