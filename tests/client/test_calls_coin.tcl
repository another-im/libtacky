# Unit tests for XEP-0298 Coin on calls (mixer.tcl OnFocus, OnConferenceIq,
# MergeConference, conference_info, over calls/coin.tcl): a peer saying
# it mixes the call, its RFC 4575 documents (the XEP's own example) taken
# only from it and merged by version and state, and what conference_info
# and <ConferenceInfo> say. Runs against tacky::mockrtc.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc
package require tacky::core::wire

set coin_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {mockrtc::reset}]

set COIN_PEER peer@example.com/phone
set NS_COINX urn:xmpp:jingle:apps:category:0
set NS_RTP urn:xmpp:jingle:apps:rtp:1

mockrtc::install

# The peer's session-initiate: audio, and video unless $video is 0, the
# video's description carrying the categories $cats.
proc coin_initiate {sid {video 1} {cats {}}} {
    j iq -type set -from $::COIN_PEER -to user@test.example.com -id si1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-initiate -sid $sid {
            j content -creator initiator -name audio -senders both {
                j description -ns $::NS_RTP -media audio {
                    j payload-type -id 111 -name opus -clockrate 48000 -channels 2
                }
                j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyzxyzxyzxyz {
                    j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA:BB
                }
            }
            if {$video} {
                j content -creator initiator -name video -senders both {
                    j description -ns $::NS_RTP -media video {
                        foreach n $cats { j category -ns $::NS_COINX -name $n }
                        j payload-type -id 96 -name VP8 -clockrate 90000
                    }
                    j transport -ns urn:xmpp:jingle:transports:ice-udp:1 -ufrag abc -pwd xyzxyzxyzxyz {
                        j fingerprint -ns urn:xmpp:jingle:apps:dtls:0 -hash sha-256 -setup actpass -body AA:BB
                    }
                }
            }
        }
    }
}

proc coin_extdisco {} {
    set id ""
    foreach w [c.conn get_written] {
        if {[dict get $w tag] ne "iq"} continue
        set child [lindex [dict get $w children] 0]
        if {$child ne "" && [dict get $child tag] eq "services"} { set id [xsearch $w -get @id] }
    }
    if {$id eq ""} return
    c.conn feed [j iq -type result -from test.example.com -to user@test.example.com -id $id {
        j services -ns urn:xmpp:extdisco:2
    }]
}

# A call we answered: the peer proposes, we accept, its initiate lands.
proc coin_callee {sid {video 1} {cats {}}} {
    c.conn feed [calls_jmi_in propose $sid $::COIN_PEER]
    c.calls accept -sid $sid
    c.conn feed [coin_initiate $sid $video $cats]
    coin_extdisco
    c.conn clear
    set ::_emitted {}
}

proc coin_error {stanza} {
    list [xsearch $stanza -get @type] [xsearch $stanza error * -ns urn:xmpp:jingle:errors:1 -get tag]
}

set NS_COIN urn:xmpp:coin:1
set NS_CI urn:ietf:params:xml:ns:conference-info

# The XEP's conference-info document (its comments out), in an IQ set from
# the peer, the <jingle sid/> naming $sid when it is not "", the version
# and state as given.
proc coin_doc {sid {version 1} {state full} {users ""} {from ""}} {
    if {$from eq ""} { set from $::COIN_PEER }
    if {$users eq ""} {
        set users {
       <user entity="xmpp:romeo@montague.lit" state="full">
         <display-text>Romeo</display-text>
         <endpoint entity="xmpp:romeo@montague.lit/orchard">
           <display-text>Romeo's smartphone</display-text>
           <status>disconnected</status>
           <disconnection-info><when>2011-01-31T20:00:00Z</when><reason>poisoned</reason></disconnection-info>
           <media id="1"><display-text>main audio</display-text><type>audio</type><src-id>432424</src-id></media>
         </endpoint>
       </user>
       <user entity="xmpp:juliet@capulet.lit" state="full">
         <display-text>Juliet</display-text>
         <endpoint entity="juliet@capulet.lit/balcony">
           <display-text>Juliet's netbook</display-text>
           <status>connected</status>
           <media id="1"><type>audio</type><src-id>2124</src-id></media>
         </endpoint>
       </user>
       <user entity="sip:alice@example.com" state="full">
         <display-text>Alice</display-text>
         <endpoint entity="sip:4kfk4j392jsu@example.com;grid=433kj4j3u">
           <status>connected</status>
           <media id="1"><type>audio</type><src-id>534232</src-id></media>
         </endpoint>
       </user>}
    }
    set j [expr {$sid eq "" ? "" : "<jingle xmlns='urn:xmpp:jingle:1' sid='$sid'/>"}]
    set xml "<iq xmlns='jabber:client' from='$from' id='zid615d9' to='user@test.example.com/res' type='set'>$j<conference-info xmlns='urn:ietf:params:xml:ns:conference-info' entity='xmpp:romeo@monague.lit/orchard' state='$state' version='$version'><conference-description><subject>Ending a relationship</subject></conference-description><conference-state><user-count>3</user-count></conference-state><users>$users</users></conference-info></iq>"
    ::tacky::core::xml::parse $xml
}

