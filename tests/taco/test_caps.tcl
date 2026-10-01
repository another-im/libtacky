# Unit tests for capsmod (XEP-0115)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set caps_common [tacky_env -stub-emit 1 -mock conn -taco-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
}]

test caps-verstr-1 {XEP-0115 example verification string} {*}$caps_common -body {
    # Build the XEP example disco#info query node using j
    set queryNode [j query -ns http://jabber.org/protocol/disco#info \
        -node {http://psi-im.org#q07IKJEyjvHSyhy//CH0CxmKi8w=} {
        j identity -xml:lang en -category client -name {Psi 0.11} -type pc
        j identity -xml:lang el -category client -name "\u03A8 0.11" -type pc
        j feature -var http://jabber.org/protocol/caps
        j feature -var http://jabber.org/protocol/disco#info
        j feature -var http://jabber.org/protocol/disco#items
        j feature -var http://jabber.org/protocol/muc
        j x -ns jabber:x:data -type result {
            j field -var FORM_TYPE -type hidden {
                j value -body urn:xmpp:dataforms:softwareinfo
            }
            j field -var ip_version -type text-multi {
                j value -body ipv4
                j value -body ipv6
            }
            j field -var os {
                j value -body Mac
            }
            j field -var os_version {
                j value -body 10.5.1
            }
            j field -var software {
                j value -body Psi
            }
            j field -var software_version {
                j value -body 0.11
            }
        }
    }]

    c.caps VerificationString $queryNode
} -result "client/pc/el/\u03A8 0.11<client/pc/en/Psi 0.11<http://jabber.org/protocol/caps<http://jabber.org/protocol/disco#info<http://jabber.org/protocol/disco#items<http://jabber.org/protocol/muc<urn:xmpp:dataforms:softwareinfo<ip_version<ipv4<ipv6<os<Mac<os_version<10.5.1<software<Psi<software_version<0.11<"

test caps-hash-1 {XEP-0115 example hash} {*}$caps_common -body {
    set queryNode [j query -ns http://jabber.org/protocol/disco#info \
        -node {http://psi-im.org#q07IKJEyjvHSyhy//CH0CxmKi8w=} {
        j identity -xml:lang en -category client -name {Psi 0.11} -type pc
        j identity -xml:lang el -category client -name "\u03A8 0.11" -type pc
        j feature -var http://jabber.org/protocol/caps
        j feature -var http://jabber.org/protocol/disco#info
        j feature -var http://jabber.org/protocol/disco#items
        j feature -var http://jabber.org/protocol/muc
        j x -ns jabber:x:data -type result {
            j field -var FORM_TYPE -type hidden {
                j value -body urn:xmpp:dataforms:softwareinfo
            }
            j field -var ip_version -type text-multi {
                j value -body ipv4
                j value -body ipv6
            }
            j field -var os {
                j value -body Mac
            }
            j field -var os_version {
                j value -body 10.5.1
            }
            j field -var software {
                j value -body Psi
            }
            j field -var software_version {
                j value -body 0.11
            }
        }
    }]

    c.caps HashDiscoQuery $queryNode
} -result {q07IKJEyjvHSyhy//CH0CxmKi8w=}

test caps-hash-2 {Cheogram real-world verification hash} {*}$caps_common -body {
    set queryNode [j query -ns http://jabber.org/protocol/disco#info \
        -node {https://cheogram.com#hAx0qhppW5/ZjrpXmbXW0F2SJVM=} {
        j identity -type phone -name Cheogram -category client
        j feature -var eu.siacs.conversations.axolotl.devicelist+notify
        j feature -var http://jabber.org/protocol/caps
        j feature -var http://jabber.org/protocol/chatstates
        j feature -var http://jabber.org/protocol/disco#info
        j feature -var http://jabber.org/protocol/muc
        j feature -var http://jabber.org/protocol/nick+notify
        j feature -var http://jabber.org/protocol/xhtml-im
        j feature -var jabber:iq:version
        j feature -var jabber:x:conference
        j feature -var jabber:x:oob
        j feature -var urn:xmpp:avatar:metadata+notify
        j feature -var urn:xmpp:bob
        j feature -var urn:xmpp:bookmarks:1+notify
        j feature -var urn:xmpp:chat-markers:0
        j feature -var urn:xmpp:idle:1
        j feature -var urn:xmpp:jingle-message:0
        j feature -var urn:xmpp:jingle:1
        j feature -var urn:xmpp:jingle:apps:dtls:0
        j feature -var urn:xmpp:jingle:apps:file-transfer:5
        j feature -var urn:xmpp:jingle:apps:rtp:1
        j feature -var urn:xmpp:jingle:apps:rtp:audio
        j feature -var urn:xmpp:jingle:apps:rtp:video
        j feature -var urn:xmpp:jingle:jet-omemo:0
        j feature -var urn:xmpp:jingle:jet:0
        j feature -var urn:xmpp:jingle:transports:ibb:1
        j feature -var urn:xmpp:jingle:transports:ice-udp:1
        j feature -var urn:xmpp:jingle:transports:s5b:1
        j feature -var urn:xmpp:jingle:transports:webrtc-datachannel:1
        j feature -var urn:xmpp:mds:displayed:0+notify
        j feature -var urn:xmpp:message-correct:0
        j feature -var urn:xmpp:ping
        j feature -var urn:xmpp:receipts
        j feature -var urn:xmpp:time
    }]

    c.caps HashDiscoQuery $queryNode
} -result {hAx0qhppW5/ZjrpXmbXW0F2SJVM=}

# Our own identity: the host's -client-name and -client-form (client.tcl),
# the disco#info answer a peer gets and the caps hash our presence carries.
set caps_named [tacky_env -stub-emit 1 -mock conn -taco-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -client-name {another.im (Qt)} -client-form phone
}]

