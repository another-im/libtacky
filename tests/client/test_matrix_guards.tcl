# What the device takes from a Matrix gateway and what it does not
# (tacky/xmpp/encryption/olm/matrix.tcl, megolm-0 §10), rule by rule, on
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

# What E writes goes sealed or not at all, whatever the gateway says of the
# room: a line, a correction, a file, a reaction, and the way of a call.
proc ::mxg::nothingInClear {cl} {
    dict set ::mxg::Rooms [::mxg::roomOfJid $::mxg::BOBJID] encrypted 0
    set ts [$cl message send -chat $::mxg::BOBJID -body "secret one"]
    pump
    set rid [row_id_of $cl $::mxg::BOBJID $ts]
    catch {$cl message edit -chat $::mxg::BOBJID -id $rid -body "secret two"}
    catch {$cl message react -chat $::mxg::BOBJID -id $rid -emoji 👍}
    catch {$cl message send_file -chat $::mxg::BOBJID -path [mkfile a.txt secret-file] -mime text/plain}
    pump
    set out [inClear $cl]
    foreach w $::mxg::Wire { if {[regexp {secret (one|two)|secret-file} $w]} { lappend out wire } }
    foreach {url bytes} [array get ::mxg::Blobs] { if {$bytes eq "secret-file"} { lappend out upload } }
    set ::mxg::way NONE
    $cl matrixgateway CallWay $::mxg::BOBJID ::mxg::hearWay
    pump
    lappend out [lindex $::mxg::way 0] [$cl matrix Routes $::mxg::BOBJID]
}
proc ::mxg::hearWay {args} { set ::mxg::way $args }

test guard-matrix-a-chat-read-encrypted-stays-so \
    {e has read our other device's line in bob's chat and heard no more of its room; the gateway then names that room without encryption: a line, a correction, a file and a reaction of e's go sealed, and a call as sealed events} \
    {*}$::mxg::common -body {
        ::mxg::up
        c message send -chat $::mxg::BOBJID -body "sealed one"
        ::mxg::pump
        list [::mxg::bodies e $::mxg::BOBJID] [::mxg::nothingInClear e]
    } -result {{{sealed one}} {event 1}}

test guard-matrix-a-chat-whose-line-waits-for-its-key-stays-encrypted \
    {the same where e could not read that line: the key never reached it} \
    {*}$::mxg::common -body {
        ::mxg::up
        lappend ::mxg::Hold e
        c message send -chat $::mxg::BOBJID -body "sealed one"
        ::mxg::pump
        list [::mxg::field e $::mxg::BOBJID unreadable] [::mxg::nothingInClear e]
    } -result {matrix_key {event 1}}

test guard-matrix-a-room-row-kept-as-plain-is-put-right-by-its-lines \
    {a store in which the room of a chat with sealed lines stands as not encrypted: the chat is encrypted, at once and after the gateway's word; a chat with no sealed line stays as the gateway says, a room key somebody sent for it notwithstanding} \
    {*}$::mxg::common -body {
        ::mxg::up
        c message send -chat $::mxg::BOBJID -body "sealed one"
        ::mxg::pump
        set room [::mxg::roomOfJid $::mxg::BOBJID]
        e matrix Put room/$room [dict create jid $::mxg::BOBJID direct 1 encrypted 0 algorithm "" members {}]
        set out [list [e matrix Routes $::mxg::BOBJID] [::mxg::nothingInClear e]]
        ::mxg::newRoom [::mxg::carolJid] 1 0 [dict create $::mxg::ME join @carol:matrix.org join]
        e matrix Put megolm_in/[::mxg::roomOfJid [::mxg::carolJid]]/sid [dict create sender_key K ed25519 E mxid @x:y device D pickle ""]
        e message send -chat [::mxg::carolJid] -body "plain"
        ::mxg::pump
        lappend out [::mxg::inClear e]
    } -result {1 {event 1} plain}

test guard-matrix-another-room-of-no-encryption-takes-nothing \
    {bob's encrypted DM, and the gateway then names another room, not encrypted, for his chat: a first line and those after it, a correction, a file and a reaction go nowhere} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "sealed one"
        ::mxg::pump
        dict unset ::mxg::Rooms [::mxg::roomOfJid $::mxg::BOBJID]
        ::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join]
        c matrix RoomInfo $::mxg::BOBJID list
        ::mxg::pump
        set n [llength [::mxg::peer::read BOBPHONEAA]]
        list [::mxg::nothingInClear c] [expr {[llength [::mxg::peer::read BOBPHONEAA]] - $n}] \
            [lindex [::mxg::field c $::mxg::BOBJID server_status] 1]
    } -result {{event 1} 0 failed}