proc coin_focus_info {sid on} {
    j iq -type set -from $::COIN_PEER -to user@test.example.com -id fi1 {
        j jingle -ns urn:xmpp:jingle:1 -action session-info -sid $sid {
            j conference-info -ns $::NS_COIN -isfocus [expr {$on ? "true" : "false"}]
        }
    }
}

proc coin_events {} {
    lmap e [calls_events] { if {[lindex $e 0] ne "<ConferenceInfo>"} continue; set e }
}
proc coin_users {sid} {
    lmap u [dict get [c.calls conference_info -sid $sid] users] {
        list [dict get $u entity] [dict get $u display] \
            [lmap ep [dict get $u endpoints] { dict get $ep status }]
    }
}

test coin-the-xeps-document-is-the-calls-conference \
    {the XEP's conference-info IQ from the call's peer is acked, and conference_info answers its subject, version, user count and three users with their endpoints; <ConferenceInfo> tells it} \
    {*}$coin_env -body {
        coin_callee tk-k1
        c.conn feed [coin_doc tk-k1]
        set ack [xsearch [calls_last_written] -get @type]
        set i [c.calls conference_info -sid tk-k1]
        list $ack [dict get $i focus] [dict get $i subject] [dict get $i version] [dict get $i user_count] \
            [coin_users tk-k1] [llength [coin_events]] \
            [dict get [lindex [dict get [lindex [dict get $i users] 0] endpoints] 0] media]
    } -result {result 0 {Ending a relationship} 1 3 {{xmpp:romeo@montague.lit Romeo disconnected} {xmpp:juliet@capulet.lit Juliet connected} {sip:alice@example.com Alice connected}} 1 {{id 1 type audio display {main audio} status {}}}}

test coin-a-peer-says-it-mixes-in-a-session-info \
    {a session-info carrying only <conference-info xmlns='urn:xmpp:coin:1' isfocus='true'/> is acked and makes focus true, told; false makes it false again} \
    {*}$coin_env -body {
        coin_callee tk-k2
        c.conn feed [coin_focus_info tk-k2 1]
        set ack [xsearch [calls_last_written] -get @type]
        set f1 [dict get [c.calls conference_info -sid tk-k2] focus]
        c.conn feed [coin_focus_info tk-k2 0]
        list $ack $f1 [dict get [c.calls conference_info -sid tk-k2] focus] [llength [coin_events]]
    } -result {result 1 0 2}

test coin-a-document-without-jingle-names-the-peers-one-call \
    {a conference-info IQ with no <jingle sid/> from the peer of one call is that call's} \
    {*}$coin_env -body {
        coin_callee tk-k3
        c.conn feed [coin_doc ""]
        list [xsearch [calls_last_written] -get @type] [llength [coin_users tk-k3]]
    } -result {result 3}

test coin-a-strangers-document-is-refused \
    {a conference-info IQ from anyone but the call's peer, naming its sid or not, is unknown-session and changes nothing} \
    {*}$coin_env -body {
        coin_callee tk-k4
        c.conn feed [coin_doc tk-k4 1 full "" mallory@evil.example/x]
        set e1 [coin_error [calls_last_written]]
        c.conn feed [coin_doc "" 1 full "" mallory@evil.example/x]
        list $e1 [coin_error [calls_last_written]] [coin_users tk-k4] [coin_events]
    } -result {{error unknown-session} {error unknown-session} {} {}}

