# tacky_matrix (tacky/xmpp/modules/matrix.tcl): Matrix end-to-end encryption
# through a gateway speaking urn:tacky:matrix-e2e:0
# (docs/protocol/matrix-e2e-0.md). Two clients on mock connections --
# juliet's devices c (balcony) and e (tomb) -- and this file playing the
# account's server and a fake gateway at mx.example, behind which a scripted
# Matrix user @bob:matrix.org has two devices whose crypto is tacky::olm
# itself (the binding when built, else tests/client/matrix_olm_standin.tcl)
# and the protocol package: every key, signature, Olm message and Megolm
# event is made and checked by real engines, and the gateway only relays.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::matrixolmstandin
package require tacky::olm
package require tacky::xmpp::matrix
# DEBUG-HOOK
if {[info exists ::env(MX_MATCH)]} { ::tcltest::configure -match $::env(MX_MATCH) }
if {[info exists ::env(MX_DEBUG)]} { jlog configure -defaultlevel $::env(MX_DEBUG) }

namespace eval ::mxg {
    variable NS urn:tacky:matrix-e2e:0
    variable GW mx.example
    variable ME @juliet:capulet.lit
    variable BOB @bob:matrix.org
    variable BOBJID bob%matrix.org@mx.example
    # client -> full JID
    variable Dev {
        c juliet@capulet.lit/balcony
        e juliet@capulet.lit/tomb
    }
}

proc ::mxg::M {cmd args} { tailcall ::tacky::xmpp::matrix::$cmd {*}$args }
proc ::mxg::full {cl} { dict get $::mxg::Dev $cl }
proc ::mxg::clientOf {full} {
    dict for {cl f} $::mxg::Dev { if {$f eq $full} { return $cl } }
    return ""
}

proc ::mxg::reset {} {
    foreach v {Devices Bound Otks Fallback Xsign Rooms Got Events Peer Sent Refuse Held} {
        set ::mxg::$v [dict create]
    }
    array unset ::mxg::Answers
    array set ::mxg::Answers {}
    set ::mxg::Seq 0
    set ::mxg::EvSeq 0
    set ::mxg::Iq 0
    set ::mxg::Got {}
    set ::mxg::Events {}
    set ::mxg::Deaf {}
    set ::mxg::Hold {}
    set ::mxg::Carbons 1
    set ::mxg::Features 1
}

# ---- the gateway's delivery to our devices -----------------------------------

proc ::mxg::deliver {cl payload} {
    set id gw[incr ::mxg::Iq]
    if {$cl in $::mxg::Deaf || [info commands ::$cl] eq ""} { return $id }
    $cl conn feed [j iq -type set -id $id -from $::mxg::GW -to [full $cl] { j #as-is $payload }]
    return $id
}

# A to-device message to our device (mxid dev) from SENDER.
proc ::mxg::toDevice {dev type sender content} {
    set cl ""
    dict for {key full} $::mxg::Bound {
        lassign $key m d
        if {$m eq $::mxg::ME && $d eq $dev} { set cl [clientOf $full] }
    }
    if {$cl eq ""} return
    set seq [incr ::mxg::Seq]
    if {$cl in $::mxg::Hold} {
        dict lappend ::mxg::Held $cl [list $seq $type $sender $content]
        return
    }
    deliver $cl [j to-device -ns $::mxg::NS -seq $seq -type $type -sender $sender \
        -message_id m$seq -body [M jtext $content]]
}

proc ::mxg::release {cl} {
    set ::mxg::Hold [lsearch -all -inline -not -exact $::mxg::Hold $cl]
    foreach h [dict getdef $::mxg::Held $cl {}] {
        lassign $h seq type sender content
        deliver $cl [j to-device -ns $::mxg::NS -seq $seq -type $type -sender $sender \
            -message_id m$seq -body [M jtext $content]]
    }
    dict unset ::mxg::Held $cl
}

proc ::mxg::answer {cl iq type {payload ""}} {
    set st [j iq -type $type -id [xsearch $iq -get @id] -from [xsearch $iq -get @to] -to [full $cl] {
        if {$payload ne ""} { j #as-is $payload }
    }]
    $cl conn feed $st
}

proc ::mxg::refuse {cl iq cond {app ""}} {
    answer $cl $iq error [j error -type cancel {
        j $cond -ns urn:ietf:params:xml:ns:xmpp-stanzas
        if {$app ne ""} { j $app -ns $::mxg::NS }
    }]
}

# ---- the pump ---------------------------------------------------------------------

proc ::mxg::pump {{rounds 80}} {
    set moved 1
    for {set i 0} {$i < $rounds && $moved} {incr i} {
        update
        set moved 0
        foreach cl {c e} {
            if {[info commands ::$cl] eq ""} continue
            set written [$cl conn get_written]
            $cl conn clear
            foreach s $written {
                set moved 1
                switch -- [dict get $s tag] {
                    iq { ::mxg::iq $cl $s }
                    message { ::mxg::message $cl $s }
                }
            }
        }
        update
    }
}

proc ::mxg::server {cl s} {
    set q [lindex [dict get $s children] 0]
    switch -- [dict getdef $q ns ""] {
        http://jabber.org/protocol/disco#items {
            answer $cl $s result [j query -ns http://jabber.org/protocol/disco#items {
                j item -jid $::mxg::GW
            }]
        }
        http://jabber.org/protocol/pubsub {
            if {[xsearch $q publish -get node] ne ""} {
                answer $cl $s result
            } else {
                answer $cl $s error [j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }]
            }
        }
        default { answer $cl $s result }
    }
}

