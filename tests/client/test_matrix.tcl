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
    # The upload service's blobs (GET url -> bytes), the mxcs the gateway
    # minted (url -> mxc) and where each mxc's copy is (mxc -> url), the
    # transfers answered, and a knob failing the next PUTs.
    array unset ::mxg::Blobs
    array set ::mxg::Blobs {}
    set ::mxg::Media [dict create]
    set ::mxg::MxcUrl [dict create]
    set ::mxg::Handled {}
    set ::mxg::FailPut 0
    set ::mxg::NextBlob 0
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
        if {[::mxg::transfers]} { set moved 1 }
    }
}

# The host's transfers (the clients' owner is the driver, -transfer host):
# a PUT lands its bytes as a blob under the slot's GET url, a GET of a blob
# writes it to the transfer's file.
proc ::mxg::transfers {} {
    set moved 0
    foreach e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>"} continue
        set d [lrange $e 2 end]
        set tok [dict get $d -id]
        if {$tok in $::mxg::Handled} continue
        lappend ::mxg::Handled $tok
        set moved 1
        if {[dict get $d -method] eq "PUT"} {
            if {$::mxg::FailPut > 0} {
                incr ::mxg::FailPut -1
                tacky file transfer_done -id $tok -status 500 -error ""
                continue
            }
            set f [open [dict get $d -path] rb]; set bytes [read $f]; close $f
            set ::mxg::Blobs([string map {/put/ /get/} [dict get $d -url]]) $bytes
            tacky file transfer_done -id $tok -status 201 -error ""
        } else {
            set url [dict get $d -url]
            if {![info exists ::mxg::Blobs($url)]} {
                tacky file transfer_done -id $tok -status 404 -error ""
                continue
            }
            set f [open [dict get $d -path] wb]; puts -nonewline $f $::mxg::Blobs($url); close $f
            tacky file transfer_done -id $tok -status 200 -error ""
        }
    }
    return $moved
}

