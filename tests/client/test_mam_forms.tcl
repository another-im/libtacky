# Tests for tacky_mam: fulltext field discovery ahead of a search, the
# cached field name, cancelling a query and the archive metadata request.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set mam_common [tacky_env -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
} -extra-setup {
    c configure -jid user@test.example.com/res
}]

proc mamf_req {} { lindex [c.conn get_written] end }
proc mamf_count {} { llength [c.conn get_written] }

# Answer the last request; a request with a -to is answered from it.
proc mamf_answer {type script} {
    set req [mamf_req]
    set from [xsearch $req -get @to]
    set attrs [list -type $type -id [xsearch $req -get @id]]
    if {$from ne ""} { lappend attrs -from $from }
    c.conn feed [uplevel 1 [list j iq {*}$attrs $script]]
}

# The MAM form reply advertising the given field vars.
proc mamf_form_reply {vars} {
    set fields ""
    foreach v $vars { append fields [list j field -var $v] \n }
    mamf_answer result [string map [list @FIELDS@ $fields] {
        j query -ns urn:xmpp:mam:2 {
            j x -ns jabber:x:data -type form {
                j field -var FORM_TYPE -type hidden {
                    j value -body urn:xmpp:mam:2
                }
                @FIELDS@
            }
        }
    }]
}

# -- fulltext discovery before the query --------------------------------------

test mam-fulltext-discovers-field-then-queries {a search first asks the archive's form, then queries with the field it names} \
    {*}$mam_common \
    -body {
        c mam query -to room@muc.example.com -fulltext hello \
            -command {apply {{r} { set ::got $r }}}
        set ask [mamf_req]
        set asked [list [xsearch $ask -get @type] [xsearch $ask -get @to] \
            [llength [xsearch $ask query -ns urn:xmpp:mam:2 x]]]
        mamf_form_reply {with start end {{urn:xmpp:fulltext:0}fulltext}}
        set q [mamf_req]
        list $asked [xsearch $q -get @type] \
            [xsearch $q query x field @var {{urn:xmpp:fulltext:0}fulltext} value -get body] \
            [c mam fulltextVar room@muc.example.com]
    } -result {{get room@muc.example.com 0} set hello {{urn:xmpp:fulltext:0}fulltext}}

