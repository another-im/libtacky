# Two corners of tacky_message that test_message.tcl leaves out: the observe
# hook (`pull`) that seeds a fresh <Tail> listener, and the plaintext scratch
# copy a forward of downloaded encrypted media waits on (OnForwardCopy).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@test.example.com
set common [tacky_env -mock conn -account $acc]
set captured [tacky_env -mock conn -capture-emit 1 -account $acc]

proc msg_msg {args} {
    dict merge {
        timestamp 1000000 chat_jid alice@example.com
        from_jid alice@example.com/phone body hello
        server_id "" own_id "" raw_xml ""
    } $args
}

# -- pull / observe ------------------------------------------------------------

test message-observe-tail-seeds-the-listener {observe message <Tail> calls back at once with the chat's newest row} \
    {*}$common -body {
        $::_client message messagestore store [list [msg_msg timestamp 1000000 body a] \
                                                    [msg_msg timestamp 2000000 body b]]
        set ::tails {}
        tacky observe message <Tail> -acc $acc -jid alice@example.com \
            {apply {{ev} {lappend ::tails [dict get $ev -jid] [dict get $ev -timestamp]}}}
        set ::tails
    } -result {alice@example.com 2000000}

test message-pull-tail-of-an-empty-chat {pull <Tail> of a chat with nothing stored emits an empty timestamp} \
    {*}$captured -body {
        tacky message pull -acc $acc -event <Tail> -jid nobody@example.com
        set e [lsearch -inline -index 1 $::_emitted <Tail>]
        list [dict get [lrange $e 2 end] -jid] [dict get [lrange $e 2 end] -timestamp]
    } -result {nobody@example.com {}}

test message-pull-refuses-other-events {only <Tail> is pullable from the message module} \
    {*}$common -body {
        tacky message pull -acc $acc -event <New> -jid alice@example.com
    } -returnCodes error -result {message pull: event <New> is not pullable}

# -- OnForwardCopy ---------------------------------------------------------------

# The forward's optimistic row in bob's chat, as forward leaves it before the
# scratch copy is ready: uploading, the url empty.
proc forward_row {} {
    set oid [clock microseconds]
    set att [dict create url "" path "" type image name pic.png size 4 mime image/png \
        kind "" duration 0]
    set inserted [dict get [$::_client message messagestore store [list [dict create \
        timestamp $oid chat_jid bob@example.com from_jid $::acc from_resource res \
        body "" server_id "" own_id $oid origin_id $oid raw_xml "" encryption "" \
        attachments [list $att] server_status uploading]]] inserted]
    list $oid [lindex $inserted 0] $att
}

proc row_of {chat ts} { $::_client message messagestore rowAt $chat $ts }

test message-forward-copy-missing-fails-the-row {with no scratch copy the forward's row fails and a failed <Status> goes out; nothing is sent} \
    {*}$captured -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        lassign [forward_row] oid ts att
        $::_client conn clear
        set ::_emitted {}
        $::_client message OnForwardCopy bob@example.com $oid $ts $att \
            [dict create name "" from alice@example.com date 2 peer "" id ""] "" ""
        set st [lsearch -inline -index 1 $::_emitted <Status>]
        list [dict get [row_of bob@example.com $ts] server_status] \
            [dict get [lrange $st 2 end] -server_status] [llength [$::_client conn get_written]]
    } -result {failed failed 0}

test message-forward-copy-gone-file-fails-the-row {a scratch path that no longer names a file fails the row the same way} \
    {*}$captured -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        lassign [forward_row] oid ts att
        $::_client message OnForwardCopy bob@example.com $oid $ts $att \
            [dict create name "" from alice@example.com date 2 peer "" id ""] "" \
            /tmp/no-such-forward-copy-[pid].png
        dict get [row_of bob@example.com $ts] server_status
    } -result failed

test message-forward-copy-uploads-in-the-clear {with the scratch copy in hand the bytes go up unencrypted and the row stays uploading} \
    {*}$common -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        lassign [forward_row] oid ts att
        set tmp /tmp/fwdcopy_[pid].png
        set f [open $tmp w]; puts -nonewline $f data; close $f
        set ::uploads {}
        # Record what the file module is asked for instead of discovering an
        # upload service the mock server never answers.
        rename ::tacky_file::Snit_methodupload ::tacky_file::Snit_methodupload.real
        proc ::tacky_file::Snit_methodupload {type selfns win self args} {
            lappend ::uploads [dict remove $args -command]
        }
        try {
            $::_client message OnForwardCopy bob@example.com $oid $ts $att \
                [dict create name "" from alice@example.com date 2 peer "" id ""] "" $tmp
        } finally {
            rename ::tacky_file::Snit_methodupload {}
            rename ::tacky_file::Snit_methodupload.real ::tacky_file::Snit_methodupload
            file delete $tmp
        }
        set u [lindex $::uploads 0]
        list [llength $::uploads] [dict get $u -path] [dict get $u -encrypt] [expr {[dict get $u -id] == $ts}] \
            [dict get [row_of bob@example.com $ts] server_status]
    } -result [list 1 /tmp/fwdcopy_[pid].png 0 1 uploading]

# -- pending_uploads ---------------------------------------------------------------

# A row of ours in $state carrying a file at $path (or none), stored
# directly, the way send_file leaves its optimistic row.
proc own_file_row {ts state path} {
    set att [dict create url "" path $path type image name pic$ts.png size 4 mime image/png \
        kind "" duration 0]
    if {$path eq ""} { dict set att url https://up.example/pic$ts.png }
    dict create timestamp $ts chat_jid bob@example.com from_jid $::acc from_resource res \
        body "" server_id "" own_id own$ts origin_id own$ts raw_xml "" encryption "" \
        attachments [list $att] server_status $state
}

test message-pending-uploads-names-the-files-still-to-send {pending_uploads lists our uploading and failed rows with their paths, oldest first, and leaves out a sent row, a row with no path and a contact's} \
    {*}$common -body {
        # Oldest first: the store keeps a chat's stamps monotonic and moves
        # a row stored after a newer one.
        $::_client message messagestore store [list \
            [own_file_row 1000000 uploading /outbox/one.png] \
            [own_file_row 2000000 "" /outbox/two.png] \
            [own_file_row 3000000 pending /outbox/three.png] \
            [own_file_row 4000000 failed ""] \
            [own_file_row 5000000 failed /outbox/five.png] \
            [dict merge [own_file_row 6000000 failed /outbox/theirs.png] \
                [dict create own_id "" origin_id "" from_jid bob@example.com/phone]]]
        lmap r [tacky message pending_uploads -acc $acc] {
            list [dict get $r chat] [dict get $r timestamp] [dict get $r path] [dict get $r server_status]
        }
    } -result {{bob@example.com 1000000 /outbox/one.png uploading} {bob@example.com 5000000 /outbox/five.png failed}}

test message-pending-uploads-of-nothing-is-empty {pending_uploads answers an empty list when every file of ours is on the server} \
    {*}$common -body {
        $::_client message messagestore store [list [own_file_row 2000000 "" /outbox/two.png]]
        tacky message pending_uploads -acc $acc
    } -result {}

test message-pending-uploads-json-shape {pending_uploads' reply goes over the wire typed} \
    -setup {package require tacky::core::wire} \
    -body {
        ::tacky::core::wire::jsonify convert message/pending_uploads [list \
            [dict create chat bob@example.com timestamp 1000000 path /outbox/one.png server_status failed]]
    } -result {[{"chat":"bob@example.com","timestamp":1000000,"path":"/outbox/one.png","server_status":"failed"}]}