test guard-matrix-encrypted-or-not-at-all \
    {require_encryption in bob's encrypted DM: a line, a correction, a retry and a file are taken as Megolm's, and a reaction is refused, whose emoji the gateway reads beside the ciphertext; in the chat of a room not heard of yet, which is in the clear, a line and a forward fail `not_encrypted`; so do, once it is known, a line and a retry, and a file (which finds no upload service here) goes nowhere} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ts [c message send -chat $::mxg::BOBJID -body "one" -require_encryption 1]
        ::mxg::pump
        set id [row_id_of c $::mxg::BOBJID $ts]
        c message edit -chat $::mxg::BOBJID -id $id -body "two" -require_encryption 1
        catch {c message react -chat $::mxg::BOBJID -id $id -emoji 👍 -require_encryption 1} - o
        set reacted [list [dict getdef $o -errorcode ""] [c message messagestore ownReactions $::mxg::BOBJID \
            [c message ReferenceId $::mxg::BOBJID $ts] [c message OwnReactionSenderId $::mxg::BOBJID]]]
        c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile a.txt words] -mime text/plain -require_encryption 1
        ::mxg::pump
        set ts [c message send -chat $::mxg::BOBJID -body "three"]
        c message MarkOutgoingFailed $::mxg::BOBJID [dict get [c message messagestore rowAt $::mxg::BOBJID $ts] own_id] matrix
        c message retry -chat $::mxg::BOBJID -id [row_id_of c $::mxg::BOBJID $ts] -require_encryption 1
        ::mxg::pump
        set out [list {*}$reacted [lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] msgtype }] \
            [lsort -unique [::mxg::field c $::mxg::BOBJID server_status]] [::mxg::inClear c]]
        ::mxg::newRoom [::mxg::carolJid] 1 0 [dict create $::mxg::ME join @carol:matrix.org join]
        set out1 [c message send -chat [::mxg::carolJid] -body words -require_encryption 1]
        c message forward -chat $::mxg::BOBJID -id $id -to [::mxg::carolJid] -require_encryption 1
        ::mxg::pump
        lappend out [::mxg::inClear c] [::mxg::field c [::mxg::carolJid] server_status] [::mxg::field c [::mxg::carolJid] fail_reason]
        # Heard of now: an ordinary contact, whose OMEMO lists are not read.
        foreach cmd {{send -body words} {send_file -path /etc/hostname}} {
            catch {c message {*}$cmd -chat [::mxg::carolJid] -require_encryption 1} - o
            lappend out [dict getdef $o -errorcode ""]
        }
        c message retry -chat [::mxg::carolJid] -id [row_id_of c [::mxg::carolJid] $out1]
        ::mxg::pump
        lappend out [::mxg::inClear c] [::mxg::field c [::mxg::carolJid] fail_reason]
    } -result {{TACKY_MESSAGE SEND NOT_ENCRYPTED} {} {m.text m.text m.file m.text m.text} {{}} {} {} {failed failed} {not_encrypted not_encrypted} {} {} {} {not_encrypted not_encrypted not_encrypted upload}}

foreach {name how} {
    waiting {}
    restarted { foreach v {SendQ SendBusy} { set [c.matrix.sendqueue info vars $v] {} } }
    failed {
        c message MarkOutgoingFailed $chat [dict get [c message messagestore rowAt $chat $ts] own_id] matrix
        foreach v {SendQ SendBusy} { set [c.matrix.sendqueue info vars $v] {} }
        c message retry -chat $chat -id $id
    }
} {
    test guard-matrix-encrypted-or-not-at-all-correction-of-a-line-$name \
        "a line to a chat whose room is not heard of yet waits without the argument ($name), and is corrected with it, then once more without: no new words in the clear, in the line's own stanza neither" \
        {*}$::mxg::common -body [string map [list @HOW@ $how] {
            ::mxg::up c
            set chat [::mxg::carolJid]
            ::mxg::newRoom $chat 1 0 [dict create $::mxg::ME join @carol:matrix.org join]
            set ts [c message send -chat $chat -body OLD]
            set id [row_id_of c $chat $ts]
            c message edit -chat $chat -id $id -body NEWSECRET -require_encryption 1
            c message edit -chat $chat -id $id -body NEWSECRET2
            @HOW@
            c message RetryPending "" 1
            ::mxg::pump
            list [lsearch -all -inline -glob [::mxg::inClear c] *NEWSECRET*] [::mxg::field c $chat fail_reason]
        }] -result {{} not_encrypted}
}

test guard-matrix-encrypted-or-not-at-all-correction-of-an-old-line \
    {a line thirty hours old is corrected with the argument and the correction waits over a restart; the user sends the line again: no new words in the clear} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set chat [::mxg::carolJid]
        ::mxg::newRoom $chat 1 0 [dict create $::mxg::ME join @carol:matrix.org join]
        set ts [expr {[tacky::clock microseconds] - 30 * 3600000000}]
        c message messagestore store [list [dict create timestamp $ts chat_jid $chat from_jid $::mxg::ME body OLD \
            server_id "" own_id old1 origin_id old1 server_status "" encryption ""]]
        set id [row_id_of c $chat $ts]
        c message edit -chat $chat -id $id -body NEWSECRET -require_encryption 1
        foreach v {SendQ SendBusy} { set [c.matrix.sendqueue info vars $v] {} }
        set [c.message.sealedonly info vars Rows] -
        c message sealedonly held another
        c message resend -chat $chat -id $id
        ::mxg::pump
        list [::mxg::inClear c] [::mxg::field c $chat fail_reason]
    } -result {{} not_encrypted}

test guard-matrix-encrypted-or-not-at-all-files \
    {a file and a sticker with the argument to a chat whose room is not heard of yet and then is not encrypted: nothing goes, the rows say not_encrypted} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set chat [::mxg::carolJid]
        ::mxg::newRoom $chat 1 0 [dict create $::mxg::ME join @carol:matrix.org join]
        set ts [c message send_file -chat $chat -path [::mxg::mkfile a.txt words] -mime text/plain -require_encryption 1]
        set att [dict create url https://up.example/s.png name s.png size 5 mime image/png type image path ""]
        set ::mxg::pic [::mxg::mkfile s.png picture]
        mock_rename ::tacky_file plain_copy plain_copy.real
        mock_proc ::tacky_file plain_copy {args} { return $::mxg::pic }
        try { c message send -chat $chat -body smile -sticker [dict create pack p attachment $att] -require_encryption 1 } finally {
            mock_rename ::tacky_file plain_copy {}
            mock_rename ::tacky_file plain_copy.real plain_copy
        }
        set out [lmap r [c message messagestore rows $chat] { c message sealedonly held [dict get $r own_id] }]
        ::mxg::pump
        lappend out [::mxg::inClear c] [::mxg::field c $chat server_status] [::mxg::field c $chat fail_reason]
    } -result {1 1 {} {failed failed} {not_encrypted not_encrypted}}

