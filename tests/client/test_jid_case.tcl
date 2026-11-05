# JIDs compared without case (RFC 7622 3.2, 3.3): every bare JID a method
# takes is the one the schema types jid or list<jid>, normalised on entry
# (tacky_call, from tacky/core/methods.tcl's jidargs), so an account and a
# chat are one however the host spells them, and events carry the one
# spelling the store keeps.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

# -- the door ----------------------------------------------------------------

test jidcase-norm-args-bare-full-room-list {tacky_norm_jids: a bare JID lowercased, a resource kept, a room's ?join key kept, a list element by element, a non-JID as given} \
    -body {
        list \
            [tacky_norm_jids message send -acc Ivan@Example.ORG -chat Bob@X.Example -body Hi] \
            [tacky_norm_jids disco info -acc ivan@example.org -jid Bob@X.Example/Phone] \
            [tacky_norm_jids chats view -acc ivan@example.org -jid Room@MUC.X.Example?join] \
            [tacky_norm_jids blocking block -acc ivan@example.org -jid {Spam@X.Example X.EXAMPLE}] \
            [tacky_norm_jids message send -acc ivan@example.org -chat "" -body Hi] \
            [tacky_norm_jids message send -acc ivan@example.org -chat \uFF41\uFF49@Example.org. -body Hi] \
            [tacky_norm_jids nosuch method -acc Ivan@Example.ORG]
    } -result {{-acc ivan@example.org -chat bob@x.example -body Hi} {-acc ivan@example.org -jid bob@x.example/Phone} {-acc ivan@example.org -jid room@muc.x.example?join} {-acc ivan@example.org -jid {spam@x.example x.example}} {-acc ivan@example.org -chat {} -body Hi} {-acc ivan@example.org -chat ai@example.org -body Hi} {-acc Ivan@Example.ORG}}

test jidcase-norm-args-refuses-what-jid-valid-refuses {tacky_norm_jids: a localpart with a forbidden or control character, a part over 1023 bytes, a control character in the resource, each an error naming the argument} \
    -body {
        set out {}
        foreach v [list {q"b@x.example} q&b@x.example q'b@x.example q:b@x.example q<b@x.example \
                       q>b@x.example q\x01b@x.example [string repeat a 1024]@x.example \
                       b@[string repeat a 1024] b@x.example/r\x01] {
            lappend out [catch {tacky_norm_jids message send -acc ivan@example.org -chat $v} e] \
                [string match {message send: argument "chat" is not a valid JID (*} $e]
        }
        lappend out [catch {tacky_norm_jids blocking block -acc ivan@example.org -jid [list ok@x.example q<b@x.example]} e] \
            [string match {blocking block: argument "jid" is not a valid JID*} $e]
        set out
    } -result {1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1}

tacky_test jidcase-send-to-invalid-jid-refused {message send to an address jid valid refuses answers an error, stores no chat and writes nothing} \
    -modes direct -mock conn -account user@test.example.com \
    -body {
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
        set before [llength [$::_client conn get_written]]
        set out {}
        foreach v [list {q"b@x.example} q\x01b@x.example [string repeat a 1024]@x.example b@x.example/r\x01] {
            lappend out [string match {message send: argument "chat" is not a valid JID*} \
                [wait_call_error tacky message send -acc user@test.example.com -chat $v -body hi]]
        }
        list $out [llength [$::_client message messagestore rows]] \
            [expr {[llength [$::_client conn get_written]] - $before}]
    } -result {{1 1 1 1} 0 0}

tacky_test jidcase-account-add-invalid-refused {account add with an address jid valid refuses answers an error and adds nothing} \
    -body {
        set out {}
        foreach v [list {q"b@x.example} q<b@x.example q\x01b@x.example [string repeat a 1024]@x.example] {
            lappend out [string match {account add: argument "acc" is not a valid JID*} \
                [wait_call_error tacky account add -acc $v]]
        }
        list $out [wait_call tacky account list]
    } -result {{1 1 1 1} {}}

# -- accounts ------------------------------------------------------------------

tacky_test jidcase-account-any-spelling {an account added as Ivan@Example.com is ivan@example.com: listed so, and found by every spelling} \
    -body {
        tacky account add -acc Ivan@Example.com
        list [wait_call tacky account list] \
            [wait_call tacky account exists -acc ivan@example.com] \
            [wait_call tacky account exists -acc IVAN@EXAMPLE.COM] \
            [wait_call tacky account exists -acc Ivan@Example.com] \
            [wait_call tacky account get -acc IVAN@example.COM -field username] \
            [wait_call tacky account get -acc ivan@example.com -field domain]
    } -result {ivan@example.com 1 1 1 ivan example.com}

tacky_test jidcase-account-one-client {every spelling of the account reaches its one client} \
    -modes direct -mock conn \
    -body {
        tacky account add -acc Ivan@Example.com
        set a [tacky client ivan@example.com]
        set b [tacky client IVAN@EXAMPLE.COM]
        list [expr {$a eq $b}] [$a cget -jid]
    } -result {1 ivan@example.com}

tacky_test jidcase-events-acc-stable-across-bind {events carry the stored spelling before and after a bind the server answers in its own case} \
    -modes direct -mock conn -capture-emit 1 -account Ivan@Test.Example.com \
    -body {
        set ::_emitted {}
        $::_client emit account <Probe>
        $::_client conn configure -bound-jid IVAN@TEST.EXAMPLE.COM/Res
        $::_client conn fire_ready 0
        $::_client emit account <Probe>
        set accs {}
        foreach e $::_emitted {
            lassign $e module event
            if {$event ne "<Probe>"} continue
            lappend accs [dict get [lrange $e 2 end] -acc]
        }
        list $accs [$::_client cget -jid]
    } -result {{ivan@test.example.com ivan@test.example.com} ivan@test.example.com/Res}

tacky_test jidcase-fast-token-saved-after-lowercase-bind {a FAST token the server rotates after binding in lower case is saved on the account added with capitals} \
    -modes direct -mock conn -account Ivan@Test.Example.com \
    -body {
        $::_client conn configure -bound-jid ivan@test.example.com/res
        $::_client conn fire_ready 0
        $::_client OnFastToken t9 HT-SHA-256-NONE 2027-01-01T00:00:00Z
        $::_client OnFastTokenUsed t9 3
        list [wait_call tacky account get -acc Ivan@Test.Example.com -field fast_token] \
            [wait_call tacky account get -acc ivan@test.example.com -field fast_token_count]
    } -result {t9 3}

# -- chats ---------------------------------------------------------------------

tacky_test jidcase-send-and-reply-one-chat {a send to Bob@Example.com and bob's reply are one chat, whichever spelling history asks by} \
    -modes direct -mock conn -account user@test.example.com \
    -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        $::_client conn configure -bound-jid user@test.example.com/res
        $::_client conn fire_ready 0
        tacky message send -acc user@test.example.com -chat Bob@Example.com -body out
        $::_client conn feed [j message -type chat -id r1 -from bob@example.com/Phone {
            j body -body back
        }]
        set ::h {}
        tacky message history -acc USER@test.example.com -chat Bob@Example.com -limit 10 \
            -command [list apply {{r} { set ::h $r }}]
        set bodies [lsort [lmap m $::h { dict get $m content body }]]
        set chats [lsort -unique [lmap r [$::_client message messagestore rows] { dict get $r chat_jid }]]
        list $bodies $chats
    } -result {{back out} bob@example.com}
