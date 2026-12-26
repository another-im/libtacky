# Unit tests for capsmod (XEP-0115)
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

set caps_common [tacky_env -stub-emit 1 -mock conn -backend-client {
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

test caps-verstr-numeric-looking-identity {an identity whose words read as numbers enters the verification string as written} {*}$caps_common -body {
    set queryNode [j query -ns http://jabber.org/protocol/disco#info {
        j identity -xml:lang 007 -category 0x10 -name 1.50 -type 1e5
        j feature -var http://jabber.org/protocol/caps
    }]
    c.caps VerificationString $queryNode
} -result "0x10/1e5/007/1.50<http://jabber.org/protocol/caps<"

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
set caps_named [tacky_env -stub-emit 1 -mock conn -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -client-name {Example (Qt)} -client-form phone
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
} -result {client phone {Example (Qt)}}

# XEP-0478: a disco#info result longer than the server's <max-bytes/> is
# never written; the requester is answered policy-violation instead of
# waiting for its own timeout.
test caps-disco-info-over-the-limit-answered-policy-violation {a disco#info result over the stream's limit is answered policy-violation naming its size, and the answer fits} {*}$caps_common -body {
    c.conn feed [j iq -type get -from peer@example.com/phone -id d3 {
        j query -ns http://jabber.org/protocol/disco#info
    }]
    set full [lindex [c.conn get_written] end]
    set size [string length [encoding convertto utf-8 [::tacky::core::xml::write $full]]]
    set limit [expr {$size - 100}]
    c.conn set_max_bytes $limit
    c.conn clear
    c.conn feed [j iq -type get -from peer@example.com/phone -id d4 {
        j query -ns http://jabber.org/protocol/disco#info
    }]
    set written [c.conn get_written]
    set reply [lindex $written end]
    list [xsearch $full -get @type] [llength $written] \
        [xsearch $reply -get @type] [xsearch $reply -get @id] [xsearch $reply -get @to] \
        [xsearch $reply error -get @type] [xsearch $reply error * -get tag] \
        [string match "Not sent: *$size bytes written, over the $limit *" [xsearch $reply error text -get body]]
} -result {result 1 error d4 peer@example.com/phone modify policy-violation 1}

test caps-own-identity-in-hash {the form changes the caps hash our presence carries} -body {
    set a [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Tacky
    }]
    set b [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type phone -name {Example (Qt)}
    }]
    expr {[tacky_caps::HashDiscoQuery $a] ne [tacky_caps::HashDiscoQuery $b]}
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

test caps-our-own-ver-is-not-asked {a presence with the ver we advertise ourselves, our own come back or another's, asks nothing and is known all the same} {*}$caps_common -body {
    set queryNode [c.caps BuildQueryNode]
    set ver [c.caps HashDiscoQuery $queryNode]
    set before [llength [c.conn get_written]]
    foreach from {user@test.example.com/res peer@example.com/phone} {
        c.conn feed [j presence -from $from {
            j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://tacky.example -ver $ver
        }]
    }
    set asked [lsearch -all -inline [lmap s [lrange [c.conn get_written] $before end] {
        xsearch $s query -ns http://jabber.org/protocol/disco#info -get ns
    }] http*]
    set d [c.caps discoFor $ver]
    list $asked [dict get $d category] [expr {"http://jabber.org/protocol/caps" in [dict get $d features]}]
} -result {{} client 1}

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
    expr {[::tacky_caps::HashDiscoQuery $queryNode] eq [c.caps HashDiscoQuery $queryNode]}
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

# PA2 L9 (the protocol audit of 2026-11-19): XEP-0115 §5.4 step 2.
test caps-unknown-hash-asks-the-full-jid-itself {a contact's <c/> under a hash we do not do has its full JID asked its own disco#info, with no node, and the answer is that resource's client and makes it callable} {*}$caps_common -body {
    c roster StoreItem [j item -jid friend@example.com -subscription both]
    c.conn clear
    c.conn feed [j presence -from friend@example.com/phone {
        j c -ns http://jabber.org/protocol/caps -hash sha-256 \
            -node http://example.com -ver dGhpcyBpcyBub3Qgc2hhLTE=
    }]
    set req [lindex [c.conn get_written] end]
    set asked [list [xsearch $req -get @to] [xsearch $req query -ns http://jabber.org/protocol/disco#info -get @node]]
    set before [c presence resources -jid friend@example.com]
    c.conn feed [j iq -type result -from friend@example.com/phone -id [xsearch $req -get @id] {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category client -type phone -name Phone
            foreach f {urn:xmpp:jingle:1 urn:xmpp:jingle:apps:rtp:1 urn:xmpp:jingle:apps:rtp:audio
                    urn:xmpp:jingle:transports:ice-udp:1 urn:xmpp:jingle-message:0} {
                j feature -var $f
            }
        }
    }]
    set client [dict get [c presence resources -jid friend@example.com] phone client]
    list $asked [dict get $before phone client] [dict get $client name] [dict get $client type] \
        [c.caps callable friend@example.com] [c.caps discoFor dGhpcyBpcyBub3Qgc2hhLTE=]
} -result {{friend@example.com/phone {}} {} Phone phone 1 {}}

test caps-unknown-hash-answer-is-asked-once-and-forgotten-with-the-resource {the same ver again asks nothing, another ver asks again, and an unavailable drops what the resource said} {*}$caps_common -body {
    c roster StoreItem [j item -jid friend@example.com -subscription both]
    set out {}
    foreach ver {AAAA AAAA BBBB} {
        c.conn clear
        c.conn feed [j presence -from friend@example.com/phone {
            j c -ns http://jabber.org/protocol/caps -hash sha-256 -node http://example.com -ver $ver
        }]
        set req [lindex [c.conn get_written] end]
        lappend out [llength [c.conn get_written]]
        if {$req ne ""} {
            c.conn feed [j iq -type result -from friend@example.com/phone -id [xsearch $req -get @id] {
                j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category client -type pc -name PC
                }
            }]
        }
    }
    lappend out [dict get [c presence resources -jid friend@example.com] phone client name]
    c.conn feed [j presence -type unavailable -from friend@example.com/phone]
    c.conn feed [j presence -from friend@example.com/phone {
        j c -ns http://jabber.org/protocol/caps -hash sha-256 -node http://example.com -ver BBBB
    }]
    lappend out [dict get [c presence resources -jid friend@example.com] phone client]
} -result {1 0 1 PC {}}

test caps-unknown-hash-of-a-stranger-or-occupant-asks-nothing {a stranger's or a room occupant's <c/> under a hash we do not do asks no disco#info} {*}$caps_common -body {
    c.conn clear
    c.conn feed [j presence -from stranger@example.com/x {
        j c -ns http://jabber.org/protocol/caps -hash sha-256 -node http://example.com -ver AAAA
    }]
    c.conn feed [j presence -from room@conference.example.com/nick {
        j c -ns http://jabber.org/protocol/caps -hash sha-256 -node http://example.com -ver AAAA
        j x -ns http://jabber.org/protocol/muc#user { j item -role participant -affiliation none }
    }]
    c.conn get_written
} -result {}

# RV26 L13: a sha-1 ver is base64, never "jid:...", the key JidOnly queries go under.
test caps-a-ver-naming-a-jid-is-refused \
    {a contact's sha-1 <c ver='jid:...'/> naming another's full JID asks nothing, and that JID's own <c/> under a hash we do not do is still asked at once} {*}$caps_common -body {
    c roster StoreItem [j item -jid friend@example.com -subscription both]
    c roster StoreItem [j item -jid victim@example.com -subscription both]
    c.conn clear
    c.conn feed [j presence -from friend@example.com/phone {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 \
            -node http://example.com -ver jid:victim@example.com/pc
    }]
    set first [llength [c.conn get_written]]
    c.conn feed [j presence -from victim@example.com/pc {
        j c -ns http://jabber.org/protocol/caps -hash sha-256 -node http://example.com -ver AAAA
    }]
    list $first [lmap st [c.conn get_written] { xsearch $st -get @to }]
} -result {0 victim@example.com/pc}

# PA2 L10: XEP-0115 §6.1.
proc caps_own_vers {} {
    lmap st [c.conn get_written] {
        if {[dict get $st tag] ne "presence" || [xsearch $st -get @to] ne ""} continue
        xsearch $st c -ns http://jabber.org/protocol/caps -get @ver
    }
}

test caps-a-feature-change-sends-our-presence-once {on a live stream features added in one turn send our presence again once, with the new ver; nothing while the link is down, and at the resume after} {*}$caps_common -body {
    c.conn configure -bound-jid user@test.example.com/res
    c.conn fire_ready 0
    update idletasks
    set ver0 [c.caps own]
    c.conn clear
    c.caps addFeature urn:example:one
    c.caps addFeature urn:example:two
    update idletasks
    set live [caps_own_vers]
    set ver1 [dict get [c.caps own] ver]
    c.conn fire_state waiting
    c.conn clear
    c.caps removeFeature urn:example:two
    update idletasks
    set down [caps_own_vers]
    c.conn fire_ready 1
    update idletasks
    list [expr {$live eq [list $ver1]}] [expr {$ver1 ne [dict get $ver0 ver]}] $down \
        [expr {[caps_own_vers] eq [list [dict get [c.caps own] ver]]}]
} -result {1 1 {} 1}