test guard-matrix-a-file-that-fails-does-not-send-the-line-before-it-twice \
    {a line waits for bob's keys, a file behind it fails to upload: bob reads the line once} \
    {*}$::mxg::common -body {
        ::mxg::up
        c message send -chat $::mxg::BOBJID -body "zero"
        ::mxg::pump
        c matrix Put user/$::mxg::BOB [dict replace [c matrix Get user/$::mxg::BOB] fetched_at 0]
        c message send -chat $::mxg::BOBJID -body "line"
        set fts [c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile f.bin 12345] -mime application/octet-stream]
        c matrix FailFile $::mxg::BOBJID $fts "upload refused"
        ::mxg::pump
        lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] body }
    } -result {zero line}

test guard-matrix-a-reaction-taken-back-before-its-id-is-told-goes-back \
    {a reaction set, taken back, set and taken back again before the gateway has said the event's id: bob is left with none, one reaction event went and it is redacted; set once more it stands} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ts [c message send -chat $::mxg::BOBJID -body "one"]
        ::mxg::pump
        set rid [row_id_of c $::mxg::BOBJID $ts]
        # The gateway's words kept back.
        set mine { c message react -chat $::mxg::BOBJID -id $rid -emoji 👍 }
        set ::mxg::Events {}
        rename ::mxg::message ::mxg::message_real
        set ::mxg::Later {}
        proc ::mxg::message {cl s} { lappend ::mxg::Later [list $cl $s] }
        eval $mine
        ::mxg::pump
        eval $mine
        eval $mine
        eval $mine
        ::mxg::pump
        rename ::mxg::message ""
        rename ::mxg::message_real ::mxg::message
        set went [llength $::mxg::Later]
        foreach l $::mxg::Later { ::mxg::message {*}$l }
        ::mxg::pump
        set out [list $went [llength [lsearch -all -index 0 $::mxg::Events redact]] \
            [dict keys [c message messagestore reactionsForMessage $::mxg::BOBJID $ts]]]
        eval $mine
        ::mxg::pump
        lappend out [llength [lsearch -all -index 0 $::mxg::Events redact]] [llength [lsearch -all -index 0 $::mxg::Events message]]
    } -result {1 1 {} 1 2}

# A room key of G for ROOM from the account ACC of the user FROM, to c.
proc ::mxg::keyFrom {acc g room from} {
    set odev [::mxg::devOf c]
    lassign [dict get [::mxg::peer::ours] $odev] curve ed
    lassign [::mxg::claimOne $::mxg::ME $odev] kid ko
    set h [::tacky::olm session outbound $acc $curve [::mxg::M jval $ko key]]
    set me [::tacky::olm account identity $acc]
    set plain [::mxg::M olm_wrap $from [dict get $me ed25519] $::mxg::ME $ed m.room_key \
        [::mxg::M room_key $room [::tacky::olm group id $g] [::tacky::olm group session_key $g]]]
    set enc [::tacky::olm session encrypt $h [encoding convertto utf-8 $plain]]
    ::tacky::olm session free $h
    ::mxg::toDevice $odev m.room.encrypted $from \
        [::mxg::M olm_event [dict get $me curve25519] $curve [dict get $enc type] [dict get $enc body]]
    ::mxg::pump
}

test guard-matrix-a-line-that-names-no-sender-key-is-read-under-its-senders-binding \
    {mallory hands on bob's room key before it comes from bob: bob's line is read, with the sender_key Matrix has deprecated and without it} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "before"
        ::mxg::pump
        set macc [::tacky::olm account new]
        dict set ::mxg::Devices @mallory:evil.org MALLORYDEV [::mxg::M device_keys $macc @mallory:evil.org MALLORYDEV]
        set bacc $::mxg::peer::Acc(BOBPHONEAA)
        set g [::tacky::olm group new]
        ::mxg::keyFrom $macc $g $room @mallory:evil.org
        ::mxg::keyFrom $bacc $g $room $::mxg::BOB
        foreach {text strip} {with 0 without 1} {
            set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::mxg::M megolm_wrap $room m.room.message \
                [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr $text]]]]]
            set ev [::mxg::M megolm_event [dict get [::tacky::olm account identity $bacc] curve25519] BOBPHONEAA \
                [::tacky::olm group id $g] $ct]
            if {$strip} { set ev [::mxg::M jdel [::mxg::M jdel $ev sender_key] device_id] }
            ::mxg::eventFrom $::mxg::BOBJID $room $::mxg::BOB m.room.encrypted $ev
        }
        ::mxg::bodies c $::mxg::BOBJID
    } -result {before with without}

