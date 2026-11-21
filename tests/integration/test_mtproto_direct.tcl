# Telegram-style secret chats directly between two XMPP devices (module
# mtproto, https://ns.another.im/mtproto-direct/0, docs/protocol/mtproto-direct-0.md)
# on a real server: romeo and juliet, roster contacts both ways, each with
# one device. juliet starts, romeo accepts, the DH exchange and the sealed
# messages run iq by iq through the server, text goes both ways, a re-key
# runs inside the chat, a message waits while romeo's device is away and
# arrives when it is back, and the end reaches the other side. What the
# server keeps is checked too: its archive for each of them holds nothing
# of the chat, and no <message> of it ever reached either client.
# protocols: mtproto
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::mtd_int {
    variable HOST "example.local"
    variable TIMEOUT 15000
    variable ROMEO "mtpa@example.local"
    variable JULIET "mtpb@example.local"
    variable NS https://ns.another.im/mtproto-direct/0
    variable N 0
    variable START ""

    ::tcltest::testConstraint httpsUpload [info exists ::env(XMPP_UPLOAD_PORT)]

    # Run SCRIPT and wait for one event of `module event` matching the
    # -key value pairs given; the event's arguments.
    proc await {module event match script} {
        variable TIMEOUT
        variable N
        set var [namespace current]::_ev[incr N]
        set $var ""
        set tag [tacky listen $module $event [list apply {{var match argsL} {
            foreach {k v} $match {
                if {![dict exists $argsL $k] || [dict get $argsL $k] ne $v} return
            }
            if {[set $var] eq ""} { set $var $argsL }
        }} $var $match]]
        uplevel 1 $script
        try {
            wait_var $var $TIMEOUT
        } finally {
            tacky unlisten $tag
        }
        return [set $var]
    }

    # Each sees the other's one device with the direct mode in its caps.
    proc await_capable {acc peer} {
        set deadline [expr {[clock milliseconds] + 30000}]
        while {[llength [tacky mtproto devices -acc $acc -jid $peer]] != 1} {
            if {[clock milliseconds] > $deadline} {
                error "$acc never saw a device of $peer with $::test::mtd_int::NS"
            }
            after 50 [list set ::test::mtd_int::_tick 1]
            vwait ::test::mtd_int::_tick
        }
    }

    proc setup {} {
        variable HOST
        variable ROMEO
        variable JULIET
        variable START
        set START [clock format [expr {[clock seconds] - 2}] \
            -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
        server_tacky
        # The ejabberd rig's upload service has https slots on the loopback.
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        foreach {user pass} {mtpa mtpapass mtpb mtpbpass} {
            tacky account add -acc $user@$HOST -password $pass -domain $HOST -username $user
        }
        set seen [expect_events [list \
            [list presence <Changed> -acc $ROMEO -jid $JULIET] \
            [list presence <Changed> -acc $JULIET -jid $ROMEO]]]
        foreach acc [list $ROMEO $JULIET] { tacky account enable -acc $acc }
        wait_events [list \
            [list conn <State> -acc $ROMEO -state connected] \
            [list conn <State> -acc $JULIET -state connected]]
        server_befriend $ROMEO $JULIET
        wait_expected $seen
        await_sole_device $ROMEO $JULIET
        await_sole_device $JULIET $ROMEO
        await_capable $ROMEO $JULIET
        await_capable $JULIET $ROMEO
        # Every stanza each client receives, to show that none of the chat
        # came as a <message>.
        set ::test::mtd_int::inbound {}
        foreach acc [list $ROMEO $JULIET] {
            [tacky client $acc] bus subscribe mtdspy <Message> [list apply {{acc args} {
                set s [lindex $args end]
                if {[dict get $s tag] eq "message"} { lappend ::test::mtd_int::inbound [list $acc $s] }
            }} $acc]
        }
    }

    proc cleanup {} {
        foreach acc [list $::test::mtd_int::ROMEO $::test::mtd_int::JULIET] {
            catch {[tacky client $acc] bus unsubscribe mtdspy}
        }
        server_tacky_destroy
    }

    proc full {acc} { [tacky client $acc] cget -jid }

    # juliet asks romeo's device; romeo accepts; both ready. -> {jchat rchat}
    proc ready {} {
        variable ROMEO
        variable JULIET
        set req [await mtproto <Request> [list -acc $ROMEO -direct 1] {
            set ::test::mtd_int::started ""
            tacky mtproto start -acc $JULIET -jid $ROMEO
        }]
        set rchat [dict get $req -chat]
        set jchat ""
        await mtproto <State> [list -acc $JULIET -state ready] {
            await mtproto <State> [list -acc $ROMEO -chat $rchat -state ready] {
                tacky mtproto accept -acc $ROMEO -chat $rchat
            }
        }
        foreach c [tacky mtproto chats -acc $JULIET] {
            if {[dict get $c state] eq "ready" && [dict get $c direct]} { set jchat [dict get $c chat] }
        }
        list $jchat $rchat $req
    }

    # The archive the server hands JULIET with WITH since this case began:
    # every archived message of this query: {body carries-our-namespace}.
    proc archived {acc with} {
        variable START
        set ::test::mtd_int::arch {}
        set ::test::mtd_int::done ""
        set client [tacky client $acc]
        $client bus subscribe mtdarch <Message> [list apply {{args} {
            set stanza [lindex $args end]
            # Only this query's results: the client's own archive catch-up
            # runs beside it and, on a server earlier suites wrote to, hands
            # over their messages too.
            if {[xsearch $stanza result -ns urn:xmpp:mam:2 -get @queryid] ne "mtdcheck"} return
            foreach m [xsearch $stanza result -ns urn:xmpp:mam:2 forwarded -ns urn:xmpp:forward:0 message] {
                lappend ::test::mtd_int::arch [list [xsearch $m body -get body] \
                    [expr {[xsearch $m * -ns $::test::mtd_int::NS -get tag] ne ""}]]
            }
        }}]
        $client iq request -type set -payload [j query -ns urn:xmpp:mam:2 -queryid mtdcheck {
            j x -ns jabber:x:data -type submit {
                j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:mam:2 }
                j field -var with { j value -body $with }
                j field -var start { j value -body $START }
            }
            j set -ns http://jabber.org/protocol/rsm { j max -body 100 }
        }] -command [list apply {{args} { set ::test::mtd_int::done 1 }}]
        wait_var ::test::mtd_int::done 10000
        $client bus unsubscribe mtdarch
        return $::test::mtd_int::arch
    }

    set common {
        -constraints withServer
        -setup { ::test::mtd_int::setup }
        -cleanup { ::test::mtd_int::cleanup }
    }

    test mtdirect-int-a-chat-through-the-server \
        {a request to romeo's device, the accept, one key on both ends (the same emoji), text both ways, a re-key inside the chat and text after it; verify kept} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            lassign [ready] jchat rchat req
            set jk [tacky mtproto fingerprint -acc $JULIET -chat $jchat]
            set rk [tacky mtproto fingerprint -acc $ROMEO -chat $rchat]
            set got [await message <New> [list -acc $ROMEO -jid $rchat] {
                tacky message send -acc $JULIET -chat $jchat -body "wherefore art thou"
            }]
            set back [await message <New> [list -acc $JULIET -jid $jchat] {
                tacky message send -acc $ROMEO -chat $rchat -body "here, in the garden"
            }]
            set fp0 [dict get [[tacky client $JULIET] mtproto Describe $jchat] fp]
            tacky mtproto rekey -acc $JULIET -chat $jchat
            set deadline [expr {[clock milliseconds] + 15000}]
            while {[dict get [[tacky client $JULIET] mtproto Describe $jchat] fp] == $fp0
                    || [dict get [[tacky client $ROMEO] mtproto Describe $rchat] fp] == $fp0} {
                if {[clock milliseconds] > $deadline} { error "no re-key" }
                after 50 [list set ::test::mtd_int::_tick 1]
                vwait ::test::mtd_int::_tick
            }
            set after [await message <New> [list -acc $ROMEO -jid $rchat] {
                tacky message send -acc $JULIET -chat $jchat -body "under the new key"
            }]
            tacky mtproto verify -acc $JULIET -chat $jchat -verified 1
            list [expr {[dict get $req -device] eq [full $JULIET]}] [regexp {^mtpa@example.local/mtproto-[0-9]+$} $jchat] \
                [expr {[dict get $jk emoji] eq [dict get $rk emoji]}] \
                [::test::helpers::msgText [dict get $got -message]] [dict get $got -message encryption] \
                [::test::helpers::msgText [dict get $back -message]] \
                [::test::helpers::msgText [dict get $after -message]] \
                [expr {[tacky mtproto fingerprint -acc $JULIET -chat $jchat] eq $jk}] \
                [dict get [tacky mtproto state -acc $JULIET -chat $jchat] verified] \
                [dict get [tacky mtproto state -acc $ROMEO -chat $rchat] verified]
        } -result {1 1 1 {wherefore art thou} mtproto {here, in the garden} {under the new key} 1 1 0}

    test mtdirect-int-the-server-keeps-nothing-of-it \
        {after a direct chat, neither archive holds anything of it and no <message> of it reached either client: it went by iq only} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            lassign [ready] jchat rchat
            await message <New> [list -acc $ROMEO -jid $rchat] {
                tacky message send -acc $JULIET -chat $jchat -body "not for the archive"
            }
            await message <New> [list -acc $JULIET -jid $jchat] {
                tacky message send -acc $ROMEO -chat $rchat -body "nor this"
            }
            set leaked 0
            foreach x $::test::mtd_int::inbound {
                lassign $x acc s
                set text [xsearch $s body -get body]
                if {[string match "*archive*" $text] || [string match "*nor this*" $text]
                        || [xsearch $s * -ns $::test::mtd_int::NS -get tag] ne ""} {
                    incr leaked
                }
            }
            # Counted by what was said here: on a server earlier suites
            # used, the two accounts' archives hold their talk too. A
            # message of it is one with its text or its namespace.
            set ours {{not for the archive} {nor this}}
            set of {{items ours} {llength [lmap x $items {
                lassign $x b ns
                if {$b ni $ours && !$ns} continue
                set x
            }]}}
            list [apply $of [archived $JULIET $ROMEO] $ours] \
                [apply $of [archived $ROMEO $JULIET] $ours] $leaked
        } -result {0 0 0}

    # Not on MongooseIM (`notMongoose`): its Bind 2 makes a new resource
    # (<tag>/<unique id>) at every sign-in instead of deriving one from the
    # SASL2 user-agent id as Prosody and ejabberd do, so romeo comes back as
    # another device, and the chat's device (a full JID, fixed at the
    # request) is gone.
    test mtdirect-int-a-message-waits-for-the-device \
        {romeo's device away: juliet's message stays pending; romeo back (the same resource), it arrives, and the chat goes on both ways} \
        {*}$common -constraints {withServer notMongoose} -body {
            variable ROMEO
            variable JULIET
            lassign [ready] jchat rchat
            set rres [jid resource [full $ROMEO]]
            await presence <Changed> [list -acc $JULIET -jid $ROMEO] {
                tacky account disable -acc $ROMEO
            }
            set ts [tacky message send -acc $JULIET -chat $jchat -body "while you were out"]
            after 1500 [list set ::test::mtd_int::_tick 1]
            vwait ::test::mtd_int::_tick
            set pending [dict get [[tacky client $JULIET] message messagestore rowAt $jchat $ts] server_status]
            set got [await message <New> [list -acc $ROMEO -jid $rchat] {
                tacky account enable -acc $ROMEO
            }]
            set back [await message <New> [list -acc $JULIET -jid $jchat] {
                tacky message send -acc $ROMEO -chat $rchat -body "back"
            }]
            list $pending [expr {[jid resource [full $ROMEO]] eq $rres}] \
                [::test::helpers::msgText [dict get $got -message]] \
                [::test::helpers::msgText [dict get $back -message]]
        } -result {pending 1 {while you were out} back}

    test mtdirect-int-a-file-through-the-upload-service \
        {juliet sends romeo a file (the ejabberd rig: its XEP-0363 service has https slots): the ciphertext on juliet's server's upload service, its url beside the seal; romeo's row carries an mtproto: url and the file, fetched when opened, decrypts to the same bytes} \
        {*}$common -constraints {withServer httpsUpload} -body {
            variable ROMEO
            variable JULIET
            lassign [ready] jchat rchat
            set bytes [string repeat "a rose by any other name " 200]
            set path [file join [::tcltest::temporaryDirectory] mtd-int-[pid].txt]
            set f [open $path wb]; puts -nonewline $f $bytes; close $f
            set got [await message <New> [list -acc $ROMEO -jid $rchat] {
                tacky message send_file -acc $JULIET -chat $jchat -path $path -mime text/plain
            }]
            file delete $path
            set att [lindex [dict get $got -message content attachments] 0]
            set url [dict get $att url]
            set ::test::mtd_int::dl ""
            tacky file download -acc $ROMEO -url $url \
                -command [list apply {{args} { set ::test::mtd_int::dl ok }}] \
                -onerror [list apply {{m} { set ::test::mtd_int::dl [list error $m] }}]
            wait_var ::test::mtd_int::dl $::test::mtd_int::TIMEOUT
            set back [[tacky client $ROMEO] file read -url $url]
            set rc [tacky client $ROMEO]
            set src [dict get [[$rc store] mtproto_file [$rc account_id] $url] source]
            list [regexp {^mtproto:-?[0-9]+/[0-9a-f]{16}/mtd-int-[0-9]+[.]txt$} $url] [dict get $att size] \
                $::test::mtd_int::dl [expr {$back eq $bytes}] [regexp {^https?://} $src]
        } -result {1 5000 ok 1 1}

    test mtdirect-int-end-reaches-the-peer \
        {juliet ends the chat; romeo's side ends with reason peer, its rows kept} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            lassign [ready] jchat rchat
            await message <New> [list -acc $ROMEO -jid $rchat] {
                tacky message send -acc $JULIET -chat $jchat -body "farewell"
            }
            set ended [await mtproto <State> [list -acc $ROMEO -chat $rchat -state ended] {
                tacky mtproto end -acc $JULIET -chat $jchat
            }]
            list [dict get $ended -reason] [dict get [tacky mtproto state -acc $JULIET -chat $jchat] reason]
        } -result {peer owner}
}