proc ::mxg::iq {cl s} {
    set to [xsearch $s -get @to]
    set type [xsearch $s -get @type]
    if {$type in {result error}} {
        set ::mxg::Answers([xsearch $s -get @id]) $s
        return
    }
    set server [lindex [split [full $cl] @/] 1]
    if {$to eq "" || $to eq $server || [string match juliet@capulet.lit* $to]} {
        ::mxg::server $cl $s
        return
    }
    set domain [lindex [split [lindex [split $to /] 0] @] end]
    if {$domain ne $::mxg::GW} {
        answer $cl $s error [j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }]
        return
    }
    set q [lindex [dict get $s children] 0]
    lappend ::mxg::Got [list $cl $s]
    if {[dict getdef $q ns ""] eq "http://jabber.org/protocol/disco#info"} {
        answer $cl $s result [j query -ns http://jabber.org/protocol/disco#info {
            j identity -category gateway -type matrix
            j feature -var http://jabber.org/protocol/disco#info
            if {$::mxg::Features} { j feature -var $::mxg::NS }
        }]
        return
    }
    set tag [dict get $q tag]
    if {[dict exists $::mxg::Refuse $tag]} {
        refuse $cl $s {*}[dict get $::mxg::Refuse $tag]
        return
    }
    ::mxg::gw::$tag $cl $s $q $to
}

# The device a client registered.
proc ::mxg::devOf {cl} {
    dict for {key full} $::mxg::Bound {
        if {$full eq [full $cl]} { return [lindex $key 1] }
    }
    return ""
}

namespace eval ::mxg::gw {}

proc ::mxg::gw::device {cl s q to} {
    set dev [xsearch $q -get @id]
    dict for {key full} $::mxg::Bound {
        if {[lindex $key 1] eq $dev && $full ne [::mxg::full $cl]} {
            ::mxg::refuse $cl $s conflict bound-elsewhere
            return
        }
    }
    dict set ::mxg::Bound [list $::mxg::ME $dev] [::mxg::full $cl]
    ::mxg::answer $cl $s result [j device -ns $::mxg::NS -id $dev -user $::mxg::ME -stream_id 1]
}

proc ::mxg::gw::keys-upload {cl s q to} {
    set dev [::mxg::devOf $cl]
    if {$dev eq ""} { ::mxg::refuse $cl $s not-authorized; return }
    set dk [xsearch $q device-keys -get body]
    if {$dk ne ""} {
        set t [::mxg::M jparse $dk]
        if {[catch {::mxg::M check_device_keys $t $::mxg::ME $dev}]} {
            ::mxg::refuse $cl $s not-acceptable bad-signature
            return
        }
        dict set ::mxg::Devices $::mxg::ME $dev $t
    }
    set ed [::mxg::M jval [dict get $::mxg::Devices $::mxg::ME $dev] keys ed25519:$dev]
    foreach {el fb} {one-time-keys 0 fallback-keys 1} {
        set text [xsearch $q $el -get body]
        if {$text eq ""} continue
        set obj [::mxg::M jparse $text]
        foreach k [::mxg::M jkeys $obj] {
            set ko [::mxg::M jget $obj $k]
            ::mxg::M check_key_object $ko $::mxg::ME $dev $ed
            if {$fb} {
                dict set ::mxg::Fallback "$::mxg::ME $dev" [list $k $ko]
            } else {
                dict lappend ::mxg::Otks "$::mxg::ME $dev" [list $k $ko]
            }
        }
    }
    ::mxg::answer $cl $s result [j keys-upload -ns $::mxg::NS {
        j count -algorithm signed_curve25519 -body [llength [dict getdef $::mxg::Otks "$::mxg::ME $dev" {}]]
    }]
}

