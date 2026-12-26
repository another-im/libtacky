# The fixture of the Matrix suites (test_matrix.tcl, test_matrix_calls.tcl):
# two clients on mock connections -- juliet's devices c (balcony) and e
# (tomb) -- and this file playing the account's server and a fake gateway at
# mx.example (https://ns.another.im/matrix-e2e/0, docs/protocol/matrix-e2e-0.md), behind
# which a scripted Matrix user @bob:matrix.org has two devices whose crypto
# is tacky::olm itself (the binding when built, else matrix_olm_standin.tcl)
# and the protocol package: every key, signature, Olm message and Megolm
# event is made and checked by real engines, and the gateway only relays.
# ::mxg::makeEnv builds a suite's tacky_env (its extra arguments are
# tacky_type's, e.g. a media backend for the call suite).
package provide tacky::matrixfixture 0.1

package require tacky::testhelpers
package require tacky::matrixolmstandin
package require tacky::olm
package require tacky::xmpp::matrix

namespace eval ::mxg {
    variable NS https://ns.another.im/megolm/0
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
    foreach v {Devices Bound Otks Fallback Xsign Rooms Got Events Peer Sent Refuse Held Pep} {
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
    # Client -> the nodes of our own account whose read it gets answered
    # remote-server-timeout (a read that failed, FR13 C2).
    set ::mxg::FailRead [dict create]
    # Our server's clock less ours in ms, for the XEP-0202 time query a
    # fresh stream asks; "" for a server that answers with no time.
    set ::mxg::ServerClockMs ""
    set ::mxg::Hold {}
    set ::mxg::Carbons 1
    set ::mxg::OwnMsgs {}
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
    set ::mxg::Calls 1
    # More features the gateway advertises (test_matrixrtc.tcl's
    # https://ns.another.im/matrix-rtc/0).
    set ::mxg::ExtraFeatures {}
    # And those of its users alone (calls as Jingle: XEP-0353's).
    set ::mxg::UserFeatures {}
    # Every stanza our devices wrote, which the pump takes off their streams.
    set ::mxg::Wire {}
    # Users the gateway answers as it does when it cannot refresh them:
    # fresh='0', no device keys, no master key.
    set ::mxg::Stale {}
    # Queries the gateway leaves unanswered (their tags).
    set ::mxg::Silent {}
    # Iqs to domains other than the gateway's, the server's and the store's.
    set ::mxg::Others {}
    set ::mxg::ToDeviceSizes {}
    # The key backup (test_matrix_backup.tcl): off, the gateway answers
    # feature-not-implemented as one without it does; on, the homeserver's
    # /room_keys store: versions (id -> {algorithm auth}), the current one,
    # its sessions (version -> room -> sid -> KeyBackupData, typed), the
    # etag, the page size of a <keys/> get and the <keys/> puts seen.
    set ::mxg::BackupOn 0
    set ::mxg::BkVersions [dict create]
    set ::mxg::BkCur ""
    set ::mxg::BkKeys [dict create]
    set ::mxg::BkSeq 0
    set ::mxg::BkEtag 0
    set ::mxg::BkPage 100
    set ::mxg::BkPuts {}
    # The gateway's <sent/> also to the account's other devices (since
    # 1.3.0): 0 not, after (after the server's carbon), before (ahead of it).
    set ::mxg::SentCopies 0
}

# ---- the gateway's delivery to our devices -----------------------------------

# The client whose device id is DEV ("" for none up).
proc ::mxg::clientOfDev {dev} {
    foreach cl {c e} {
        if {[info commands ::$cl] ne "" && [$cl matrix OwnDevice] eq $dev} { return $cl }
    }
    return ""
}

# One megolm/0 to-device stanza for device DEV, from SENDER's JID.
proc ::mxg::toDeviceStanza {dev type sender content} {
    # A Matrix user @u:srv is u%srv@G (megolm-0 §1.1).
    if {$sender eq $::mxg::ME} {
        set from juliet@capulet.lit/elsewhere
    } else {
        regexp {^@([^:]+):(.+)$} $sender -> u srv
        set from $u%$srv@$::mxg::GW
    }
    set txn t[incr ::mxg::Seq]
    j message -from $from -to juliet@capulet.lit -type chat -id $txn {
        j to-device -ns $::mxg::NS -type $type -txn $txn { j device -id $dev -body [M jtext $content] }
        j store -ns urn:xmpp:hints
    }
}

# A to-device message to our device DEV from SENDER, as the gateway
# translates one (megolm-0 §10): a <message/> from the sender's JID to our
# bare JID, which the server hands to every resource.
proc ::mxg::toDevice {dev type sender content} {
    set ::mxg::LastToDevice [list $dev $type $sender $content]
    set st [toDeviceStanza $dev $type $sender $content]
    foreach cl {c e} {
        if {[info commands ::$cl] eq "" || $cl in $::mxg::Deaf} continue
        if {$cl in $::mxg::Hold} {
            dict lappend ::mxg::Held $cl $st
            continue
        }
        $cl conn feed $st
    }
}

# A stanza of the gateway's to CL (a test's own).
proc ::mxg::deliver {cl payload} {
    set id gw[incr ::mxg::Iq]
    if {$cl in $::mxg::Deaf || [info commands ::$cl] eq ""} { return $id }
    $cl conn feed [j iq -type set -id $id -from $::mxg::GW -to [full $cl] { j #as-is $payload }]
    return $id
}

# The node's event from USER's JID: its devices changed.
proc ::mxg::devicesChanged {{jid ""}} {
    if {$jid eq ""} { set jid $::mxg::BOBJID }
    foreach cl {c e} {
        if {[info commands ::$cl] eq "" || $cl in $::mxg::Deaf} continue
        $cl conn feed [j message -from $jid -to [full $cl] -type headline {
            j event -ns http://jabber.org/protocol/pubsub#event { j items -node $::mxg::NS }
        }]
    }
}

proc ::mxg::release {cl} {
    set ::mxg::Hold [lsearch -all -inline -not -exact $::mxg::Hold $cl]
    foreach st [dict getdef $::mxg::Held $cl {}] { $cl conn feed $st }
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
                lappend ::mxg::Wire $s
                switch -- [dict get $s tag] {
                    iq { ::mxg::iq $cl $s }
                    message { ::mxg::message $cl $s }
                    presence { ::mxg::presence $cl $s }
                }
            }
        }
        update
        if {[::mxg::transfers]} { set moved 1 }
    }
}