test caps-own-identity-default {without a client name we are Tacky on a pc} {*}$caps_common -body {
    c.conn feed [j iq -type get -from peer@example.com/phone -id d1 {
        j query -ns http://jabber.org/protocol/disco#info
    }]
    set reply [lindex [c.conn get_written] end]
    list [xsearch $reply query identity -get @category] \
        [xsearch $reply query identity -get @type] \
        [xsearch $reply query identity -get @name]
} -result {client pc Tacky}

test caps-own-identity-named {the client name and form are the identity a peer sees} {*}$caps_named -body {
    c.conn feed [j iq -type get -from peer@example.com/phone -id d2 {
        j query -ns http://jabber.org/protocol/disco#info
    }]
    set reply [lindex [c.conn get_written] end]
    list [xsearch $reply query identity -get @category] \
        [xsearch $reply query identity -get @type] \
        [xsearch $reply query identity -get @name]
} -result {client phone {another.im (Qt)}}

test caps-own-identity-in-hash {the form changes the caps hash our presence carries} -body {
    set a [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Tacky
    }]
    set b [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type phone -name {another.im (Qt)}
    }]
    expr {[taco_caps::HashDiscoQuery $a] ne [taco_caps::HashDiscoQuery $b]}
} -result 1

test caps-disco-identity {a resolved hash reports the client identity, not the first} {*}$caps_common -body {
    set queryNode [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category pubsub -type pep
        j identity -category client -type phone -name Conversations
        j feature -var urn:xmpp:receipts
    }]
    set ver [c.caps HashDiscoQuery $queryNode]
    c.conn feed [j presence -from peer@example.com/phone {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 \
            -node http://conversations.im -ver $ver
    }]
    c.conn feed [j iq -type result -from peer@example.com/phone \
        -id [xsearch [lindex [c.conn get_written] end] -get @id] {
            j #as-is $queryNode
        }]
    c.caps discoFor $ver
} -result {name Conversations category client type phone features urn:xmpp:receipts}