proc ::mxg::gw::signing-keys {cl s q to} {
    set m [::mxg::M jparse [xsearch $q master -get body]]
    set sk [::mxg::M jparse [xsearch $q self-signing -get body]]
    set mpub [::mxg::M check_csk $m $::mxg::ME master]
    if {![::mxg::M verify_json $sk $::mxg::ME ed25519:$mpub $mpub]} {
        ::mxg::refuse $cl $s not-acceptable bad-signature
        return
    }
    dict set ::mxg::Xsign $::mxg::ME [dict create master $m self $sk]
    ::mxg::answer $cl $s result
}

proc ::mxg::gw::keys-query {cl s q to} {
    set users [xsearch $q user -gather @id]
    ::mxg::answer $cl $s result [j keys-query -ns $::mxg::NS {
        foreach u $users {
            set o [::mxg::M jobj]
            set dk [::mxg::M jobj]
            dict for {dev t} [dict getdef $::mxg::Devices $u {}] { set dk [::mxg::M jput $dk $dev $t] }
            set o [::mxg::M jput $o device_keys $dk]
            if {[dict exists $::mxg::Xsign $u]} {
                set o [::mxg::M jput $o master_key [dict get $::mxg::Xsign $u master]]
                set o [::mxg::M jput $o self_signing_key [dict get $::mxg::Xsign $u self]]
            }
            j user -id $u -stream_id 1 -fresh 1 -body [::mxg::M jtext $o]
        }
    }]
}

# A one-time key of (mxid dev), else its fallback, else none.
proc ::mxg::claimOne {m d} {
    set list [dict getdef $::mxg::Otks "$m $d" {}]
    if {[llength $list]} {
        dict set ::mxg::Otks "$m $d" [lrange $list 1 end]
        return [list {*}[lindex $list 0] 0]
    }
    if {[dict exists $::mxg::Fallback "$m $d"]} {
        return [list {*}[dict get $::mxg::Fallback "$m $d"] 1]
    }
    return {}
}

proc ::mxg::gw::keys-claim {cl s q to} {
    set got {}
    xsearch $q key -script k {
        lappend got [list [xsearch $k -get @user] [xsearch $k -get @device]]
    }
    ::mxg::answer $cl $s result [j keys-claim -ns $::mxg::NS {
        foreach g $got {
            lassign $g m d
            set c [::mxg::claimOne $m $d]
            if {![llength $c]} {
                j missing -user $m -device $d
                continue
            }
            lassign $c id ko fb
            j key -user $m -device $d -algorithm signed_curve25519 -id $id -fallback $fb \
                -body [::mxg::M jtext $ko]
        }
    }]
}

# Our to-device messages: to our own devices through the queue, to bob's
# devices into the scripted peer.
proc ::mxg::gw::to-device {cl s q to} {
    set type [xsearch $q -get @type]
    set sender $::mxg::ME
    set from [::mxg::devOf $cl]
    ::mxg::answer $cl $s result
    xsearch $q user -script u {
        set mxid [xsearch $u -get @id]
        xsearch $u device -script d {
            set dev [xsearch $d -get @id]
            set content [::mxg::M jparse [xsearch $d -get body]]
            lappend ::mxg::Events [list todevice $mxid $dev $type $content $from]
            if {$mxid eq $::mxg::ME} {
                ::mxg::toDevice $dev $type $sender $content
            } elseif {$mxid eq $::mxg::BOB} {
                ::mxg::peer::onToDevice $dev $type $sender $from $content
            }
        }
    }
}

proc ::mxg::roomOfJid {jid} {
    dict for {id r} $::mxg::Rooms {
        if {[dict get $r jid] eq $jid} { return $id }
    }
    return ""
}

proc ::mxg::roomInfo {id} {
    set r [dict get $::mxg::Rooms $id]
    j room-info -ns $::mxg::NS -id $id -version 9 -direct [dict get $r direct] -power 100 \
        {*}[expr {[dict get $r encrypted] ? [list -encryption m.megolm.v1.aes-sha2 \
            -rotation_period_ms 604800000 -rotation_period_msgs [dict get $r rotation_msgs]] : {}}] {
        dict for {m st} [dict get $r members] { j member -id $m -membership $st }
    }
}

proc ::mxg::gw::room-info {cl s q to} {
    set id [::mxg::roomOfJid $to]
    if {$id eq ""} { ::mxg::refuse $cl $s item-not-found; return }
    ::mxg::answer $cl $s result [::mxg::roomInfo $id]
}

proc ::mxg::newRoom {jid direct encrypted members} {
    set id "!r[incr ::mxg::EvSeq]:matrix.org"
    dict set ::mxg::Rooms $id [dict create jid $jid direct $direct encrypted $encrypted \
        members $members rotation_msgs 100]
    return $id
}

