# What the device takes from a Matrix gateway and what it does not
# (tacky/xmpp/modules/matrix.tcl, megolm-0 §10), rule by rule, on
# matrix_fixture.tcl: the branches no other suite enters.
# protocols: olm omemo
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixfixture

set ::mxg::common [::mxg::makeEnv]

# Our messages to bob's DM that went in the clear, from CL.
proc ::mxg::inClear {cl} {
    lmap e $::mxg::Events {
        if {[lindex $e 0] ne "message" || [lindex $e 1] ne $cl || [lindex $e 3] ne ""} continue
        lindex $e 5
    }
}
proc ::mxg::carolJid {} { return carol%matrix.org@$::mxg::GW }
# An event of the gateway's from JID to c.
proc ::mxg::eventFrom {jid room sender type content {evid ""}} {
    if {$evid eq ""} { set evid "\$g[incr ::mxg::EvSeq]" }
    c conn feed [j message -type chat -from $jid -to [::mxg::full c] -id x$evid {
        j event -ns $::mxg::NS -type $type -id $evid -room $room -sender $sender -body [::mxg::M jtext $content]
    }]
    ::mxg::pump
    return $evid
}

test guard-matrix-an-event-names-its-own-chats-room \
    {an event in carol's chat that names bob's room is dropped and changes neither room; one naming a room of hers makes that one's row} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "from bob"
        ::mxg::pump
        set before [c matrix Get room/$room]
        set m [::mxg::M jobj membership [::mxg::M jstr leave] state_key [::mxg::M jstr $::mxg::BOB]]
        ::mxg::eventFrom [::mxg::carolJid] $room @carol:matrix.org m.room.member $m
        set out [list [expr {[c matrix Get room/$room] eq $before}] [c matrix RoomOf [::mxg::carolJid]]]
        set m [::mxg::M jobj membership [::mxg::M jstr join] state_key [::mxg::M jstr @carol:matrix.org]]
        ::mxg::eventFrom [::mxg::carolJid] !hers:matrix.org @carol:matrix.org m.room.member $m
        lappend out [c matrix RoomOf [::mxg::carolJid]] [dict get [c matrix Get room/!hers:matrix.org] members]
    } -result {1 {} !hers:matrix.org {@carol:matrix.org join}}

test guard-matrix-an-encryption-event-turns-the-chat-on-and-nothing-turns-it-off \
    {m.room.encryption makes the room encrypted, with the periods it names; a later one with other periods, and a <room-info/> that names no encryption, leave it so, and our line goes sealed} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join]]
        set enc {n { ::mxg::M jobj algorithm [::mxg::M jstr m.megolm.v1.aes-sha2] rotation_period_msgs [::mxg::M jint $n] }}
        ::mxg::eventFrom $::mxg::BOBJID $room $::mxg::BOB m.room.encryption [apply $enc 7]
        set out [list [c matrix Routes $::mxg::BOBJID] [dict get [c matrix Get room/$room] rotation_period_msgs]]
        ::mxg::eventFrom $::mxg::BOBJID $room $::mxg::BOB m.room.encryption [apply $enc 100000]
        lappend out [dict get [c matrix Get room/$room] rotation_period_msgs]
        c message send -chat $::mxg::BOBJID -body "sealed, please"
        ::mxg::pump
        lappend out [dict get [c matrix Get room/$room] encrypted] [::mxg::inClear c] [c matrix KeptSealed $::mxg::BOBJID]
    } -result {1 7 7 1 {} 1}

test guard-matrix-a-verification-request-in-the-room-is-for-whom-it-names \
    {a request in bob's DM that names another user in `to` opens nothing; one that names us does; the same request again opens no second} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ask {to { ::mxg::M jobj msgtype [::mxg::M jstr m.key.verification.request] body [::mxg::M jstr x] \
            from_device [::mxg::M jstr BOBPHONEAA] methods [::mxg::M StrArr m.sas.v1] to [::mxg::M jstr $to] }}
        ::mxg::eventFrom $::mxg::BOBJID $room $::mxg::BOB m.room.message [apply $ask @other:matrix.org]
        set out [llength [::mxg::events matrix <Sas>]]
        foreach n {1 2} {
            ::mxg::eventFrom $::mxg::BOBJID $room $::mxg::BOB m.room.message [apply $ask $::mxg::ME] {$ask1}
            lappend out [llength [::mxg::events matrix <Sas>]]
        }
        set out
    } -result {0 1 1}