test caps-disco-coalesced {presences sharing an unresolved hash ask once} {*}$caps_common -body {
    set queryNode [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Tacky
        j feature -var urn:xmpp:receipts
    }]
    set ver [c.caps HashDiscoQuery $queryNode]
    set before [llength [c.conn get_written]]
    foreach nick {one two three} {
        c.conn feed [j presence -from room@conference.example.com/$nick {
            j c -ns http://jabber.org/protocol/caps -hash sha-1 \
                -node http://tacky.example -ver $ver
        }]
    }
    set queries 0
    foreach s [lrange [c.conn get_written] $before end] {
        if {[llength [xsearch $s query \
                -ns http://jabber.org/protocol/disco#info]] > 0} {
            incr queries
        }
    }
    set queries
} -result 1

test caps-disco-unknown {an unresolved hash reports nothing} {*}$caps_common -body {
    c.caps discoFor sha-1-nobody-published-this
} -result {}


# -- the server's own disco#info -------------------------------------------

# Answer every disco#info the client asked its server on ready (caps and
# blocking each ask their own); returns those requests.
proc caps_server_disco_reply {features} {
    set asked {}
    foreach iq [c.conn get_written] {
        if {[dict get $iq tag] ne "iq" || [xsearch $iq -get @to] ne "test.example.com"} continue
        if {[llength [xsearch $iq query -ns http://jabber.org/protocol/disco#info]] == 0} continue
        lappend asked $iq
        c.conn feed [j iq -type result -from test.example.com \
            -id [xsearch $iq -get @id] {
            j query -ns http://jabber.org/protocol/disco#info {
                j identity -category server -type im -name Prosody
                foreach f $features { j feature -var $f }
            }
        }]
    }
    return $asked
}

test caps-server-features-asked-on-ready {a fresh session asks the server what it does, and keeps the answer} {*}$caps_common -body {
    c.conn configure -bound-jid user@test.example.com/res
    c.conn fire_ready 0
    set asked [caps_server_disco_reply {urn:xmpp:mam:2 urn:xmpp:blocking urn:xmpp:push:0}]
    list [expr {[llength $asked] >= 1}] \
        [c caps server_features] [c caps serverHas urn:xmpp:mam:2] \
        [c caps serverHas urn:xmpp:csi:0] [c caps server_identities]
} -result {1 {urn:xmpp:blocking urn:xmpp:mam:2 urn:xmpp:push:0} 1 0 {{category server type im name Prosody}}}

test caps-server-features-cleared-on-disconnect {the answer belongs to the session and goes with it} {*}$caps_common -body {
    c.conn configure -bound-jid user@test.example.com/res
    c.conn fire_ready 0
    caps_server_disco_reply {urn:xmpp:mam:2}
    c.conn fire_disconnect gone
    list [c caps server_features] [c caps server_identities]
} -result {{} {}}

test caps-server-features-error-is-none {an error answer leaves the list empty rather than wrong} {*}$caps_common -body {
    c.conn configure -bound-jid user@test.example.com/res
    c.conn fire_ready 0
    foreach iq [c.conn get_written] {
        if {[dict get $iq tag] ne "iq" || [llength [xsearch $iq query -ns http://jabber.org/protocol/disco#info]] == 0} continue
        c.conn feed [j iq -type error -from test.example.com -id [xsearch $iq -get @id] {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
    }
    c caps server_features
} -result {}

test caps-advertises-chatstates-and-mds {this client says it speaks XEP-0085 and wants XEP-0490 events} {*}$caps_common -body {
    set q [c caps BuildQueryNode]
    set vars [xsearch $q feature -gather @var]
    list [expr {"http://jabber.org/protocol/chatstates" in $vars}] \
         [expr {"urn:xmpp:mds:displayed:0+notify" in $vars}]
} -result {1 1}

test caps-hash-is-a-proc {the hash needs no instance: a caller without a caps module can hash a query} {*}$caps_common -body {
    set queryNode [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc
        j feature -var urn:xmpp:jingle:1
    }]
    expr {[::taco_caps::HashDiscoQuery $queryNode] eq [c.caps HashDiscoQuery $queryNode]}
} -result 1

# -- §5.4's checks: what cannot be trusted is not cached --------------------

# Present $ver from peer@example.com/x, answer the query with $queryNode.
proc caps_resolve {ver queryNode {hash sha-1}} {
    c.conn clear
    c.conn feed [j presence -from peer@example.com/x {
        j c -ns http://jabber.org/protocol/caps -hash $hash \
            -node http://example.com -ver $ver
    }]
    set req [lindex [c.conn get_written] end]
    if {$req eq ""} return
    c.conn feed [j iq -type result -from peer@example.com/x -id [xsearch $req -get @id] {
        j #as-is $queryNode
    }]
}

test caps-delimiter-in-a-name-is-not-cached {an identity whose name spells features hashes like a real client but is not stored under that client's ver} {*}$caps_common -body {
    set real [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j feature -var urn:xmpp:jingle:1
        j feature -var urn:xmpp:receipts
    }]
    set forged [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X<urn:xmpp:jingle:1<urn:xmpp:receipts
    }]
    set ver [c.caps HashDiscoQuery $real]
    caps_resolve $ver $forged
    list [expr {[c.caps HashDiscoQuery $forged] eq $ver}] [c.caps discoFor $ver]
} -result {1 {}}

test caps-slash-in-an-identity-type-is-not-cached {a '/' in an identity's type could move its fields, so the answer is not stored} {*}$caps_common -body {
    set forged [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc//X
    }]
    set ver [c.caps HashDiscoQuery $forged]
    caps_resolve $ver $forged
    c.caps discoFor $ver
} -result {}

test caps-repeated-feature-is-not-cached {a feature listed twice is a malformed answer (§5.4 3.4)} {*}$caps_common -body {
    set q [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j feature -var urn:xmpp:receipts
        j feature -var urn:xmpp:receipts
    }]
    set ver [c.caps HashDiscoQuery $q]
    caps_resolve $ver $q
    c.caps discoFor $ver
} -result {}

test caps-repeated-identity-is-not-cached {an identity listed twice is a malformed answer (§5.4 3.3)} {*}$caps_common -body {
    set q [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j identity -category client -type pc -name X
        j feature -var urn:xmpp:receipts
    }]
    set ver [c.caps HashDiscoQuery $q]
    caps_resolve $ver $q
    c.caps discoFor $ver
} -result {}

test caps-form-without-form-type-is-ignored {a data form with no hidden FORM_TYPE takes no part in the verification string (§5.4 3.6)} {*}$caps_common -body {
    set plain [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j feature -var urn:xmpp:receipts
    }]
    set withForm [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j feature -var urn:xmpp:receipts
        j x -ns jabber:x:data -type result {
            j field -var extra { j value -body urn:xmpp:jingle:1 }
        }
    }]
    expr {[c.caps VerificationString $plain] eq [c.caps VerificationString $withForm]}
} -result 1