test guard-matrix-a-blocked-device-gone-from-the-list-stays-untrusted \
    {the rows of a device the user blocked read untrusted after its user's node lists it no more} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "from the phone"
        ::mxg::pump
        set fp [dict get [::mxg::peer::id BOBPHONEAA] ed25519]
        c matrix trust -mxid $::mxg::BOB -device BOBPHONEAA -trust blocked
        set out [c matrix senderUntrusted $::mxg::BOBJID $fp]
        dict unset ::mxg::Devices $::mxg::BOB BOBPHONEAA
        c matrix NodeRefresh $::mxg::BOB
        ::mxg::pump
        lappend out [c matrix Has devgone/$::mxg::BOB/BOBPHONEAA] [c matrix senderUntrusted $::mxg::BOBJID $fp]
        # And as read back from the store.
        tacky_matrix c.matrix2 -client c
        lappend out [c.matrix2 senderUntrusted $::mxg::BOBJID $fp]
        c.matrix2 destroy
        set out
    } -result {1 1 1 1}

test guard-matrix-a-sealed-line-that-comes-after-the-gateways-word-counts \
    {the gateway has named bob's room unencrypted, and a plain line went; then our other device's sealed line comes and waits for its key: from there on nothing of e's goes in the clear, also once the key has come} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join]]
        e message send -chat $::mxg::BOBJID -body "plain"
        ::mxg::pump
        set out [list [::mxg::inClear e] [e matrix Routes $::mxg::BOBJID]]
        # c knows the room encrypted; its line, the key kept back.
        lappend ::mxg::Hold e
        dict set ::mxg::Rooms $room encrypted 1
        c message send -chat $::mxg::BOBJID -body "sealed"
        ::mxg::pump
        dict set ::mxg::Rooms $room encrypted 0
        lappend out [lindex [::mxg::field e $::mxg::BOBJID unreadable] end]
        set ::mxg::Events {}
        set ::mxg::Wire {}
        lappend out [::mxg::nothingInClear e]
        set ::mxg::Hold {}
        ::mxg::release e
        lappend out [::mxg::nothingInClear e]
    } -result {plain 0 matrix_key {event 1} {event 1}}

test guard-matrix-a-chat-known-by-its-lines-alone-stays-encrypted-over-a-restart \
    {a store with a sealed line of bob's chat and of a room's, and no row that names their rooms: the chats are encrypted, with matrix_encrypt_dms off too; a chat with no such line is not} \
    {*}$::mxg::common -body {
        ::mxg::up
        c message send -chat $::mxg::BOBJID -body "sealed one"
        ::mxg::pump
        [c cget -owner] setting set -key matrix_encrypt_dms -value 0
        e matrix Del room/[::mxg::roomOfJid $::mxg::BOBJID]
        set [lindex [e.matrix.chatrooms info vars JidRoom] 0] [dict create]
        list [e matrix Routes $::mxg::BOBJID] [::mxg::nothingInClear e] [e matrix Routes [::mxg::carolJid]]
    } -result {1 {event 1} 0}

test guard-matrix-what-is-refused-says-so \
    {bob's encrypted DM is made anew without encryption: a line, a file, a correction and a reaction of ours do not go, and none waits in silence: the lines fail with the reason, the correction and the reaction are undone, and the host hears of each why} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ts [c message send -chat $::mxg::BOBJID -body "sealed one"]
        ::mxg::pump
        set rid [row_id_of c $::mxg::BOBJID $ts]
        dict unset ::mxg::Rooms [::mxg::roomOfJid $::mxg::BOBJID]
        ::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join]
        c matrix RoomInfo $::mxg::BOBJID list
        ::mxg::pump
        set ::_emitted {}
        set new [c message send -chat $::mxg::BOBJID -body "line"]
        c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile a.bin 12345] -mime application/octet-stream
        c message edit -chat $::mxg::BOBJID -id $rid -body "corrected"
        c message react -chat $::mxg::BOBJID -id $rid -emoji 👍
        ::mxg::pump
        set row [c message messagestore rowAt $::mxg::BOBJID $ts]
        set told [lsort [lmap e [::mxg::events message <EditRefused>] {
            list [dict get $e -change] [expr {[dict get $e -timestamp] == $ts}] [string match "*not sent in the clear*" [dict get $e -error]]
        }]]
        list [lrange [::mxg::field c $::mxg::BOBJID server_status] 1 end] \
            [llength [lsearch -all [lmap e [::mxg::events message <Status>] {
                if {[dict get $e -server_status] ne "failed" || [dict get $e -timestamp] != $new} continue
                dict getdef $e -error ""
            }] "*not sent in the clear*"]] \
            [dict get $row body] [c message messagestore reactionsForMessage $::mxg::BOBJID $ts] $told [c matrix KeyCount job]
    } -result {{failed failed} 1 {sealed one} {} {{edit 1 1} {reaction 1 1}} 0}

test guard-matrix-a-chat-is-encrypted-from-the-moment-a-sealed-line-comes \
    {matrix_encrypt_dms off, no room known: our other device's sealed line comes with no key here, and a listener that is told of it asks at once what a send would be, before the line is in the store: sealed, then and after} \
    {*}$::mxg::common -body {
        ::mxg::up
        [c cget -owner] setting set -key matrix_encrypt_dms -value 0
        set room [::mxg::dm]
        c matrix RoomInfo $::mxg::BOBJID list
        ::mxg::pump
        lappend ::mxg::Hold e
        set ::mxg::asked {}
        proc ::mxg::askNow {args} { lappend ::mxg::asked [e matrix Routes $::mxg::BOBJID] }
        e bus subscribe ::mxg::listener matrix:<DecryptFailed> ::mxg::askNow
        set out [list [e matrix Routes [::mxg::carolJid]]]
        c message send -chat $::mxg::BOBJID -body "sealed one"
        ::mxg::pump
        e bus unsubscribe ::mxg::listener
        lappend out [lsort -unique $::mxg::asked] [e matrix Routes $::mxg::BOBJID]
    } -result {0 1 1}

