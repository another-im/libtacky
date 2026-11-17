# Unit tests for XEP-0507 Jingle Content Category on calls (calls.tcl
# set_screen_share, HandleDescriptionInfo, NotePeerCategory, over
# modules/jinglecategory.tcl): our video contents marked slides or speaker
# in a description-info, the peer's categories read from its
# session-initiate and its description-info into CallRow.category and
# <ScreenShare>, and what is refused. Runs against tacky::mockrtc.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::callshelpers
package require tacky::mockrtc

set cat_env [tacky_env -mock conn -capture-emit 1 -backend-client {
    -host test.example.com -port 5222
    -username user -password pass -resource res
    -owner ::tacky
} -bound-jid user@test.example.com/res -extra-setup {mockrtc::reset}]

set CAT_PEER peer@example.com/phone
set NS_CAT urn:xmpp:jingle:apps:category:0
set NS_RTP urn:xmpp:jingle:apps:rtp:1

mockrtc::install

# The peer's session-initiate: audio, and video unless $video is 0, the
# video's description carrying the categories $cats.
proc cat_initiate {sid {video 1} {cats {}}} {
    j iq -type set -from $::CAT_PEER -to user@test.example.com -id si1 {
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
                        foreach n $cats { j category -ns $::NS_CAT -name $n }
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

proc cat_extdisco {} {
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
proc cat_callee {sid {video 1} {cats {}}} {
    c.conn feed [calls_jmi_in propose $sid $::CAT_PEER]
    c.calls accept -sid $sid
    c.conn feed [cat_initiate $sid $video $cats]
    cat_extdisco
    c.conn clear
    set ::_emitted {}
}

# The peer's description-info of the video content with categories $cats
# (and $extra more children in the description).
proc cat_description_info {sid cats {extra {}} {from ""}} {
    if {$from eq ""} { set from $::CAT_PEER }
    j iq -type set -from $from -to user@test.example.com -id di1 {
        j jingle -ns urn:xmpp:jingle:1 -action description-info -sid $sid {
            j content -creator initiator -name video {
                j description -ns $::NS_RTP -media video {
                    foreach n $cats { j category -ns $::NS_CAT -name $n }
                    foreach e $extra { j #as-is $e }
                }
            }
        }
    }
}

proc cat_row {sid} {
    foreach r [c.calls list] { if {[dict get $r sid] eq $sid} { return $r } }
    return ""
}
proc cat_screen_events {} {
    lmap e [calls_events] { if {[lindex $e 0] ne "<ScreenShare>"} continue; set e }
}
proc cat_error {stanza} {
    list [xsearch $stanza -get @type] [xsearch $stanza error * -ns urn:xmpp:jingle:errors:1 -get tag]
}

test category-screen-share-marks-the-video-content-slides \
    {set_screen_share 1 sends a description-info naming the video content, its RTP video description carrying <category name='slides'/>, and tells <ScreenShare> for us; 0 sends speaker} \
    {*}$cat_env -body {
        cat_callee tk-c1
        c.calls set_screen_share -sid tk-c1 -enabled 1
        set j1 [xsearch [calls_last_iq] jingle -ns urn:xmpp:jingle:1 -get node]
        c.calls set_screen_share -sid tk-c1 -enabled 0
        set j2 [xsearch [calls_last_iq] jingle -ns urn:xmpp:jingle:1 -get node]
        list [xsearch $j1 -get @action] [xsearch $j1 content -get @name] [xsearch $j1 content -get @creator] \
            [xsearch $j1 content description -ns $NS_RTP -get @media] \
            [xsearch $j1 content description -ns $NS_RTP category -ns $NS_CAT -gather @name] \
            [xsearch $j2 content description -ns $NS_RTP category -ns $NS_CAT -gather @name] \
            [xsearch [calls_last_iq] -get @to] [cat_screen_events]
    } -result [list description-info video initiator video slides speaker $CAT_PEER \
        [list {<ScreenShare> -sid tk-c1 -jid user@test.example.com -enabled 1} \
              {<ScreenShare> -sid tk-c1 -jid user@test.example.com -enabled 0}]]

test category-the-same-state-twice-sends-nothing \
    {set_screen_share to what the call already shares sends no second description-info and tells nothing} \
    {*}$cat_env -body {
        cat_callee tk-c2
        c.calls set_screen_share -sid tk-c2 -enabled 1
        set n [llength [c.conn get_written]]
        c.calls set_screen_share -sid tk-c2 -enabled 1
        list [expr {[llength [c.conn get_written]] - $n}] [llength [cat_screen_events]]
    } -result {0 1}

test category-a-call-without-video-or-session-is-refused \
    {set_screen_share on an audio call is an error naming it, and on an unknown call too; nothing is sent} \
    {*}$cat_env -body {
        cat_callee tk-c3 0
        set c1 [catch {c.calls set_screen_share -sid tk-c3 -enabled 1} e1]
        set c2 [catch {c.calls set_screen_share -sid tk-nosuch -enabled 1} e2]
        list $c1 $e1 $c2 $e2 [llength [c.conn get_written]] [dict exists [cat_row tk-c3] category]
    } -result {1 {set_screen_share: call tk-c3 has no video} 1 {set_screen_share: no such call tk-nosuch} 0 0}

test category-the-peers-description-info-is-the-calls-category \
    {the peer's description-info with slides is acked, CallRow.category screen and <ScreenShare> for the peer; speaker after is camera again} \
    {*}$cat_env -body {
        cat_callee tk-c4
        set before [dict get [cat_row tk-c4] category]
        c.conn feed [cat_description_info tk-c4 {slides alt}]
        set ack [xsearch [calls_last_written] -get @type]
        set during [dict get [cat_row tk-c4] category]
        c.conn feed [cat_description_info tk-c4 speaker]
        list $before $ack $during [dict get [cat_row tk-c4] category] [cat_screen_events]
    } -result {camera result screen camera {{<ScreenShare> -sid tk-c4 -jid peer@example.com -enabled 1} {<ScreenShare> -sid tk-c4 -jid peer@example.com -enabled 0}}}

test category-a-description-info-with-more-than-categories-is-unsupported \
    {a description-info carrying anything but categories (a payload-type), or no category, is unsupported-info as before and changes nothing} \
    {*}$cat_env -body {
        cat_callee tk-c5
        c.conn feed [cat_description_info tk-c5 slides [list [j payload-type -id 96 -name VP8 -clockrate 90000]]]
        set e1 [cat_error [calls_last_written]]
        c.conn feed [cat_description_info tk-c5 {}]
        set e2 [cat_error [calls_last_written]]
        list $e1 $e2 [dict get [cat_row tk-c5] category] [cat_screen_events]
    } -result {{error unsupported-info} {error unsupported-info} camera {}}

test category-a-strangers-description-info-is-unknown-session \
    {a description-info from anyone but the call's peer is refused before it is read} \
    {*}$cat_env -body {
        cat_callee tk-c6
        c.conn feed [cat_description_info tk-c6 slides {} stranger@example.com/x]
        list [cat_error [calls_last_written]] [dict get [cat_row tk-c6] category] [cat_screen_events]
    } -result {{error unknown-session} camera {}}

test category-a-strangers-initiate-for-our-call-changes-nothing \
    {a session-initiate naming our call's sid from someone else, refused unknown-session, neither sets the call's category nor its focus (audit 2026-11-02 W3-4)} \
    {*}$cat_env -body {
        cat_callee tk-c8
        set st [cat_initiate tk-c8 1 slides]
        dict set st attrs from stranger@example.com/x
        set jn [lindex [dict get $st children] 0]
        dict lappend jn children [j conference-info -ns urn:xmpp:coin:1 -isfocus true]
        dict set st children [list $jn]
        c.conn feed $st
        list [cat_error [calls_last_written]] [dict get [cat_row tk-c8] category] \
            [cat_screen_events] [dict get [c.calls conference_info -sid tk-c8] focus] \
            [lmap e [calls_events] { if {[lindex $e 0] ne "<ConferenceInfo>"} continue; set e }]
    } -result {{error unknown-session} camera {} 0 {}}

test category-the-peers-initiate-names-its-screen \
    {a session-initiate whose video description carries slides (XEP-0507's example's first content) starts the call with CallRow.category screen} \
    {*}$cat_env -body {
        c.conn feed [calls_jmi_in propose tk-c7 $::CAT_PEER]
        c.calls accept -sid tk-c7
        c.conn feed [cat_initiate tk-c7 1 {slides alt}]
        list [dict get [cat_row tk-c7] category] \
            [lsearch -inline [cat_screen_events] {*tk-c7*}]
    } -result {screen {<ScreenShare> -sid tk-c7 -jid peer@example.com -enabled 1}}

test category-the-backend-is-handed-the-peers-categories-as-a-content-line \
    {the SDP the backend is given for a peer's session-initiate whose video carries slides holds RFC 4796's a=content:slides,alt in the video section and nowhere else} \
    {*}$cat_env -body {
        c.conn feed [calls_jmi_in propose tk-c9 $::CAT_PEER]
        c.calls accept -sid tk-c9
        c.conn feed [cat_initiate tk-c9 1 {slides alt}]
        cat_extdisco
        set sdp ""
        foreach args [mockrtc::calls set-remote-description] {
            set sdp [dict get [lrange $args 1 end] -sdp]
        }
        set video [string range $sdp [string first "m=video" $sdp] end]
        list [regexp -all -inline {a=content:[^\r\n]*} $video] [regexp -all {a=content:} $sdp]
    } -result {a=content:slides,alt 1}