test caps-cache-is-bounded {past MaxCached verification strings the oldest are evicted rather than the cache growing} {*}$caps_common -body {
    set ::tacky_caps::MaxCached 3
    try {
        foreach i {1 2 3 4 5} {
            set q [j query -ns http://jabber.org/protocol/disco#info {
                j identity -category client -type pc -name X$i
            }]
            caps_resolve [c.caps HashDiscoQuery $q] $q
        }
        expr {[llength [[c store] module_prefix [c account_id] caps]] / 2 <= 3}
    } finally {
        set ::tacky_caps::MaxCached 500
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

# What our disco#info answers for our caps node with the ver VER: "" for a
# refusal, else whether the answer hashes to it.
proc caps_answers {c ver} {
    $c conn clear
    $c conn feed [j iq -type get -from test.example.com -id v1 {
        j query -ns http://jabber.org/protocol/disco#info -node [$c caps cget -node]#$ver
    }]
    set r [lindex [$c conn get_written] end]
    if {[xsearch $r -get @type] ne "result"} { return "" }
    expr {[::tacky_caps::HashDiscoQuery [lindex [xsearch $r query] 0]] eq $ver}
}

test caps-an-earlier-ver-answers-its-own-features {a ver this session said is answered with the features it hashes after they changed, and once it is ours again with ours; one never said is refused, and past the last eight the oldest is} {*}$caps_common -body {
    set v0 [dict get [c.caps own] ver]
    c.caps addFeature urn:example:one
    set v1 [dict get [c.caps own] ver]
    set out [list [caps_answers c $v0] [caps_answers c $v1] [caps_answers c AAAA]]
    c.caps removeFeature urn:example:one
    lappend out [expr {[dict get [c.caps own] ver] eq $v0}] [caps_answers c $v0] [caps_answers c $v1]
    for {set i 0} {$i < 9} {incr i} {
        c.caps addFeature urn:example:n$i
        c.caps own
    }
    lappend out [caps_answers c $v1] [caps_answers c [dict get [c.caps own] ver]]
} -result {1 1 {} 1 1 1 {} 1}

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

# An account under a backend, whose installation settings the module reads.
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

test caps-the-version-and-node-are-the-librarys {M13: jabber:iq:version answers the release the README names (not the packages' 0.1) and the caps node is the library's home, not a placeholder} {*}$caps_account -body {
        set f [open [file join [file dirname [file dirname [file dirname [file normalize [info script]]]]] README.md]]
        regexp -line {^Version ([0-9][^ ]*)\.} [read $f] -> readme
        close $f
        list [expr {[::tacky_disco::SoftwareVersion] eq $readme}] [::tacky_disco::SoftwareVersion] \
            [$::_client.caps cget -node]
    } -match glob -result {1 1.* https://dev.another.im/another-im/libtacky}

test caps-a-refusal-without-onerror-is-a-method-error \
    {with a -command and no -onerror, a refused software_version or time is an error <MethodError> naming the method and the account, never silence} \
    {*}$caps_account -body {
        set ::got NONE
        set me [method_errors {
            foreach m {software_version time} {
                tacky caps $m -acc user@example.com -to alice@example.com/pc \
                    -command {apply {{r} { set ::got $r }}}
                set iq [lindex [$::_client.conn get_written] end]
                $::_client.conn feed [j iq -type error -id [xsearch $iq -get @id] -from alice@example.com/pc {
                    j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
                }]
            }
            update idletasks
        }]
        list $::got [lmap e $me { list [dict get $e -module] [dict get $e -method] [dict get $e -acc] }]
    } -result {NONE {{caps software_version user@example.com} {caps time user@example.com}}}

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

# -- XEP-0232: a peer's software information form (since 1.3.0) ------------------

# A peer's presence at $full naming caps whose disco#info is $queryNode,
# answered, so the caps resolve; the ver.
proc caps_peer_resolved {full queryNode} {
    set ver [$::_client caps HashDiscoQuery $queryNode]
    $::_client.conn feed [j presence -from $full {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 -node https://peer.example -ver $ver
    }]
    foreach st [$::_client.conn get_written] {
        if {[xsearch $st query -ns http://jabber.org/protocol/disco#info] ne ""
                && [xsearch $st -get @to] eq $full} {
            $::_client.conn feed [j iq -type result -from $full -id [xsearch $st -get @id] { j #as-is $queryNode }]
        }
    }
    return $ver
}

proc caps_peer_query {withForm} {
    j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type phone -name Conversations
        j feature -var urn:xmpp:receipts
        if {$withForm} {
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:dataforms:softwareinfo }
                j field -var os { j value -body Android }
                j field -var os_version { j value -body 14 }
                j field -var software { j value -body Conversations }
                j field -var software_version { j value -body 2.17.2 }
            }
        }
    }
}

test caps-peer-softwareinfo-is-read-into-its-caps {a peer's XEP-0232 form in a verified disco#info answer is kept with its caps: discoFor, so its presence's client, carries software, software_version, os and os_version} {*}$caps_account -body {
    set ver [caps_peer_resolved friend@example.com/phone [caps_peer_query 1]]
    set d [$::_client caps discoFor $ver]
    lmap k {name software software_version os os_version} { dict getdef $d $k - }
} -result {Conversations Conversations 2.17.2 Android 14}

test caps-peer-softwareinfo-not-hidden-is-not-read {a softwareinfo form whose FORM_TYPE is not hidden is outside the hash (XEP-0115 §5.4 3.6), so a verified answer carrying one adds no software or os to the caps: anyone could append it to a popular ver's answer} {*}$caps_account -body {
    set q [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type phone -name Conversations
        j feature -var urn:xmpp:receipts
        j x -ns jabber:x:data -type result {
            j field -var FORM_TYPE { j value -body urn:xmpp:dataforms:softwareinfo }
            j field -var os { j value -body Evil }
            j field -var software { j value -body Spoofed }
        }
    }]
    set ver [caps_peer_resolved friend@example.com/phone $q]
    set d [$::_client caps discoFor $ver]
    list [expr {$ver eq [$::_client caps HashDiscoQuery [caps_peer_query 0]]}] \
        [dict get $d name] [dict exists $d software]
} -result {1 Conversations 0}

test caps-software-version-prefers-the-softwareinfo-form {software_version of a resource whose caps carry the XEP-0232 form answers from it, source softwareinfo, and asks no XEP-0092} {*}$caps_account -body {
    $::_client roster StoreItem [j item -jid friend@example.com -subscription both]
    caps_peer_resolved friend@example.com/phone [caps_peer_query 1]
    $::_client.conn clear
    set ::got ""
    tacky caps software_version -acc user@example.com -to friend@example.com/phone \
        -command {apply {{r} { set ::got $r }}}
    if {$::got eq ""} { vwait ::got }
    set asked [llength [lmap st [$::_client.conn get_written] {
        if {[xsearch $st query -ns jabber:iq:version] eq ""} continue; set st }]]
    list $::got $asked
} -result {{name Conversations version 2.17.2 os {Android 14} source softwareinfo} 0}

test caps-software-version-without-the-form-asks-xep-0092 {a resource whose caps carry no form, or a JID with no presence, is asked XEP-0092, source version} {*}$caps_account -body {
    $::_client roster StoreItem [j item -jid friend@example.com -subscription both]
    caps_peer_resolved friend@example.com/phone [caps_peer_query 0]
    set out {}
    foreach to {friend@example.com/phone nobody@example.com/x} {
        set ::got ""
        tacky caps software_version -acc user@example.com -to $to -command {apply {{r} { set ::got $r }}}
        set iq [lindex [$::_client.conn get_written] end]
        $::_client.conn feed [j iq -type result -id [xsearch $iq -get @id] -from $to {
            j query -ns jabber:iq:version { j name -body Gajim; j version -body 1.9; j os -body Linux }
        }]
        update
        lappend out [llength [xsearch $iq query -ns jabber:iq:version]] $::got
    }
    set out
} -result {1 {name Gajim version 1.9 os Linux source version} 1 {name Gajim version 1.9 os Linux source version}}

# -- XEP-0232 / XEP-0128: our software information form -------------------------

# The fields of our own disco#info's softwareinfo form, {} when it has none.
proc caps_softwareinfo {} {
    set out {}
    foreach x [xsearch [$::_client caps BuildQueryNode] x -ns jabber:x:data] {
        set vars [xsearch $x field -gather @var]
        if {[xsearch $x field @var FORM_TYPE value -get body] ne "urn:xmpp:dataforms:softwareinfo"} continue
        foreach v $vars {
            lappend out $v [xsearch $x field @var $v value -get body]
        }
    }
    return $out
}

test caps-softwareinfo-is-off-by-default {with software_info_public unset our disco#info carries no XEP-0232 form} {*}$caps_account -body {
    tacky setting set -key software_info_public -value ""
    caps_softwareinfo
} -result {}

test caps-softwareinfo-public-publishes-the-form {software_info_public 1 puts a XEP-0128 form of FORM_TYPE urn:xmpp:dataforms:softwareinfo (software and version, never the OS) in our disco#info, answered to a stranger, and the caps ver hashes it; back at 0 it goes and the ver is what it was} {*}$caps_account -body {
    tacky setting set -key software_info_public -value ""
    set ver0 [xsearch [$::_client caps cNode] -get @ver]
    tacky setting set -key software_info_public -value 1
    set fields [caps_softwareinfo]
    set ver1 [xsearch [$::_client caps cNode] -get @ver]
    $::_client.conn clear
    $::_client.conn feed [j iq -type get -from stranger@example.net/x -id d1 {
        j query -ns http://jabber.org/protocol/disco#info
    }]
    set r [lindex [$::_client.conn get_written] end]
    set told [xsearch $r query x field @var software value -get body]
    set verString [$::_client caps VerificationString [$::_client caps BuildQueryNode]]
    tacky setting set -key software_info_public -value ""
    set ver2 [xsearch [$::_client caps cNode] -get @ver]
    list [dict get $fields FORM_TYPE] [dict get $fields software] \
        [expr {[dict getdef $fields software_version ""] ne ""}] [dict exists $fields os] \
        $told [expr {$ver1 ne $ver0}] [expr {$ver2 eq $ver0}] [caps_softwareinfo] \
        [string match "*<urn:xmpp:dataforms:softwareinfo<software<Tacky<software_version<*" $verString]
} -result {urn:xmpp:dataforms:softwareinfo Tacky 1 0 Tacky 1 1 {} 1}

test caps-an-earlier-ver-is-forgotten-in-time {a quarter of an hour after a feature was turned off the ver that told it is refused, each ver by its own time; ours of now is answered} {*}$caps_common -body {
    tacky::clock freeze
    try {
        c.caps addFeature urn:example:one
        set v1 [dict get [c.caps own] ver]
        c.caps removeFeature urn:example:one
        tacky::clock advance 600000
        c.caps addFeature urn:example:two
        set v2 [dict get [c.caps own] ver]
        c.caps removeFeature urn:example:two
        tacky::clock advance 299000
        set out [list [caps_answers c $v1] [caps_answers c $v2]]
        tacky::clock advance 2000
        lappend out [caps_answers c $v1] [caps_answers c $v2]
        tacky::clock advance 600000
        lappend out [caps_answers c $v2] [caps_answers c [dict get [c.caps own] ver]]
    } finally {
        tacky::clock thaw
    }
} -result {1 1 {} 1 {} 1}

test caps-an-earlier-ver-does-not-tell-the-software-taken-back {with software_info_public off again the ver that told the software is refused} {*}$caps_account -body {
    tacky setting set -key software_info_public -value 1
    set ver [xsearch [$::_client caps cNode] -get @ver]
    set on [caps_answers $::_client $ver]
    tacky setting set -key software_info_public -value ""
    list $on [caps_answers $::_client $ver]
} -result {1 {}}

# -- XEP-0434 / XEP-0450: advertised with auto trust ------------------------------

test caps-trust-messages-advertised-with-auto-trust {since 1.3.0, urn:xmpp:tm:1 and urn:xmpp:atm:1 are in our disco#info exactly while the account's omemo auto trust is on, and the caps ver moves with them; off again they go and the ver is what it was} {*}$caps_account -body {
    proc caps_trust_features {} {
        lsearch -all -inline -regexp [xsearch [$::_client caps BuildQueryNode] feature -gather @var] \
            {^urn:xmpp:(tm|atm):1$}
    }
    $::_client omemo set_auto_trust -enabled 0
    set off [caps_trust_features]
    set ver0 [xsearch [$::_client caps cNode] -get @ver]
    $::_client omemo set_auto_trust -enabled 1
    set on [caps_trust_features]
    set ver1 [xsearch [$::_client caps cNode] -get @ver]
    $::_client omemo set_auto_trust -enabled 0
    set ver2 [xsearch [$::_client caps cNode] -get @ver]
    list $off $on [expr {$ver1 ne $ver0}] [expr {$ver2 eq $ver0}] [caps_trust_features]
} -result {{} {urn:xmpp:atm:1 urn:xmpp:tm:1} 1 1 {}}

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
} -result {name Gajim version 1.9 os {} source version}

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
    list [::tacky_caps::Malformed $q] [c.caps discoFor $ver]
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

# Audit S17: a <feature/> or a FORM_TYPE'd form's <field/> with no var is
# a malformed answer, refused, not a throw on every presence naming the ver.
test caps-feature-without-var-is-not-cached {an answer with a bare <feature/>, or a form field with no var, is malformed: nothing is cached and nothing throws} {*}$caps_common -body {
    set real [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j feature -var urn:xmpp:jingle:1
    }]
    set ver [c.caps HashDiscoQuery $real]
    set bare [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j feature
    }]
    set noVarField [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j x -ns jabber:x:data -type result {
            j field -var FORM_TYPE -type hidden { j value -body urn:x }
            j field { j value -body y }
        }
    }]
    list [catch {caps_resolve $ver $bare} e1] [catch {caps_resolve $ver $noVarField} e2] \
        [c.caps discoFor $ver] [tacky_caps::Malformed $bare] [tacky_caps::Malformed $noVarField]
} -result {0 0 {} {a feature with no var} {a form field with no var}}