test coin-older-versions-are-ignored-and-partial-ones-merge \
    {after version 2, a version 1 changes nothing; a partial version 3 deletes Alice, marks Juliet's endpoint disconnected and adds Bob, the rest kept} \
    {*}$coin_env -body {
        coin_callee tk-k5
        c.conn feed [coin_doc tk-k5 2]
        c.conn feed [coin_doc tk-k5 1 full {<user entity="xmpp:x@y" state="full"/>}]
        set after1 [llength [coin_users tk-k5]]
        c.conn feed [coin_doc tk-k5 3 partial {
            <user entity="sip:alice@example.com" state="deleted"/>
            <user entity="xmpp:juliet@capulet.lit" state="partial">
              <endpoint entity="juliet@capulet.lit/balcony"><status>disconnected</status></endpoint>
            </user>
            <user entity="xmpp:bob@example.com" state="full"><display-text>Bob</display-text></user>}]
        list $after1 [coin_users tk-k5] [dict get [c.calls conference_info -sid tk-k5] version] [llength [coin_events]]
    } -result {3 {{xmpp:romeo@montague.lit Romeo disconnected} {xmpp:juliet@capulet.lit Juliet disconnected} {xmpp:bob@example.com Bob {}}} 3 2}

test coin-partial-documents-do-not-grow-the-conference-past-its-bound \
    {partial documents adding new users each time (and endpoints to one user) keep the conference at coin::MaxUsers users and coin::MaxEndpoints endpoints a user, as one document is (audit 2026-11-02 W3-6)} \
    {*}$coin_env -body {
        coin_callee tk-k9
        c.conn feed [coin_doc tk-k9 1 full {<user entity="xmpp:u0@x" state="full"/>}]
        for {set v 2} {$v < 6} {incr v} {
            set users ""
            for {set i 0} {$i < 200} {incr i} {
                append users "<user entity='xmpp:u$v-$i@x' state='full'/>"
            }
            set eps ""
            for {set i 0} {$i < 16} {incr i} { append eps "<endpoint entity='xmpp:u0@x/$v-$i'/>" }
            append users "<user entity='xmpp:u0@x' state='partial'>$eps</user>"
            c.conn feed [coin_doc tk-k9 $v partial $users]
        }
        set u [dict get [c.calls conference_info -sid tk-k9] users]
        list [llength $u] [llength [dict get [lindex $u 0] endpoints]] [dict get [lindex $u 0] entity]
    } -result [list $::coin::MaxUsers $::coin::MaxEndpoints xmpp:u0@x]

test coin-users-whose-entity-is-no-call-uri-are-dropped \
    {a document's users whose entity is no xmpp:, sip:, sips: or tel: URI (https:, a bare JID, an empty rest, a scheme alone, an xmpp: URI naming no valid JID) are dropped, the others kept in order} \
    {*}$coin_env -body {
        coin_callee tk-k10
        c.conn feed [coin_doc tk-k10 1 full {
            <user entity="https://evil.example/phish" state="full"><display-text>Click</display-text></user>
            <user entity="xmpp:romeo@montague.lit" state="full"/>
            <user entity="romeo@montague.lit" state="full"/>
            <user entity="sip:" state="full"/>
            <user entity="tel:+1-201-555-0123" state="full"/>
            <user entity="xmpp:" state="full"/>
            <user entity="xmpp:a b@x" state="full"/>
            <user entity="SIPS:bob@example.com" state="full"/>
            <user entity="javascript:alert(1)" state="full"/>
            <user state="full"/>}]
        list [xsearch [calls_last_written] -get @type] [lmap u [coin_users tk-k10] { lindex $u 0 }]
    } -result {result {xmpp:romeo@montague.lit tel:+1-201-555-0123 SIPS:bob@example.com}}

test coin-dropped-users-do-not-count-against-the-bound \
    {coin::MaxUsers users with bad entities ahead of good ones leave room for the good ones} \
    {*}$coin_env -body {
        set users ""
        for {set i 0} {$i < $::coin::MaxUsers} {incr i} { append users "<user entity='mailto:u$i@x'/>" }
        append users "<user entity='xmpp:ok@x'/>"
        lmap u [dict get [coin::parse_info [coin_doc "" 1 full $users]] users] { dict get $u entity }
    } -result {xmpp:ok@x}

test coin-a-deleted-document-empties-the-conference \
    {a document of state deleted leaves no users} \
    {*}$coin_env -body {
        coin_callee tk-k6
        c.conn feed [coin_doc tk-k6 1]
        c.conn feed [coin_doc tk-k6 2 deleted {}]
        coin_users tk-k6
    } -result {}

test coin-conference-info-of-a-plain-call-and-an-unknown-one \
    {a call whose peer never said anything answers focus false and no users; an unknown sid is an error} \
    {*}$coin_env -body {
        coin_callee tk-k7
        set i [c.calls conference_info -sid tk-k7]
        list $i [catch {c.calls conference_info -sid tk-none} e] $e
    } -result {{focus 0 users {}} 1 {conference_info: no such call tk-none}}