proc ::mxg::gw::encryption {cl s q to} {
    set id [::mxg::roomOfJid $to]
    if {$id eq ""} {
        set id [::mxg::newRoom $to 1 1 [dict create $::mxg::ME join $::mxg::BOB join]]
    }
    dict set ::mxg::Rooms $id encrypted 1
    ::mxg::answer $cl $s result [::mxg::roomInfo $id]
}

proc ::mxg::gw::redact {cl s q to} {
    set ev [xsearch $q -get @event]
    lappend ::mxg::Events [list redact $to $ev]
    ::mxg::answer $cl $s result [j sent -ns $::mxg::NS -event "\$red[incr ::mxg::EvSeq]"]
}

proc ::mxg::gw::event-id {cl s q to} {
    set id [xsearch $q -get @id]
    if {![dict exists $::mxg::Sent $id]} { ::mxg::refuse $cl $s item-not-found; return }
    lassign [dict get $::mxg::Sent $id] ev room
    ::mxg::answer $cl $s result [j event-id -ns $::mxg::NS -event $ev -room $room]
}

proc ::mxg::gw::resume {cl s q to} {
    set dev [::mxg::devOf $cl]
    if {$dev eq ""} { ::mxg::refuse $cl $s not-authorized; return }
    ::mxg::answer $cl $s result [j resume -ns $::mxg::NS -device $dev -queued 0 \
        -count [llength [dict getdef $::mxg::Otks "$::mxg::ME $dev" {}]]]
}

# Our messages: a room event to bob's DM (to the peer, <sent/> back to the
# sender, a carbon to the account's other device).
proc ::mxg::message {cl s} {
    set to [xsearch $s -get @to]
    if {[lindex [split [lindex [split $to /] 0] @] end] ne $::mxg::GW} return
    set ev [xsearch $s event -ns $::mxg::NS -get node]
    set id [xsearch $s -get @id]
    set room [::mxg::roomOfJid [lindex [split $to /] 0]]
    set evid "\$e[incr ::mxg::EvSeq]"
    dict set ::mxg::Sent $id [list $evid $room]
    lappend ::mxg::Events [list message $cl $to [xsearch $ev -get @type] $evid \
        [expr {$ev eq "" ? [xsearch $s body -get body] : [::mxg::M jparse [xsearch $ev -get body]]}] $id]
    if {$ev ne ""} {
        $cl conn feed [j message -from $::mxg::GW -to [full $cl] {
            j sent -ns $::mxg::NS -id $id -event $evid -room $room
            j no-store -ns urn:xmpp:hints
        }]
        ::mxg::peer::onRoomEvent $room $evid [xsearch $ev -get @type] [::mxg::M jparse [xsearch $ev -get body]]
    }
    if {$::mxg::Carbons} {
        foreach other {c e} {
            if {$other eq $cl || [info commands ::$other] eq "" || $other in $::mxg::Deaf} continue
            $other conn feed [j message -from juliet@capulet.lit -to [full $other] -type chat {
                j sent -ns urn:xmpp:carbons:2 {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j #as-is [dict replace $s attrs [dict merge [dict get $s attrs] \
                            [dict create from [full $cl]]]]
                    }
                }
            }]
        }
    }
}

# A room event from bob to every online device of ours.
proc ::mxg::fromBob {room type content {evid ""} {extra {}}} {
    if {$evid eq ""} { set evid "\$b[incr ::mxg::EvSeq]" }
    foreach cl {c e} {
        if {[info commands ::$cl] eq "" || $cl in $::mxg::Deaf} continue
        $cl conn feed [j message -type chat -from $::mxg::BOBJID -to juliet@capulet.lit -id x$evid {
            if {$type eq "m.room.encrypted"} {
                j body -body "Encrypted message (Matrix)"
                j encryption -ns urn:xmpp:eme:0 -namespace $::mxg::NS -name Matrix
            } elseif {[dict exists $extra body]} {
                j body -body [dict get $extra body]
            }
            j event -ns $::mxg::NS -type $type -id $evid -room $room -sender $::mxg::BOB \
                -ts 1761390000000 {*}[dict getdef $extra attrs {}] \
                -body [expr {$content eq "" ? "" : [::mxg::M jtext $content]}]
            j x -ns p1:matrix -room_id $room
        }]
    }
    return $evid
}

# ---- the scripted Matrix user: bob, two devices -------------------------------------

namespace eval ::mxg::peer {}