test guard-matrix-a-store-that-cannot-say-is-no-word-for-the-clear \
    {the store throws as it is asked for a chat's sealed lines: nothing goes in the clear; it answers again: a chat with none is plain} \
    {*}$::mxg::common -body {
        ::mxg::up c
        ::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join]
        mock_rename ::tacky_messagestore wasEncrypted wasEncrypted.real
        mock_proc ::tacky_messagestore wasEncrypted {args} { error "disk I/O error" }
        try {
            c message send -chat $::mxg::BOBJID -body "secret one"
            ::mxg::pump
            set out [list [::mxg::inClear c]]
        } finally {
            mock_rename ::tacky_messagestore wasEncrypted {}
            mock_rename ::tacky_messagestore wasEncrypted.real wasEncrypted
        }
        c message send -chat $::mxg::BOBJID -body "plain"
        ::mxg::pump
        lappend out [::mxg::inClear c]
    } -result {{} plain}

test guard-matrix-a-withheld-for-a-line-with-no-sender-key-is-its-authors-alone \
    {bob's event names no sender_key (Matrix deprecated it): eve, who knows the session's id, says the key was withheld: nothing changes; bob says so: the line says it} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        rename ::tacky::xmpp::matrix::megolm_event ::tacky::xmpp::matrix::megolm_event.real
        proc ::tacky::xmpp::matrix::megolm_event {curve args} { megolm_event.real "" {*}$args }
        try {
            set ev [::mxg::peer::say BOBPHONEAA $room "held" {} 0]
        } finally {
            rename ::tacky::xmpp::matrix::megolm_event {}
            rename ::tacky::xmpp::matrix::megolm_event.real ::tacky::xmpp::matrix::megolm_event
        }
        ::mxg::pump
        set sid [::tacky::olm group id $g]
        set out [list [dict get [c matrix Get pending/$room/$sid] sender_key]]
        foreach who [list @eve:matrix.org $::mxg::BOB] {
            ::mxg::toDevice [::mxg::devOf c] m.room_key.withheld $who \
                [::mxg::M withheld $room $sid [dict get [::mxg::peer::id BOBPHONEAA] curve25519] m.blacklisted]
            ::mxg::pump
            lappend out [string match "*withheld*" [dict get [c message messagestore rowByTarget $::mxg::BOBJID $ev] body]]
        }
        set out
    } -result {{} 0 1}

test guard-matrix-a-service-that-is-no-gateway-by-its-identity-is-none \
    {an account with no gateway yet: the server's walk lists a service with the protocol's feature and no gateway/matrix identity, and one with the identity and no feature: neither becomes the account's gateway, nor is a chat there one of its chats; the third, both, does} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c matrixgateway SetPin ""
        c matrixgateway OnServices -services [list \
            [dict create jid feature.example identities [list [dict create category component type generic]] features [list $::mxg::NS]] \
            [dict create jid ident.example identities [list [dict create category gateway type matrix]] features {}] \
            [dict create jid mx.example identities [list [dict create category gateway type matrix]] features [list $::mxg::NS]]]
        ::mxg::pump
        lmap d {feature.example ident.example mx.example} { c matrix IsMatrix bob%matrix.org@$d }
    } -result {0 0 1}

test guard-matrix-a-sealed-line-turns-its-room-on \
    {bob's DM is known, unencrypted; a Megolm event of his comes in it, its key not here: the chat is encrypted from then on, the host is told, and our next line goes sealed} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set jroom [::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join]]
        c matrix RoomInfo $::mxg::BOBJID list
        ::mxg::pump
        set out [dict get [c matrix Get room/$jroom] encrypted]
        dict set ::mxg::Rooms $jroom encrypted 1
        set ::_emitted {}
        ::mxg::peer::say BOBPHONEAA $jroom "sealed" {} 0
        ::mxg::pump
        lappend out [dict get [c matrix Get room/$jroom] encrypted] \
            [lsort -unique [lmap e [::mxg::events matrix <State>] { dict get $e -encrypted }]]
        c message send -chat $::mxg::BOBJID -body "ours"
        ::mxg::pump
        lappend out [::mxg::inClear c]
    } -result {0 1 1 {}}

test guard-matrix-only-a-transport-we-are-registered-with-is-asked \
    {the roster has gateways' domains we are not registered with (subscription from, none): none is asked what it is; one with `to` is} \
    {*}$::mxg::common -body {
        foreach {dom sub} {from.example from none.example none to.example to} {
            [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] $dom -subscription $sub]]
        }
        ::mxg::up c
        list [lsort [lmap d [c matrixgateway Transports] { if {![string match *.example $d] || $d eq "mx.example"} continue; set d }]] \
            [lmap d {from.example none.example to.example} { expr {[lsearch -index 1 $::mxg::Others $d] >= 0} }]
    } -result {to.example {0 0 1}}

