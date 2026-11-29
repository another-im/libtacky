# A contact offline at sign-in gets its picture (avatar.tcl Probe). The
# server pushes a contact's last metadata item (+notify) only with the
# contact's presence, and ejabberd 26.09 pushes nothing for an offline one,
# so a fresh sign-in marking such a contact `visible` had no picture at all
# before the probe asked the contact's node.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require base64
package require sha1

namespace eval ::test::avatar_offline_int {

    variable HOST "example.local"
    variable TIMEOUT 15000

    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    # A 1x1 PNG: the bytes are published verbatim, so the hash is theirs.
    variable PNG [::base64::decode "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg=="]
    variable HASH [::sha1::sha1 -hex $PNG]

    variable _n 0

    # A request with -command/-onerror: its answer, or the error raised.
    proc call {args} {
        variable TIMEOUT
        set var [namespace current]::_call[incr [namespace current]::_n]
        set $var ""
        tacky {*}$args \
            -command [list apply {{var r} { set $var [list ok $r] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        lassign [set $var] status r
        if {$status ne "ok"} { error $r }
        return $r
    }

    proc accounts {} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
    }

    # romeo publishes the picture while juliet is away, then signs off too:
    # neither stream carries juliet a notification of it.
    proc publishWhileAway {} {
        variable ROMEO
        variable JULIET
        variable PNG
        accounts
        tacky account enable -acc $ROMEO
        tacky account enable -acc $JULIET
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {conn <State> -acc juliet@example.local -state connected}
        }
        server_befriend $ROMEO $JULIET
        tacky account disable -acc $JULIET
        call avatar publish -acc $ROMEO -data $PNG -type image/png
        server_tacky_destroy
    }

    proc cleanup {} {
        variable ROMEO
        catch {
            tacky account enable -acc $ROMEO
            wait_events {{conn <State> -acc romeo@example.local -state connected}}
            call avatar disable -acc $ROMEO
        }
        catch {server_tacky_destroy}
        catch {tacky destroy}
    }

    test avatar-offline-int-fresh-sign-in-gets-the-picture {a fresh sign-in shown a contact who is offline gets the picture its node holds} \
        -constraints withServer -cleanup { ::test::avatar_offline_int::cleanup } -body {
        variable ROMEO
        variable JULIET
        variable HASH
        variable PNG
        variable TIMEOUT
        publishWhileAway
        # A fresh front end (transient stores): juliet's cache is empty.
        accounts
        set ::test::avatar_offline_int::_got ""
        set tag [tacky listen avatar <Update> -acc $JULIET -jid $ROMEO {apply {{ev} {
            set ::test::avatar_offline_int::_got [dict get $ev -hash]
        }}}]
        tacky account enable -acc $JULIET
        # Marked at once, as a host's list does: before the session is up
        # and before the roster says romeo is a contact.
        tacky avatar visible -acc $JULIET -jid $ROMEO
        wait_events {{conn <State> -acc juliet@example.local -state connected}}
        set ok [expr {![catch {wait_var ::test::avatar_offline_int::_got $TIMEOUT}]}]
        tacky unlisten $tag
        set got $::test::avatar_offline_int::_got
        list $ok [expr {$got eq $HASH}] \
            [expr {[tacky avatar data -acc $JULIET -hash $HASH] eq $PNG}]
    } -result {1 1 1}
}