test caps-non-sha1-ver-is-not-asked {a ver under a hash this client cannot check is not queried} {*}$caps_common -body {
    caps_resolve abc {} sha-256
    c.conn get_written
} -result {}

test caps-cache-is-bounded {past MaxCached verification strings the cache starts over rather than growing} {*}$caps_common -body {
    set ::taco_caps::MaxCached 3
    try {
        foreach i {1 2 3 4 5} {
            set q [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category client -type pc -name X$i
            }]
            caps_resolve [c.caps HashDiscoQuery $q] $q
        }
        expr {[llength [[c store] module_prefix [c account_id] caps]] / 2 <= 3}
    } finally {
        set ::taco_caps::MaxCached 500
    }
} -result 1

test caps-foreign-node-is-item-not-found {disco#info for a node that is not our caps node is answered item-not-found, not with our features} {*}$caps_common -body {
    set own [dict get [c caps BuildQueryNode] attrs node]
    set out {}
    foreach node [list http://other.example#abc $own ""] {
        c.conn clear
        c.conn feed [j iq -type get -from peer@example.com/x -id q1 {
            if {$node eq ""} {
                j query -ns http://jabber.org/protocol/disco#info
            } else {
                j query -ns http://jabber.org/protocol/disco#info -node $node
            }
        }]
        set r [lindex [c.conn get_written] end]
        lappend out [list [xsearch $r -get @type] \
            [expr {[xsearch $r error item-not-found] ne ""}] \
            [llength [xsearch $r query feature]]]
    }
    lmap o $out { list [lindex $o 0] [lindex $o 1] [expr {[lindex $o 2] > 0}] }
} -result {{error 1 0} {result 0 1} {result 0 1}}

# -- XEP-0199: pings are answered ---------------------------------------------

test caps-ping-is-answered {a ping from anyone is answered with an empty result, and urn:xmpp:ping is advertised} {*}$caps_common -body {
    c.conn clear
    c.conn feed [j iq -type get -from room@conference.example.com/me -id p1 {
        j ping -ns urn:xmpp:ping
    }]
    set r [lindex [c.conn get_written] end]
    list [xsearch $r -get @type] [xsearch $r -get @id] [xsearch $r -get @to] \
        [llength [dict get $r children]] \
        [expr {"urn:xmpp:ping" in [xsearch [c caps BuildQueryNode] feature -gather @var]}]
} -result {result p1 room@conference.example.com/me 0 1}