test guard-matrix-a-bridge-that-fails-lets-nothing-go-in-the-clear \
    {the bridge throws as it is asked whose a chat is: a line, a correction and a file in bob's encrypted DM, and a line in one never written to, fail with the reason; nothing is on the wire. It answers again: the next line goes sealed} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ts [c message send -chat $::mxg::BOBJID -body "sealed one"]
        ::mxg::pump
        set rid [row_id_of c $::mxg::BOBJID $ts]
        mock_rename ::tacky_matrixgateway GatewaysChat GatewaysChat.real
        mock_proc ::tacky_matrixgateway GatewaysChat {args} { error "broken" }
        set n [llength $::mxg::Events]
        set out {}
        try {
            c message send -chat $::mxg::BOBJID -body "line"
            c message edit -chat $::mxg::BOBJID -id $rid -body "corrected"
            catch { c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile a.bin 12345] -mime application/octet-stream }
            c message send -chat [::mxg::carolJid] -body "to carol"
            ::mxg::pump
            lappend out [llength [lsearch -all -index 0 [lrange $::mxg::Events $n end] message]] [::mxg::inClear c] \
                [lindex [::mxg::field c $::mxg::BOBJID server_status] 1] [::mxg::field c [::mxg::carolJid] server_status] \
                [dict get [c message messagestore rowAt $::mxg::BOBJID $ts] body]
        } finally {
            mock_rename ::tacky_matrixgateway GatewaysChat {}
            mock_rename ::tacky_matrixgateway GatewaysChat.real GatewaysChat
        }
        c message send -chat $::mxg::BOBJID -body "again"
        ::mxg::pump
        lappend out [::mxg::inClear c] [lindex [::mxg::field c $::mxg::BOBJID server_status] end]
    } -result {0 {} failed failed {sealed one} {} {}}

test guard-matrix-a-gateways-chat-stays-shut-in-a-build-with-no-bridge \
    {the store of a client with a gateway, read by one that has no such module: nothing goes to bob's DM, sealed or in the clear, nor to a chat never written to at that gateway} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "sealed one"
        ::mxg::pump
        c matrix bridge leave
        set n [llength $::mxg::Events]
        c message send -chat $::mxg::BOBJID -body "line"
        c message send -chat [::mxg::carolJid] -body "to carol"
        ::mxg::pump
        list [llength [lsearch -all -index 0 [lrange $::mxg::Events $n end] message]] [::mxg::inClear c] \
            [lindex [::mxg::field c $::mxg::BOBJID server_status] 1] [::mxg::field c [::mxg::carolJid] server_status]
    } -result {0 {} failed failed}

test guard-matrix-who-a-jid-is-and-how-he-is-reached \
    {the address book: a gateway's user by his spelling there, its room and a second spelling of a user nobody, an XMPP account by the id its JID fixes and at his own server; back from the user id; and with the bridge failing nobody at the gateway, nor any other, is somebody} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set out {}
        set jids [list $::mxg::BOBJID !r%matrix.org@mx.example BOB%matrix.org@mx.example nurse@capulet.lit]
        foreach j $jids { lappend out [c matrix bridge userOf $j] }
        lappend out [expr {[c matrix JidOf $::mxg::BOB] eq $::mxg::BOBJID}] [c matrix JidOf @new:matrix.org]
        c matrix bridge leave
        c matrix bridge enrol {error broken}
        lappend out [lsort -unique [lmap j $jids { c matrix MxidOfJid $j }]] [c matrix JidOf @other:matrix.org]
    } -result {{@bob:matrix.org gateway} {{} gateway} {{} gateway} {@nurse:capulet.lit own} 1 new%matrix.org@mx.example {{}} {}}