proc ::mxg::peer::reset {} {
    variable Acc
    variable Sess
    variable In
    variable Out
    variable Got
    foreach d [array names Acc] { catch {::tacky::olm account free $Acc($d)} }
    array unset Acc
    array set Acc {}
    set Sess [dict create]
    set In [dict create]
    set Out [dict create]
    set Got {}
    foreach dev {BOBPHONEAA BOBLAPTOPB} {
        set Acc($dev) [::tacky::olm account new]
        ::tacky::olm account generate_one_time_keys $Acc($dev) 5
        set dk [::mxg::M device_keys $Acc($dev) $::mxg::BOB $dev]
        dict set ::mxg::Devices $::mxg::BOB $dev $dk
        set otks [::mxg::M one_time_keys_json $Acc($dev) $::mxg::BOB $dev]
        foreach k [::mxg::M jkeys $otks] {
            dict lappend ::mxg::Otks "$::mxg::BOB $dev" [list $k [::mxg::M jget $otks $k]]
        }
        ::tacky::olm account mark_published $Acc($dev)
    }
}

proc ::mxg::peer::id {dev} { ::tacky::olm account identity $::mxg::peer::Acc($dev) }

# Our devices' keys as the gateway has them: {dev {curve ed}}.
proc ::mxg::peer::ours {} {
    set out {}
    dict for {dev t} [dict getdef $::mxg::Devices $::mxg::ME {}] {
        lappend out $dev [list [::mxg::M jval $t keys curve25519:$dev] [::mxg::M jval $t keys ed25519:$dev]]
    }
    return $out
}

# Olm from bob's DEV to our device ODEV: TYPE CONTENT, a session made from a
# claimed key when there is none.
proc ::mxg::peer::olm {dev odev type content {tamper {}}} {
    variable Sess
    lassign [dict get [ours] $odev] curve ed
    if {![dict exists $Sess "$dev $curve"]} {
        lassign [::mxg::claimOne $::mxg::ME $odev] kid ko
        set otk [::mxg::M jval $ko key]
        dict set Sess "$dev $curve" [::tacky::olm session outbound $::mxg::peer::Acc($dev) $curve $otk]
    }
    set h [dict get $Sess "$dev $curve"]
    set me [id $dev]
    set plain [::mxg::M olm_wrap [dict getdef $tamper sender $::mxg::BOB] \
        [dict getdef $tamper keys [dict get $me ed25519]] \
        [dict getdef $tamper recipient $::mxg::ME] [dict getdef $tamper recipient_keys $ed] $type $content]
    set enc [::tacky::olm session encrypt $h [encoding convertto utf-8 $plain]]
    ::mxg::toDevice $odev m.room.encrypted $::mxg::BOB \
        [::mxg::M olm_event [dict get $me curve25519] $curve [dict get $enc type] [dict get $enc body]]
}

# Bob's DEV outbound Megolm session in ROOM, shared with every device of
# ours that has not had it (unless -noshare).
proc ::mxg::peer::outbound {dev room {share 1} {only {}}} {
    variable Out
    if {![dict exists $Out "$dev $room"]} {
        set g [::tacky::olm group new]
        dict set Out "$dev $room" [dict create g $g shared {} key0 [::tacky::olm group session_key $g]]
    }
    set o [dict get $Out "$dev $room"]
    set g [dict get $o g]
    if {$share} {
        foreach {odev keys} [ours] {
            if {[llength $only] && $odev ni $only} continue
            if {$odev in [dict get $o shared]} continue
            # The key from the session's start: a late one still opens the
            # first messages.
            olm $dev $odev m.room_key [::mxg::M room_key $room [::tacky::olm group id $g] [dict get $o key0]]
            dict lappend o shared $odev
        }
        dict set Out "$dev $room" $o
    }
    return $g
}

proc ::mxg::peer::rotate {dev room} {
    variable Out
    dict unset Out "$dev $room"
}

# Bob writes TEXT from DEV in ROOM: the event id.
proc ::mxg::peer::say {dev room text {extra {}} {share 1}} {
    set g [outbound $dev $room $share]
    set content [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr $text]]
    foreach {k v} $extra { set content [::mxg::M jput $content {*}$k $v] }
    sayContent $dev $room m.room.message $content $g
}

proc ::mxg::peer::sayContent {dev room type content g {plainRoom ""}} {
    if {$plainRoom eq ""} { set plainRoom $room }
    set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::mxg::M megolm_wrap $plainRoom $type $content]]]
    set me [id $dev]
    set ev [::mxg::M megolm_event [dict get $me curve25519] $dev [::tacky::olm group id $g] $ct]
    ::mxg::fromBob $room m.room.encrypted $ev
}