test coin-we-advertise-coin \
    {our disco features name urn:xmpp:coin:1} \
    {*}$coin_env -body {
        expr {"urn:xmpp:coin:1" in [dict get [c caps own] features]}
    } -result 1

test coin-the-wire-types-the-conference \
    {conference_info as tacky::core::wire serialises it: focus a boolean, version and user_count numbers, users an array} \
    {*}$coin_env -body {
        coin_callee tk-k8
        c.conn feed [coin_doc tk-k8]
        set j [::tacky::core::wire::jsonify convert calls/conference_info [c.calls conference_info -sid tk-k8] string]
        list [string match {*"focus":false*} $j] [string match {*"version":1,*} $j] \
            [string match {*"user_count":3*} $j] [string match {*"users":\[\{*} $j]
    } -result {1 1 1 1}

proc coin_log_capture {record} { lappend ::coin_log [dict get $record -text] }

test coin-a-document-of-many-bad-users-is-scanned-to-a-bound-and-logged-once \
    {R13-XEP-12: past coin::MaxScan users nothing more of a document is read (a good user after 2000 bad ones is not kept), and what was dropped is one log line, not one a user} \
    {*}$coin_env -body {
        set users ""
        for {set i 0} {$i < 2000} {incr i} { append users "<user entity='mailto:u$i@x'/>" }
        append users "<user entity='xmpp:ok@x'/>"
        set ::coin_log {}
        set saved [list [jlog cget -logproc] [jlog cget -defaultlevel]]
        jlog configure -logproc coin_log_capture -defaultlevel debug
        set info [coin::parse_info [coin_doc "" 1 full $users]]
        jlog configure -logproc [lindex $saved 0] -defaultlevel [lindex $saved 1]
        set lines [lsearch -all -inline $::coin_log {coin: *}]
        list [dict get $info users] [llength $lines] \
            [string match "coin: $::coin::MaxScan conference user*" [lindex $lines 0]]
    } -result {{} 1 1}

test coin-a-user-uri-with-a-control-character-is-dropped \
    {a sip: or tel: entity with a CR, LF or other control character in its rest is no call URI} \
    {*}$coin_env -body {
        list [coin::user_uri "sip:alice@example.com"] [coin::user_uri "sip:alice@example.com\r\nBob"] \
            [coin::user_uri "tel:+1\n555"] [coin::user_uri "sip:a\x01b@x"]
    } -result {1 0 0 0}

test coin-a-partial-document-first-is-the-conference \
    {a partial document with nothing before it stands as the conference, its deleted users left out; so does a full one's} \
    {*}$coin_env -body {
        coin_callee tk-k11
        c.conn feed [coin_doc tk-k11 1 partial {<user entity="xmpp:a@x" state="full"/><user entity="xmpp:b@x" state="deleted"/>}]
        set out [list [lmap u [coin_users tk-k11] { lindex $u 0 }]]
        c.conn feed [coin_doc tk-k11 2 full {<user entity="xmpp:c@x" state="deleted"/><user entity="xmpp:d@x" state="full"/>}]
        lappend out [lmap u [coin_users tk-k11] { lindex $u 0 }]
    } -result {xmpp:a@x xmpp:d@x}

test coin-the-same-focus-again-is-told-to-nobody \
    {the peer saying again that it mixes the call is acked and tells the host nothing} \
    {*}$coin_env -body {
        coin_callee tk-k13
        c.conn feed [coin_focus_info tk-k13 1]
        c.conn feed [coin_focus_info tk-k13 1]
        list [xsearch [calls_last_written] -get @type] [llength [coin_events]]
    } -result {result 1}

test coin-a-partial-user-takes-a-new-name \
    {a partial user's display text replaces the one there was; one without keeps it} \
    {*}$coin_env -body {
        coin_callee tk-k12
        c.conn feed [coin_doc tk-k12 1 full {<user entity="xmpp:a@x" state="full"><display-text>Ann</display-text></user>}]
        c.conn feed [coin_doc tk-k12 2 partial {<user entity="xmpp:a@x" state="partial"><display-text>Anna</display-text></user>}]
        set out [list [coin_users tk-k12]]
        c.conn feed [coin_doc tk-k12 3 partial {<user entity="xmpp:a@x" state="partial"/>}]
        lappend out [coin_users tk-k12]
    } -result {{{xmpp:a@x Anna {}}} {{xmpp:a@x Anna {}}}}