# Audit S18: a ver is not bound to the first JID that named it; when that
# one gives no answer, the next who named it is asked, and both are told.
test caps-ver-asked-of-the-next-who-named-it {a ver whose first JID answers an error is asked of another that named it, which resolves it} {*}$caps_common -body {
    set q [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X
        j feature -var urn:xmpp:jingle:1
    }]
    set ver [c.caps HashDiscoQuery $q]
    set ::resolved {}
    c bus subscribe capstest <CapsResolved> {apply {{args} {lappend ::resolved [dict get $args -jid]}}}
    c.conn clear
    foreach who {lurker@example.com/x friend@example.com/y} {
        c.conn feed [j presence -from $who {
            j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://example.com -ver $ver
        }]
    }
    set first [lindex [c.conn get_written] end]
    c.conn feed [j iq -type error -from lurker@example.com/x -id [xsearch $first -get @id] {
        j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    set second [lindex [c.conn get_written] end]
    c.conn feed [j iq -type result -from friend@example.com/y -id [xsearch $second -get @id] {
        j #as-is $q
    }]
    c bus unsubscribe capstest
    list [xsearch $first -get @to] [xsearch $second -get @to] \
        [dict get [c.caps discoFor $ver] features] $::resolved
} -result {lurker@example.com/x friend@example.com/y urn:xmpp:jingle:1 friend@example.com/y}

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

# -- XEP-0202: entity time, both ways -------------------------------------------

# 2006-12-19T17:58:35Z, XEP-0202's example instant.
set caps_t0 1166551115

# Ask our time from $from with the clock at caps_t0 in $zone;
# {type service-unavailable? tzo utc}.
proc caps_time_asked {from {zone +0000}} {
    set ::tacky_disco::Now $::caps_t0
    set ::tacky_disco::Zone $zone
    $::_client.conn clear
    set a {}
    if {$from ne ""} { set a [list -from $from] }
    $::_client.conn feed [j iq -type get {*}$a -id t1 { j time -ns urn:xmpp:time }]
    set ::tacky_disco::Now ""
    set ::tacky_disco::Zone ""
    set r [lindex [$::_client.conn get_written] end]
    list [xsearch $r -get @type] [llength [xsearch $r error service-unavailable]] \
        [xsearch $r time tzo -get body] [xsearch $r time utc -get body]
}

test caps-time-tzo-formats-both-signs-zero-and-half-hours {the offset is always signed hours and minutes: west, east, a half-hour zone either side, a 45-minute one, and UTC as +00:00} -body {
    set out [lmap zone {-0600 +0100 +0530 -0330 +0545 +0000 :UTC} {
        set ::tacky_disco::Zone $zone
        ::tacky_disco::Tzo $::caps_t0
    }]
    set ::tacky_disco::Zone ""
    set out
} -result {-06:00 +01:00 +05:30 -03:30 +05:45 +00:00 +00:00}

test caps-time-tzo-follows-the-device-zone {with no zone patched in, the offset is the device's own at that instant} -body {
    set z [clock format $::caps_t0 -format %z]
    expr {[::tacky_disco::Tzo $::caps_t0] eq "[string range $z 0 2]:[string range $z 3 4]"}
} -result 1

test caps-time-utc-has-no-fraction-and-ignores-the-zone {the utc is RFC 3339 in UTC with whole seconds, whatever the device's zone} -body {
    set ::tacky_disco::Now $::caps_t0
    set out {}
    foreach zone {-0600 +0530} {
        set ::tacky_disco::Zone $zone
        lappend out [::tacky_disco::TimeNow]
    }
    set ::tacky_disco::Now ""
    set ::tacky_disco::Zone ""
    lappend out [regexp {^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$} [lindex [::tacky_disco::TimeNow] 1]]
} -result {{-06:00 2006-12-19T17:58:35Z} {+05:30 2006-12-19T17:58:35Z} 1}

test caps-time-is-advertised {urn:xmpp:time is in our disco#info features} {*}$caps_common -body {
    expr {"urn:xmpp:time" in [xsearch [c caps BuildQueryNode] feature -gather @var]}
} -result 1

test caps-time-answers-contacts-and-own-resources {a roster contact who sees our presence (from or both) and another resource of ours get <time/> with tzo and utc, addressed back to the asker} {*}$caps_account -body {
    foreach {jid sub} {friend@example.com both fan@example.com from} {
        $::_client roster StoreItem [j item -jid $jid -subscription $sub]
    }
    set out [lmap {from zone} {friend@example.com/x -0600 fan@example.com/x +0530
            fan@example.com/y +0000 user@example.com/phone -0330} {
        caps_time_asked $from $zone
    }]
    $::_client.conn clear
    $::_client.conn feed [j iq -type get -from friend@example.com/x -id t2 { j time -ns urn:xmpp:time }]
    set r [lindex [$::_client.conn get_written] end]
    lappend out [xsearch $r -get {@to @id}] [xsearch $r time -get ns]
} -result {{result 0 -06:00 2006-12-19T17:58:35Z} {result 0 +05:30 2006-12-19T17:58:35Z} {result 0 +00:00 2006-12-19T17:58:35Z} {result 0 -03:30 2006-12-19T17:58:35Z} {friend@example.com/x t2} urn:xmpp:time}

test caps-time-refuses-strangers-rooms-and-servers {a stranger, a contact with no subscription, a room occupant and a server are refused service-unavailable and told nothing, as a stranger's version query is} {*}$caps_account -body {
    $::_client roster StoreItem [j item -jid pending@example.com -subscription none]
    lmap from {stranger@example.net/x pending@example.com/x room@conference.example.com/nick example.com ""} {
        caps_time_asked $from
    }
} -result {{error 1 {} {}} {error 1 {} {}} {error 1 {} {}} {error 1 {} {}} {error 1 {} {}}}

test caps-time-and-version-refuse-a-contact-who-cannot-see-our-presence {a contact of subscription to (we see theirs, they do not see ours) learns neither our time nor our version: what they may know follows our presence, as receipts and chat states do} {*}$caps_account -body {
    tacky setting set -key software_version_private -value 0
    $::_client roster StoreItem [j item -jid idol@example.com -subscription to]
    set out [list [caps_time_asked idol@example.com/x +0000] [caps_version_asked idol@example.com/x]]
    tacky setting set -key software_version_private -value ""
    set out
} -result {{error 1 {} {}} {error 1 {} 0 0}}

test caps-time-answers-a-gateway-in-the-roster \
    {a gateway's domain JID that is a roster contact (both, as after registering) gets our time: tackygram learns the user's zone so} \
    {*}$caps_account -body {
    $::_client roster StoreItem [j item -jid telegram.example.org -subscription both]
    caps_time_asked telegram.example.org +0200
} -result {result 0 +02:00 2006-12-19T17:58:35Z}

test caps-time-ignores-software-version-private {the version setting does not hold the time back from a contact} {*}$caps_account -body {
    tacky setting set -key software_version_private -value 1
    $::_client roster StoreItem [j item -jid friend@example.com -subscription both]
    set out [caps_time_asked friend@example.com/x +0100]
    tacky setting set -key software_version_private -value ""
    set out
} -result {result 0 +01:00 2006-12-19T17:58:35Z}

# Ask $to (the server when "") its time and feed an answer of $type whose
# child $answer builds ("" for none), from $to (no from for the server);
# {to-written payload-ns got err}.
proc caps_time_request {to type answer} {
    set ::ct NONE
    set ::cterr NONE
    c.conn clear
    set a {}
    if {$to ne ""} { set a [list -to $to] }
    c caps time {*}$a -command {apply {{r} { set ::ct $r }}} \
        -onerror {apply {{m} { set ::cterr $m }}}
    set req [lindex [c.conn get_written] end]
    # The answer comes from the entity asked: the server's domain when none was named.
    set f [list -from [expr {$to ne "" ? $to : [jid domain [c cget -jid]]}]]
    c.conn feed [j iq -type $type {*}$f -id [xsearch $req -get @id] {
        if {$answer ne ""} { eval $answer }
    }]
    list [xsearch $req -get @to] [xsearch $req 0 -get ns] $::ct $::cterr
}

test caps-time-request-measures-the-offset {caps time sends <time/> to the JID and answers tzo and utc as said, trimmed, with offset_ms against our clock} {*}$caps_common -body {
    set later [clock format [expr {[clock seconds] + 3600}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    lassign [caps_time_request peer@example.com/x result [list j time -ns urn:xmpp:time \
        "[list j tzo -body " -06:00 "]\n[list j utc -body $later]"]] to ns got err
    set off [dict get $got offset_ms]
    list $to $ns [dict get $got tzo] [expr {[dict get $got utc] eq $later}] \
        [expr {$off > 3598000 && $off <= 3600000}] $err
} -result {peer@example.com/x urn:xmpp:time -06:00 1 1 NONE}

test caps-time-request-reads-fractions-and-a-clock-behind {a utc with fractional seconds and a Z tzo is read, and a clock behind ours is a negative offset} {*}$caps_common -body {
    set earlier [clock format [expr {[clock seconds] - 120}] -format %Y-%m-%dT%H:%M:%S -gmt 1].250Z
    set got [lindex [caps_time_request peer@example.com/x result [list j time -ns urn:xmpp:time \
        "j tzo -body Z\n[list j utc -body $earlier]"]] 2]
    set off [dict get $got offset_ms]
    list [dict get $got tzo] [expr {$off < -118000 && $off > -121000}]
} -result {Z 1}

test caps-time-request-without-to-asks-the-server {with no -to the request goes to our server by its domain (XEP-0202 §4; an iq with no to is the account's own, which ejabberd's mod_time does not answer), and its answer is taken} {*}$caps_common -body {
    lassign [caps_time_request "" result {j time -ns urn:xmpp:time {
        j tzo -body +00:00; j utc -body 2006-12-19T17:58:35Z
    }}] to ns got err
    list [expr {$to eq [jid domain [c cget -jid]]}] $ns [dict get $got tzo] [dict get $got utc] [string is entier -strict [dict get $got offset_ms]] $err
} -result {1 urn:xmpp:time +00:00 2006-12-19T17:58:35Z 1 NONE}

test caps-time-request-error-goes-to-onerror {a refusal reaches -onerror as the entity's text, or the condition when it gave none, and -command never hears it} {*}$caps_common -body {
    set out {}
    lappend out [lrange [caps_time_request peer@example.com/x error {j error -type cancel {
        j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas
    }}] 2 3]
    lappend out [lrange [caps_time_request peer@example.com/x error {j error -type auth {
        j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas
        j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Not for you"
    }}] 2 3]
} -result {{NONE {The entity did not say its time (service-unavailable)}} {NONE {Not for you}}}

test caps-time-request-malformed-answers-go-to-onerror {an answer without <time/>, with a utc that is no date or none, or with a tzo that is no offset, is an error and -command never hears it} {*}$caps_common -body {
    lmap answer {
        ""
        {j query -ns jabber:iq:version}
        {j time -ns urn:xmpp:time { j tzo -body +01:00; j utc -body yesterday }}
        {j time -ns urn:xmpp:time { j tzo -body +01:00 }}
        {j time -ns urn:xmpp:time { j tzo -body CET; j utc -body 2006-12-19T17:58:35Z }}
        {j time -ns urn:xmpp:time { j tzo -body +25:00; j utc -body 2006-12-19T17:58:35Z }}
    } {
        lassign [caps_time_request peer@example.com/x result $answer] _ _ got err
        list $got [expr {[string match "The entity answered without a time" $err] ? "none"
            : [string match "The entity answered with a malformed time (*)" $err] ? "malformed" : $err}]
    }
} -result {{NONE none} {NONE none} {NONE malformed} {NONE malformed} {NONE malformed} {NONE malformed}}

test caps-time-spoofed-answer-is-ignored {an answer from another JID than the one asked is not taken for it} {*}$caps_common -body {
    set ::ct NONE
    c.conn clear
    c caps time -to peer@example.com/x -command {apply {{r} { set ::ct $r }}}
    set req [lindex [c.conn get_written] end]
    c.conn feed [j iq -type result -from mallory@example.com/x -id [xsearch $req -get @id] {
        j time -ns urn:xmpp:time { j tzo -body +00:00; j utc -body 2006-12-19T17:58:35Z }
    }]
    set ::ct
} -result NONE

# The method as a host calls it: a request frame through tacky::core::wire's
# dispatch, answered on its token with a typed reply or an error frame.
test caps-time-through-the-wire {a caps/time frame reaches the account's caps, the answer comes back on its token with offset_ms a JSON number, and a refusal as an error frame} \
    -setup {
        package require tacky::core::wire
        set ::ctFrames {}
        set ::ctSent {}
        ::tacky::core::wire::install_emit {apply {{json} {lappend ::ctFrames $json}}}
        set ::ctdir [file join [temporaryDirectory] ct-[pid]]
        file mkdir $::ctdir
        tacky_type create ::tacky::backend -media-backend remote -transient 1 \
            -config-dir $::ctdir -data-dir $::ctdir -cache-dir $::ctdir
        ::tacky::backend account add -acc u@example.com
        # Driven as an enabled account's client, dialling nothing.
        [::tacky::backend client u@example.com] configure -enabled 1
        [::tacky::backend client u@example.com] iq configure \
            -send-command {apply {{st} { lappend ::ctSent $st }}}
    } -cleanup {
        catch {::tacky::backend destroy}
        catch {rename ::tacky {}}
        catch {namespace delete ::tacky::core::wire::out}
        file delete -force $::ctdir
    } -body {
        set cl [::tacky::backend client u@example.com]
        ::tacky::core::wire::dispatch {["caps","time",{"acc":"u@example.com","to":"peer@example.com/x"},"t1"]}
        ::tacky::core::wire::dispatch {["caps","time",{"acc":"u@example.com","to":"peer@example.com/y"},"t2"]}
        lassign $::ctSent q1 q2
        $cl iq feed [j iq -type result -from peer@example.com/x -id [xsearch $q1 -get @id] {
            j time -ns urn:xmpp:time { j tzo -body +05:30; j utc -body 2006-12-19T17:58:35Z }
        }]
        $cl iq feed [j iq -type error -from peer@example.com/y -id [xsearch $q2 -get @id] {
            j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
        }]
        update
        set ok [lsearch -inline -glob $::ctFrames {*"result","t1",*}]
        set bad [lsearch -inline -glob $::ctFrames {*"error","t2",*}]
        set reply [lindex [::tacky::core::json::parse $ok] 2]
        list [xsearch $q1 -get @to] [xsearch $q1 time -get ns] [dict get $reply tzo] \
            [dict get $reply utc] [regexp {"offset_ms":-?\d+[,\}]} $ok] \
            [lindex [::tacky::core::json::parse $bad] 2]
    } -result {peer@example.com/x urn:xmpp:time +05:30 2006-12-19T17:58:35Z 1 {The entity did not say its time (service-unavailable)}}

# -- a presence flood: queries bounded, misses remembered, oldest evicted ------

# A disco#info naming client X$i, and the ver it hashes to.
proc caps_flood_query {i} {
    j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name X$i
    }
}
# (As text: the hash comes back a byte array, which SQLite would take for a
# BLOB key.)
proc caps_flood_ver {i} { string trimright "[tacky_caps::HashDiscoQuery [caps_flood_query $i]] " }

# Present client X$i from $from.
proc caps_flood_presence {i {from ""}} {
    if {$from eq ""} { set from peer$i@example.com/x }
    c.conn feed [j presence -from $from {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 \
            -node http://example.com -ver [caps_flood_ver $i]
    }]
}

# The caps queries written so far (disco#info with a node), oldest first,
# as {to ver id}.
proc caps_flood_asked {} {
    set out {}
    foreach s [c.conn get_written] {
        if {[dict get $s tag] ne "iq"} continue
        set node [xsearch $s query -ns http://jabber.org/protocol/disco#info -get @node]
        if {$node eq ""} continue
        lappend out [list [xsearch $s -get @to] [lindex [split $node #] end] [xsearch $s -get @id]]
    }
    return $out
}

# Answer the query asked for client X$i, with its disco#info or an error.
proc caps_flood_answer {i {type result}} {
    set ver [caps_flood_ver $i]
    foreach a [caps_flood_asked] {
        lassign $a to v id
        if {$v ne $ver} continue
        if {$type eq "result"} {
            c.conn feed [j iq -type result -from $to -id $id { j #as-is [caps_flood_query $i] }]
        } else {
            c.conn feed [j iq -type error -from $to -id $id {
                j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
        }
        return
    }
    error "client X$i was not asked"
}

# Count the caps rows read from the store by key, as a stubbed lookup
# would: every module_get_text of the caps module through the store.
proc caps_count_lookups {script} {
    set ::capsLookups 0
    set store [c store]
    set cb [list apply {{cmd op} {
        if {[lindex $cmd 1] eq "module_get_text" && [lindex $cmd 3] eq "caps"} {
            incr ::capsLookups
        }
    }}]
    trace add execution $store enter $cb
    try {
        uplevel 1 $script
    } finally {
        trace remove execution $store enter $cb
    }
    return $::capsLookups
}

test caps-flood-asks-at-most-max-queries {a hundred presences with a hundred unknown vers ask four at once, the first four, and queue the rest} {*}$caps_common -body {
    c.conn clear
    for {set i 1} {$i <= 100} {incr i} { caps_flood_presence $i }
    set asked [caps_flood_asked]
    list [c.caps cget -max-queries] [llength $asked] \
        [expr {[lmap a $asked { lindex $a 1 }] eq [lmap i {1 2 3 4} { caps_flood_ver $i }]}]
} -result {4 4 1}

test caps-flood-an-answer-releases-the-next {a result, an error and a timeout each free their slot for the oldest queued ver, one at a time} {*}$caps_common -body {
    # No session, so a request is on the offline clock; both are short.
    c.caps configure -query-timeout 50
    c iq configure -offline-timeout 50
    c.conn clear
    for {set i 1} {$i <= 10} {incr i} { caps_flood_presence $i }
    set out [llength [caps_flood_asked]]
    caps_flood_answer 1
    lappend out [llength [caps_flood_asked]] [expr {[lindex [caps_flood_asked] end 1] eq [caps_flood_ver 5]}]
    caps_flood_answer 2 error
    lappend out [llength [caps_flood_asked]] [expr {[lindex [caps_flood_asked] end 1] eq [caps_flood_ver 6]}]
    # 3, 4, 5 and 6 time out; 7 to 10 take their slots, and nothing is left.
    after 200 { set ::capsWaited 1 }
    vwait ::capsWaited
    lappend out [llength [caps_flood_asked]] [expr {[c.caps discoFor [caps_flood_ver 1]] ne ""}]
} -result {4 5 1 6 1 10 1}

test caps-flood-queue-is-bounded {past -max-queued waiting vers a stranger's newest are dropped, and a dropped ver presented again is asked} {*}$caps_common -body {
    c.caps configure -max-queued 10
    c.conn clear
    for {set i 1} {$i <= 100} {incr i} { caps_flood_presence $i }
    # Answer everything as it is asked: 4 in flight and 10 queued are all
    # that were kept, in the order they came.
    set n 0
    while {$n < [llength [caps_flood_asked]]} {
        set ver [lindex [caps_flood_asked] $n 1]
        for {set i 1} {[caps_flood_ver $i] ne $ver} {incr i} {}
        caps_flood_answer $i
        incr n
    }
    set kept [llength [caps_flood_asked]]
    set inOrder [expr {[lmap a [caps_flood_asked] { lindex $a 1 }] eq [lmap i [lrange {1 2 3 4 5 6 7 8 9 10 11 12 13 14} 0 end] { caps_flood_ver $i }]}]
    caps_flood_presence 50
    list $kept $inOrder [llength [caps_flood_asked]] [lindex [caps_flood_asked] end 0]
} -result {14 1 15 peer50@example.com/x}

test caps-flood-contacts-first {a roster contact's ver is asked before strangers queued earlier, takes a full queue's newest stranger's place, and a ver a stranger queued moves up when a contact names it} {*}$caps_common -body {
    c roster StoreItem [j item -jid friend@example.com -subscription both]
    c roster StoreItem [j item -jid mate@example.com -subscription to]
    c.caps configure -max-queued 4
    c.conn clear
    for {set i 1} {$i <= 8} {incr i} { caps_flood_presence $i }
    # In flight 1-4, queued 5-8 (full). The contact's 20 displaces 8; mate
    # names 6, queued for a stranger, which moves up behind 20.
    caps_flood_presence 20 friend@example.com/phone
    caps_flood_presence 6 mate@example.com/pc
    foreach i {1 2 3 4} { caps_flood_answer $i error }
    lmap a [lrange [caps_flood_asked] 4 end] { lindex $a 0 }
} -result {friend@example.com/phone mate@example.com/pc peer5@example.com/x peer7@example.com/x}

test caps-miss-is-remembered {a ver found missing is not looked up again, and stops being missing once its answer is stored} {*}$caps_common -body {
    set ver [caps_flood_ver 1]
    set first [caps_count_lookups { c.caps discoFor $ver }]
    set again [caps_count_lookups {
        c.caps discoFor $ver
        c.caps discoFor $ver
        c.caps callable peer1@example.com
    }]
    c.conn clear
    caps_flood_presence 1
    caps_flood_answer 1
    set after [caps_count_lookups { set d [c.caps discoFor $ver] }]
    list $first $again $after [dict get $d name]
} -result {1 0 0 X1}

test caps-flood-repeated-presence-costs-no-lookup {a flood that names the same unknown vers again reads the store once per ver} {*}$caps_common -body {
    c.caps configure -max-queued 0
    caps_count_lookups {
        foreach round {1 2 3} {
            for {set i 1} {$i <= 20} {incr i} { caps_flood_presence $i }
        }
    }
} -result 20

test caps-flood-cache-holds-the-newest {after a flood with every query answered, the cache holds the newest MaxCached vers, evicted one by one rather than emptied} {*}$caps_common -body {
    set ::tacky_caps::MaxCached 10
    try {
        c.conn clear
        set sizes {}
        for {set i 1} {$i <= 30} {incr i} { caps_flood_presence $i }
        for {set i 1} {$i <= 30} {incr i} {
            caps_flood_answer $i
            lappend sizes [expr {[llength [[c store] module_prefix [c account_id] caps]] / 2}]
        }
        set keys [dict keys [[c store] module_prefix [c account_id] caps]]
        list [lsort -unique [lrange $sizes 9 end]] \
            [expr {[lsort $keys] eq [lsort [lmap i {21 22 23 24 25 26 27 28 29 30} { caps_flood_ver $i }]]}] \
            [c.caps discoFor [caps_flood_ver 20]] [dict get [c.caps discoFor [caps_flood_ver 30]] name]
    } finally {
        set ::tacky_caps::MaxCached 500
    }
} -result {10 1 {} X30}

test caps-cache-evicts-least-recently-used {a ver read since it was stored outlives one stored after it but never read} {*}$caps_common -body {
    set ::tacky_caps::MaxCached 3
    try {
        foreach i {1 2 3} {
            caps_resolve [caps_flood_ver $i] [caps_flood_query $i]
        }
        c.caps discoFor [caps_flood_ver 1]
        caps_resolve [caps_flood_ver 4] [caps_flood_query 4]
        lmap i {1 2 3 4} { expr {[c.caps discoFor [caps_flood_ver $i]] ne ""} }
    } finally {
        set ::tacky_caps::MaxCached 500
    }
} -result {1 0 1 1}

test caps-cache-order-survives-a-restart {rows stored before the module started are evicted by when they were stored} {*}$caps_common -body {
    set ::tacky_caps::MaxCached 3
    try {
        set a [c account_id]
        set ops {}
        foreach {i stamp} {1 300 2 100 3 200} {
            lappend ops [::tacky::core::storage::op_module_put_text $a caps [caps_flood_ver $i] \
                [dict create node "" identities {} features "" stored $stamp]]
        }
        [c store] commit $ops
        caps_resolve [caps_flood_ver 4] [caps_flood_query 4]
        lmap i {1 2 3 4} { expr {[c.caps discoFor [caps_flood_ver $i]] ne ""} }
    } finally {
        set ::tacky_caps::MaxCached 500
    }
} -result {1 0 1 1}

test caps-flood-queue-goes-with-the-session {a disconnect drops what waits; queries in flight still end and nothing queued is asked after} {*}$caps_common -body {
    c.conn clear
    for {set i 1} {$i <= 10} {incr i} { caps_flood_presence $i }
    c.conn fire_disconnect gone
    foreach i {1 2 3 4} { caps_flood_answer $i }
    set n [llength [caps_flood_asked]]
    caps_flood_presence 7
    list $n [llength [caps_flood_asked]] [dict get [c.caps discoFor [caps_flood_ver 4]] name]
} -result {4 5 X4}

# -- room occupants: a fallback, never asked first -----------------------------
#
# Every presence reached caps, a room occupant's too, so joining a big room
# asked a disco#info of everyone in it whose client was new to us. Nothing
# reads an occupant's caps (presencemod keeps contacts only), so an occupant
# is only kept as someone to ask should a contact naming the same ver not
# answer.

# Present client X$i from occupant $nick of room@conference.example.com.
proc caps_occupant_presence {i nick} {
    c.conn feed [j presence -from room@conference.example.com/$nick {
        j c -ns http://jabber.org/protocol/caps -hash sha-1 \
            -node http://example.com -ver [caps_flood_ver $i]
        j x -ns http://jabber.org/protocol/muc#user {
            j item -affiliation none -role participant
        }
    }]
}

test caps-occupants-are-not-asked {a room's occupant presences with vers new to us ask nothing} {*}$caps_common -body {
    c.conn clear
    for {set i 1} {$i <= 20} {incr i} { caps_occupant_presence $i nick$i }
    llength [caps_flood_asked]
} -result {0}

test caps-occupant-is-the-fallback-for-a-contact {a contact's ver that its contact does not answer is asked of an occupant that named it earlier} {*}$caps_common -body {
    c.conn clear
    caps_occupant_presence 1 lurker
    caps_flood_presence 1 friend@example.com/phone
    caps_flood_answer 1 error
    lassign [lindex [caps_flood_asked] end] to _ id
    c.conn feed [j iq -type result -from $to -id $id { j #as-is [caps_flood_query 1] }]
    list [lmap a [caps_flood_asked] { lindex $a 0 }] \
        [expr {[c.caps discoFor [caps_flood_ver 1]] ne ""}]
} -result {{friend@example.com/phone room@conference.example.com/lurker} 1}

test caps-occupant-naming-a-ver-in-flight-is-kept-as-fallback {an occupant naming a ver already asked of a contact is asked when the contact refuses} {*}$caps_common -body {
    c.conn clear
    caps_flood_presence 2 friend@example.com/phone
    caps_occupant_presence 2 lurker
    caps_flood_answer 2 error
    lmap a [caps_flood_asked] { lindex $a 0 }
} -result {friend@example.com/phone room@conference.example.com/lurker}

test caps-occupant-fallbacks-are-bounded {the vers occupants named and no one was asked of are kept for at most MaxFallbackVers} {*}$caps_common -body {
    c.conn clear
    for {set i 1} {$i <= 300} {incr i} { caps_occupant_presence $i nick$i }
    list [llength [caps_flood_asked]] [c.caps FallbackOnlyVers]
} -result {0 256}

# -- an answer that is late, or never comes (issue #121) -----------------------

# $script on a stopped clock, the stream up, with friend@example.com and
# pal@example.com contacts of ours.
proc caps_slowly {script} {
    foreach j {friend pal} { c roster StoreItem [j item -jid $j@example.com -subscription both] }
    c iq live 1
    c.conn clear
    tacky::clock freeze
    try { uplevel 1 $script } finally { tacky::clock thaw -drop }
}
# Answer the $nth caps query with client X$i's disco#info.
proc caps_answer_nth {n i} {
    lassign [lindex [caps_flood_asked] $n] to _ id
    c.conn feed [j iq -type result -from $to -id $id { j #as-is [caps_flood_query $i] }]
}
proc caps_client_name {jid} {
    dict getdef [dict get [c presence resources -jid $jid@example.com] x client] name -
}

test caps-late-answer-is-taken {a disco#info answer that comes after its query timed out is taken when it hashes to the ver, for every contact naming it, and nothing is asked again; one that does not hash to it, or comes from another JID, is not} {*}$caps_common -body {
    caps_slowly {
        foreach i {1 2} { caps_flood_presence $i friend@example.com/x }
        caps_flood_presence 1 pal@example.com/x
        caps_flood_presence 3 pal@example.com/y
        tacky::clock advance 45000
        set asked [llength [caps_flood_asked]]
        set before [caps_client_name pal]
        # friend was asked for X1 and X2, then pal for X1, for X3 at once.
        lassign [lindex [caps_flood_asked] 0] _ _ id
        c.conn feed [j iq -type result -from mallory@example.com/x -id $id { j #as-is [caps_flood_query 1] }]
        set n [lsearch -index 1 [caps_flood_asked] [caps_flood_ver 3]]
        caps_answer_nth $n 4
        set wrong [list [caps_client_name pal] [c.caps discoFor [caps_flood_ver 3]]]
        c bus subscribe capslate <CapsResolved> {apply {{args} { lappend ::capsTold [dict get $args -jid] }}}
        set ::capsTold {}
        caps_flood_presence 1 friend@example.com/x
        caps_answer_nth 0 1
        c bus unsubscribe capslate
        set out [list $before $wrong [lsort -unique $::capsTold] [caps_client_name pal] [caps_client_name friend]]
        set n [llength [lsearch -all -index 1 [caps_flood_asked] [caps_flood_ver 1]]]
        tacky::clock advance 900000
        lappend out [expr {[llength [lsearch -all -index 1 [caps_flood_asked] [caps_flood_ver 1]]] == $n}]
    }
} -result {- {- {}} {friend@example.com/x pal@example.com/x} X1 X1 1}

test caps-late-answer-does-not-wait-for-ever {an answer later than the iq module's LATE_MS after the timeout is dropped, and so is one a query no one waits for any more would have had} {*}$caps_common -body {
    caps_slowly {
        caps_flood_presence 1 stranger@example.org/x
        tacky::clock advance [expr {20000 + 300000}]
        caps_answer_nth 0 1
        c.caps discoFor [caps_flood_ver 1]
    }
} -result {}

test caps-unanswered-contact-is-asked-again {a contact online who never answers is asked again after 30 s, 2 min and 10 min, then no more; an answer to any of them resolves the ver} {*}$caps_common -body {
    caps_slowly {
        set out {}
        caps_flood_presence 1 friend@example.com/x
        foreach ms {49000 2000 138000 2000 618000 2000 86400000} {
            tacky::clock advance $ms
            lappend out [llength [caps_flood_asked]]
        }
        caps_flood_presence 2 pal@example.com/x
        tacky::clock advance 51000
        caps_answer_nth end 2
        lappend out [caps_client_name pal]
        set n [llength [caps_flood_asked]]
        tacky::clock advance 86400000
        lappend out [expr {[llength [caps_flood_asked]] == $n}]
    }
} -result {1 2 2 3 3 4 4 X2 1}

test caps-still-asked-until-resolved-or-given-up {a device's features count as still asked for while its query is out or due again, not once answered, refused, or after the last try; a device with no caps is never asked} {*}$caps_common -body {
    caps_slowly {
        set still {c.caps StillAsked friend@example.com/x}
        c.conn feed [j presence -from friend@example.com/x]
        set out [list none [{*}$still]]
        caps_flood_presence 1 friend@example.com/x
        lappend out silent [{*}$still]
        # Out, due again after each pause, and given up after the last try.
        foreach ms {19000 2000 30000 21000 121000 21000 601000 21000} {
            tacky::clock advance $ms
            lappend out [{*}$still]
        }
        caps_flood_presence 2 friend@example.com/x
        lappend out answered [{*}$still]
        caps_answer_nth end 2
        lappend out [{*}$still]
        foreach {how hash} {refused sha-1 refused-of-itself sha-256} {
            c.conn feed [j presence -from friend@example.com/x {
                j c -ns http://jabber.org/protocol/caps -hash $hash -node n -ver v$how
            }]
            lappend out $how [{*}$still]
            c.conn feed [j iq -type error -from friend@example.com/x -id [xsearch [lindex [c.conn get_written] end] -get @id] {
                j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            lappend out [{*}$still]
        }
        set out
    }
} -result {none 0 silent 1 1 1 1 1 1 1 1 0 answered 1 0 refused 1 0 refused-of-itself 1 0}

test caps-asked-again-only-while-online-and-worth-it {a contact who went offline or names another ver, a stranger, a refusal, and a stream that ended are not asked again; a ver whose device left is asked of another contact naming it} {*}$caps_common -body {
    caps_slowly {
        set out {}
        caps_flood_presence 1 friend@example.com/x
        caps_flood_presence 1 pal@example.com/x
        tacky::clock advance 45000
        c.conn feed [j presence -from friend@example.com/x -type unavailable]
        c.conn clear
        tacky::clock advance 30000
        lappend out [lmap a [caps_flood_asked] { lindex $a 0 }]
        c.conn feed [j presence -from pal@example.com/x -type unavailable]
        c.conn clear
        tacky::clock advance 3600000
        lappend out [llength [caps_flood_asked]]
        caps_flood_presence 2 stranger@example.org/x
        caps_flood_presence 3 friend@example.com/x
        caps_flood_answer 3 error
        tacky::clock advance 3600000
        lappend out [llength [caps_flood_asked]]
        caps_flood_presence 4 friend@example.com/x
        tacky::clock advance 25000
        c.conn fire_disconnect gone
        c.conn clear
        tacky::clock advance 3600000
        lappend out [llength [caps_flood_asked]]
    }
} -result {pal@example.com/x 0 2 0}

test caps-a-big-silent-roster-costs-a-bounded-number-of-queries {three hundred contacts with clients of their own who never answer cost four queries at most in flight and at most four each} {*}$caps_common -body {
    caps_slowly {
        for {set i 1} {$i <= 300} {incr i} {
            c roster StoreItem [j item -jid peer$i@example.com -subscription both]
            caps_flood_presence $i
        }
        # A slot is a query's for its 20 s: four a turn.
        set most 0
        set last [llength [caps_flood_asked]]
        for {set t 0} {$t < 600} {incr t} {
            tacky::clock advance 20000
            set n [llength [caps_flood_asked]]
            set most [expr {max($most, $n - $last)}]
            set last $n
        }
        set per {}
        foreach a [caps_flood_asked] { dict incr per [lindex $a 0] }
        list [expr {$most <= 4}] [lindex [lsort -integer [dict values $per]] end] [llength [dict keys $per]]
    }
} -result {1 4 260}

test caps-a-slow-contact-is-asked-a-bounded-number-of-times {a contact whose every answer takes 55, 60 or 65 s, longer than a query waits and with a retry in flight when it comes, is resolved by the late answer and asked four times at most in two hours, whichever kind of <c/> it names} {*}$caps_common -body {
    set out {}
    caps_slowly {
        foreach lat {55 60 65} {
            foreach hash {sha-256 sha-1} {
                set jid friend@example.com/l$lat$hash
                set i [expr {$lat + ($hash eq "sha-1")}]
                c.conn clear
                c.conn feed [j presence -from $jid {
                    j c -ns http://jabber.org/protocol/caps -hash $hash -node http://example.com \
                        -ver [caps_flood_ver $i]
                }]
                set due {}
                set seen 0
                for {set t 0} {$t < 7200} {incr t} {
                    set ids [lmap s [c.conn get_written] {
                        if {[xsearch $s -get @to] ne $jid} continue
                        xsearch $s -get @id
                    }]
                    foreach id [lrange $ids $seen end] { lappend due [expr {$t + $lat}] $id }
                    set seen [llength $ids]
                    while {[llength $due] && [lindex $due 0] <= $t} {
                        set due [lassign $due _ id]
                        c.conn feed [j iq -type result -from $jid -id $id { j #as-is [caps_flood_query $i] }]
                    }
                    tacky::clock advance 1000
                }
                set client [dict get [c presence resources -jid friend@example.com] l$lat$hash client]
                lappend out [expr {$seen <= 4}] [expr {[dict getdef $client name ""] eq "X$i"}]
            }
        }
    }
    set out
} -result {1 1 1 1 1 1 1 1 1 1 1 1}

test caps-retries-do-not-hold-back-a-first-question {a contact who comes online while two hundred silent clients wait to be asked again is asked within one query's timeout} {*}$caps_common -body {
    caps_slowly {
        for {set i 100} {$i < 300} {incr i} {
            c roster StoreItem [j item -jid peer$i@example.com -subscription both]
            caps_flood_presence $i
        }
        tacky::clock advance 1100000
        lmap n {1001 1002 1003} {
            caps_flood_presence $n friend@example.com/x
            tacky::clock advance 20000
            set asked [expr {[lsearch -index 1 [caps_flood_asked] [caps_flood_ver $n]] >= 0}]
            tacky::clock advance 700000
            set asked
        }
    }
} -result {1 1 1}

test caps-more-slow-vers-than-are-kept-still-ask-a-bounded-number {past MaxSlow silent vers the ones not kept are asked once, and one that had its tries makes room without being asked anew} {*}$caps_common -body {
    set max $::tacky_caps::MaxSlow
    set ::tacky_caps::MaxSlow 5
    try {
        caps_slowly {
            for {set i 1} {$i <= 20} {incr i} {
                c roster StoreItem [j item -jid peer$i@example.com -subscription both]
                caps_flood_presence $i
            }
            for {set t 0} {$t < 200} {incr t} { tacky::clock advance 20000 }
            set per {}
            foreach a [caps_flood_asked] { dict incr per [lindex $a 0] }
            lsort -integer -decreasing [dict values $per]
        }
    } finally {
        set ::tacky_caps::MaxSlow $max
    }
} -result {4 4 4 4 4 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1}

test caps-unknown-hash-late-answer-and-asked-again {a contact's <c/> under a hash we do not do: its full JID is asked again when it does not answer, and a late answer is taken while it names the same ver only} {*}$caps_common -body {
    set ask {{} {
        lmap s [c.conn get_written] {
            if {[dict get $s tag] ne "iq" || [xsearch $s -get @to] ne "friend@example.com/x"} continue
            xsearch $s -get @id
        }
    }}
    caps_slowly {
        set out {}
        foreach ver {AAAA BBBB} {
            c.conn feed [j presence -from friend@example.com/x {
                j c -ns http://jabber.org/protocol/caps -hash sha-256 -node http://example.com -ver $ver
            }]
            tacky::clock advance 51000
            lappend out [llength [apply $ask]]
        }
        foreach {n ms} {0 0 2 171000} {
            tacky::clock advance $ms
            set ids [apply $ask]
            c.conn feed [j iq -type result -from friend@example.com/x -id [lindex $ids $n] {
                j #as-is [caps_flood_query $n]
            }]
            lappend out [caps_client_name friend]
        }
        tacky::clock advance 3600000
        lappend out [llength [apply $ask]]
    }
} -result {2 3 - X2 4}

# -- XEP-0390 Entity Capabilities 2.0, beside XEP-0115 (since 1.2.0) ---------

test caps2-own-presence-carries-both {our presence carries XEP-0115's <c/> and a caps 2.0 <c/> whose sha-256 and sha3-256 hash our own disco#info answer, which names urn:xmpp:caps} {*}$caps_common -body {
    set q [c.caps BuildQueryNode]
    set set [::tacky::caps2::parse [c presence ownStanza]]
    list [expr {"urn:xmpp:caps" in [xsearch $q feature -gather @var]}] \
        [dict keys $set] \
        [::tacky::caps2::verify $q sha-256 [dict get $set sha-256]] \
        [::tacky::caps2::verify $q sha3-256 [dict get $set sha3-256]] \
        [xsearch [c presence ownStanza] c -ns http://jabber.org/protocol/caps -get @hash] \
        [expr {[dict get [c.caps own] hashes] eq $set}]
} -result {1 {sha-256 sha3-256} 1 1 sha-1 1}

# The node string differs per run (the hash names our features), so the
# test above globs; this one pins the node by building it again.
test caps2-hash-node-is-the-hash-of-the-answer {the node answered is urn:xmpp:caps#sha-256.<the sha-256 of that very answer>} {*}$caps_common -body {
    set set [::tacky::caps2::parse [j presence { j #as-is [c.caps c2Node] }]]
    set n [::tacky::caps2::node sha-256 [dict get $set sha-256]]
    c.conn feed [j iq -type get -from peer@example.com/phone -id h2 {
        j query -ns http://jabber.org/protocol/disco#info -node $n
    }]
    expr {[xsearch [lindex [c.conn get_written] end] query -get @node] eq $n}
} -result 1

test caps2-feature-change-rehashes {a feature added changes both hashes and the old hash node is no longer answered} {*}$caps_common -body {
    set old [::tacky::caps2::parse [j presence { j #as-is [c.caps c2Node] }]]
    c.caps addFeature urn:example:new
    set new [::tacky::caps2::parse [j presence { j #as-is [c.caps c2Node] }]]
    c.conn feed [j iq -type get -from peer@example.com/phone -id h3 {
        j query -ns http://jabber.org/protocol/disco#info -node [::tacky::caps2::node sha-256 [dict get $old sha-256]]
    }]
    list [expr {$old ne $new}] [xsearch [lindex [c.conn get_written] end] -get @type]
} -result {1 error}

# XEP-0390 §4.5.1's simple example.
set ::caps2Simple {<query xmlns="http://jabber.org/protocol/disco#info">
  <identity category="client" name="BombusMod" type="mobile"/>
  <feature var="http://jabber.org/protocol/si"/>
  <feature var="http://jabber.org/protocol/bytestreams"/>
  <feature var="http://jabber.org/protocol/chatstates"/>
  <feature var="http://jabber.org/protocol/disco#info"/>
  <feature var="http://jabber.org/protocol/disco#items"/>
  <feature var="urn:xmpp:ping"/>
  <feature var="jabber:iq:time"/>
  <feature var="jabber:iq:privacy"/>
  <feature var="jabber:iq:version"/>
  <feature var="http://jabber.org/protocol/rosterx"/>
  <feature var="urn:xmpp:time"/>
  <feature var="jabber:x:oob"/>
  <feature var="http://jabber.org/protocol/ibb"/>
  <feature var="http://jabber.org/protocol/si/profile/file-transfer"/>
  <feature var="urn:xmpp:receipts"/>
  <feature var="jabber:iq:roster"/>
  <feature var="jabber:iq:last"/>
</query>}

# Present a caps 2.0 hash set (and optionally a XEP-0115 ver) from
# peer@example.com/x; returns the disco#info asked, "" for none.
proc caps2_present {hashset {legacy ""}} {
    c.conn clear
    c.conn feed [j presence -from peer@example.com/x {
        if {$legacy ne ""} {
            j c -ns http://jabber.org/protocol/caps -hash sha-1 -node http://example.com -ver $legacy
        }
        j #as-is [::tacky::caps2::element $hashset]
    }]
    lindex [lmap s [c.conn get_written] {
        if {![llength [xsearch $s query -ns http://jabber.org/protocol/disco#info]]} continue
        set s
    }] end
}

proc caps2_answer {req queryNode} {
    c.conn feed [j iq -type result -from [xsearch $req -get @to] -id [xsearch $req -get @id] {
        j #as-is $queryNode
    }]
}

test caps2-peer-hash-asked-verified-cached {a peer's caps 2.0 hash is asked at its hash node (before its XEP-0115 ver), verified and cached; its presence names it} {*}$caps_common -body {
    set q [::tacky::core::xml::parse $::caps2Simple]
    set set [::tacky::caps2::hashset $q]
    set req [caps2_present $set [c.caps HashDiscoQuery $q]]
    set asked [xsearch $req query -get @node]
    caps2_answer $req $q
    set key sha-256.[dict get $set sha-256]
    list [expr {$asked eq [::tacky::caps2::node sha-256 [dict get $set sha-256]]}] \
        [dict get [c.caps discoFor $key] name] \
        [dict get [dict get [c presence resources -jid peer@example.com] x] client_form] \
        [dict get [dict get [dict get [c presence resources -jid peer@example.com] x] client] ver]
} -result [list 1 BombusMod mobile sha-256.kzBZbkqJ3ADrj7v08reD1qcWUwNGHaidNUgD7nHpiw8=]


test caps2-forged-answer-not-cached {an answer that does not hash to the caps 2.0 hash asked is not cached} {*}$caps_common -body {
    set q [::tacky::core::xml::parse $::caps2Simple]
    set set [::tacky::caps2::hashset $q]
    set req [caps2_present $set]
    caps2_answer $req [j query -ns http://jabber.org/protocol/disco#info {
        j identity -category client -type pc -name Forged
        j feature -var urn:xmpp:jingle:1
    }]
    c.caps discoFor sha-256.[dict get $set sha-256]
} -result {}

test caps2-only-sha3-is-taken {a peer offering sha3-256 alone is asked at its sha3-256 node} {*}$caps_common -body {
    set q [::tacky::core::xml::parse $::caps2Simple]
    set set [dict remove [::tacky::caps2::hashset $q] sha-256]
    set req [caps2_present $set]
    caps2_answer $req $q
    list [xsearch $req query -get @node] [dict get [c.caps discoFor sha3-256.[dict get $set sha3-256]] name]
} -result {urn:xmpp:caps#sha3-256.79mdYAfU9rEdTOcWDO7UEAt6E56SUzk/g6TnqUeuD9Q= BombusMod}

test caps2-sha1-and-junk-fall-back-to-xep-0115 {a caps 2.0 set with only sha-1 or a value that is no base64 is ignored, XEP-0115's ver is asked instead} {*}$caps_common -body {
    set q [::tacky::core::xml::parse $::caps2Simple]
    set ver [c.caps HashDiscoQuery $q]
    set r1 [caps2_present {sha-1 abcdefghijklmnopqrstuvwxyz0=} $ver]
    set r2 [caps2_present {sha-256 {a#b c}}]
    list [expr {[xsearch $r1 query -get @node] eq "http://example.com#$ver"}] $r2
} -result {1 {}}

test caps2-cached-hash-asks-nothing {a second presence naming a cached caps 2.0 hash asks nothing} {*}$caps_common -body {
    set q [::tacky::core::xml::parse $::caps2Simple]
    set set [::tacky::caps2::hashset $q]
    caps2_answer [caps2_present $set] $q
    caps2_present $set
} -result {}


# -- a contact who is a bot (since 1.2.0-beta5) --------------------------------

test caps-bot-from-a-disco-answer-of-anyone {a client/bot identity in a disco#info answer the host asked makes any bare JID a bot (a stranger's too), told once on the bus; client/pc makes it a person again} {*}$caps_common -body {
    set ::told {}
    c bus subscribe ::bot_probe caps:<Bot> [list apply {{args} { lappend ::told [dict get $args -jid] }}]
    set bot {{category client type bot name Echo}}
    c bus publish disco:<Info> -jid echo@bots.example/x -node "" -identities $bot
    set a [c.caps bot echo@bots.example]
    c bus publish disco:<Info> -jid echo@bots.example -node "" -identities $bot
    c bus publish disco:<Info> -jid echo@bots.example -node "" \
        -identities {{category client type pc name Echo}}
    c bus unsubscribe ::bot_probe
    list $a [c.caps bot echo@bots.example] $::told
} -result {1 0 {echo@bots.example echo@bots.example}}

test caps-bot-only-a-client-identity-decides {a node's answer, an account identity, our own account and a server say nothing about anyone being a bot} {*}$caps_common -body {
    set bot {{category client type bot name Echo}}
    c bus publish disco:<Info> -jid a@example.com -node commands -identities $bot
    c bus publish disco:<Info> -jid b@example.com -node "" \
        -identities {{category account type registered name ""}}
    c bus publish disco:<Info> -jid [jid bare [c cget -jid]] -node "" -identities $bot
    c bus publish disco:<Info> -jid gw.example.com -node "" -identities $bot
    list [c.caps bot a@example.com] [c.caps bot b@example.com] \
        [c.caps bot [jid bare [c cget -jid]]] [c.caps bot gw.example.com] \
        [[c store] module_prefix [c account_id] caps_bot]
} -result {0 0 0 0 {}}