# A to-device message for bob's DEV (our room key, a verification step).
proc ::mxg::peer::onToDevice {dev type sender from content} {
    variable Sess
    variable In
    variable Got
    if {$type ne "m.room.encrypted"} {
        lappend Got [list $dev $type $content]
        return
    }
    set me [id $dev]
    set b [::mxg::M olm_body $content [dict get $me curve25519]]
    set sk [dict get $b sender_key]
    set plain ""
    if {[dict exists $Sess "$dev $sk"]} {
        catch {set plain [::tacky::olm session decrypt [dict get $Sess "$dev $sk"] [dict get $b type] [dict get $b body]]}
    }
    if {$plain eq ""} {
        set r [::tacky::olm session inbound $::mxg::peer::Acc($dev) $sk [dict get $b body]]
        dict set Sess "$dev $sk" [dict get $r session]
        set plain [dict get $r plaintext]
    }
    lassign [dict get [ours] $from] curve ed
    set p [::mxg::M olm_check [encoding convertfrom utf-8 $plain] $sender $ed $::mxg::BOB [dict get $me ed25519]]
    set ptype [::mxg::M jval $p type]
    set c [::mxg::M jget $p content]
    lappend Got [list $dev $ptype $c]
    if {$ptype eq "m.room_key"} {
        dict set In "$dev [::mxg::M jval $c session_id]" [::tacky::olm inbound new [::mxg::M jval $c session_key]]
    }
}

# Our room event: bob's devices decrypt what they hold the key of.
proc ::mxg::peer::onRoomEvent {room evid type content} {
    variable In
    variable Got
    if {$type ne "m.room.encrypted"} {
        lappend Got [list room $type $content $evid]
        return
    }
    set sid [::mxg::M jval $content session_id]
    foreach dev {BOBPHONEAA BOBLAPTOPB} {
        if {![dict exists $In "$dev $sid"]} {
            lappend Got [list $dev undecryptable $evid]
            continue
        }
        set r [::tacky::olm inbound decrypt [dict get $In "$dev $sid"] [::mxg::M jval $content ciphertext]]
        set p [::mxg::M megolm_check [encoding convertfrom utf-8 [dict get $r plaintext]] $room]
        lappend Got [list $dev read [::mxg::M jval $p type] [::mxg::M jget $p content] $evid]
    }
}

# What bob's DEV read: {type content evid} of our room events.
proc ::mxg::peer::read {dev} {
    set out {}
    foreach g $::mxg::peer::Got {
        if {[lindex $g 0] eq $dev && [lindex $g 1] eq "read"} { lappend out [lrange $g 2 end] }
    }
    return $out
}

# ---- reading the clients --------------------------------------------------------

proc ::mxg::sent {cl tag} {
    set out {}
    foreach g $::mxg::Got {
        lassign $g from s
        if {$from ne $cl} continue
        if {[dict get [lindex [dict get $s children] 0] tag] eq $tag} { lappend out $s }
    }
    return $out
}

proc ::mxg::events {module event {acc ""}} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne $module || [lindex $e 1] ne $event} continue
        set d [lrange $e 2 end]
        if {$acc ne "" && [dict exists $d -acc] && [dict get $d -acc] ne $acc} continue
        lappend out $d
    }
    return $out
}
proc ::mxg::last {module event {acc ""}} { lindex [events $module $event $acc] end }

proc ::mxg::code {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    return [lrange [dict get $opts -errorcode] 0 2]
}

proc ::mxg::rows {cl chat} {
    lmap r [$cl message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
        set r
    }
}
proc ::mxg::bodies {cl chat} { lmap r [rows $cl $chat] { dict get $r body } }
proc ::mxg::field {cl chat f} { lmap r [rows $cl $chat] { dict get $r $f } }

# Both devices up: registered, keys uploaded, our devices known to each other.
proc ::mxg::up {{clients {c e}}} {
    # A device not brought up hears nothing.
    foreach cl {c e} {
        if {$cl ni $clients} { lappend ::mxg::Deaf $cl }
    }
    foreach cl $clients {
        $cl conn fire_ready 0
    }
    pump
}

# A DM with bob, encrypted, both sides present.
proc ::mxg::dm {} {
    newRoom $::mxg::BOBJID 1 1 [dict create $::mxg::ME join $::mxg::BOB join]
}

# The clients' owner: the backend under the ::tacky driver.
proc ::mxg::owner {args} { [info object namespace ::tacky]::backend {*}$args }