# Our presences: nobody's business here; a suite that plays a room at the
# gateway answers them.
proc ::mxg::presence {cl s} {}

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
        http://jabber.org/protocol/disco#info {
            # The account has a PEP service (megolm/0's keys live there).
            if {$to in {"" juliet@capulet.lit}} {
                answer $cl $s result [j query -ns http://jabber.org/protocol/disco#info {
                    j identity -category pubsub -type pep
                    j identity -category account -type registered
                    j feature -var http://jabber.org/protocol/pubsub#publish-options
                }]
            } else {
                answer $cl $s result
            }
        }
        http://jabber.org/protocol/disco#items {
            answer $cl $s result [j query -ns http://jabber.org/protocol/disco#items {
                j item -jid $::mxg::GW
                j item -jid upload.capulet.lit
            }]
        }
        http://jabber.org/protocol/pubsub {
            # The account's PEP. megolm/0's node is also kept as the
            # Devices, Fallback and Xsign of our user (what the scripted
            # peer and the tests read, and what a test changes to make the
            # server lie about our node).
            set pub [xsearch $q publish -get node]
            if {$pub ne ""} {
                set node [xsearch $pub -get @node]
                foreach item [xsearch $pub item] {
                    dict set ::mxg::Pep $node [xsearch $item -get @id] $item
                    if {$node eq $::mxg::NS} { ::mxg::tookItem $item }
                }
                answer $cl $s result
            } elseif {[xsearch $q retract -get node] ne ""} {
                set r [xsearch $q retract -get node]
                foreach item [xsearch $r item] {
                    catch {dict unset ::mxg::Pep [xsearch $r -get @node] [xsearch $item -get @id]}
                    if {[xsearch $r -get @node] eq $::mxg::NS} {
                        catch {dict unset ::mxg::Devices $::mxg::ME [xsearch $item -get @id]}
                    }
                }
                answer $cl $s result
            } else {
                set node [xsearch $q items -get @node]
                if {$node in [dict getdef $::mxg::FailRead $cl {}]} {
                    answer $cl $s error [j error -type wait { j remote-server-timeout -ns urn:ietf:params:xml:ns:xmpp-stanzas }]
                    return
                }
                if {$node eq $::mxg::NS} {
                    set items [::mxg::nodeItems $::mxg::ME]
                } else {
                    set items [expr {[dict exists $::mxg::Pep $node] ? [dict values [dict get $::mxg::Pep $node]] : {}}]
                }
                if {![llength $items]} {
                    answer $cl $s error [j error -type cancel { j item-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }]
                } else {
                    answer $cl $s result [j pubsub -ns http://jabber.org/protocol/pubsub {
                        j items -node $node { foreach item $items { j #as-is $item } }
                    }]
                }
            }
        }
        urn:xmpp:time {
            if {$::mxg::ServerClockMs eq ""} { answer $cl $s result; return }
            set ms [expr {[tacky::clock milliseconds] + $::mxg::ServerClockMs}]
            set utc [format %s.%03dZ [clock format [expr {$ms / 1000}] \
                -format %Y-%m-%dT%H:%M:%S -gmt 1] [expr {$ms % 1000}]]
            answer $cl $s result [j time -ns urn:xmpp:time { j tzo -body Z; j utc -body $utc }]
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
        lappend ::mxg::Others [list $cl $to [dict getdef [lindex [dict get $s children] 0] ns ""]]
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
            if {$::mxg::Features && $::mxg::Calls} { j feature -var $::mxg::NS#calls }
            foreach f $::mxg::ExtraFeatures { j feature -var $f }
            if {[string first @ $to] >= 0} { foreach f $::mxg::UserFeatures { j feature -var $f } }
        }]
        return
    }
    set tag [dict get $q tag]
    if {$tag in $::mxg::Silent} return
    if {[dict exists $::mxg::Refuse $tag]} {
        refuse $cl $s {*}[dict get $::mxg::Refuse $tag]
        return
    }
    # megolm-0 §10: a Matrix user's keys are the items of its node at
    # u%srv@G, a one-time key a <claim/> to that JID.
    if {$tag eq "pubsub"} {
        set user [::mxg::userOfJid $to]
        if {$user in $::mxg::Stale} { refuse $cl $s remote-server-timeout; return }
        set items [::mxg::nodeItems $user]
        if {![llength $items]} { refuse $cl $s item-not-found; return }
        answer $cl $s result [j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $::mxg::NS { foreach item $items { j #as-is $item } }
        }]
        return
    }
    if {$tag eq "claim"} {
        set user [::mxg::userOfJid $to]
        answer $cl $s result [j claim -ns $::mxg::NS {
            foreach k [xsearch $q key] {
                set d [xsearch $k -get @device]
                set c [::mxg::claimOne $user $d]
                if {![llength $c]} { j missing -device $d; continue }
                lassign $c id ko fb
                j key -device $d -id $id -fallback $fb -body [::mxg::M jtext $ko]
            }
        }]
        return
    }
    if {[info commands ::mxg::gw::$tag] eq ""} { refuse $cl $s feature-not-implemented; return }
    ::mxg::gw::$tag $cl $s $q $to
}