# -- XEP-0092: software version, both ways --------------------------------------

# An account under a taco, whose installation settings the module reads.
set caps_account [tacky_env -mock conn -account user@example.com \
    -bound-jid user@example.com/res1 -extra-setup {$::_client.conn clear}]

# Ask our version from $from; {type service-unavailable? name version-set? os?}.
proc caps_version_asked {from} {
    $::_client.conn clear
    $::_client.conn feed [j iq -type get -from $from -id v1 { j query -ns jabber:iq:version }]
    set r [lindex [$::_client.conn get_written] end]
    list [xsearch $r -get @type] [llength [xsearch $r error service-unavailable]] \
        [xsearch $r query name -get body] \
        [expr {[xsearch $r query version -get body] ne ""}] \
        [llength [xsearch $r query os]]
}

test caps-version-is-private-by-default {with software_version_private unset, a version query is refused service-unavailable, a contact's too, and jabber:iq:version is still advertised} {*}$caps_account -body {
    tacky setting set -key software_version_private -value ""
    $::_client roster StoreItem [j item -jid friend@example.com -subscription both]
    list [caps_version_asked friend@example.com/x] \
        [expr {"jabber:iq:version" in [xsearch [$::_client caps BuildQueryNode] feature -gather @var]}]
} -result {{error 1 {} 0 0} 1}

test caps-version-not-private-answers-contacts-and-own-resources {with software_version_private 0, a roster contact and another resource of ours get our name and version but never the OS, and a stranger or a room occupant is refused} {*}$caps_account -body {
    tacky setting set -key software_version_private -value 0
    $::_client roster StoreItem [j item -jid friend@example.com -subscription both]
    set out [lmap from {friend@example.com/x user@example.com/phone stranger@example.net/x room@conference.example.com/nick} {
        caps_version_asked $from
    }]
    tacky setting set -key software_version_private -value ""
    set out
} -result {{result 0 Tacky 1 0} {result 0 Tacky 1 0} {error 1 {} 0 0} {error 1 {} 0 0}}

test caps-version-private-is-refused {with software_version_private 1, even a contact's version query is refused service-unavailable and nothing is told} {*}$caps_account -body {
    tacky setting set -key software_version_private -value 1
    $::_client roster StoreItem [j item -jid friend@example.com -subscription both]
    set out [caps_version_asked friend@example.com/x]
    tacky setting set -key software_version_private -value ""
    set out
} -result {error 1 {} 0 0}

test caps-software-version-parses-the-answer {software_version hands -command the name, version and os, trimmed, with "" for what is missing} {*}$caps_common -body {
    set ::sv {}
    c.conn clear
    c caps software_version -to peer@example.com/x -command {apply {{r} { set ::sv $r }}}
    set req [lindex [c.conn get_written] end]
    c.conn feed [j iq -type result -from peer@example.com/x -id [xsearch $req -get @id] {
        j query -ns jabber:iq:version {
            j name -body " Gajim "
            j version -body 1.9
        }
    }]
    set ::sv
} -result {name Gajim version 1.9 os {}}

