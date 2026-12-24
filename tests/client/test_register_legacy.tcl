# XEP-0077 registration against a server that answers with the legacy
# jabber:iq:register fields (<username/>, <password/>, ...) and no data form:
# the session turns them into a form the front ends draw like any other, and
# submits the answers back as the same plain elements.
#
# Runs the real registration session over the real bareconn, with the
# recording stand-in for tacky::xmpp::session (mock_session.tcl) as the server end.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::mocksession

set legacy_common [tacky_env -extra-setup {
    mocksession::install
    jlog configure -logproc {apply {{opts} {}}}
    set ::_reg {}
    foreach ev {<Form> <Error> <Success>} {
        tacky listen register $ev [list apply {{ev args} {lappend ::_reg $ev}} $ev]
    }
    tacky register connect -host example.com
} -extra-cleanup {
    catch {tacky register cancel}
    jlog configure -logproc {}
    mocksession::uninstall
    unset -nocomplain ::_reg
}]

proc deliver {node} {
    mocksession::event [mocksession::last] [list type stanza h 0 node $node]
}

# The features, then the server's answer to the query they draw.
proc legacy_answer {query} {
    deliver [j features {j register -ns http://jabber.org/features/iq-register}]
    set q [lindex [mocksession::sent [mocksession::last]] end]
    deliver [j iq -type result -id [xsearch $q -get @id] { j #as-is $query }]
}

set legacy_query [j query -ns jabber:iq:register {
    j instructions -body "Choose a username and password."
    j username
    j password
    j email -body juliet@example.org
}]

test register-legacy-fields-become-a-form {legacy fields arrive as a form: one field per element, the password private, instructions kept} \
    {*}$legacy_common -body {
        legacy_answer $legacy_query
        set form [tacky register form]
        list $::_reg [dict get $form instructions] \
            [lmap f [dict get $form fields] {list [dict get $f var] [dict get $f type]}]
    } -result {<Form> {Choose a username and password.} {{username text-single} {password text-private} {email text-single}}}

test register-legacy-prefilled-value-is-kept {a value the server put in a legacy element is the field's value} \
    {*}$legacy_common -body {
        legacy_answer $legacy_query
        set email [lsearch -inline -index 1 [lmap f [dict get [tacky register form] fields] {
            list x [dict get $f var] [dict get $f value]
        }] email]
        lindex $email 2
    } -result juliet@example.org

test register-legacy-submit-sends-plain-elements {the answers to a legacy form go back as plain jabber:iq:register elements, no data form} \
    {*}$legacy_common -body {
        legacy_answer $legacy_query
        tacky register submit -values {username juliet password s3cret}
        set iq [lindex [mocksession::sent [mocksession::last]] end]
        list [xsearch $iq -get @type] [xsearch $iq query username -get body] \
            [xsearch $iq query password -get body] \
            [llength [xsearch $iq query x -ns jabber:x:data]]
    } -result {set juliet s3cret 0}

test register-legacy-form-says-so {the form made from legacy fields says legacy 1, and an answer it has no field for is an <Error>, not dropped} \
    {*}$legacy_common -body {
        legacy_answer $legacy_query
        set before [llength [mocksession::sent [mocksession::last]]]
        tacky register submit -values {username juliet password s3cret colour red}
        list [dict get [tacky register form] legacy] $::_reg \
            [expr {[llength [mocksession::sent [mocksession::last]]] - $before}]
    } -result {1 {<Form> <Error>} 0}

test register-legacy-without-fields-is-an-error {a legacy answer with only instructions offers nothing to fill: <Error> with the instructions, no form} \
    {*}$legacy_common -body {
        legacy_answer [j query -ns jabber:iq:register {
            j instructions -body "Registration is closed."
        }]
        list $::_reg [catch {tacky register form} err] $err
    } -result {<Error> 1 {No registration form available}}

test register-legacy-only-field-elements-are-fields {<registered/>, <data/>, <remove/> and unknown children are no fields, and <key/> is a hidden one returned as it came} \
    {*}$legacy_common -body {
        legacy_answer [j query -ns jabber:iq:register {
            j registered
            j username -body juliet
            j password
            j key -body tok3n
            j data -ns urn:xmpp:bob -cid c@bob.xmpp.org -type image/png -body AAAA
            j remove
            j favourite-colour
        }]
        set form [tacky register form]
        set fields [lmap f [dict get $form fields] {list [dict get $f var] [dict get $f type]}]
        tacky register submit -values {password s3cret}
        set iq [lindex [mocksession::sent [mocksession::last]] end]
        list $fields [xsearch $iq query key -get body] [llength [xsearch $iq query registered]]
    } -result {{{username text-single} {password text-private} {key hidden}} tok3n 0}
