# The node builder. Everything else this file used to cover -- name checks,
# the serialiser, the reader -- went to tests/client/test_xmlpeer.tcl with the
# code, when the client side of the tree stopped handling XML (tacky/xmpp/base/node.tcl).
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp

test xmppnode-j-key-fields {-ns and -body set fields, not attributes} \
    -body {
        set n [j x -ns urn:example -body hello]
        list [dict get $n ns] [dict get $n body] [dict get $n attrs]
    } -result {urn:example hello {}}

test xmppnode-j-key-attrs {any other -name, and every @name, is an attribute} \
    -body {
        set n [j x -id 1 @ns N @body B]
        list [dict get $n ns] [dict get $n body] [dict get $n attrs]
    } -result {{} {} {id 1 ns N body B}}

test xmppnode-j-key-matched-whole {a key is not matched on a substring} \
    -body {
        set out {}
        foreach k {@xml-ns -xml-ns} {
            set n [j x $k v]
            lappend out [list [dict get $n ns] [dict get $n attrs]]
        }
        set out
    } -result {{{} {xml-ns v}} {{} {xml-ns v}}}

test xmppnode-j-key-unprefixed-errors {a key with no - or @ is refused} \
    -body {
        set caught {}
        foreach k {bogus foo-bar mybody - @} {
            lappend caught [catch {j x $k v}]
        }
        set caught
    } -result {1 1 1 1 1}

test xmppnode-j-error-clears-accumulator \
    {a failed j leaves the frame usable for the next one} -body {
        catch {j x -id 1 {j inner bogus v}}
        dict get [j y -body ok] body
    } -result ok