test caps-software-version-error-goes-to-onerror {a refusal reaches -onerror as text and -command never hears it} {*}$caps_common -body {
    set ::sv NONE
    set ::sverr ""
    c.conn clear
    c caps software_version -to peer@example.com/x -command {apply {{r} { set ::sv $r }}} \
        -onerror {apply {{m} { set ::sverr $m }}}
    set req [lindex [c.conn get_written] end]
    c.conn feed [j iq -type error -from peer@example.com/x -id [xsearch $req -get @id] {
        j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    list $::sv $::sverr
} -result {NONE {The entity did not say its version (service-unavailable)}}

test caps-software-version-spoofed-answer-is-ignored {an answer from another JID than the one asked is not taken for it} {*}$caps_common -body {
    set ::sv NONE
    c.conn clear
    c caps software_version -to peer@example.com/x -command {apply {{r} { set ::sv $r }}}
    set req [lindex [c.conn get_written] end]
    c.conn feed [j iq -type result -from mallory@example.com/x -id [xsearch $req -get @id] {
        j query -ns jabber:iq:version { j name -body Evil; j version -body 6.6.6 }
    }]
    set ::sv
} -result NONE

# -- XEP-0030: what the client says of itself ---------------------------------

test caps-disco-info-without-node-names-none {a disco#info with no node is answered with no node, one naming our caps node with that node} {*}$caps_common -body {
    set own [dict get [c caps BuildQueryNode] attrs node]
    set out {}
    foreach node [list "" $own] {
        c.conn clear
        c.conn feed [j iq -type get -from peer@example.com/x -id q2 {
            if {$node eq ""} {
                j query -ns http://jabber.org/protocol/disco#info
            } else {
                j query -ns http://jabber.org/protocol/disco#info -node $node
            }
        }]
        set q [xsearch [lindex [c.conn get_written] end] query -get node]
        lappend out [expr {[dict getdef [dict get $q attrs] node NONE] eq ($node eq "" ? "NONE" : $own)}]
    }
    set out
} -result {1 1}

test caps-disco-items-answered-empty {disco#items is answered with an empty list, a node with item-not-found, and the feature is advertised} {*}$caps_common -body {
    set out {}
    foreach node {"" http://jabber.org/protocol/commands} {
        c.conn clear
        c.conn feed [j iq -type get -from peer@example.com/x -id i1 {
            if {$node eq ""} {
                j query -ns http://jabber.org/protocol/disco#items
            } else {
                j query -ns http://jabber.org/protocol/disco#items -node $node
            }
        }]
        set r [lindex [c.conn get_written] end]
        lappend out [list [xsearch $r -get @type] [llength [xsearch $r query -ns http://jabber.org/protocol/disco#items]] \
            [llength [xsearch $r query item]] [llength [xsearch $r error item-not-found]]]
    }
    lappend out [expr {"http://jabber.org/protocol/disco#items" in [xsearch [c caps BuildQueryNode] feature -gather @var]}]
} -result {{result 1 0 0} {error 0 0 1} 1}

# -- §5.1 and §5.4: the verification string and what is trusted ----------------

test caps-identities-sort-field-by-field {identities sort by category, then type, then lang, so pc comes before pc-x though '-' sorts before '/'} {*}$caps_common -body {
    set q [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc-x -name B
        j identity -category client -type pc -name A
        j identity -category client -type pc -name A -xml:lang en
    }]
    c.caps VerificationString $q
} -result {client/pc//A<client/pc/en/A<client/pc-x//B<}

test caps-form-type-with-several-values-is-not-cached {a FORM_TYPE field with more than one value makes the answer ill-formed (§5.4 3.5)} {*}$caps_common -body {
    set q [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j x -ns jabber:x:data -type result {
            j field -var FORM_TYPE -type hidden {
                j value -body urn:xmpp:dataforms:softwareinfo
                j value -body urn:example:other
            }
            j field -var software { j value -body X }
        }
    }]
    set ver [c.caps HashDiscoQuery $q]
    caps_resolve $ver $q
    list [::taco_caps::Malformed $q] [c.caps discoFor $ver]
} -result {{a FORM_TYPE with several values} {}}

test caps-hash-mismatch-is-not-cached {an answer that does not hash to the ver the presence named is not stored under it} {*}$caps_common -body {
    set claimed [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j feature -var urn:xmpp:jingle:1
    }]
    set answered [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j feature -var urn:xmpp:receipts
    }]
    set ver [c.caps HashDiscoQuery $claimed]
    caps_resolve $ver $answered
    c.caps discoFor $ver
} -result {}

test caps-answer-from-another-jid-is-not-taken {an answer carrying the query's id but from another JID than the one asked is not the answer, and nothing is cached} {*}$caps_common -body {
    set q [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j feature -var urn:xmpp:jingle:1
    }]
    set ver [c.caps HashDiscoQuery $q]
    c.conn clear
    c.conn feed [j presence -from peer@example.com/x {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://example.com -ver $ver
    }]
    set req [lindex [c.conn get_written] end]
    c.conn feed [j iq -type result -from mallory@example.com/x -id [xsearch $req -get @id] {
        j #as-is $q
    }]
    c.caps discoFor $ver
} -result {}
