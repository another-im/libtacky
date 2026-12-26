# XEP-0401 Ad-hoc Account Invitation Generation (since 1.2.0, register.tcl
# over tacky/xmpp/account/invite.tcl): `register invite` and `create_account` run the
# account's server's urn:xmpp:invite#* commands and answer the invitation's
# xmpp: URI.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set acc user@example.com
set inv_env [tacky_env -mock conn -account $acc]
set CMD_NS http://jabber.org/protocol/commands

proc last_command {} {
    set last ""
    foreach st [$::_client.conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st command -ns $::CMD_NS] ne ""} {
            set last $st
        }
    }
    return $last
}

proc answer {iq body} {
    $::_client.conn feed [j iq -type result -from [xsearch $iq -get @to] -id [xsearch $iq -get @id] $body]
}

proc capture {} {
    set ::got NONE
    set ::err ""
    list -command [list apply {{r} { set ::got $r }}] \
        -onerror [list apply {{e} { set ::err $e }}]
}

proc invitation {node uri {formtype urn:xmpp:invite#invitation}} {
    j command -ns $::CMD_NS -node $node -status completed -sessionid s1 {
        j x -ns jabber:x:data -type result {
            if {$formtype ne ""} {
                j field -var FORM_TYPE -type hidden { j value -body $formtype }
            }
            j field -var uri -type text-single { j value -body $uri }
            j field -var landing-url -type text-single { j value -body https://example.com/i/#T }
        }
    }
}

test invite-runs-the-servers-command-and-answers-the-uri \
    {register invite executes urn:xmpp:invite#invite at the account's domain and answers the invitation's uri} \
    {*}$inv_env -body {
        tacky register invite -acc $acc {*}[capture]
        set iq [last_command]
        answer $iq [list j #as-is [invitation urn:xmpp:invite#invite {xmpp:user@example.com?roster;preauth=TOKEN;ibr=y}]]
        list [xsearch $iq -get @to] [xsearch $iq command -get @node] [xsearch $iq command -get @action] $::got
    } -result {example.com urn:xmpp:invite#invite execute {xmpp:user@example.com?roster;preauth=TOKEN;ibr=y}}

test invite-reads-an-invitation-without-a-form-type \
    {Prosody's invitation form, with no FORM_TYPE, is read too} \
    {*}$inv_env -body {
        tacky register invite -acc $acc {*}[capture]
        answer [last_command] [list j #as-is [invitation urn:xmpp:invite#invite {xmpp:user@example.com?roster;preauth=X;ibr=y} ""]]
        set ::got
    } -result {xmpp:user@example.com?roster;preauth=X;ibr=y}

test invite-a-form-of-another-kind-is-no-invitation \
    {a completed form of another FORM_TYPE, or a uri that is not xmpp:, fails in words} \
    {*}$inv_env -body {
        tacky register invite -acc $acc {*}[capture]
        answer [last_command] [list j #as-is [invitation urn:xmpp:invite#invite {xmpp:a@b?roster} urn:example:other]]
        set one $::err
        tacky register invite -acc $acc {*}[capture]
        answer [last_command] [list j #as-is [invitation urn:xmpp:invite#invite https://evil.example/]]
        list $one $::err
    } -result {{The server handed out no invitation} {The server handed out no invitation}}

test create-account-fills-the-servers-form \
    {register create_account executes create-account, then sends its form back with username and roster-subscription under the session, and answers the register URI} \
    {*}$inv_env -body {
        tacky register create_account -acc $acc -username juliet -roster 1 {*}[capture]
        set first [last_command]
        answer $first {
            j command -ns $::CMD_NS -node urn:xmpp:invite#create-account -status executing -sessionid cfg1 {
                j actions -execute complete { j complete }
                j x -ns jabber:x:data -type form {
                    j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:invite#create-account }
                    j field -var username -type text-single
                    j field -var roster-subscription -type boolean
                }
            }
        }
        set second [last_command]
        answer $second [list j #as-is [invitation urn:xmpp:invite#create-account {xmpp:juliet@example.com?register;preauth=T}]]
        set vals {}
        foreach f [xsearch $second command x field] {
            lappend vals [xsearch $f -get @var] [xsearch $f value -get body]
        }
        list [xsearch $first command -get @node] [xsearch $second command -get @sessionid] \
            [xsearch $second command -get @action] $vals $::got
    } -result {urn:xmpp:invite#create-account cfg1 complete {FORM_TYPE urn:xmpp:invite#create-account username juliet roster-subscription 1} {xmpp:juliet@example.com?register;preauth=T}}

test create-account-refuses-a-roster-that-is-no-boolean \
    {-roster other than 0 or 1 is refused before anything goes out} \
    {*}$inv_env -body {
        set n [llength [$::_client.conn get_written]]
        tacky register create_account -acc $acc -roster maybe {*}[capture]
        list $::err [expr {[llength [$::_client.conn get_written]] - $n}]
    } -result {{register create_account: -roster is 0 or 1} 0}

test invite-a-refusal-reaches-the-onerror \
    {the server's forbidden reaches -onerror in words} \
    {*}$inv_env -body {
        tacky register invite -acc $acc {*}[capture]
        set iq [last_command]
        $::_client.conn feed [j iq -type error -from [xsearch $iq -get @to] -id [xsearch $iq -get @id] {
            j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        list $::got [expr {$::err ne ""}]
    } -result {NONE 1}

test invite-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refusal (a server without the command answers item-not-found) is an error <MethodError> naming the method and the account, never silence} \
    {*}$inv_env -body {
        set ::me {}
        set tag [tacky listen error <MethodError> [list apply {{a} { lappend ::me $a }}]]
        set ::got NONE
        tacky register create_account -acc $acc -username x -command [list apply {{r} { set ::got $r }}]
        set iq [last_command]
        $::_client.conn feed [j iq -type error -from [xsearch $iq -get @to] -id [xsearch $iq -get @id] {
            j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        tacky unlisten $tag
        set e [lindex $::me 0]
        list $::got [llength $::me] [dict get $e -module] [dict get $e -method] [dict get $e -acc] \
            [string match "*item-not-found*" [dict get $e -message]]
    } -result [list NONE 1 register create_account $acc 1]