# The Matrix user a gateway JID names (u%srv@G).
proc ::mxg::userOfJid {jid} {
    set local [lindex [split [lindex [split $jid /] 0] @] 0]
    set at [string last % $local]
    if {$at < 1} { return "" }
    return "@[string range $local 0 $at-1]:[string range $local $at+1 end]"
}

# A user's megolm/0 node as items (megolm-0 §2): its devices and, when it
# has them, its cross-signing keys. Ours carry what our own items said
# beside the keys (the fallback key, the OMEMO binding).
proc ::mxg::nodeItems {user} {
    set out {}
    dict for {dev t} [dict getdef $::mxg::Devices $user {}] {
        set mine [dict getdef [dict getdef $::mxg::Pep $::mxg::NS {}] $dev ""]
        lappend out [j item -id $dev {
            j device -ns $::mxg::NS -id $dev {
                j keys -body [::mxg::M jtext $t]
                if {$user eq $::mxg::ME && $mine ne ""} {
                    foreach tag {fallback omemo} {
                        set n [xsearch $mine device $tag -get node]
                        if {$n ne ""} { j #as-is $n }
                    }
                }
            }
        }]
    }
    if {[dict exists $::mxg::Xsign $user]} {
        set x [dict get $::mxg::Xsign $user]
        lappend out [j item -id cross-signing {
            j cross-signing -ns $::mxg::NS {
                j master -body [::mxg::M jtext [dict get $x master]]
                j self-signing -body [::mxg::M jtext [dict get $x self]]
            }
        }]
    }
    return $out
}

# An item our device published to its megolm/0 node, as the facts of our user.
proc ::mxg::tookItem {item} {
    set id [xsearch $item -get @id]
    if {$id eq "cross-signing"} {
        set cs [xsearch $item cross-signing -get node]
        dict set ::mxg::Xsign $::mxg::ME [dict create master [::mxg::M jparse [xsearch $cs master -get body]] \
            self [::mxg::M jparse [xsearch $cs self-signing -get body]]]
        return
    }
    set d [xsearch $item device -get node]
    dict set ::mxg::Devices $::mxg::ME $id [::mxg::M jparse [xsearch $d keys -get body]]
    set fb [string trim [xsearch $d fallback -get body]]
    if {$fb ne ""} {
        set obj [::mxg::M jparse $fb]
        set k [lindex [::mxg::M jkeys $obj] 0]
        dict set ::mxg::Fallback "$::mxg::ME $id" [list $k [::mxg::M jget $obj $k]]
    }
}

# A client's device id.
proc ::mxg::devOf {cl} { $cl matrix OwnDevice }
# The Ed25519 key of our device DEV, as that device itself has it.
proc ::mxg::edOf {dev} {
    foreach cl {c e} {
        if {[devOf $cl] eq $dev} { return [dict get [$cl matrix Get device/$::mxg::ME/$dev] ed25519] }
    }
}

# The sync store's entries under PREFIX of tier TIER on client FROM taken
# by client TO as from the node (merged, its watchers told remote): what TO
# reads once FROM's items are sealed to it (the fixture's devices do not
# trust each other's OMEMO identities).
proc ::mxg::syncTo {from to tier prefix} {
    set T [$to sync tier $tier]
    foreach {key e} [[$from sync tier $tier] own_list $prefix -deleted 1] {
        set entry [dict create value [dict get $e value] ts [dict get $e ts] dev [dict get $e dev] \
            del [dict get $e del] u 0]
        $T Merge [::tacky_sync::BidOf tacky $key] \
            [dict create entries [dict create [::tacky_sync::EKey tacky $key] $entry] gc 0]
    }
}

# An entry KEY = VALUE (TS, by device DEV; DEL 1 a tombstone) of tier TIER
# taken by client CL as from the node.
proc ::mxg::remote {cl tier key value ts {dev 4242} {del 0}} {
    set entry [dict create value [expr {$del ? "" : $value}] ts $ts dev $dev del $del u 0]
    [$cl sync tier $tier] Merge [::tacky_sync::BidOf tacky $key] \
        [dict create entries [dict create [::tacky_sync::EKey tacky $key] $entry] gc 0]
}

# CL's seeds' entry in the sync store (secret tier, matrix-secrets): {TS
# BACKUP}, BACKUP its <backup/> parsed ("" for none); {0 ""} for no entry.
proc ::mxg::secrets {cl} {
    set e [[$cl sync tier secret] own_get matrix-secrets]
    if {$e eq ""} { return [list 0 ""] }
    set b [M jval [M jparse [dict get $e value]] backup]
    list [dict get $e ts] [expr {$b eq "" ? "" : [::tacky::core::xml::parse $b]}]
}

namespace eval ::mxg::gw {}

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

proc ::mxg::roomOfJid {jid} {
    dict for {id r} $::mxg::Rooms {
        if {[dict get $r jid] eq $jid} { return $id }
    }
    return ""
}

# A room's <room-info/>; a room with `powers` {mxid level} and `redact`
# also says each member's level and the redact level (AUDIT2 L4/B18), as
# the gateway does since; one without them is an older gateway's.
proc ::mxg::roomInfo {id} {
    set r [dict get $::mxg::Rooms $id]
    j room-info -ns $::mxg::NS -id $id -version 9 -direct [dict get $r direct] -power 100 \
        {*}[expr {[dict get $r encrypted] ? [list -encryption m.megolm.v1.aes-sha2 \
            -rotation_period_ms 604800000 -rotation_period_msgs [dict get $r rotation_msgs]] : {}}] \
        {*}[expr {[dict exists $r redact] ? [list -redact [dict get $r redact]] : {}}] {
        dict for {m st} [dict get $r members] {
            if {[dict exists $r powers]} {
                j member -id $m -membership $st -power [dict getdef [dict get $r powers] $m 0]
            } else {
                j member -id $m -membership $st
            }
        }
    }
}

proc ::mxg::gw::room-info {cl s q to} {
    set id [::mxg::roomOfJid $to]
    if {$id eq ""} { ::mxg::refuse $cl $s item-not-found; return }
    ::mxg::answer $cl $s result [::mxg::roomInfo $id]
}

# disco#info of a room JID (what a client asks around a MUC join): none here.
proc ::mxg::gw::query {cl s q to} {
    ::mxg::refuse $cl $s service-unavailable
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

# <backup/>: the homeserver's /room_keys, as the gateway proxies it
# (docs/protocol/matrix-e2e-0.md, "Key backup").
proc ::mxg::gw::backup {cl s q to} {
    if {!$::mxg::BackupOn} { ::mxg::refuse $cl $s feature-not-implemented; return }
    set op [lindex [dict get $q children] 0]
    set type [xsearch $s -get @type]
    set ns $::mxg::NS
    switch -- $type/[dict get $op tag] {
        get/version {
            if {$::mxg::BkCur eq ""} { ::mxg::refuse $cl $s item-not-found; return }
            set v [dict get $::mxg::BkVersions $::mxg::BkCur]
            ::mxg::answer $cl $s result [j backup -ns $ns {
                j version -id $::mxg::BkCur -algorithm [dict get $v algorithm] -count [::mxg::bkCount] \
                    -etag $::mxg::BkEtag -body [::mxg::M jtext [dict get $v auth]]
            }]
        }
        set/version {
            set id [incr ::mxg::BkSeq]
            dict set ::mxg::BkVersions $id [dict create algorithm [xsearch $op -get @algorithm] \
                auth [::mxg::M jparse [xsearch $op -get body]]]
            set ::mxg::BkCur $id
            ::mxg::answer $cl $s result [j backup -ns $ns { j version -id $id }]
        }
        set/delete {
            set id [xsearch $op -get @version]
            if {![dict exists $::mxg::BkVersions $id]} { ::mxg::refuse $cl $s item-not-found; return }
            dict unset ::mxg::BkVersions $id
            dict unset ::mxg::BkKeys $id
            if {$::mxg::BkCur eq $id} { set ::mxg::BkCur "" }
            ::mxg::answer $cl $s result
        }
        set/keys {
            set id [xsearch $op -get @version]
            if {$id ne $::mxg::BkCur} {
                ::mxg::answer $cl $s error [j error -type cancel {
                    j conflict -ns urn:ietf:params:xml:ns:xmpp-stanzas
                    j wrong-version -ns $::mxg::NS -current $::mxg::BkCur
                }]
                return
            }
            set body [xsearch $op -get body]
            lappend ::mxg::BkPuts [string length $body]
            set rooms [::mxg::M jget [::mxg::M jparse $body] rooms]
            foreach room [::mxg::M jkeys $rooms] {
                set ss [::mxg::M jget $rooms $room sessions]
                foreach sid [::mxg::M jkeys $ss] {
                    set new [::mxg::M jget $ss $sid]
                    set old [dict getdef $::mxg::BkKeys $id $room $sid ""]
                    if {$old eq "" || [::mxg::M jval $new first_message_index] < [::mxg::M jval $old first_message_index]} {
                        dict set ::mxg::BkKeys $id $room $sid $new
                    }
                }
            }
            incr ::mxg::BkEtag
            ::mxg::answer $cl $s result [j backup -ns $ns {
                j keys -version $id -count [::mxg::bkCount] -etag $::mxg::BkEtag
            }]
        }
        get/keys {
            set id [xsearch $op -get @version]
            set room [xsearch $op -get @room]
            set sid [xsearch $op -get @session]
            set after [xsearch $op -get @after]
            set all [dict getdef $::mxg::BkKeys $id $room {}]
            if {$sid ne ""} {
                set all [expr {[dict exists $all $sid] ? [dict create $sid [dict get $all $sid]] : {}}]
            }
            set ids [lsort [lmap k [dict keys $all] { if {$after ne "" && [string compare $k $after] <= 0} continue; set k }]]
            if {![llength $ids]} { ::mxg::refuse $cl $s item-not-found; return }
            set more [expr {[llength $ids] > $::mxg::BkPage}]
            set sessions [::mxg::M jobj]
            foreach k [lrange $ids 0 $::mxg::BkPage-1] { set sessions [::mxg::M jput $sessions $k [dict get $all $k]] }
            set out [::mxg::M jobj rooms [::mxg::M jobj $room [::mxg::M jobj sessions $sessions]]]
            ::mxg::answer $cl $s result [j backup -ns $ns {
                j keys -version $id -more $more -body [::mxg::M jtext $out]
            }]
        }
        default { ::mxg::refuse $cl $s bad-request }
    }
}

# The sessions on the current backup version.
proc ::mxg::bkCount {} {
    set n 0
    dict for {room ss} [dict getdef $::mxg::BkKeys $::mxg::BkCur {}] { incr n [dict size $ss] }
    return $n
}

# Our messages: a room event to bob's DM (to the peer, <sent/> back to the
# sender, a carbon to the account's other device).
proc ::mxg::message {cl s} {
    set to [xsearch $s -get @to]
    set td [xsearch $s to-device -ns $::mxg::NS -get node]
    if {$td ne ""} {
        # megolm-0 §3: to our own bare JID the server hands it to our other
        # resources; to bob's JID the gateway hands each device its own.
        lappend ::mxg::Got [list $cl $s]
        if {[dict exists $::mxg::Refuse to-device]} {
            # Not delivered: the stanza comes back as an error from where
            # it was sent.
            $cl conn feed [j message -type error -from $to -to [full $cl] -id [xsearch $s -get @id] {
                j #as-is $td
                j error -type cancel { j remote-server-not-found -ns urn:ietf:params:xml:ns:xmpp-stanzas }
            }]
            return
        }
        set type [xsearch $td -get @type]
        set size 0
        foreach d [xsearch $td device] { incr size [string length [xsearch $d -get body]] }
        lappend ::mxg::ToDeviceSizes $size
        set user [expr {$to eq "juliet@capulet.lit" ? $::mxg::ME : [userOfJid $to]}]
        foreach d [xsearch $td device] {
            set dev [xsearch $d -get @id]
            set content [M jparse [xsearch $d -get body]]
            lappend ::mxg::Events [list todevice $user $dev $type $content [devOf $cl]]
            if {$user eq $::mxg::BOB} { ::mxg::peer::onToDevice $dev $type $::mxg::ME [devOf $cl] $content }
        }
        if {$user eq $::mxg::ME} {
            set st [dict replace $s attrs [dict merge [dict get $s attrs] [dict create from [full $cl]]]]
            foreach other {c e} {
                if {$other eq $cl || [info commands ::$other] eq "" || $other in $::mxg::Deaf} continue
                if {$other in $::mxg::Hold} { dict lappend ::mxg::Held $other $st; continue }
                $other conn feed $st
            }
        }
        return
    }
    if {$to eq "juliet@capulet.lit"} return
    if {[lindex [split [lindex [split $to /] 0] @] end] ne $::mxg::GW} return
    set ev [xsearch $s event -ns $::mxg::NS -get node]
    set id [xsearch $s -get @id]
    set room [::mxg::roomOfJid [lindex [split $to /] 0]]
    set evid "\$e[incr ::mxg::EvSeq]"
    dict set ::mxg::Sent $id [list $evid $room]
    lappend ::mxg::Events [list message $cl $to [expr {$ev eq "" ? "" : [xsearch $ev -get @type]}] $evid \
        [expr {$ev eq "" ? [xsearch $s body -get body] : [::mxg::M jparse [xsearch $ev -get body]]}] $id]
    if {$ev ne ""} {
        $cl conn feed [j message -from $::mxg::GW -to [full $cl] {
            j sent -ns $::mxg::NS -id $id -event $evid -room $room
            j no-store -ns urn:xmpp:hints
        }]
        ::mxg::peer::onRoomEvent $room $evid [xsearch $ev -get @type] [::mxg::M jparse [xsearch $ev -get body]]
        if {$::mxg::SentCopies eq "before"} { ::mxg::sentCopies $cl $id $evid $room }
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
    if {$ev ne "" && $::mxg::SentCopies eq "after"} { ::mxg::sentCopies $cl $id $evid $room }
}

# The gateway's <sent/> of CL's event to the account's other online devices.
proc ::mxg::sentCopies {cl id evid room} {
    foreach other {c e} {
        if {$other eq $cl || [info commands ::$other] eq "" || $other in $::mxg::Deaf} continue
        $other conn feed [j message -from $::mxg::GW -to [full $other] {
            j sent -ns $::mxg::NS -id $id -event $evid -room $room
            j no-store -ns urn:xmpp:hints
        }]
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
            j event -ns $::mxg::NS -type $type -id $evid -room $room -sender [dict getdef $extra sender $::mxg::BOB] \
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
proc ::mxg::peer::sendFile {dev room name bytes mime {share 1} {w 0} {h 0} {caption ""}} {
    set g [outbound $dev $room $share]
    set enc [::mxg::M encrypt_file $bytes]
    set n [incr ::mxg::NextBlob]
    set url https://upload.capulet.lit/get/$n/$name
    set mxc mxc://matrix.org/bob$n
    set ::mxg::Blobs($url) [dict get $enc ciphertext]
    dict set ::mxg::MxcUrl $mxc $url
    set fileObj [::mxg::M jput [dict get $enc file] url [::mxg::M jstr $mxc]]
    set kind [expr {[string match image/* $mime] ? "image" : "file"}]
    set content [::mxg::M media_content $kind $name $mime [string length $bytes] $w $h 0 $fileObj "" $caption]
    sayContent $dev $room m.room.message $content $g
}

# An m.image from bob's DEV with a thumbnail_file: BYTES the picture,
# TBYTES the thumbnail (TMIME its type in thumbnail_info, TSIZE the size the
# event states, its real size when ""; SHARE 0 keeps the room key back, a
# late key). Answers the thumbnail's https url on the store, for a test to
# tamper with.
proc ::mxg::peer::sendImage {dev room name bytes mime tbytes tmime {tsize ""} {share 1}} {
    set g [outbound $dev $room $share]
    set enc [::mxg::M encrypt_file $bytes]
    set n [incr ::mxg::NextBlob]
    set url https://upload.capulet.lit/get/$n/$name
    set mxc mxc://matrix.org/bob$n
    set ::mxg::Blobs($url) [dict get $enc ciphertext]
    dict set ::mxg::MxcUrl $mxc $url
    set fileObj [::mxg::M jput [dict get $enc file] url [::mxg::M jstr $mxc]]
    set tenc [::mxg::M encrypt_file $tbytes]
    set tn [incr ::mxg::NextBlob]
    set turl https://upload.capulet.lit/get/$tn/thumb
    set tmxc mxc://matrix.org/bob$tn
    set ::mxg::Blobs($turl) [dict get $tenc ciphertext]
    dict set ::mxg::MxcUrl $tmxc $turl
    set tObj [::mxg::M jput [dict get $tenc file] url [::mxg::M jstr $tmxc]]
    if {$tsize eq ""} { set tsize [string length $tbytes] }
    set thumb [dict create src $tObj w 96 h 72 mime $tmime size $tsize]
    set content [::mxg::M media_content image $name $mime [string length $bytes] 640 480 0 $fileObj $thumb ""]
    sayContent $dev $room m.room.message $content $g
    return $turl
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
# The rows of CHAT a page shows (a handled placeholder is kept, hidden).
proc ::mxg::shown {cl chat} {
    lmap r [::mxg::rows $cl $chat] { if {[dict get $r attached_ts] != 0} continue; set r }
}
proc ::mxg::shownBodies {cl chat} { lmap r [::mxg::shown $cl $chat] { dict get $r body } }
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
# A client's download of URL: the path it landed at ("" when kept sealed),
# or the words it failed with. An automatic one comes from bob, a contact
# (the default autofetch is from contacts only).
proc ::mxg::fetch {cl url {auto 0}} {
    set ::mxg::got NONE
    set ::mxg::why ""
    $cl file download -url $url -auto $auto -from [expr {$auto ? $::mxg::BOBJID : ""}] \
        -command {set ::mxg::got} -onerror {set ::mxg::why}
    pump
    expr {$::mxg::got ne "NONE" ? $::mxg::got : "failed: $::mxg::why"}
}
# A client's download of URL read back through `file read` (an encrypted
# Matrix file is kept sealed at rest by default): its bytes, or the words
# the download failed with.
proc ::mxg::fetchBytes {cl url {auto 0}} {
    set got [fetch $cl $url $auto]
    if {[string match "failed: *" $got]} { return $got }
    $cl file read -url $url
}

# EXTRA: more of tacky_type's arguments (a media backend); SETUP: a script
# run after the fixture's own setup.
proc ::mxg::makeEnv {{extra {}} {setup {}}} {
    tacky_env -mock conn -capture-emit 1 -backend-args [concat {-transfer host} $extra] \
        -backend-client {-host capulet.lit -port 5222 -username juliet -password pass -resource balcony \
            -owner ::mxg::owner} \
        -extra-setup [string cat {
        # On (unset is on since 1.3.0; 0 in 1.2), said outright.
        [c cget -owner] setting set -key olm_enabled -value 1
        c matrix OnSetting olm_enabled 1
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
        } "\n" $setup] -extra-cleanup {
        catch {e destroy}
        foreach k {olm_enabled matrix_encrypt_dms} {
            catch {[c cget -owner] setting set -key $k -value ""}
        }
        removeDirectory matrix
    }
}