test mam-fulltext-unsupported-answers-without-querying {an archive with no fulltext field fails the search instead of running it unfiltered} \
    {*}$mam_common \
    -body {
        set ::got {}
        c mam query -to room@muc.example.com -fulltext hello \
            -command {apply {{r} { set ::got $r }}}
        mamf_form_reply {with start end}
        # No field in the form: the archive's disco#info is asked, and says
        # nothing of XEP-0431 either.
        set disco [mamf_req]
        mamf_answer result {
            j query -ns http://jabber.org/protocol/disco#info { j feature -var urn:xmpp:mam:2 }
        }
        set n [mamf_count]
        list [xsearch $disco -get @to] [llength [xsearch $disco query -ns http://jabber.org/protocol/disco#info]] \
             [dict get $::got error] [dict get $::got error_condition] \
             [c mam fulltextVar room@muc.example.com] \
             [expr {[mamf_count] == $n}]
    } -result {room@muc.example.com 1 1 fulltext-unsupported {} 1}

test mam-fulltext-disco-feature-without-form-field {an archive advertising urn:xmpp:fulltext:0 is searched by the XEP-0431 field even when its form lists none} \
    {*}$mam_common \
    -body {
        set ::got {}
        c mam query -fulltext hello -command {apply {{r} { set ::got $r }}}
        mamf_form_reply {with start end}
        set disco [mamf_req]
        mamf_answer result {
            j query -ns http://jabber.org/protocol/disco#info { j feature -var urn:xmpp:fulltext:0 }
        }
        set q [mamf_req]
        list [xsearch $disco -get @to] [xsearch $q -get @type] \
            [xsearch $q query x field @var {{urn:xmpp:fulltext:0}fulltext} value -get body] \
            [c mam fulltextVar]
    } -result {user@test.example.com set hello {{urn:xmpp:fulltext:0}fulltext}}

test mam-fulltext-supported-asks-disco-when-the-form-names-nothing {fulltext_supported answers from the disco feature when the form names no field} \
    {*}$mam_common \
    -body {
        set ::got NEVER
        c mam fulltext_supported -chat room@muc.example.com?join -command {apply {{r} { set ::got $r }}}
        mamf_form_reply {with}
        mamf_answer result {
            j query -ns http://jabber.org/protocol/disco#info { j feature -var urn:xmpp:fulltext:0 }
        }
        set ::got
    } -result {1}

test mam-fulltext-second-search-uses-cache {a second search on the same archive skips the form request} \
    {*}$mam_common \
    -body {
        c mam query -fulltext one -command {apply {{r} {}}}
        mamf_form_reply {withtext}
        set before [mamf_count]
        c mam query -fulltext two -command {apply {{r} {}}}
        set q [mamf_req]
        list [expr {[mamf_count] - $before}] [xsearch $q -get @type] \
             [xsearch $q query x field @var withtext value -get body] \
             [c mam fulltextVar]
    } -result {1 set two withtext}

test mam-fulltext-cancel-during-discovery {a query cancelled while its form request is out is never sent} \
    {*}$mam_common \
    -body {
        set ::got NEVER
        set qid [c mam query -fulltext hello -command {apply {{r} { set ::got $r }}}]
        c mam cancel $qid
        set n [mamf_count]
        mamf_form_reply {withtext}
        list [expr {[mamf_count] == $n}] $::got [c mam fulltextVar]
    } -result {1 NEVER withtext}

test mam-fulltextvar-unknown-target {fulltextVar of an archive never asked is empty} \
    {*}$mam_common \
    -body {
        c mam fulltextVar nowhere@example.com
    } -result {}

test mam-fulltextvar-forgotten-on-disconnect {the cached field name is session state and goes with the connection} \
    {*}$mam_common \
    -body {
        c mam discover_fields
        mamf_form_reply {withtext}
        set before [c mam fulltextVar]
        c.conn fire_disconnect gone
        list $before [c mam fulltextVar]
    } -result {withtext {}}

# -- cancel -------------------------------------------------------------------

test mam-cancel-drops-the-answer {a cancelled query's fin reaches no callback and its results are refused} \
    {*}$mam_common \
    -body {
        set ::got NEVER
        set qid [c mam query -with peer@example.com -command {apply {{r} { set ::got $r }}}]
        set req [mamf_req]
        c mam cancel $qid
        set taken [c mam onResultMessage [j message -from user@test.example.com {
            j result -ns urn:xmpp:mam:2 -queryid $qid -id r1 {
                j forwarded -ns urn:xmpp:forward:0
            }
        }]]
        c.conn feed [j iq -type result -id [xsearch $req -get @id] {
            j fin -ns urn:xmpp:mam:2 -complete true
        }]
        # Claimed (1) so nothing further down the chain reads it, and
        # collected by nobody: the fin below finds no callback.
        list $taken $::got
    } -result {1 NEVER}

test mam-cancel-unknown-id-is-harmless {cancelling an id never issued does nothing} \
    {*}$mam_common \
    -body {
        c mam cancel mam-nope-1
    } -result {}

# -- metadata -----------------------------------------------------------------

test mam-metadata-reads-both-ends {metadata delivers the ids and microsecond times of the oldest and newest entries} \
    {*}$mam_common \
    -body {
        set ::got {}
        c mam metadata -to room@muc.example.com -command {apply {{m} { set ::got $m }}}
        set req [mamf_req]
        set asked [list [xsearch $req -get @type] [xsearch $req -get @to] \
            [llength [xsearch $req metadata -ns urn:xmpp:mam:2]]]
        mamf_answer result {
            j metadata -ns urn:xmpp:mam:2 {
                j start -id first -timestamp 2020-01-01T00:00:00Z
                j end -id newest -timestamp 2020-01-01T00:00:01.5Z
            }
        }
        list $asked [dict get $::got start_id] [dict get $::got start_timestamp] \
             [dict get $::got end_id] [dict get $::got end_timestamp] \
             [dict exists $::got error]
    } -result {{get room@muc.example.com 1} first 1577836800000000 newest 1577836801500000 0}

test mam-metadata-empty-archive {an empty archive's metadata has every value empty} \
    {*}$mam_common \
    -body {
        set ::got {}
        c mam metadata -command {apply {{m} { set ::got $m }}}
        set to [xsearch [mamf_req] -get @to]
        mamf_answer result { j metadata -ns urn:xmpp:mam:2 }
        list $to $::got
    } -result {{} {start_id {} start_timestamp {} end_id {} end_timestamp {}}}

test mam-metadata-error-text {a refused metadata request fails with the server's text, -command never hearing it} \
    {*}$mam_common \
    -body {
        set ::got NEVER
        set ::err NEVER
        c mam metadata -command {apply {{m} { set ::got $m }}} \
            -onerror {apply {{e} { set ::err $e }}}
        mamf_answer error {
            j error -type cancel {
                j feature-not-implemented -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body {no metadata here}
            }
        }
        list $::got $::err
    } -result {NEVER {no metadata here}}

test mam-metadata-error-condition {a refused metadata request without text fails with the condition} \
    {*}$mam_common \
    -body {
        set ::got NEVER
        set ::err NEVER
        c mam metadata -command {apply {{m} { set ::got $m }}} \
            -onerror {apply {{e} { set ::err $e }}}
        mamf_answer error {
            j error -type cancel {
                j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        list $::got $::err
    } -result {NEVER service-unavailable}

# -- form fields and fulltext_supported refused -----------------------------

test mam-form-fields-error-fails-the-request {a refused form request fails form_fields with the server's text rather than answering no fields} \
    {*}$mam_common \
    -body {
        set ::got NEVER
        set ::err NEVER
        c mam form_fields -to room@muc.example.com -command {apply {{f} { set ::got $f }}} \
            -onerror {apply {{e} { set ::err $e }}}
        mamf_answer error {
            j error -type cancel {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body {members only}
            }
        }
        list $::got $::err
    } -result {NEVER {members only}}

test mam-fulltext-supported-error-fails-and-is-not-cached {a refused form request fails fulltext_supported, and the next call asks again} \
    {*}$mam_common \
    -body {
        set ::got NEVER
        set ::err NEVER
        c mam fulltext_supported -chat room@muc.example.com?join \
            -command {apply {{r} { set ::got $r }}} \
            -onerror {apply {{e} { set ::err $e }}}
        mamf_answer error {
            j error -type wait {
                j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        set n [mamf_count]
        c mam fulltext_supported -chat room@muc.example.com?join -command {apply {{r} {}}}
        list $::got $::err [expr {[mamf_count] - $n}]
    } -result {NEVER remote-server-timeout 1}

test mam-search-discovery-error-still-means-no-fulltext {a fulltext query whose form request is refused fails as unsupported, as before} \
    {*}$mam_common \
    -body {
        set ::got {}
        c mam query -to room@muc.example.com -fulltext hello \
            -command {apply {{r} { set ::got $r }}}
        mamf_answer error {
            j error -type cancel {
                j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
            }
        }
        # The disco#info question CacheFields asks next.
        mamf_answer result {
            j query -ns http://jabber.org/protocol/disco#info
        }
        list [dict get $::got error] [dict get $::got error_condition]
    } -result {1 fulltext-unsupported}

# A refusal is not an answer: a form request and a disco#info that both
# come back as errors (offline, the account disabled) cache no "no fulltext
# field". The search goes out with the usual field for the archive to
# answer for itself, and the next one asks the form again (upstream tacky
# 987b643).
test mam-search-discovery-refused-twice-is-not-cached {a fulltext query whose form and disco requests are both refused is sent with the usual field, uncached} \
    {*}$mam_common \
    -body {
        set ::got {}
        c mam query -to room@muc.example.com -fulltext hello \
            -command {apply {{r} { set ::got $r }}}
        mamf_answer error {
            j error -type cancel { j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        mamf_answer error {
            j error -type cancel { j not-allowed -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }
        set q [mamf_req]
        set sent [list [xsearch $q -get @type] \
            [xsearch $q query x field @var withtext value -get body]]
        set n [mamf_count]
        c mam query -to room@muc.example.com -fulltext again \
            -command {apply {{r} { set ::got $r }}}
        set ask [mamf_req]
        list $sent [c mam fulltextVar room@muc.example.com] [expr {[mamf_count] - $n}] \
            [llength [xsearch $ask query -ns urn:xmpp:mam:2 x]] [xsearch $ask -get @type]
    } -result {{set hello} {} 1 0 get}