test guard-matrix-a-reaction-is-taken-back-in-its-own-chat-alone \
    {a redaction in carol's chat that names bob's reaction, or that names no sender, leaves it; bob's own in his chat takes it back} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ts [c message send -chat $::mxg::BOBJID -body "react to me"]
        ::mxg::pump
        set target ""
        dict for {id s} $::mxg::Sent { set target [lindex $s 0] }
        set g [::mxg::peer::outbound BOBPHONEAA $room]
        set evid [::mxg::peer::sayContent BOBPHONEAA $room m.reaction [::mxg::M jobj m.relates_to [::mxg::M jobj \
            rel_type [::mxg::M jstr m.annotation] event_id [::mxg::M jstr $target] key [::mxg::M jstr 👍]]] $g]
        ::mxg::pump
        set seen { dict keys [c message messagestore reactionsForMessage $::mxg::BOBJID $ts] }
        set out [list [eval $seen]]
        set red [::mxg::M jobj redacts [::mxg::M jstr $evid]]
        ::mxg::eventFrom [::mxg::carolJid] !hers:matrix.org $::mxg::BOB m.room.redaction $red
        lappend out [eval $seen]
        ::mxg::eventFrom $::mxg::BOBJID $room "" m.room.redaction $red
        lappend out [eval $seen]
        ::mxg::eventFrom $::mxg::BOBJID $room $::mxg::BOB m.room.redaction $red
        lappend out [eval $seen]
    } -result {👍 👍 👍 {}}

test guard-matrix-a-file-address-is-what-it-says \
    {FetchFile: a url that is no mxc, and an answer of the gateway's that is no http(s) url, are errors; the gateway's https url comes with the key the url held} \
    {*}$::mxg::common -body {
        ::mxg::up c
        proc ::mxg::hear {verdict what} { set ::mxg::heard [list $verdict [expr {$verdict eq "ok" ? [dict get $what url] : $what}]] }
        set out {}
        c matrix FetchFile https://x.lit/plain ::mxg::hear
        lappend out [lindex $::mxg::heard 0]
        foreach url {file:///etc/passwd https://upload.capulet.lit/get/1/x} {
            dict set ::mxg::MxcUrl mxc://matrix.org/abc $url
            c matrix FetchFile mxc://matrix.org/abc ::mxg::hear
            ::mxg::pump
            lappend out $::mxg::heard
        }
        set out
    } -result {error {error {the gateway answered no http(s) url}} {ok https://upload.capulet.lit/get/1/x}}

test guard-matrix-a-file-the-gateway-names-badly-does-not-go \
    {<media-id/> answered with no mxc address: the file's row fails, no event goes, nothing goes in the clear, and the chat goes on} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        rename ::mxg::gw::media-id ::mxg::media_id_real
        proc ::mxg::gw::media-id {cl s q to} { ::mxg::answer $cl $s result [j media-id -ns $::mxg::NS -mxc https://evil.lit/x] }
        try {
            c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile a.bin 12345] -mime application/octet-stream
            ::mxg::pump
        } finally {
            rename ::mxg::gw::media-id ""
            rename ::mxg::media_id_real ::mxg::gw::media-id
        }
        set out [list [::mxg::field c $::mxg::BOBJID server_status] [llength [::mxg::peer::read BOBPHONEAA]] [::mxg::inClear c]]
        c message send -chat $::mxg::BOBJID -body "after"
        ::mxg::pump
        lappend out [lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] body }]
    } -result {failed 0 {} after}

cleanupTests