set ::mxg::common [tacky_env -mock conn -capture-emit 1 -backend-args {-transfer host} \
    -backend-client {-host capulet.lit -port 5222 -username juliet -password pass -resource balcony \
        -owner ::mxg::owner} \
    -extra-setup {
        set ::mxg::dir [makeDirectory matrix]
        file mkdir [file join $::mxg::dir e data] [file join $::mxg::dir e cache]
        tacky_client e -host capulet.lit -port 5222 -username juliet -password pass -resource tomb \
            -owner ::mxg::owner -data-dir [file join $::mxg::dir e data] -cache-dir [file join $::mxg::dir e cache]
        foreach cl {c e} {
            $cl conn configure -bound-jid [::mxg::full $cl]
            [$cl store] commit [list \
                [::tacky::core::storage::op_roster_put [$cl account_id] $::mxg::GW -subscription both -name Matrix] \
                [::tacky::core::storage::op_roster_put [$cl account_id] $::mxg::BOBJID -subscription both -name Bob]]
        }
        ::mxg::reset
        ::mxg::peer::reset
        set ::_emitted {}
    } -extra-cleanup {
        catch {e destroy}
        foreach k {matrix_e2e_enabled matrix_encrypt_dms} {
            catch {[c cget -owner] setting set -key $k -value ""}
        }
        removeDirectory matrix
    }]

# ---- registration and keys -------------------------------------------------------

test matrix-registers-the-device-and-uploads-its-keys \
    {at <Ready>: the gateway's disco, <device> with ten upper-case letters, the self-signed device keys, 50 one-time keys and a fallback key, then <resume/>} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set reg [lindex [::mxg::sent c device] 0]
        set dev [xsearch $reg device -get @id]
        set up [lindex [::mxg::sent c keys-upload] 0]
        set dk [::mxg::M jparse [xsearch $up keys-upload device-keys -get body]]
        set own [c matrix own_keys]
        list [regexp {^[A-Z]{10}$} $dev] [xsearch $reg -get @to] \
            [dict exists [::mxg::M check_device_keys $dk $::mxg::ME $dev] ed25519] \
            [llength [dict get $::mxg::Otks "$::mxg::ME $dev"]] [dict exists $::mxg::Fallback "$::mxg::ME $dev"] \
            [llength [::mxg::sent c resume]] [dict get $own mxid] [expr {[dict get $own device_id] eq $dev}] \
            [expr {[dict get $own ed25519] eq [::mxg::M jval $dk keys ed25519:$dev]}]
    } -result [list 1 mx.example 1 50 1 1 @juliet:capulet.lit 1 1]

test matrix-keys-count-tops-up-the-one-time-keys \
    {<keys-count count=10/> from the gateway: 40 more one-time keys uploaded; a used fallback key replaced} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set dev [::mxg::devOf c]
        dict set ::mxg::Otks "$::mxg::ME $dev" [lrange [dict get $::mxg::Otks "$::mxg::ME $dev"] 0 9]
        set fb [lindex [dict get $::mxg::Fallback "$::mxg::ME $dev"] 0]
        set before [llength [::mxg::sent c keys-upload]]
        ::mxg::deliver c [j keys-count -ns $::mxg::NS -seq 1 -algorithm signed_curve25519 -count 10 -fallback_used 1]
        ::mxg::pump
        set up [lindex [::mxg::sent c keys-upload] end]
        list [expr {[llength [::mxg::sent c keys-upload]] - $before}] \
            [llength [::mxg::M jkeys [::mxg::M jparse [xsearch $up keys-upload one-time-keys -get body]]]] \
            [llength [dict get $::mxg::Otks "$::mxg::ME $dev"]] \
            [expr {[lindex [dict get $::mxg::Fallback "$::mxg::ME $dev"] 0] ne $fb}]
    } -result {1 40 50 1}

# ---- a DM ------------------------------------------------------------------------------

test matrix-first-send-in-a-new-dm-creates-it-encrypted-and-shares-the-key \
    {message send to bob with no room yet: <encryption/> creates the DM, keys of both users asked, one-time keys claimed, the room key Olm-encrypted to bob's two devices and our other device in one <to-device/>, then the Megolm <event/>; bob reads it; <sent/> confirms the row} \
    {*}$::mxg::common -body {
        ::mxg::up
        set ts [c message send -chat $::mxg::BOBJID -body "hello bob"]
        ::mxg::pump
        set td [lindex [::mxg::sent c to-device] 0]
        set rcpts {}
        xsearch $td to-device user -script u {
            foreach d [xsearch $u device -gather @id] { lappend rcpts "[xsearch $u -get @id]/$d" }
        }
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        list [llength [::mxg::sent c encryption]] [xsearch $td to-device -get @type] [llength $rcpts] \
            [lsort [lmap r $rcpts { lindex [split $r /] 0 }]] \
            [lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] body }] \
            [lmap g [::mxg::peer::read BOBLAPTOPB] { ::mxg::M jval [lindex $g 1] body }] \
            [dict get $row body] [dict get $row encryption] [dict get $row server_status] \
            [dict get [c matrix entryOf $::mxg::BOBJID] encrypted]
    } -result {1 m.room.encrypted 3 {@bob:matrix.org @bob:matrix.org @juliet:capulet.lit} {{hello bob}} {{hello bob}} {hello bob} matrix {} 1}

