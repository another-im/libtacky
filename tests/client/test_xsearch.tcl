# Filter and extraction spell a field the same way, and an attribute value is
# free to start with a dash - only a keyword ends the filter early.
package require tcltest
namespace import ::tcltest::*
package require tacky::xmpp::client

proc _xsDoc {} {
    j r {
        j a @id 1 -body hello
        j a @id -2 -ns urn:example -body world
    }
}

test xsearch-get-accepts-dashed-field {-get -body and -get body agree} -body {
    set d [_xsDoc]
    list [xsearch $d a -get body] [xsearch $d a -get -body] \
        [xsearch $d a -gather -tag] [xsearch $d a @id -2 -get -ns]
} -result {hello hello {a a} urn:example}

test xsearch-attr-value-may-start-with-dash \
    {a leading dash in an attribute value is a value, not a keyword} -body {
        set d [_xsDoc]
        list [xsearch $d a @id -2 -get body] [llength [xsearch $d a @id]]
    } -result {world 2}

test xsearch-attr-existence-still-ends-at-keyword \
    {@attr followed by a keyword stays an existence filter} -body {
        set d [_xsDoc]
        list [xsearch $d a @id -get body] [llength [xsearch $d a @id -ns urn:example]]
    } -result {hello 1}

# The shapes xsearch answers without the general walk answer as it does,
# over every tag, namespace and field the document below has and some it
# has not, matches and misses, first and every.
test xsearch-fast-shapes-answer-as-the-general-walk \
    {-get FIELD, TAG, TAG -ns NS, TAG -get FIELD and TAG -ns NS -get FIELD agree with the general walk} -body {
        set d [j message -from a@b/c -to d@e -type chat -id m1 -xml:lang en {
            j body -body hello
            j body -ns other -body second
            j x -ns jabber:x:oob { j url -body http://u }
            j x -ns http://jabber.org/protocol/muc#user { j item -role member }
            j origin-id -ns urn:xmpp:sid:0 -id o1
            j stanza-id -ns urn:xmpp:sid:0 -id s1 -by d@e
            j a-b.c:d -ns urn:x -body dotted
        }]
        set tags {body x origin-id stanza-id a-b.c:d missing url}
        set nss {jabber:client other jabber:x:oob urn:xmpp:sid:0 urn:x "" nope}
        set fields {@id @from @to @type @xml:lang @by @missing body tag ns tail node}
        set shapes {}
        foreach f $fields { lappend shapes [list -get $f] }
        foreach t $tags {
            lappend shapes [list $t]
            foreach ns $nss {
                lappend shapes [list $t -ns $ns]
                foreach f $fields { lappend shapes [list $t -ns $ns -get $f] }
            }
            foreach f $fields { lappend shapes [list $t -get $f] }
        }
        set bad {}
        foreach s $shapes {
            if {[xsearch $d {*}$s] ne [xsearch_general $d {*}$s]} { lappend bad $s }
        }
        list [llength $shapes] $bad
    } -result {740 {}}