# C with bob's chat known encrypted, and its account's gateway another domain
# since; nothing says of bob's what it is. LINES 1: the chat known by its lines
# alone.
proc ::mxg::elsewhere {cl lines} {
    $cl matrixgateway SetPin mx.moved
    if {!$lines} return
    foreach k [$cl matrix Keys room/*] { $cl matrix Del $k }
    foreach v {JidRoom PlainKnown LinesKnown} {
        set var [lindex [$cl.matrix.chatrooms info vars $v] 0]
        if {$var ne ""} { set $var [dict create] }
    }
}

test guard-matrix-a-chat-known-encrypted-at-another-domain-than-the-gateways-stays-shut \
    {bob's DM is known encrypted, by its room's row or by its lines alone, and its domain is not, or not yet, known as the account's gateway, online and in a process with no network: a line, a correction, a file and a reaction do not go in the clear, and the line says why} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set first [c message send -chat $::mxg::BOBJID -body "sealed one"]
        ::mxg::pump
        set ::mxg::Features 0
        set out {}
        foreach lines {0 1} {
            ::mxg::elsewhere c $lines
            lappend out [lindex [::mxg::nothingInClear c] end] [::mxg::inClear c]
        }
        lappend out [lsort -unique [lrange [::mxg::field c $::mxg::BOBJID server_status] 1 end]]
        c conn fire_disconnect gone
        c message send -chat $::mxg::BOBJID -body "offline"
        ::mxg::pump
        c conn fire_ready 0
        ::mxg::pump
        lappend out [::mxg::inClear c] [dict get [c message messagestore rowAt $::mxg::BOBJID $first] body] \
            [llength [lsearch -all [lmap e [::mxg::events message <Status>] { dict getdef $e -error "" }] "*not sent in the clear*"]]
    } -result {1 {} 1 {} failed {} {sealed one} 5}

# The account's gateway moved to another host: the server lists mx2.example;
# mx.example answers HOW: none (a server, no gateway), gone (no such server),
# or not at all (silent).
proc ::mxg::moves {how} {
    set ::mxg::GW mx2.example
    set ::mxg::BOBJID bob%matrix.org@mx2.example
    set ::mxg::OldSays $how
    set ::mxg::OldAsked {}
    dict for {id r} $::mxg::Rooms { dict set ::mxg::Rooms $id jid [string map {@mx.example @mx2.example} [dict get $r jid]] }
    if {[info commands ::mxg::movedIq] ne ""} return
    rename ::mxg::iq ::mxg::movedIq
    proc ::mxg::iq {cl s} {
        if {![string match *mx.example [xsearch $s -get @to]]} { tailcall ::mxg::movedIq $cl $s }
        lappend ::mxg::OldAsked [dict get [lindex [dict get $s children] 0] tag]
        if {$::mxg::OldSays eq "none" && [lindex $::mxg::OldAsked end] ne "query"} {
            ::mxg::refuse $cl $s service-unavailable
            return
        }
        switch -- $::mxg::OldSays {
            none { ::mxg::answer $cl $s result [j query -ns http://jabber.org/protocol/disco#info { j identity -category server -type im }] }
            gone { ::mxg::refuse $cl $s remote-server-not-found }
            silent {
                # (What the iq module makes of no answer.)
                ::mxg::answer $cl $s error [j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }]
            }
        }
    }
}
proc ::mxg::movedBack {} {
    if {[info commands ::mxg::movedIq] ne ""} { rename ::mxg::iq {}; rename ::mxg::movedIq ::mxg::iq }
    set ::mxg::GW mx.example
    set ::mxg::BOBJID bob%matrix.org@mx.example
}
proc ::mxg::session {cl} {
    $cl conn fire_disconnect gone
    $cl conn fire_ready 0
    pump
}

test guard-matrix-the-gateway-moves-when-the-server-lists-another-and-the-old-one-is-none \
    {the server lists another gateway. The old one is silent: nothing moves, session after session. It says there is no such server: not in that session nor in one right after, in a later one it does; it answers and is no gateway: at once. Never both, and nothing of Matrix is asked of the old one after} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set old $::mxg::BOBJID
        c message send -chat $old -body "before"
        ::mxg::pump
        set out {}
        set gw { list [c matrix A gw] [c matrix bridge claims bob%matrix.org@mx.example] [c matrix bridge claims bob%matrix.org@mx2.example] }
        set keep $::tacky_matrixgateway::GW_GONE_MS
        try {
            ::mxg::moves silent
            foreach n {1 2} { ::mxg::session c }
            lappend out [lindex [eval $gw] 0]
            set ::mxg::OldSays gone
            foreach n {1 2} { ::mxg::session c }
            lappend out [lindex [eval $gw] 0]
            set ::tacky_matrixgateway::GW_GONE_MS 0
            ::mxg::session c
            lappend out [eval $gw]
            set ::mxg::OldAsked {}
            ::mxg::session c
            c matrix state -jid $old
            catch {c message send -chat $old -body "to the old one"}
            ::mxg::pump
            # (Other modules ask any chat's domain what it is, disco#info.)
            lappend out [lsearch -all -inline -not -exact $::mxg::OldAsked query]
        } finally {
            set ::tacky_matrixgateway::GW_GONE_MS $keep
            ::mxg::movedBack
        }
        set out
    } -result {mx.example mx.example {mx2.example wait 1} {}}

test guard-matrix-what-is-kept-when-the-gateway-moves \
    {the old gateway answers that it is none and the server lists another: moved at once, the hosts' rows told. Kept: the old chat's lines, a verified device of bob's, the sessions, the backup's version and key. The old chat takes nothing and says where it goes on; bob's lines and ours go on in the chat at the new one, encrypted, in the same room} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set old $::mxg::BOBJID
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "before"
        c message send -chat $old -body "ours before"
        ::mxg::pump
        c matrix trust -mxid $::mxg::BOB -device BOBPHONEAA -trust verified
        set backup [[set [lindex [c matrixgateway info vars Backup] 0]] Get backup]
        set sessions [c matrix KeyCount megolm_in]
        set out {}
        try {
            ::mxg::moves none
            set ::_emitted {}
            ::mxg::session c
            lappend out [c matrix A gw] [lsort -unique [lmap e [::mxg::events chatlist <Item>] {
                set j [dict get $e -jid]; if {![string match bob%* $j]} continue; set j
            }]]
            lappend out [::mxg::bodies c $old] [dict get [c matrix Get device/$::mxg::BOB/BOBPHONEAA] trust] \
                [expr {[c matrix KeyCount megolm_in] >= $sessions}] \
                [expr {[[set [lindex [c matrixgateway info vars Backup] 0]] Get backup] eq $backup}]
            set ::_emitted {}
            c message send -chat $old -body "to the old one"
            ::mxg::pump
            lappend out [lindex [::mxg::field c $old server_status] end] \
                [llength [lsearch -all [lmap e [::mxg::events message <Status>] { dict getdef $e -error "" }] "*goes on at mx2.example*"]]
            ::mxg::peer::say BOBPHONEAA $room "after"
            ::mxg::pump
            c message send -chat $::mxg::BOBJID -body "ours after"
            ::mxg::pump
            lappend out [::mxg::bodies c $::mxg::BOBJID] [::mxg::inClear c] \
                [lsort -unique [::mxg::field c $::mxg::BOBJID encryption]] [expr {[c matrix RoomOf $::mxg::BOBJID] eq $room}]
        } finally { ::mxg::movedBack }
        set out
    } -result {mx2.example bob%matrix.org@mx.example {before {ours before}} verified 1 1 failed 1 {after {ours after}} {} matrix 1}

test guard-matrix-a-build-without-the-gateway-keeps-the-backups-key-for-others \
    {the seeds' entry with the key backup's field comes to a client with no gateway's module: what it writes of its own has the field as it came, and its stamp; a later entry with another key is kept instead; a client that has the module again takes the field, and nothing of it stays behind} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set was [[set [lindex [c matrixgateway info vars Backup] 0]] Get backup]
        c matrixgateway destroy
        set ns https://ns.another.im/matrix-secrets/0
        set field { j backup -ns $ns -version 7 -key $key }
        set out {}
        foreach {ts key} [list [clock microseconds] [string repeat A 43]= [expr {[clock microseconds] + 5000000}] [string repeat B 42]A=] {
            c.matrix.secrets TakeSeeds $ts [dict replace [c matrix Get xsign] ts $ts] [eval $field]
            lassign [c.matrix.secrets SecretsValue] at json
            set back [::tacky::core::xml::parse [::mxg::M jval [::mxg::M jparse $json] backup]]
            lappend out [expr {$at == $ts}] [expr {[xsearch $back -get @key] eq $key}] [xsearch $back -get @version]
        }
        tacky_matrixgateway c.gateway2 -client c
        set b [[set [lindex [c.gateway2 info vars Backup] 0]] Get backup]
        lappend out [expr {[dict getdef $b secret ""] eq $key}] [c matrix Has sealedfield]
    } -cleanup [concat {catch {c.gateway2 destroy};} [dict get $::mxg::common -cleanup]] \
    -result {1 1 7 1 1 7 1 0}

test guard-matrix-what-is-enrolled-for-a-question-can-answer-it \
    {client/ask.tcl logs an answer that fails and goes on: every command that a module of a client with a gateway enrolled names a method its object has} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set out {}
        dict for {question answers} [set [lindex [c ask info vars Answers] 0]] {
            dict for {owner cmd} $answers {
                lassign $cmd obj method
                if {![info object isa object $obj] || $method eq ""} continue
                if {$method eq "my"} { set method [lindex $cmd 2] }
                if {$method ni [info object methods $obj -all -private]} { lappend out $question $owner $method }
            }
        }
        set out
    } -result {}

test guard-matrix-a-calls-media-key-is-taken-out-of-olm-alone \
    {a call's media key from bob's phone: sent in the clear nobody hears of it; sealed in Olm whoever takes such keys is asked, with the device whose session brought it; one that nobody's call is of goes to the bridge, and one that a taker took does not} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ::mxg::heard {}
        c matrix CallKeys test {apply {{room user dev content} { lappend ::mxg::heard taker $room $user $dev; expr {$room eq "!mine:x"} }}}
        mock_rename ::tacky_matrixgateway answer answer.real
        mock_proc ::tacky_matrixgateway answer {verb args} {
            if {$verb eq "callKey"} { lappend ::mxg::heard bridge {*}[lrange $args 0 1]; return }
            $self answer.real $verb {*}$args
        }
        set out {}
        try {
            foreach room {!mine:x !other:x} {
                set key [::mxg::M jobj room_id [::mxg::M jstr $room]]
                ::mxg::toDevice [::mxg::devOf c] io.element.call.encryption_keys $::mxg::BOB $key
                ::mxg::pump
                lappend out $::mxg::heard
                ::mxg::peer::olm BOBPHONEAA [::mxg::devOf c] io.element.call.encryption_keys $key
                ::mxg::pump
                lappend out $::mxg::heard
                set ::mxg::heard {}
            }
        } finally {
            mock_rename ::tacky_matrixgateway answer {}
            mock_rename ::tacky_matrixgateway answer.real answer
        }
        set out
    } -result {{} {taker !mine:x @bob:matrix.org BOBPHONEAA} {} {taker !other:x @bob:matrix.org BOBPHONEAA bridge @bob:matrix.org BOBPHONEAA}}

test guard-matrix-an-xmpp-room-with-a-gateways-first-letter-is-xmpps \
    {sealed lines brought in from another device, with no room's row here, in a room #x of an ordinary server: it is not taken for one a gateway made, which has its homeserver in its name; bob's chat at a domain that is no gateway's, known so by its lines, is still shut} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c matrixgateway SetPin mx.moved
        set n 0
        foreach chat [list #x@rooms.capulet.lit?join $::mxg::BOBJID] {
            set ts [expr {[clock microseconds] - 1000000 + [incr n]}]
            c message messagestore store [list [dict create timestamp $ts chat_jid $chat from_jid [regsub {\?join$} $chat {}] \
                from_resource x body imported encryption matrix origin_id imp$n]]
        }
        lmap chat [list #x@rooms.capulet.lit?join $::mxg::BOBJID] {
            list [c matrix Routes $chat] [c matrix bridge claims $chat]
        }
    } -result {{0 0} {1 wait}}

test guard-matrix-a-line-the-bridge-does-not-take-in-the-clear-fails \
    {bob's DM is not encrypted; the bridge throws as the line is handed to it: the line fails with a word and keeps its mark, nothing is on the wire; the next one goes} \
    {*}$::mxg::common -body {
        ::mxg::up c
        ::mxg::newRoom $::mxg::BOBJID 1 0 [dict create $::mxg::ME join $::mxg::BOB join]
        mock_rename ::tacky_matrixgateway SendPlain SendPlain.real
        mock_proc ::tacky_matrixgateway SendPlain {args} { error "broken" }
        try {
            c message send -chat $::mxg::BOBJID -body "one"
            ::mxg::pump
            set out [list [::mxg::inClear c] [::mxg::field c $::mxg::BOBJID server_status]]
        } finally {
            mock_rename ::tacky_matrixgateway SendPlain {}
            mock_rename ::tacky_matrixgateway SendPlain.real SendPlain
        }
        c message send -chat $::mxg::BOBJID -body "two"
        ::mxg::pump
        lappend out [::mxg::inClear c]
    } -result {{} failed two}

cleanupTests