proc ::mxg::server {cl s} {
    set q [lindex [dict get $s children] 0]
    set to [xsearch $s -get @to]
    # The account's upload service (XEP-0363): a slot per request.
    if {$to eq "upload.capulet.lit"} {
        switch -- [dict getdef $q ns ""] {
            http://jabber.org/protocol/disco#info {
                answer $cl $s result [j query -ns http://jabber.org/protocol/disco#info {
                    j feature -var urn:xmpp:http:upload:0
                }]
            }
            urn:xmpp:http:upload:0 {
                set name [xsearch $q -get @filename]
                set n [incr ::mxg::NextBlob]
                answer $cl $s result [j slot -ns urn:xmpp:http:upload:0 {
                    j put -url https://upload.capulet.lit/put/$n/$name
                    j get -url https://upload.capulet.lit/get/$n/$name
                }]
            }
            default { answer $cl $s error [j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }] }
        }
        return
    }
    switch -- [dict getdef $q ns ""] {
        http://jabber.org/protocol/disco#items {
            answer $cl $s result [j query -ns http://jabber.org/protocol/disco#items {
                j item -jid $::mxg::GW
                j item -jid upload.capulet.lit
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
    if {$to eq "" || $to eq $server || $to eq "upload.$server" || [string match juliet@capulet.lit* $to]} {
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

# <media-id/>: an mxc minted for an upload of the account's store, the
# same for the same url; a url elsewhere refused.
proc ::mxg::gw::media-id {cl s q to} {
    set url [xsearch $q -get @url]
    lappend ::mxg::Events [list media-id $cl $url [xsearch $q -get @mime] [xsearch $q -get @size]]
    if {![string match https://upload.capulet.lit/* $url]} { ::mxg::refuse $cl $s not-allowed; return }
    if {![dict exists $::mxg::Media $url]} {
        set mxc "mxc://capulet.lit/m[incr ::mxg::EvSeq]"
        dict set ::mxg::Media $url $mxc
        dict set ::mxg::MxcUrl $mxc $url
    }
    ::mxg::answer $cl $s result [j media-id -ns $::mxg::NS -mxc [dict get $::mxg::Media $url]]
}

# <media-fetch/>: where the gateway's copy of an mxc is (ours from the
# table, a remote one re-hosted: both are the store's urls here).
proc ::mxg::gw::media-fetch {cl s q to} {
    set mxc [xsearch $q -get @mxc]
    lappend ::mxg::Events [list media-fetch $cl $mxc]
    if {![dict exists $::mxg::MxcUrl $mxc]} { ::mxg::refuse $cl $s item-not-found; return }
    set url [dict get $::mxg::MxcUrl $mxc]
    ::mxg::answer $cl $s result [j media-fetch -ns $::mxg::NS -url $url \
        -size [expr {[info exists ::mxg::Blobs($url)] ? [string length $::mxg::Blobs($url)] : 0}] \
        -mime application/octet-stream]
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
    set ::mxg::LastStanza [bobStanza $room $type $content $evid $extra]
    foreach cl {c e} {
        if {[info commands ::$cl] eq "" || $cl in $::mxg::Deaf} continue
        $cl conn feed $::mxg::LastStanza
    }
    return $evid
}

proc ::mxg::bobStanza {room type content evid extra} {
        j message -type chat -from $::mxg::BOBJID -to juliet@capulet.lit -id x$evid {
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
        }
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

# Bob sends the file NAME of BYTES from DEV in ROOM, Element's way: the
# bytes AES-CTR encrypted under a fresh key, the ciphertext on his
# homeserver (here a blob the gateway re-hosts under the account's store,
# mxc -> url) and the EncryptedFile inside the Megolm event; the event id.
proc ::mxg::peer::sendFile {dev room name bytes mime {share 1} {w 0} {h 0}} {
    set g [outbound $dev $room $share]
    set enc [::mxg::M encrypt_file $bytes]
    set n [incr ::mxg::NextBlob]
    set url https://upload.capulet.lit/get/$n/$name
    set mxc mxc://matrix.org/bob$n
    set ::mxg::Blobs($url) [dict get $enc ciphertext]
    dict set ::mxg::MxcUrl $mxc $url
    set fileObj [::mxg::M jput [dict get $enc file] url [::mxg::M jstr $mxc]]
    set kind [expr {[string match image/* $mime] ? "image" : "file"}]
    set content [::mxg::M media_content $kind $name $mime [string length $bytes] $w $h 0 $fileObj]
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

proc ::mxg::mkfile {name bytes} {
    set path [file join $::mxg::dir $name]
    set f [open $path wb]; puts -nonewline $f $bytes; close $f
    return $path
}
proc ::mxg::readb {path} {
    set f [open $path rb]; set b [read $f]; close $f
    return $b
}
# A client's download of URL: the path it landed at, or the words it failed with.
proc ::mxg::fetch {cl url {auto 0}} {
    set ::mxg::got NONE
    set ::mxg::why ""
    $cl file download -url $url -auto $auto -command {set ::mxg::got} \
        -onerror {set ::mxg::why}
    pump
    expr {$::mxg::got ne "NONE" ? $::mxg::got : "failed: $::mxg::why"}
}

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

# ---- own devices: key requests -------------------------------------------------------

test matrix-a-missing-key-is-asked-of-our-own-verified-device \
    {bob shares with c only: e stores a placeholder; with each trusting the other, request_keys sends m.room_key_request to c, c answers m.forwarded_room_key, e decrypts in place} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set cdev [::mxg::devOf c]
        set edev [::mxg::devOf e]
        ::mxg::peer::outbound BOBPHONEAA $room 1 [list $cdev]
        ::mxg::pump
        set ev [::mxg::peer::say BOBPHONEAA $room "for c only" {} 0]
        ::mxg::pump
        set out [list [dict get [lindex [::mxg::rows e $::mxg::BOBJID] 0] unreadable] \
            [dict get [lindex [::mxg::rows c $::mxg::BOBJID] 0] body]]
        c matrix trust -mxid $::mxg::ME -device $edev -trust verified
        e matrix trust -mxid $::mxg::ME -device $cdev -trust verified
        e matrix request_keys -jid $::mxg::BOBJID
        ::mxg::pump
        set types [lmap x $::mxg::Events { if {[lindex $x 0] ne "todevice"} continue; lindex $x 3 }]
        set row [lindex [::mxg::rows e $::mxg::BOBJID] 0]
        lappend out [expr {"m.room_key_request" in $types}] [dict get $row body] [dict get $row unreadable]
    } -result {matrix_key {for c only} 1 {for c only} {}}

test matrix-a-key-request-from-an-unverified-own-device-is-withheld \
    {c does not trust e: e's request gets m.room_key.withheld m.unauthorised and e's placeholder says why} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set cdev [::mxg::devOf c]
        ::mxg::peer::outbound BOBPHONEAA $room 1 [list $cdev]
        ::mxg::pump
        ::mxg::peer::say BOBPHONEAA $room "still for c" {} 0
        ::mxg::pump
        e matrix trust -mxid $::mxg::ME -device $cdev -trust verified
        e matrix request_keys -jid $::mxg::BOBJID
        ::mxg::pump
        set row [lindex [::mxg::rows e $::mxg::BOBJID] 0]
        list [dict get $row unreadable] [string match "*may not have the key*" [dict get $row body]] \
            [dict get [::mxg::last matrix <DecryptFailed>] -reason]
    } -result {matrix_key 1 withheld}

test matrix-a-forwarded-key-is-refused-from-another-user \
    {an m.forwarded_room_key from bob (not our own verified device) is dropped: the placeholder stays} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        set key0 [dict get $::mxg::peer::Out "BOBPHONEAA $room" key0]
        ::mxg::peer::say BOBPHONEAA $room "forwarded?" {} 0
        set h [::tacky::olm inbound new $key0]
        set exp [::tacky::olm inbound export $h 0]
        ::mxg::peer::olm BOBPHONEAA [::mxg::devOf c] m.forwarded_room_key [::mxg::M forwarded_room_key \
            $room [::tacky::olm group id $g] $exp [string repeat A 43] [string repeat B 43]]
        ::mxg::pump
        dict get [lindex [::mxg::rows c $::mxg::BOBJID] 0] unreadable
    } -result matrix_key

# ---- rotation ---------------------------------------------------------------------------

test matrix-the-outbound-session-rotates-at-its-count-and-when-a-member-leaves \
    {101 sends: the 101st under a new session; a member's leave makes the next send rotate again} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        for {set i 1} {$i <= 101} {incr i} {
            c message send -chat $::mxg::BOBJID -body "m$i"
            ::mxg::pump
        }
        set sids [lmap x $::mxg::Events {
            if {[lindex $x 0] ne "message"} continue
            ::mxg::M jval [lindex $x 5] session_id
        }]
        set out [list [llength $sids] [llength [lsort -unique [lrange $sids 0 99]]] \
            [expr {[lindex $sids 100] ne [lindex $sids 99]}]]
        dict set ::mxg::Rooms $room members [dict create $::mxg::ME join $::mxg::BOB join @carol:matrix.org join]
        ::mxg::fromBob $room m.room.member [::mxg::M jobj membership [::mxg::M jstr join] \
            state_key [::mxg::M jstr @carol:matrix.org]] "" {}
        ::mxg::fromBob $room m.room.member [::mxg::M jobj membership [::mxg::M jstr leave] \
            state_key [::mxg::M jstr @carol:matrix.org]] "" {}
        ::mxg::pump
        c message send -chat $::mxg::BOBJID -body after
        ::mxg::pump
        set last [lindex [lmap x $::mxg::Events { if {[lindex $x 0] ne "message"} continue; ::mxg::M jval [lindex $x 5] session_id }] end]
        lappend out [expr {$last ne [lindex $sids 100]}] \
            [lmap g [lrange [::mxg::peer::read BOBLAPTOPB] end-1 end] { ::mxg::M jval [lindex $g 1] body }]
    } -result {101 1 1 1 {m101 after}}

# ---- redactions, retractions, edits ------------------------------------------------------

test matrix-a-redaction-retracts-the-row-and-keeps-its-history \
    {bob redacts his message: the row is retracted (<Retracted>), its text kept as a revision, no row deleted} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "regret this"]
        ::mxg::pump
        set n [llength [::mxg::rows c $::mxg::BOBJID]]
        ::mxg::fromBob $room m.room.redaction [::mxg::M jobj] "" [list attrs [list -redacts $ev]]
        ::mxg::pump
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        set revs [c message revisions -chat $::mxg::BOBJID -timestamp [dict get $row timestamp]]
        list $n [llength [::mxg::rows c $::mxg::BOBJID]] [dict get $row retracted] \
            [expr {"regret this" in [lmap r $revs { dict get $r body }]}] \
            [expr {[::mxg::last message <Retracted>] ne ""}]
    } -result {1 1 1 1 1}

test matrix-our-retraction-sends-a-redaction \
    {message retract of our own sent message: <redact event=$id/> to the chat, then the row retracted here with its history} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ts [c message send -chat $::mxg::BOBJID -body "take it back"]
        ::mxg::pump
        set evid [lindex [lsearch -inline -index 0 -all $::mxg::Events message] 0 4]
        c message retract -chat $::mxg::BOBJID -timestamp $ts
        ::mxg::pump
        set red [lindex [lsearch -inline -index 0 -all $::mxg::Events redact] 0]
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        list [lindex $red 1] [expr {[lindex $red 2] eq $evid}] [dict get $row retracted] \
            [llength [c message revisions -chat $::mxg::BOBJID -timestamp $ts]]
    } -result {bob%matrix.org@mx.example 1 1 2}

test matrix-an-edit-by-event-id-is-applied \
    {bob's m.replace naming his message's event id corrects the row (edited, the old text a revision); one naming our message is refused} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set ev [::mxg::peer::say BOBPHONEAA $room "typo"]
        ::mxg::pump
        ::mxg::peer::say BOBPHONEAA $room "* typo fixed" [list {m.new_content} \
            [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr "typo fixed"]] \
            {m.relates_to} [::mxg::M jobj rel_type [::mxg::M jstr m.replace] event_id [::mxg::M jstr $ev]]]
        ::mxg::pump
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        list [llength [::mxg::rows c $::mxg::BOBJID]] [dict get $row body] [expr {[dict get $row edited_ts] != 0}] \
            [lmap r [c message revisions -chat $::mxg::BOBJID -timestamp [dict get $row timestamp]] { dict get $r body }]
    } -result {1 {typo fixed} 1 {typo {typo fixed}}}

test matrix-our-edit-goes-as-an-m-replace \
    {message edit of our message: an m.replace with m.new_content naming its event id, read by bob; the row corrected here} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ts [c message send -chat $::mxg::BOBJID -body "frist"]
        ::mxg::pump
        set evid [lindex [lsearch -inline -index 0 -all $::mxg::Events message] 0 4]
        c message edit -chat $::mxg::BOBJID -timestamp $ts -body "first"
        ::mxg::pump
        set g [lindex [::mxg::peer::read BOBPHONEAA] end 1]
        list [::mxg::M jval $g m.new_content body] [::mxg::M jval $g m.relates_to rel_type] \
            [expr {[::mxg::M jval $g m.relates_to event_id] eq $evid}] \
            [dict get [lindex [::mxg::rows c $::mxg::BOBJID] 0] body]
    } -result {first m.replace 1 first}

test matrix-a-withheld-key-says-why-on-the-placeholder \
    {m.room_key.withheld m.blacklisted for the session of a placeholder: its body says so, <DecryptFailed> withheld} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        ::mxg::peer::say BOBPHONEAA $room "you are blocked" {} 0
        ::mxg::pump
        ::mxg::toDevice [::mxg::devOf c] m.room_key.withheld $::mxg::BOB [::mxg::M withheld $room \
            [::tacky::olm group id $g] [dict get [::mxg::peer::id BOBPHONEAA] curve25519] m.blacklisted]
        ::mxg::pump
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        list [dict get $row unreadable] [dict get $row body] [dict get [::mxg::last matrix <DecryptFailed>] -reason]
    } -result {matrix_key {The key to this message was withheld: the sender's device has blocked this device.} withheld}

test matrix-a-blocked-device-is-withheld-the-room-key \
    {trust blocked on bob's laptop: the next send's room key goes to his phone only, the laptop gets withheld m.blacklisted} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "first"
        ::mxg::pump
        c matrix trust -mxid $::mxg::BOB -device BOBLAPTOPB -trust blocked
        c message send -chat $::mxg::BOBJID -body "second"
        ::mxg::pump
        set wh [lmap x $::mxg::Events { if {[lindex $x 0] ne "todevice" || [lindex $x 3] ne "m.room_key.withheld"} continue
            list [lindex $x 2] [::mxg::M jval [lindex $x 4] code] }]
        list [lmap g [::mxg::peer::read BOBPHONEAA] { ::mxg::M jval [lindex $g 1] body }] \
            [lmap g [::mxg::peer::read BOBLAPTOPB] { ::mxg::M jval [lindex $g 1] body }] $wh
    } -result {{first second} first {{BOBLAPTOPB m.blacklisted}}}

# ---- SAS --------------------------------------------------------------------------------

# Bob's side of a to-device verification, his engine fed what c sends and
# its answers sent back, until both rest.
proc ::mxg::sasBob {} {
    set moved 1
    while {$moved} {
        set moved 0
        ::mxg::pump
        set keep {}
        foreach g $::mxg::peer::Got {
            lassign $g dev type content
            if {![string match m.key.verification.* $type]} { lappend keep $g; continue }
            set moved 1
            set txn [::mxg::M jval $content transaction_id]
            if {$type eq "m.key.verification.request"} {
                set ::mxg::B [::mxg::M sas new responder to_device $txn \
                    [dict create user $::mxg::BOB device $dev] \
                    [dict create user $::mxg::ME device [::mxg::M jval $content from_device]] [clock milliseconds]]
                set r [::mxg::M sas ready $::mxg::B]
            } else {
                set r [::mxg::M sas receive $::mxg::B $type $content [clock milliseconds]]
            }
            set ::mxg::B [dict get $r state]
            foreach o [dict get $r out] {
                lassign $o t c
                ::mxg::toDevice [::mxg::devOf c] $t $::mxg::BOB $c
            }
        }
        set ::mxg::peer::Got $keep
    }
}

proc ::mxg::bobKeys {} {
    dict create ed25519:BOBPHONEAA [dict get [::mxg::peer::id BOBPHONEAA] ed25519]
}
proc ::mxg::cKeys {} {
    set dev [::mxg::devOf c]
    dict create ed25519:$dev [dict get [c matrix own_keys] ed25519]
}

test matrix-sas-to-device-verifies-the-peers-device \
    {verify_user -device: request, ready, start, accept, keys; the same seven emoji (as SasEmoji) on both sides; sas_match and bob's MAC: done, his device verified} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set s [c matrix verify_user -mxid $::mxg::BOB -device BOBPHONEAA]
        set txn [dict get $s txn]
        ::mxg::sasBob
        set ev [::mxg::last matrix <Sas>]
        set ours [lmap e [dict get $ev -emoji] { dict get $e emoji }]
        set theirs [lmap i [dict get $::mxg::B emoji] { lindex $::tacky_calls::SAS_EMOJI $i 0 }]
        set out [list [dict get $s stage] [dict get $ev -stage] [expr {$ours eq $theirs}] [llength $ours] \
            [dict exists [lindex [dict get $ev -emoji] 0] name] [llength [dict get $ev -decimal]]]
        c matrix sas_match -txn $txn
        set r [::mxg::M sas mac $::mxg::B [::mxg::bobKeys] [::mxg::cKeys]]
        set ::mxg::B [dict get $r state]
        foreach o [dict get $r out] { ::mxg::toDevice [::mxg::devOf c] {*}[lrange $o 0 0] $::mxg::BOB [lindex $o 1] }
        ::mxg::sasBob
        set d [lsearch -inline -index 1 [lmap x [c matrix devices -mxid $::mxg::BOB] { list x [dict get $x device_id] [dict get $x trust] }] BOBPHONEAA]
        lappend out [dict get [::mxg::last matrix <Sas>] -stage] [dict get $::mxg::B stage] [lindex $d 2] \
            [dict get $::mxg::B verified]
    } -match glob -result {requested keys 1 7 1 3 done done verified ed25519:*}

test matrix-sas-an-incoming-request-is-accepted-and-a-mismatch-cancels \
    {bob's request reaches c as <Sas stage requested>; sas_accept answers ready; at the emoji sas_mismatch cancels with m.mismatched_sas, which bob hears} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set dev [::mxg::devOf c]
        set ::mxg::B [::mxg::M sas new requester to_device T42 [dict create user $::mxg::BOB device BOBPHONEAA] \
            [dict create user $::mxg::ME device $dev] [clock milliseconds]]
        set r [::mxg::M sas request $::mxg::B]
        set ::mxg::B [dict get $r state]
        ::mxg::toDevice $dev m.key.verification.request $::mxg::BOB [lindex [dict get $r out] 0 1]
        ::mxg::pump
        set ev [::mxg::last matrix <Sas>]
        set out [list [dict get $ev -stage] [dict get $ev -txn] [dict get $ev -mxid] [dict get $ev -device]]
        c matrix sas_accept -txn T42
        ::mxg::sasBob
        lappend out [dict get [::mxg::last matrix <Sas>] -stage]
        c matrix sas_mismatch -txn T42
        ::mxg::sasBob
        lappend out [dict get [::mxg::last matrix <Sas>] -stage] [dict get [::mxg::last matrix <Sas>] -reason] \
            [dict get $::mxg::B stage] [dict get $::mxg::B code]
    } -result {requested T42 @bob:matrix.org BOBPHONEAA keys cancelled m.mismatched_sas cancelled m.mismatched_sas}

# ---- cross-signing -------------------------------------------------------------------------

test matrix-cross-signing-is-made-once-and-signs-every-own-device \
    {the first device finds no master key: it makes the three keys, uploads master and self-signing, and its device keys come back cross-signed; the second waits, and takes the seeds from the sealed list: its keys are signed too and it is verified on the first} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set out [list [dict exists $::mxg::Xsign $::mxg::ME] [dict get [c matrix own_keys] cross_signing_ready]]
        set mpub [dict get [c matrix own_keys] master_key]
        set ::mxg::Deaf [lsearch -all -inline -not -exact $::mxg::Deaf e]
        e conn fire_ready 0
        ::mxg::pump
        lappend out [dict get [e matrix own_keys] master_key] [llength [::mxg::sent e signing-keys]]
        lassign [c matrix SecretsItem] ts xml
        e matrix ApplySecrets $ts $xml ""
        ::mxg::pump
        set edev [::mxg::devOf e]
        set dk [dict get $::mxg::Devices $::mxg::ME $edev]
        set spub [::mxg::M check_csk [dict get $::mxg::Xsign $::mxg::ME self] $::mxg::ME self_signing]
        lappend out [expr {[dict get [e matrix own_keys] master_key] eq $mpub}] \
            [::mxg::M verify_json $dk $::mxg::ME ed25519:$spub $spub] [dict get [e matrix own_keys] cross_signing_ready]
        c matrix QueryOwn
        ::mxg::pump
        set d [lindex [lmap x [c matrix devices -mxid $::mxg::ME] { if {[dict get $x device_id] ne $edev} continue; set x }] 0]
        lappend out [dict get $d signed_by_ssk] [dict get $d trust]
    } -result {1 1 {} 0 1 1 1 1 verified}

# ---- the store, the switch -----------------------------------------------------------------

test matrix-the-store-keeps-the-device-and-its-sessions \
    {e destroyed and made again over its store: the same device id and keys, and bob's next message under the same session reads} \
    {*}$::mxg::common -body {
        ::mxg::up e
        set room [::mxg::dm]
        ::mxg::peer::say BOBPHONEAA $room "before"
        ::mxg::pump
        set k1 [e matrix own_keys]
        # A new module over the same store, as a restart builds it.
        e matrix destroy
        tacky_matrix e.matrix2 -client e
        lappend ::mxg::Deaf e
        ::mxg::peer::say BOBPHONEAA $room "after"
        set node [e.matrix2 Open $::mxg::LastStanza live]
        set k2 [e.matrix2 own_keys]
        list [expr {[dict get $k1 device_id] eq [dict get $k2 device_id]}] \
            [expr {[dict get $k1 ed25519] eq [dict get $k2 ed25519]}] [::mxg::bodies e $::mxg::BOBJID] \
            [xsearch $node body -get body] [dict get $node sender_fp] \
            [expr {[dict get $node sender_fp] eq [dict get [::mxg::peer::id BOBPHONEAA] ed25519]}]
    } -match glob -result {1 1 before after * 1}

test matrix-switched-off-advertises-nothing-and-refuses-the-gateway \
    {matrix_e2e_enabled 0: the feature leaves our caps, nothing is registered, a gateway iq is answered service-unavailable, a send goes as the ordinary path} \
    {*}$::mxg::common -body {
        [c cget -owner] setting set -key matrix_e2e_enabled -value 0
        c matrix OnSetting matrix_e2e_enabled 0
        ::mxg::up c
        set id [::mxg::deliver c [j keys-count -ns $::mxg::NS -seq 1 -count 1]]
        ::mxg::pump
        list [expr {$::mxg::NS in [set [lindex [c.caps info vars features] 0]]}] \
            [llength [::mxg::sent c device]] [xsearch $::mxg::Answers($id) error service-unavailable -get tag] \
            [c matrix Routes $::mxg::BOBJID] [c matrix entryOf $::mxg::BOBJID]
    } -result {0 0 service-unavailable 0 {}}

# ---- the chat list, a backup, the wire ---------------------------------------------------

test matrix-chat-entry-backup-and-state \
    {ChatEntry.matrix says encrypted and the trust in a word; a backup carries the device and user rows but no Olm account, session or seed; matrix state lists the members and their devices} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "hello"
        ::mxg::pump
        set entry ""
        foreach e [c chatlist get] { if {[dict get $e jid] eq $::mxg::BOBJID} { set entry $e } }
        set xml [::tacky_backup::WriteUser [c store] [dict create jid juliet@capulet.lit enabled 1 password ""] 0]
        set keys {}
        foreach el [regexp -all -inline {<module-state[^>]*>} $xml] {
            if {![regexp {module=.matrix.} $el] || ![regexp {key=.([^'"]*)} $el -> k]} continue
            lappend keys [lindex [split $k /] 0]
        }
        set st [c matrix state -jid $::mxg::BOBJID]
        set bob [lsearch -inline -index 1 [lmap m [dict get $st members] { list x [dict get $m mxid] [llength [dict get $m devices]] }] $::mxg::BOB]
        list [dict get $entry matrix] [lsort -unique $keys] [string match *hello* $xml] \
            [dict get $st encrypted] [dict get $st direct] [lindex $bob 2] [regexp {^![^:]+:} [dict get $st room_id]]
    } -result {{encrypted 1 trust unverified} {device user} 1 1 1 2 1}

test matrix-wire-methods-answer \
    {own_keys, devices, members, pull and the refusals of an unknown chat or verification} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "x"
        ::mxg::pump
        set ::_emitted {}
        c matrix pull -event State -jid $::mxg::BOBJID
        list [llength [c matrix devices -mxid $::mxg::BOB]] [llength [c matrix members -jid $::mxg::BOBJID]] \
            [dict get [::mxg::last matrix <State>] -encrypted] \
            [::mxg::code {c matrix state -jid romeo@montague.lit}] [::mxg::code {c matrix sas_match -txn nope}] \
            [::mxg::code {c matrix pull -event Nope}]
    } -result {2 2 1 {MATRIX NO_CHAT} {MATRIX NO_SAS} {MATRIX ARG}}

# Bob's side of an in-room verification in the DM: what c sends in the room
# (Megolm, read by his phone) into his engine, his answers as his own room
# events.
proc ::mxg::sasBobRoom {room} {
    upvar #0 ::mxg::SeenReads seen
    if {![info exists seen]} { set seen 0 }
    set moved 1
    while {$moved} {
        set moved 0
        ::mxg::pump
        set reads [::mxg::peer::read BOBPHONEAA]
        foreach g [lrange $reads $seen end] {
            incr seen
            lassign $g type content evid
            set msgtype [::mxg::M jval $content msgtype]
            if {$type eq "m.room.message" && $msgtype eq "m.key.verification.request"} {
                set ::mxg::B [::mxg::M sas new responder room $evid \
                    [dict create user $::mxg::BOB device BOBPHONEAA] \
                    [dict create user $::mxg::ME device [::mxg::M jval $content from_device]] [clock milliseconds]]
                set r [::mxg::M sas ready $::mxg::B]
            } elseif {[string match m.key.verification.* $type]} {
                set r [::mxg::M sas receive $::mxg::B $type $content [clock milliseconds]]
            } else {
                continue
            }
            set moved 1
            set ::mxg::B [dict get $r state]
            foreach o [dict get $r out] {
                lassign $o t c
                ::mxg::peer::sayContent BOBPHONEAA $room $t $c [::mxg::peer::outbound BOBPHONEAA $room]
            }
        }
    }
}

test matrix-sas-in-the-dm-verifies-the-user \
    {verify_user without -device: the request is an m.room.message in the DM (Megolm), every step relates to its event id; at the emoji both agree, and the MACs make bob's device verified} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "hi"
        ::mxg::pump
        set room [lindex [dict keys $::mxg::Rooms] 0]
        set s [c matrix verify_user -mxid $::mxg::BOB]
        set txn [dict get $s txn]
        set ::mxg::SeenReads 0
        ::mxg::sasBobRoom $room
        set ev [::mxg::last matrix <Sas>]
        set ours [lmap e [dict get $ev -emoji] { dict get $e emoji }]
        set theirs [lmap i [dict get $::mxg::B emoji] { lindex $::tacky_calls::SAS_EMOJI $i 0 }]
        set out [list [dict get $ev -stage] [dict get $ev -device] [expr {$ours eq $theirs && [llength $ours] == 7}]]
        c matrix sas_match -txn $txn
        set r [::mxg::M sas mac $::mxg::B [::mxg::bobKeys] [::mxg::cKeys]]
        set ::mxg::B [dict get $r state]
        foreach o [dict get $r out] {
            ::mxg::peer::sayContent BOBPHONEAA $room {*}$o [::mxg::peer::outbound BOBPHONEAA $room]
        }
        ::mxg::sasBobRoom $room
        set d [lindex [lmap x [c matrix devices -mxid $::mxg::BOB] { if {[dict get $x device_id] ne "BOBPHONEAA"} continue; set x }] 0]
        lappend out [dict get [::mxg::last matrix <Sas>] -stage] [dict get $d trust] \
            [llength [::mxg::rows c $::mxg::BOBJID]]
    } -result {keys BOBPHONEAA 1 done verified 1}

test matrix-a-room-event-is-opened-for-the-room-path \
    {decryptRoom (muc.tcl's hook) opens a room's Megolm groupchat event to its plaintext, keeping the room's occupant from; a plain groupchat stanza passes unchanged} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set rjid !abc%matrix.org@mx.example
        set room [::mxg::newRoom $rjid 0 1 [dict create $::mxg::ME join $::mxg::BOB join]]
        set g [::mxg::peer::outbound BOBPHONEAA $room]
        ::mxg::pump
        set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [::mxg::M megolm_wrap $room m.room.message \
            [::mxg::M jobj msgtype [::mxg::M jstr m.text] body [::mxg::M jstr "to the room"]]]]]
        set me [::mxg::peer::id BOBPHONEAA]
        set ev [::mxg::M megolm_event [dict get $me curve25519] BOBPHONEAA [::tacky::olm group id $g] $ct]
        set st [j message -type groupchat -from $rjid/bob:matrix.org -to [::mxg::full c] -id g1 {
            j body -body "Encrypted message (Matrix)"
            j event -ns $::mxg::NS -type m.room.encrypted -id {$r9} -room $room -sender $::mxg::BOB \
                -body [::mxg::M jtext $ev]
        }]
        set n [c matrix decryptRoom $rjid $st]
        set plain [j message -type groupchat -from $rjid/bob:matrix.org -to [::mxg::full c] { j body -body hi }]
        list [xsearch $n body -get body] [xsearch $n -get @from] [xsearch $n origin-id -get @id] \
            [dict get $n matrix_decrypted] [expr {[c matrix decryptRoom $rjid $plain] eq $plain}]
    } -result {{to the room} !abc%matrix.org@mx.example/bob:matrix.org {$r9} 1 1}

test matrix-an-encrypted-event-marks-its-room-encrypted \
    {a room first heard of through an m.room.encrypted event (an archived one with no key here) is encrypted: the next send is Megolm, never in clear} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set room [::mxg::dm]
        set g [::mxg::peer::outbound BOBPHONEAA $room 0]
        ::mxg::peer::say BOBPHONEAA $room "unread" {} 0
        ::mxg::pump
        set out [list [c matrix Routes $::mxg::BOBJID] [dict get [c matrix entryOf $::mxg::BOBJID] encrypted]]
        c message send -chat $::mxg::BOBJID -body "secret"
        ::mxg::pump
        lappend out [lindex [lsearch -inline -index 0 -all $::mxg::Events message] end 3] \
            [dict get [lindex [::mxg::rows c $::mxg::BOBJID] end] encryption]
    } -result {1 1 m.room.encrypted matrix}

test matrix-a-device-list-change-reaches-the-new-device \
    {bob adds a device: <devices-changed/> makes the device ask his keys again, the outbound session rotates, and the new device gets the next room key} \
    {*}$::mxg::common -body {
        ::mxg::up c
        c message send -chat $::mxg::BOBJID -body "before"
        ::mxg::pump
        set acc3 [::tacky::olm account new]
        ::tacky::olm account generate_one_time_keys $acc3 2
        set ::mxg::peer::Acc(BOBTABLETC) $acc3
        dict set ::mxg::Devices $::mxg::BOB BOBTABLETC [::mxg::M device_keys $acc3 $::mxg::BOB BOBTABLETC]
        set otks [::mxg::M one_time_keys_json $acc3 $::mxg::BOB BOBTABLETC]
        foreach k [::mxg::M jkeys $otks] { dict lappend ::mxg::Otks "$::mxg::BOB BOBTABLETC" [list $k [::mxg::M jget $otks $k]] }
        ::mxg::deliver c [j devices-changed -ns $::mxg::NS -seq 1 { j user -id $::mxg::BOB -stream_id 2 }]
        ::mxg::pump
        set out [list [llength [c matrix devices -mxid $::mxg::BOB]]]
        c message send -chat $::mxg::BOBJID -body "after"
        ::mxg::pump
        set keys [lmap x $::mxg::Events {
            if {[lindex $x 0] ne "todevice" || [lindex $x 3] ne "m.room.encrypted"} continue
            lindex $x 2
        }]
        set sids [lmap x $::mxg::Events { if {[lindex $x 0] ne "message"} continue; ::mxg::M jval [lindex $x 5] session_id }]
        lappend out [expr {"BOBTABLETC" in $keys}] [expr {[lindex $sids 0] ne [lindex $sids 1]}] \
            [llength [::mxg::sent c keys-query]]
    } -match glob -result {3 1 1 *}

test matrix-a-thousand-events-with-rotations-and-late-keys \
    {the timeline gate: bob sends 1,000 Megolm events to both devices, his session rotating every 100 and every fifth session's key held back until its ten events came; all 1,000 rows on each device end decrypted, in order, none lost or doubled} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set texts {}
        for {set s 0} {$s < 10} {incr s} {
            ::mxg::peer::rotate BOBPHONEAA $room
            set late [expr {$s % 5 == 4}]
            ::mxg::peer::outbound BOBPHONEAA $room [expr {!$late}]
            for {set i 0} {$i < 100} {incr i} {
                set t "m[expr {$s * 100 + $i}]"
                lappend texts $t
                ::mxg::peer::say BOBPHONEAA $room $t {} 0
                if {$i % 25 == 24} { ::mxg::pump }
            }
            if {$late} { ::mxg::peer::outbound BOBPHONEAA $room 1 }
            ::mxg::pump
        }
        set out {}
        foreach cl {c e} {
            set bodies [::mxg::bodies $cl $::mxg::BOBJID]
            lappend out [llength $bodies] [expr {$bodies eq $texts}] \
                [llength [lsearch -all [::mxg::field $cl $::mxg::BOBJID unreadable] matrix_key]]
        }
        return $out
    } -result {1000 1 0 1000 1 0}

test matrix-what-an-encrypted-matrix-chat-cannot-carry-is-refused \
    {a reaction into an encrypted Matrix chat is refused {MATRIX REFUSED reaction}, nothing sent in clear; a file is carried (phase 2)} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ts [c message send -chat $::mxg::BOBJID -body "x"]
        ::mxg::pump
        set n [llength [lsearch -all -index 0 $::mxg::Events message]]
        list [::mxg::code {c message react -chat $::mxg::BOBJID -timestamp $ts -emoji 👍}] \
            [expr {[llength [lsearch -all -index 0 $::mxg::Events message]] == $n}] \
            [string is entier -strict [c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile f.txt hello]]]
    } -result {{MATRIX REFUSED reaction} 1 1}

# ---- files (phase 2) ------------------------------------------------------------

test matrix-a-file-is-encrypted-uploaded-and-sent-as-an-encrypted-file \
    {send_file in the encrypted DM: the ciphertext (not the bytes) PUT on the account's store, <media-id/> asked for its url, an m.file with the EncryptedFile inside Megolm that bob decrypts to the same bytes; the row's attachment names the mxc with its key; our other device reads the carbon's share and fetches it back through <media-fetch/>} \
    {*}$::mxg::common -body {
        ::mxg::up
        set bytes [string repeat "Romeo, Romeo! " 300]
        set path [::mxg::mkfile letter.txt $bytes]
        set ts [c message send_file -chat $::mxg::BOBJID -path $path -mime text/plain]
        ::mxg::pump
        set asked [lsearch -all -inline -index 0 $::mxg::Events media-id]
        set putUrl [lindex [lindex $asked 0] 2]
        set out [list [llength $asked] [expr {$::mxg::Blobs($putUrl) ne $bytes}] \
            [expr {[string length $::mxg::Blobs($putUrl)] == [string length $bytes]}]]
        set got [lindex [::mxg::peer::read BOBPHONEAA] end]
        set c [lindex $got 1]
        set fileObj [::mxg::M jget $c file]
        lappend out [::mxg::M jval $c msgtype] [::mxg::M jval $c body] [::mxg::M jval $c info mimetype] \
            [::mxg::M jval $c info size] [::mxg::M jval $fileObj url] \
            [expr {[::mxg::M decrypt_file $fileObj $::mxg::Blobs($putUrl)] eq $bytes}]
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        set att [lindex [dict get $row attachments] 0]
        lappend out [regexp {^mxc://capulet.lit/m[0-9]+#[0-9a-f]{160}$} [dict get $att url]] \
            [dict get $row server_status] [dict get $row encryption] [dict get $att name]
        # Our own device: the carbon's share, fetched back and decrypted.
        set erow [lindex [::mxg::rows e $::mxg::BOBJID] 0]
        set eatt [lindex [dict getdef $erow attachments {}] 0]
        lappend out [expr {[dict getdef $eatt url ""] eq [dict get $att url]}] [dict get $erow encryption]
        set landed [::mxg::fetch e [dict get $eatt url]]
        lappend out [expr {[::mxg::readb $landed] eq $bytes}] \
            [llength [lsearch -all -inline -index 0 $::mxg::Events media-fetch]]
    } -result {1 1 1 m.file letter.txt text/plain 4200 mxc://capulet.lit/m1 1 1 {} matrix letter.txt 1 matrix 1 1}

test matrix-a-file-from-the-peer-is-fetched-checked-and-decrypted \
    {bob's m.image with an EncryptedFile: an attachment row (image, its name, size and type) whose mxc url is fetched automatically (the gateway's copy is on the account's own store), checked against its SHA-256 and decrypted to his bytes; a copy whose ciphertext was changed is refused on the hash} \
    {*}$::mxg::common -body {
        ::mxg::up
        set room [::mxg::dm]
        set pic [string repeat "\x89PNG picture bytes " 50]
        ::mxg::peer::sendFile BOBPHONEAA $room pic.png $pic image/png 1 640 480
        ::mxg::pump
        set row [lindex [::mxg::rows e $::mxg::BOBJID] end]
        set att [lindex [dict getdef $row attachments {}] 0]
        set out [list [dict get $row encryption] [dict get $att type] [dict get $att name] \
            [dict get $att size] [dict get $att mime] [dict get $att width] [dict get $att height] \
            [regexp {^mxc://matrix.org/bob[0-9]+#[0-9a-f]{160}$} [dict get $att url]]]
        set landed [::mxg::fetch e [dict get $att url] 1]
        lappend out [expr {[::mxg::readb $landed] eq $pic}] [string match "*#<redacted>*" [log_url [dict get $att url]]]
        # A second file whose stored ciphertext was tampered with.
        ::mxg::peer::sendFile BOBPHONEAA $room doc.pdf [string repeat "pdf " 100] application/pdf
        ::mxg::pump
        set att2 [lindex [dict get [lindex [::mxg::rows e $::mxg::BOBJID] end] attachments] 0]
        set url [dict get $::mxg::MxcUrl [dict get [::mxg::M media_parse [dict get $att2 url]] mxc]]
        set b $::mxg::Blobs($url)
        set ::mxg::Blobs($url) [string replace $b 10 10 [expr {[string index $b 10] eq "a" ? "b" : "a"}]]
        lappend out [::mxg::fetch e [dict get $att2 url]]
    } -result {matrix image pic.png 950 image/png 640 480 1 1 1 {failed: decrypt: the file's SHA-256 does not match}}

test matrix-a-picture-goes-with-its-thumbnail-and-an-album-as-files \
    {a picture with a thumbnail: two ciphertexts up, two mxcs, info.thumbnail_file inside the event decrypting to the thumbnail; send_album: each file its own event and the caption a text after them} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set thumb [string repeat "\xff\xd8 jpeg " 20]
        set path [::mxg::mkfile pic.png [string repeat "PNG" 200]]
        c message send_file -chat $::mxg::BOBJID -path $path -width 800 -height 600 \
            -thumb "data:image/jpeg;base64,[binary encode base64 $thumb]" -thumb-width 80 -thumb-height 60
        ::mxg::pump
        set got [lindex [::mxg::peer::read BOBPHONEAA] end]
        set c [lindex $got 1]
        set tObj [::mxg::M jget $c info thumbnail_file]
        set tUrl [dict get $::mxg::MxcUrl [::mxg::M jval $tObj url]]
        set out [list [llength [lsearch -all -index 0 $::mxg::Events media-id]] [::mxg::M jval $c msgtype] \
            [::mxg::M jval $c info w] [::mxg::M jval $c info thumbnail_info w] \
            [expr {[::mxg::M decrypt_file $tObj $::mxg::Blobs($tUrl)] eq $thumb}]]
        set n [llength [::mxg::peer::read BOBPHONEAA]]
        c message send_album -chat $::mxg::BOBJID -caption "two files" -files [list \
            [dict create path [::mxg::mkfile a.txt aaaa]] [dict create path [::mxg::mkfile b.txt bbbb]]]
        ::mxg::pump
        set reads [lrange [::mxg::peer::read BOBPHONEAA] $n end]
        lappend out [lmap r $reads { ::mxg::M jval [lindex $r 1] msgtype }] \
            [lmap r $reads { ::mxg::M jval [lindex $r 1] body }]
    } -result {2 m.image 800 80 1 {m.file m.file m.text} {a.txt b.txt {two files}}}

test matrix-a-failed-upload-is-retried-and-a-plain-room-refuses-a-file \
    {a PUT that fails leaves the row failed (upload) with its words; retry_upload sends it; a file into a DM whose room turns out unencrypted is failed, never sent in clear} \
    {*}$::mxg::common -body {
        ::mxg::up c
        set ::mxg::FailPut 1
        set ts [c message send_file -chat $::mxg::BOBJID -path [::mxg::mkfile r.txt retry]]
        ::mxg::pump
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        set out [list [dict get $row server_status] [dict get $row fail_reason]]
        c message retry_upload -chat $::mxg::BOBJID -timestamp $ts
        ::mxg::pump
        set row [lindex [::mxg::rows c $::mxg::BOBJID] 0]
        lappend out [dict get $row server_status] [::mxg::M jval [lindex [lindex [::mxg::peer::read BOBPHONEAA] end] 1] body]
        # A plain DM the device has not heard of yet.
        set plain carol%matrix.org@mx.example
        ::mxg::newRoom $plain 1 0 [dict create $::mxg::ME join @carol:matrix.org join]
        set n [llength [lsearch -all -index 0 $::mxg::Events message]]
        set ts2 [c message send_file -chat $plain -path [::mxg::mkfile p.txt plain]]
        ::mxg::pump
        set row [lindex [::mxg::rows c $plain] 0]
        lappend out [dict get $row server_status] [expr {[llength [lsearch -all -index 0 $::mxg::Events message]] == $n}]
    } -result {failed upload {} r.txt failed 1}

test matrix-a-media-event-in-the-clear-and-a-late-key-make-shares \
    {an m.image with an EncryptedFile forwarded as JSON in a plain DM is an attachment row; bob's file sent before its key is a placeholder that gets its attachment when the key comes} \
    {*}$::mxg::common -body {
        ::mxg::up
        set plain carol%matrix.org@mx.example
        set proom [::mxg::newRoom $plain 1 0 [dict create $::mxg::ME join @carol:matrix.org join]]
        set enc [::mxg::M encrypt_file "clear room bytes"]
        set fileObj [::mxg::M jput [dict get $enc file] url [::mxg::M jstr mxc://matrix.org/clear1]]
        set content [::mxg::M media_content image shot.png image/png 16 10 10 0 $fileObj]
        c conn feed [j message -type chat -from $plain -to juliet@capulet.lit -id xclear {
            j body -body "shot.png"
            j event -ns $::mxg::NS -type m.room.message -id {$clear1} -room $proom -sender @carol:matrix.org \
                -ts 1761390000000 -body [::mxg::M jtext $content]
            j x -ns p1:matrix -room_id $proom
        }]
        ::mxg::pump
        set att [lindex [dict getdef [lindex [::mxg::rows c $plain] end] attachments {}] 0]
        set out [list [dict getdef $att name ""] [dict getdef $att type ""] \
            [regexp {^mxc://matrix.org/clear1#[0-9a-f]{160}$} [dict getdef $att url ""]]]
        # The late key.
        set room [::mxg::dm]
        ::mxg::peer::sendFile BOBLAPTOPB $room late.txt "late bytes" text/plain 0
        ::mxg::pump
        set row [lindex [::mxg::rows e $::mxg::BOBJID] end]
        lappend out [dict get $row unreadable] [llength [dict getdef $row attachments {}]]
        ::mxg::peer::outbound BOBLAPTOPB $room
        ::mxg::pump
        set row [lindex [::mxg::rows e $::mxg::BOBJID] end]
        set att [lindex [dict getdef $row attachments {}] 0]
        lappend out [dict get $row unreadable] [dict getdef $att name ""] \
            [expr {[::mxg::readb [::mxg::fetch e [dict get $att url]]] eq "late bytes"}]
    } -result {shot.png image 1 matrix_key 0 {} late.txt 1}