test matrix-our-other-device-reads-the-carbon-with-the-shared-key \
    {e, given the room key with bob's devices, reads c's send through its carbon as our own row} \
    {*}$::mxg::common -body {
        ::mxg::up
        c message send -chat $::mxg::BOBJID -body "from the balcony"
        ::mxg::pump
        set row [lindex [::mxg::rows e $::mxg::BOBJID] 0]
        list [dict get $row body] [dict get $row encryption] [expr {[dict get $row own_id] ne ""}] \
            [dict get $row unreadable] [dict get $row from_jid]
    } -result {{from the balcony} matrix 1 {} juliet@capulet.lit}

test matrix-a-message-from-the-peer-is-decrypted-on-both-devices \
    {bob shares his session to both of our devices and writes: each stores the text, encryption matrix, sender_fp his device's Ed25519 key, origin_id the event id} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "hi juliet"]
        ::mxg::pump
        set ed [dict get [::mxg::peer::id BOBPHONEAA] ed25519]
        set out {}
        foreach cl {c e} {
            set row [lindex [::mxg::rows $cl $::mxg::BOBJID] 0]
            lappend out [dict get $row body] [dict get $row encryption] [expr {[dict get $row sender_fp] eq $ed}] \
                [expr {[dict get $row origin_id] eq $ev}] [dict get $row unreadable]
        }
        return $out
    } -result {{hi juliet} matrix 1 1 {} {hi juliet} matrix 1 1 {}}

test matrix-olm-checks-refuse-a-forged-room-key \
    {a room key whose Olm plaintext names another recipient, another recipient key, another sender or another sending key is dropped: the message stays a placeholder} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set out {}
        foreach tamper [list [list recipient @eve:capulet.lit] [list recipient_keys [string repeat A 43]] \
                [list sender @eve:matrix.org] [list keys [string repeat B 43]]] {
            set g [::tacky::olm group new]
            ::mxg::peer::olm BOBPHONEAA [::mxg::devOf c] m.room_key [::mxg::M room_key $room \
                [::tacky::olm group id $g] [::tacky::olm group session_key $g]] $tamper
            set ev [::mxg::peer::sayContent BOBPHONEAA $room m.room.message \
                [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr secret]] $g]
            ::mxg::pump
            set row [c message messagestore rowByTarget $::mxg::BOBJID $ev]
            lappend out [dict get $row unreadable]
        }
        lappend out [lsort -unique [::mxg::bodies c $::mxg::BOBJID]]
    } -result {matrix_key matrix_key matrix_key matrix_key {{Waiting for the key to this message.}}}

test matrix-megolm-room-check-refuses-another-rooms-plaintext \
    {a Megolm plaintext naming another room is refused (<DecryptFailed> check) and stores nothing} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::pump
        ::mxg::peer::sayContent BOBPHONEAA $room m.room.message \
            [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr moved]] $g "!other:matrix.org"
        ::mxg::pump
        list [llength [::mxg::rows c $::mxg::BOBJID]] [dict get [::mxg::last matrix <DecryptFailed>] -reason]
    } -result {0 check}

test matrix-a-placeholder-is-decrypted-in-place-when-its-key-comes \
    {a message whose room key has not come is a placeholder row (unreadable matrix_key, the event kept); the key's arrival decrypts it in place (<Edited> with the text) and no row is added or removed} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        set ev [::mxg::peer::sayContent BOBPHONEAA $room m.room.message \
            [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr "late key"]] $g]
        ::mxg::pump
        set before [::mxg::rows c $::mxg::BOBJID]
        set out [list [llength $before] [dict get [lindex $before 0] unreadable] \
            [dict get [::mxg::last matrix <DecryptFailed>] -reason]]
        set ::_emitted {}
        ::mxg::peer::outbound BOBPHONEAA $room 1
        ::mxg::pump
        set after [::mxg::rows c $::mxg::BOBJID]
        set ed [::mxg::last message <Edited>]
        lappend out [llength $after] [dict get [lindex $after 0] body] [dict get [lindex $after 0] unreadable] \
            [expr {[dict get [lindex $after 0] timestamp] == [dict get [lindex $before 0] timestamp]}] \
            [dict exists [dict get $ed -message] unreadable] [dict get [dict get $ed -message] content body]
    } -result {1 matrix_key no_key 1 {late key} {} 1 0 {late key}}
