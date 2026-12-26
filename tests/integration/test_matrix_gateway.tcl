# Matrix end-to-end encryption through a gateway that only translates
# (https://ns.another.im/megolm/0, docs/protocol/megolm-0.md §10) against a
# real server: a gateway in the test itself serves on the rig's component
# listener (helpers.tcl: server_component), identity gateway/matrix, and
# stands in for a Matrix homeserver and its user @bob:matrix.org at once.
# Romeo's device publishes its keys in its own PEP (the real server's),
# which the gateway reads as a homeserver's /keys/query would; bob's keys
# are the items of the node at bob%matrix.org@<gateway>, and his one-time
# key the answer to a <claim/> there. Bob's device is real crypto
# (tacky::olm with the protocol package, the code a device runs): he reads
# the room key romeo's device sends him by Olm in a <to-device/> message,
# decrypts the Megolm event, sends his own session back the same way (to
# romeo's bare JID, opened under romeo's fallback key, §4.3) and answers
# every text with "echo: " and the text. Everything crosses the server:
# to-device and room events as messages, the gateway's room iqs.
# (Until 2026-11-29 this gateway spoke matrix-e2e/0: device registration,
# key upload and the to-device queue by iq; megolm/0 has none of them.)
# Since 1.3.0 also a forward (text and file), a location, a sticker and a
# caption both ways, and a reaction known by its carbon's XMPP id getting
# its event id from the gateway's <sent/> or <event-id/>; the device's own
# files go up to the rig's https upload store (tls_ca_file the launcher's
# certificate).
# protocols: olm
# Runs on every rig: a Matrix gateway (an XEP-0114 component) needs only the
# server's component listener, which each of them has.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client
package require tacky::xmpp::component
package require tacky::olm
package require tacky::xmpp::matrix
# The call scenarios run on tests/client's mock media backend (the design's
# section 10.2: the signalling crosses the server, the SDP is generated).
lappend auto_path [file normalize [file join [file dirname [info script]] .. client]]
package require tacky::mockmedia

namespace eval ::test::mx_int {

    variable NS https://ns.another.im/megolm/0
    variable HOST "example.local"
    variable TIMEOUT 15000
    variable ROMEO "romeo@example.local"
    variable ME "@romeo:example.local"
    variable BOB "@bob:matrix.org"
    variable C ""
    variable Events {}
    variable _n 0

    proc M {cmd args} { tailcall ::tacky::xmpp::matrix::$cmd {*}$args }
    proc onEvent {h ev} {
        variable Events
        lappend Events $ev
        set [namespace current]::tick 1
    }
    proc gw {} { return [dict get [server_component] domain] }
    proc bobJid {} {
        variable BOB
        return [string map {: %} [string range $BOB 1 end]]@[gw]
    }
    proc attr {node name} {
        if {[dict exists $node attrs $name]} { return [dict get $node attrs $name] }
        return ""
    }
    proc child {node} { lindex [dict get $node children] 0 }

    # The gateway's tables, and bob's device.
    proc reset {} {
        variable G
        variable Bob
        variable BOB "@bob:matrix.org"
        catch {::tacky::olm account free [dict get $Bob acc]}
        # From the clock: a fresh store reads the case before in the archive,
        # and a <to-device/> or an event of an id it has read is a repeat
        # (MongooseIM, which had the last case's answer archived by then).
        set from [clock milliseconds]
        set G [dict create device "" keys "" fallback "" full "" room "" encrypted 0 seq $from \
            texts {} sent {} evseq $from media {} blobs {} mxcs {} calls {} plain 0 reads {} redacts {}]
        set ::test::mx_int::Fetched {}
        set acc [::tacky::olm account new]
        ::tacky::olm account generate_one_time_keys $acc 3
        set otks [M one_time_keys_json $acc $::test::mx_int::BOB BOBDEVICEX]
        ::tacky::olm account mark_published $acc
        set Bob [dict create acc $acc keys [M device_keys $acc $::test::mx_int::BOB BOBDEVICEX] \
            otks [lmap k [M jkeys $otks] { M jget $otks $k }] olm "" in {} out "" key0 ""]
    }

    # Romeo's device as the gateway reads it from his PEP node (§2, as a
    # homeserver's /keys/query is answered): the item of the device his
    # client runs now (earlier suites' devices of romeo stay in the node).
    proc readRomeo {} {
        variable G
        variable C
        variable NS
        variable ROMEO
        set dev [dict getdef [[tacky client $ROMEO] matrix own_keys] device_id ""]
        if {$dev eq ""} { return 0 }
        set ::test::mx_int::_items ""
        tacky::xmpp::component request $C [j iq -type get -to $ROMEO {
            j pubsub -ns http://jabber.org/protocol/pubsub { j items -node $NS }
        }] -command [list apply {{r} { set ::test::mx_int::_items $r }}]
        set end [expr {[clock milliseconds] + 10000}]
        while {$::test::mx_int::_items eq "" && [clock milliseconds] < $end} {
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
        set r $::test::mx_int::_items
        if {$r eq "" || ![dict get $r ok]} { return 0 }
        foreach ps [xsearch [dict get $r node] pubsub] {
            foreach its [xsearch $ps items] {
                foreach it [xsearch $its item] {
                    if {[attr $it id] ne $dev} continue
                    set d [child $it]
                    foreach c [dict get $d children] {
                        switch -- [dict get $c tag] {
                            keys { dict set G keys [M jparse [dict get $c body]] }
                            fallback { dict set G fallback [M jparse [dict get $c body]] }
                        }
                    }
                    dict set G device $dev
                    return 1
                }
            }
        }
        return 0
    }
    proc deviceKeys {} {
        variable G
        if {[dict get $G keys] eq ""} { readRomeo }
        dict get $G keys
    }
    # Bob's node at his JID on the gateway (§10): his one device.
    proc bobNode {} {
        variable NS
        variable Bob
        j pubsub -ns http://jabber.org/protocol/pubsub {
            j items -node $NS {
                j item -id BOBDEVICEX {
                    j device -ns $NS -id BOBDEVICEX { j keys -body [M jtext [dict get $Bob keys]] }
                }
            }
        }
    }
    proc onPubsub {h req} {
        if {[attr $req to] ne [bobJid]} { tacky::xmpp::component fail item-not-found }
        tacky::xmpp::component reply $h $req [bobNode]
    }

    proc onGet {h req} {
        variable NS
        variable G
        variable Bob
        set q [child $req]
        switch -- [dict get $q tag] {
            claim {
                # §4.1 at the gateway: bob's one-time keys, one per claim.
                tacky::xmpp::component reply $h $req [j claim -ns $NS {
                    foreach k [dict get $q children] {
                        if {[attr $k device] ne "BOBDEVICEX" || ![llength [dict get $Bob otks]]} {
                            j missing -device [attr $k device]
                            continue
                        }
                        set ko [lindex [dict get $Bob otks] 0]
                        dict set Bob otks [lrange [dict get $Bob otks] 1 end]
                        j key -device BOBDEVICEX -id signed_curve25519:x -fallback 0 -body [M jtext $ko]
                    }
                }]
            }
            room-info {
                if {[dict get $G room] eq ""} { tacky::xmpp::component fail item-not-found }
                tacky::xmpp::component reply $h $req [roomInfo]
            }
            event-id {
                set id [attr $q id]
                if {![dict exists $G sent $id]} { tacky::xmpp::component fail item-not-found }
                tacky::xmpp::component reply $h $req [j event-id -ns $NS -event [dict get $G sent $id] \
                    -room [dict get $G room]]
            }
            media-fetch {
                # Where the gateway's copy of a file is: here, a blob the
                # test's own HTTP server gives out (the rig has no upload
                # store; a real gateway re-hosts on the server's).
                set mxc [attr $q mxc]
                if {![dict exists $G media $mxc]} { tacky::xmpp::component fail item-not-found }
                lappend ::test::mx_int::Fetched $mxc
                tacky::xmpp::component reply $h $req [j media-fetch -ns $NS -url [dict get $G media $mxc] \
                    -size [string length [dict get $G blobs [dict get $G media $mxc]]]]
            }
            media-id {
                set url [attr $q url]
                if {![dict exists $G mxcs $url]} { dict set G mxcs $url "mxc://example.local/[dict size [dict get $G mxcs]]" }
                tacky::xmpp::component reply $h $req [j media-id -ns $NS -mxc [dict get $G mxcs $url]]
            }
            default { tacky::xmpp::component fail feature-not-implemented }
        }
    }

    # The test's HTTP server, standing in for the server's upload store:
    # GET /<path> answers the blob stored under that url.
    variable Http ""
    variable HttpPort 0
    variable Fetched {}
    proc httpUp {} {
        variable Http
        variable HttpPort
        if {$Http ne ""} return
        set Http [socket -server [namespace current]::httpAccept -myaddr 127.0.0.1 0]
        set HttpPort [lindex [fconfigure $Http -sockname] 2]
    }
    proc httpDown {} {
        variable Http
        catch {close $Http}
        set Http ""
    }
    proc httpAccept {ch addr port} {
        fconfigure $ch -translation binary -blocking 0
        fileevent $ch readable [list [namespace current]::httpRead $ch]
    }
    proc httpRead {ch} {
        variable G
        variable HttpPort
        if {[catch {gets $ch line} n] || $n < 0} {
            if {[eof $ch]} { catch {close $ch} }
            return
        }
        if {![regexp {^GET (\S+) } $line -> path]} return
        # The headers to the blank line, then the answer.
        while {[gets $ch h] > 0} {}
        set url http://127.0.0.1:$HttpPort$path
        if {[dict exists $G blobs $url]} {
            set body [dict get $G blobs $url]
            puts -nonewline $ch "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: [string length $body]\r\nConnection: close\r\n\r\n$body"
        } else {
            puts -nonewline $ch "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        catch {flush $ch}
        catch {close $ch}
    }

    # Bob sends the file NAME of BYTES: Element's EncryptedFile (AES-CTR
    # under a fresh key, the SHA-256 of the ciphertext) inside his Megolm
    # event, the ciphertext a blob of the test's HTTP server the gateway's
    # <media-fetch/> names.
    proc bobSendsFile {name bytes mime} {
        variable Bob
        variable G
        variable HttpPort
        set enc [M encrypt_file $bytes]
        set n [dict size [dict get $G media]]
        set mxc mxc://matrix.org/bobfile$n
        set url http://127.0.0.1:$HttpPort/bob/$n/$name
        dict set G blobs $url [dict get $enc ciphertext]
        dict set G media $mxc $url
        set fileObj [M jput [dict get $enc file] url [M jstr $mxc]]
        set content [M media_content [expr {[string match image/* $mime] ? "image" : "file"}] $name $mime \
            [string length $bytes] 0 0 0 $fileObj]
        bobEvent m.room.message $content
    }

    proc roomInfo {} {
        variable NS
        variable G
        # An unencrypted DM (G plain) has no algorithm.
        set enc {}
        if {![dict get $G plain]} {
            set enc {-encryption m.megolm.v1.aes-sha2 -rotation_period_ms 604800000 -rotation_period_msgs 100}
        }
        j room-info -ns $NS -id [dict get $G room] -version 9 -direct 1 -power 100 {*}$enc {
            j member -id $::test::mx_int::ME -membership join
            j member -id $::test::mx_int::BOB -membership join
        }
    }

    proc onSet {h req} {
        variable NS
        variable G
        variable Bob
        set q [child $req]
        switch -- [dict get $q tag] {
            encryption {
                if {[dict get $G room] eq ""} { dict set G room "!dm[clock clicks]:matrix.org" }
                tacky::xmpp::component reply $h $req [roomInfo]
            }
            redact {
                dict lappend G redacts [attr $q event]
                tacky::xmpp::component reply $h $req [j sent -ns $NS -event "\$red1"]
            }
            default { tacky::xmpp::component fail feature-not-implemented }
        }
    }

    # Bob's device reads an Olm message of romeo's device.
    proc bobToDevice {type content} {
        variable Bob
        if {$type ne "m.room.encrypted"} return
        set me [::tacky::olm account identity [dict get $Bob acc]]
        set b [M olm_body $content [dict get $me curve25519]]
        set r [::tacky::olm session inbound [dict get $Bob acc] [dict get $b sender_key] [dict get $b body]]
        dict set Bob olm [dict get $r session]
        set dk [deviceKeys]
        set dev [M jval $dk device_id]
        set p [M olm_check [encoding convertfrom utf-8 [dict get $r plaintext]] $::test::mx_int::ME \
            [M jval $dk keys ed25519:$dev] $::test::mx_int::BOB [dict get $me ed25519]]
        if {[M jval $p type] eq "m.room_key"} {
            set c [M jget $p content]
            dict set Bob in [M jval $c session_id] [::tacky::olm inbound new [M jval $c session_key]]
        }
    }

    # Romeo's room events: bob reads them and answers each text with an echo;
    # a call event (plain, in an unencrypted DM) is kept in G calls as
    # {type content}.
    proc onMessage {h node} {
        variable NS
        variable G
        # Romeo's device's full JID, for the <sent/> to his devices.
        if {[string match */* [attr $node from]]} { dict set G full [attr $node from] }
        # A to-device message to bob (§3, §10): the content for his device.
        foreach td [dict get $node children] {
            if {[dict get $td tag] ne "to-device"} continue
            foreach d [dict get $td children] {
                if {[attr $d id] in {BOBDEVICEX *}} {
                    after idle [list [namespace current]::bobToDevice [attr $td type] [M jparse [dict get $d body]]]
                }
            }
            return
        }
        set ev ""
        foreach c [dict get $node children] {
            if {[dict get $c tag] eq "event"} { set ev $c }
        }
        if {$ev ne "" && [string match m.call.* [attr $ev type]]} {
            dict lappend G calls [list [attr $ev type] [M jparse [dict get $ev body]] plain]
            set [namespace current]::tick 1
            return
        }
        if {$ev eq "" || [attr $ev type] ne "m.room.encrypted"} return
        dict incr G evseq
        set evid "\$e[dict get $G evseq]"
        dict set G sent [attr $node id] $evid
        tacky::xmpp::component send $h [j message -to [attr $node from] {
            j sent -ns $NS -id [attr $node id] -event $evid -room [dict get $G room]
            j no-store -ns urn:xmpp:hints
        }]
        after idle [list [namespace current]::bobReads [M jparse [dict get $ev body]]]
    }

    proc bobReads {content} {
        variable Bob
        variable G
        set sid [M jval $content session_id]
        if {![dict exists $Bob in $sid]} return
        set r [::tacky::olm inbound decrypt [dict get $Bob in $sid] [M jval $content ciphertext]]
        set p [M megolm_check [encoding convertfrom utf-8 [dict get $r plaintext]] [dict get $G room]]
        if {[string match m.call.* [M jval $p type]]} {
            dict lappend G calls [list [M jval $p type] [M jget $p content] megolm]
            set [namespace current]::tick 1
            return
        }
        # What bob read, every event: {type content}; a text he answers.
        dict lappend G reads [list [M jval $p type] [M jget $p content]]
        if {[M jval $p type] ne "m.room.message" || [M jval $p content msgtype] ne "m.text"} {
            set [namespace current]::tick 1
            return
        }
        set text [M jval $p content body]
        dict lappend G texts $text
        bobSays "echo: $text"
    }

    # The last event of TYPE bob read: its content, "" for none.
    proc bobRead {type} {
        variable G
        set out ""
        foreach r [dict get $G reads] {
            if {[lindex $r 0] eq $type} { set out [lindex $r 1] }
        }
        return $out
    }
    # How many events bob read.
    proc bobReadCount {} { llength [dict get $::test::mx_int::G reads] }

    # Bob writes to romeo: his session's key shared to romeo's device first.
    proc bobSays {text} {
        bobSends m.room.message [M jobj msgtype [M jstr m.text] body [M jstr $text]] $text
    }

    # Bob's room event TYPE with CONTENT inside Megolm (KEY names its event
    # id in G bobEvents).
    proc bobSends {type content {key ""}} {
        variable Bob
        variable G
        variable C
        variable NS
        if {[dict get $Bob out] eq ""} {
            set g [::tacky::olm group new]
            dict set Bob out $g
            dict set Bob key0 [::tacky::olm group session_key $g]
            set dk [deviceKeys]
            set dev [M jval $dk device_id]
            set curve [M jval $dk keys curve25519:$dev]
            # Romeo's fallback key (§4.3): bob's server has no claim of his.
            set fb [dict get $G fallback]
            set otk [M jval $fb [lindex [M jkeys $fb] 0] key]
            set s [::tacky::olm session outbound [dict get $Bob acc] $curve $otk]
            set me [::tacky::olm account identity [dict get $Bob acc]]
            set plain [M olm_wrap $::test::mx_int::BOB [dict get $me ed25519] $::test::mx_int::ME \
                [M jval $dk keys ed25519:$dev] m.room_key \
                [M room_key [dict get $G room] [::tacky::olm group id $g] [dict get $Bob key0]]]
            set enc [::tacky::olm session encrypt $s [encoding convertto utf-8 $plain]]
            set olmc [M olm_event [dict get $me curve25519] $curve [dict get $enc type] [dict get $enc body]]
            dict incr G seq
            tacky::xmpp::component send $C [j message -type chat -from [bobJid] -to $::test::mx_int::ROMEO \
                    -id td[dict get $G seq] {
                j to-device -ns $NS -type m.room.encrypted -txn t[dict get $G seq] {
                    j device -id $dev -body [M jtext $olmc]
                }
                j store -ns urn:xmpp:hints
            }]
        }
        set evid [bobEvent $type $content]
        if {$key ne ""} { dict set G bobEvents $key $evid }
        return $evid
    }

    # Bob's Megolm event of TYPE and CONTENT to romeo (his session shared
    # first: bobSays makes it); the event id.
    proc bobEvent {type content} {
        variable Bob
        variable G
        variable C
        variable NS
        if {[dict get $Bob out] eq ""} { bobSays "" }
        set g [dict get $Bob out]
        set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 [M megolm_wrap [dict get $G room] \
            $type $content]]]
        set me [::tacky::olm account identity [dict get $Bob acc]]
        set ev [M megolm_event [dict get $me curve25519] BOBDEVICEX [::tacky::olm group id $g] $ct]
        dict incr G evseq
        set evid "\$b[dict get $G evseq]"
        tacky::xmpp::component send $C [j message -type chat -to $::test::mx_int::ROMEO -from [bobJid] -id x$evid {
            j body -body "Encrypted message (Matrix)"
            j encryption -ns urn:xmpp:eme:0 -namespace $NS -name Matrix
            j event -ns $NS -type m.room.encrypted -id $evid -room [dict get $G room] \
                -sender $::test::mx_int::BOB -body [M jtext $ev]
            j store -ns urn:xmpp:hints
        }]
        return $evid
    }

    # disco#info of a Matrix user's JID on the gateway.
    proc onUserDisco {h kind to node from} {
        variable NS
        if {$kind ne "info"} { return {} }
        dict create identities {{category account type registered}} features [list $NS $NS#calls]
    }

    # Bob's plain room event (an unencrypted DM): the gateway's forwarded
    # <event/>.
    proc bobPlain {type content} {
        variable G
        variable C
        variable NS
        dict incr G evseq
        set evid "\$p[dict get $G evseq]"
        tacky::xmpp::component send $C [j message -type chat -to $::test::mx_int::ROMEO -from [bobJid] -id x$evid {
            j event -ns $NS -type $type -id $evid -room [dict get $G room] \
                -sender $::test::mx_int::BOB -body [M jtext $content]
            j store -ns urn:xmpp:hints
        }]
    }

    proc onPresence {h node} {
        set u [lindex [split [attr $node from] /] 0]
        switch -- [attr $node type] {
            subscribe {
                tacky::xmpp::component send $h [j presence -type subscribed -to $u]
                tacky::xmpp::component send $h [j presence -to $u]
            }
            probe { tacky::xmpp::component send $h [j presence -to $u] }
        }
    }

    proc componentUp {} {
        variable C
        variable Events
        variable TIMEOUT
        variable NS
        if {$C ne "" && [dict get [tacky::xmpp::component status $C] ready]} return
        if {$C eq ""} {
            set c [server_component]
            set C [tacky::xmpp::component new -domain [dict get $c domain] \
                -secret [dict get $c secret] -host [server_address] -port [dict get $c port] \
                -name Matrix -backoff {500} -command [namespace current]::onEvent]
            tacky::xmpp::component disco $C identity gateway matrix -name Matrix
            tacky::xmpp::component disco $C feature $NS
            # The gateway forwards m.call.* events both ways (design §10.2):
            # on G and on its users' JIDs.
            tacky::xmpp::component disco $C feature $NS#calls
            tacky::xmpp::component disco $C entity [namespace current]::onUserDisco
            tacky::xmpp::component handle $C iq get $NS [namespace current]::onGet
            tacky::xmpp::component handle $C iq set $NS [namespace current]::onSet
            tacky::xmpp::component handle $C iq get http://jabber.org/protocol/pubsub [namespace current]::onPubsub
            tacky::xmpp::component handle $C message [namespace current]::onMessage
            tacky::xmpp::component handle $C presence [namespace current]::onPresence
        }
        tacky::xmpp::component connect $C
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {![dict get [tacky::xmpp::component status $C] ready]} {
            if {[clock milliseconds] > $end} { error "the gateway never became ready: $Events" }
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
    }

    proc componentDown {} {
        variable C
        if {$C eq ""} return
        catch {tacky::xmpp::component destroy $C}
        set C ""
    }

    proc until {script want} {
        variable TIMEOUT
        set end [expr {[clock milliseconds] + $TIMEOUT}]
        while {[set got [uplevel 1 $script]] ne $want} {
            if {[clock milliseconds] > $end} { return $got }
            set tid [after 50 [list set [namespace current]::tick 0]]
            vwait [namespace current]::tick
            after cancel $tid
        }
        return $got
    }

    proc bringUp {} {
        variable HOST
        variable ROMEO
        reset
        httpUp
        componentUp
        server_tacky
        # On (unset is on since 1.3.0), said outright.
        tacky setting set -key olm_enabled -value 1
        # The rig's upload store (a file of ours goes up there) is https
        # under the launcher's certificate.
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account enable -acc $ROMEO
        wait_events {
            {conn <State> -acc romeo@example.local -state connected}
            {message <CatchupDone> -acc romeo@example.local -jid ""}
        }
        set acc [tacky client $ROMEO]
        if {[$acc roster subscription -jid [gw]] ni {to both}} {
            $acc roster subscribe -jid [gw]
            if {[until { $acc roster subscription -jid [gw] } to] ni {to both}} {
                error "the gateway never approved the subscription"
            }
        }
        # The gateway is asked once its subscription is in: as at a
        # reconnect, the module walks the roster's transports.
        ::tacky::disco::ask $acc [gw] [list $acc matrixgateway OnDisco [gw]]
        if {[until { $acc matrix IsMatrix [bobJid] } 1] ne 1} { error "the gateway is not seen as Matrix" }
        if {[until { readRomeo } 1] ne 1} {
            error "the device's item never reached its node"
        }
    }

    proc cleanup {} {
        # Romeo's subscription to the gateway goes with the suite: it lives
        # in the server's roster, and a later suite on the same rig would
        # find him registered with this component's domain.
        catch {
            # By name: [roster get] does not list a transport.
            set acc [tacky client romeo@example.local]
            if {[$acc roster subscription -jid [gw]] ne ""} {
                $acc roster remove -jid [gw]
                set end [expr {[clock milliseconds] + 3000}]
                while {[clock milliseconds] < $end && [$acc roster subscription -jid [gw]] ne ""} {
                    after 100 {set ::test::mx_int::_tick 1}
                    vwait ::test::mx_int::_tick
                }
            }
        }
        catch {tacky setting set -key olm_enabled -value ""}
        catch {tacky setting set -key tls_ca_file -value ""}
        catch {tacky destroy}
        httpDown
    }

    # The rows of the case: earlier cases' events from the archive (no key
    # here, a placeholder) are not.
    proc rows {acc chat} {
        lmap r [$acc message messagestore rows $chat] {
            if {[dict get $r kind] ne "message" || [dict get $r notice] ne ""} continue
            if {[dict get $r unreadable] ne "" || [string match unreadable:* [dict get $r encryption]]} continue
            set r
        }
    }
    proc bodies {acc chat} { lmap r [rows $acc $chat] { dict get $r body } }
    proc rowOf {acc evid} {
        foreach x [rows $acc [bobJid]] { if {[dict get $x origin_id] eq $evid} { return $x } }
        return ""
    }
    proc retractedOf {acc evid} {
        set x [rowOf $acc $evid]
        expr {$x eq "" ? "" : [dict get $x retracted]}
    }

    set common {
        -constraints withServer
        -setup { ::test::mx_int::bringUp }
        -cleanup { ::test::mx_int::cleanup }
    }

    test matrix-int-the-gateway-reads-the-device-from-pep \
        {romeo's device registers nothing with the gateway: the gateway reads its self-signed keys and fallback key from romeo's PEP node (§2, §10), its id §1.2's sixteen letters, and romeo's device reads bob's devices from bob's node at the gateway} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            set acc [tacky client $ROMEO]
            set dev [dict get $G device]
            set fb [dict get $G fallback]
            $acc message send -chat [bobJid] -body "who is there"
            until { llength [$acc matrix devices -mxid $::test::mx_int::BOB] } 1
            list [regexp {^[A-Z2-7]{16}$} $dev] \
                [dict exists [M check_device_keys [deviceKeys] $::test::mx_int::ME $dev] ed25519] \
                [llength [M jkeys $fb]] [expr {[dict get [$acc matrix own_keys] device_id] eq $dev}] \
                [lmap d [$acc matrix devices -mxid $::test::mx_int::BOB] { dict get $d device_id }]
        } -result {1 1 1 1 BOBDEVICEX}

    test matrix-int-an-encrypted-dm-both-ways \
        {romeo writes to bob: the DM is created encrypted, the room key reaches bob's device by Olm in a <to-device/> message through the gateway, he reads the Megolm event and answers; his echo, his own key sent back the same way, is a matrix row on romeo's device} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            set acc [tacky client $ROMEO]
            $acc message send -chat [bobJid] -body "wherefore art thou"
            set back [until { bodies $acc [bobJid] } [list "wherefore art thou" "echo: wherefore art thou"]]
            set echo [lindex [rows $acc [bobJid]] end]
            list [dict get $G texts] $back [dict get $echo encryption] \
                [expr {[dict get $echo sender_fp] eq [dict get [::tacky::olm account identity [dict get $::test::mx_int::Bob acc]] ed25519]}] \
                [dict get [lindex [rows $acc [bobJid]] 0] server_status] \
                [dict get [$acc matrix state -jid [bobJid]] encrypted]
        } -result {{{wherefore art thou}} {{wherefore art thou} {echo: wherefore art thou}} matrix 1 {} 1}

    test matrix-int-a-redaction-retracts-with-history \
        {bob redacts his echo: romeo's row is retracted with its text kept as a revision, no row gone} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            variable C
            variable NS
            set acc [tacky client $ROMEO]
            $acc message send -chat [bobJid] -body "but soft"
            until { expr {"echo: but soft" in [bodies $acc [bobJid]]} } 1
            set n [llength [rows $acc [bobJid]]]
            set evid [dict get $G bobEvents "echo: but soft"]
            tacky::xmpp::component send $C [j message -type chat -to $ROMEO -from [bobJid] -id red1 {
                j event -ns $NS -type m.room.redaction -id {$red9} -room [dict get $G room] \
                    -sender $::test::mx_int::BOB -redacts $evid -body "{}"
            }]
            set got [until { retractedOf $acc $evid } 1]
            set row [rowOf $acc $evid]
            list $got [expr {[llength [rows $acc [bobJid]]] == $n}] \
                [lindex [lmap v [$acc message revisions -chat [bobJid] -id [row_id_of $acc [bobJid] [dict get $row timestamp]]] { dict get $v body }] 0]
        } -result {1 1 {echo: but soft}}

    test matrix-int-a-file-from-bob-is-fetched-and-decrypted \
        {bob's m.file with an EncryptedFile inside Megolm: romeo's row carries the share (its name, size and type, the mxc with the key), and file download asks the gateway where the copy is (<media-fetch/>), fetches it from there, checks the SHA-256 and decrypts it to bob's bytes; a copy changed on the way is refused} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            set acc [tacky client $ROMEO]
            $acc message send -chat [bobJid] -body "send me the letter"
            until { expr {"echo: send me the letter" in [bodies $acc [bobJid]]} } 1
            set bytes [string repeat "Romeo, Romeo! " 300]
            bobSendsFile letter.txt $bytes text/plain
            set n [llength [rows $acc [bobJid]]]
            until { llength [rows $acc [bobJid]] } [expr {$n + 1}]
            set row [lindex [rows $acc [bobJid]] end]
            set att [lindex [dict getdef $row attachments {}] 0]
            set out [list [dict get $row encryption] [dict getdef $att name ""] [dict getdef $att size ""] \
                [dict getdef $att mime ""] [regexp {^mxc://matrix.org/bobfile[0-9]+#[0-9a-f]{160}$} [dict getdef $att url ""]]]
            set ::test::mx_int::landed ""
            # Kept sealed at rest by default: the bytes through `file read`.
            $acc file download -url [dict get $att url] \
                -command {apply {{args} { set ::test::mx_int::landed ok }}} -onerror {set ::test::mx_int::landed}
            until { expr {$::test::mx_int::landed ne ""} } 1
            set back [$acc file read -url [dict get $att url]]
            lappend out $::test::mx_int::landed [expr {$back eq $bytes}] [llength $::test::mx_int::Fetched]
            # A second file, its stored ciphertext changed.
            bobSendsFile doc.pdf [string repeat "pdf " 100] application/pdf
            until { llength [rows $acc [bobJid]] } [expr {$n + 2}]
            set att2 [lindex [dict get [lindex [rows $acc [bobJid]] end] attachments] 0]
            set url [dict get $G media [dict get [M media_parse [dict get $att2 url]] mxc]]
            set b [dict get $G blobs $url]
            dict set G blobs $url [string replace $b 10 10 [expr {[string index $b 10] eq "a" ? "b" : "a"}]]
            set ::test::mx_int::landed ""
            $acc file download -url [dict get $att2 url] \
                -command {apply {{args} { set ::test::mx_int::landed ok }}} -onerror {set ::test::mx_int::landed}
            until { expr {$::test::mx_int::landed ne ""} } 1
            lappend out $::test::mx_int::landed
        } -result {matrix letter.txt 4200 text/plain 1 ok 1 1 {decrypt: the file's SHA-256 does not match}}

    # ---- since 1.3.0: forwards, locations, stickers, captions, reactions ------

    # A blob of the test's HTTP server at PATH holding BYTES: its url.
    proc blob {path bytes} {
        variable G
        variable HttpPort
        set url http://127.0.0.1:$HttpPort/$path
        dict set G blobs $url $bytes
        return $url
    }

    # The DM up and bob's Megolm session with it (his echo of TEXT read).
    proc dmUp {acc text} {
        $acc message send -chat [bobJid] -body $text
        if {[until { expr {"echo: $text" in [bodies $acc [bobJid]]} } 1] ne 1} { error "no echo of $text" }
    }

    test matrix-int-a-forward-is-what-was-said \
        {romeo forwards bob's echo and bob's file into the encrypted DM: an m.text of the words alone (no m.relates_to), and the file fetched through <media-fetch/>, decrypted, encrypted anew, uploaded to the account's store and sent as an m.file of its own under a new mxc; the forward header on romeo's rows} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            set acc [tacky client $ROMEO]
            dmUp $acc "o happy dagger"
            set echo [lindex [rows $acc [bobJid]] end]
            set n [bobReadCount]
            $acc message forward -chat [bobJid] -id [row_id_of $acc [bobJid] [dict get $echo timestamp]] -to [bobJid]
            until { expr {[bobReadCount] > $n} } 1
            set c [bobRead m.room.message]
            set out [list [M jval $c msgtype] [M jval $c body] [M jhas $c m.relates_to] \
                [llength [lmap r [rows $acc [bobJid]] { if {[dict get $r forward] eq ""} continue; set r }]]]
            # Bob echoes the forwarded words too: that row in first, or it
            # lands after the file's and is taken for it.
            until { llength [lmap r [rows $acc [bobJid]] { if {[dict get $r body] ne "echo: echo: o happy dagger"} continue; set r }] } 1
            bobSendsFile dagger.txt [string repeat "thy drugs are quick " 40] text/plain
            set n [llength [rows $acc [bobJid]]]
            until { llength [rows $acc [bobJid]] } [expr {$n + 1}]
            set frow [lindex [rows $acc [bobJid]] end]
            set reads [bobReadCount]
            $acc message forward -chat [bobJid] -id [row_id_of $acc [bobJid] [dict get $frow timestamp]] -to [bobJid]
            until { expr {[M jval [bobRead m.room.message] msgtype] eq "m.file"} } 1
            set c [bobRead m.room.message]
            lappend out [M jval $c msgtype] [M jval $c body] [string match mxc://example.local/* [M jval $c file url]] \
                [llength $::test::mx_int::Fetched]
        } -result {m.text {echo: o happy dagger} 0 1 m.file dagger.txt 1 1}

    test matrix-int-a-location-both-ways \
        {romeo's send_location is an m.location with its geo: URI and MSC3488's location in Megolm; bob's m.location is a location row on romeo's device} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            set acc [tacky client $ROMEO]
            dmUp $acc "where art thou"
            tacky message send_location -acc $ROMEO -jid [bobJid] -lat 45.4384 -lon 10.9916 -name Verona
            until { expr {[bobRead m.room.message] ne "" && [M jval [bobRead m.room.message] msgtype] eq "m.location"} } 1
            set c [bobRead m.room.message]
            set out [list [M jval $c geo_uri] [M jval $c org.matrix.msc3488.location description]]
            set n [llength [rows $acc [bobJid]]]
            bobEvent m.room.message [M location_content "geo:43.7696,11.2558;u=15" "Florence" "Florence"]
            until { llength [rows $acc [bobJid]] } [expr {$n + 1}]
            set m [lindex [dict get [$acc message messagestore get latest [bobJid]] messages] end]
            lappend out [dict get $m content type] [dict get $m content lat] [dict get $m content name]
        } -result {geo:45.4384,10.9916 Verona location 43.7696 Florence}

    test matrix-int-a-sticker-both-ways \
        {romeo's sticker (its picture from its url) is an m.sticker with its picture an EncryptedFile on the account's store; bob's m.sticker is a sticker row on romeo's device} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            set acc [tacky client $ROMEO]
            dmUp $acc "a token"
            set png [string repeat "\x89PNG rose " 40]
            set url [blob pack/rose.png $png]
            $acc message send -chat [bobJid] -body Rose -sticker [dict create pack p1 \
                attachment [dict create url $url mime image/png desc Rose width 64 height 64 size [string length $png]]]
            until { expr {[bobRead m.sticker] ne ""} } 1
            set c [bobRead m.sticker]
            set out [list [M jval $c body] [M jval $c info mimetype] [string match mxc://example.local/* [M jval $c file url]] \
                [dict get [lindex [rows $acc [bobJid]] end] sticker]]
            set enc [M encrypt_file $png]
            set mxc mxc://matrix.org/bobsticker
            dict set G media $mxc [blob bob/sticker.png [dict get $enc ciphertext]]
            set n [llength [rows $acc [bobJid]]]
            bobEvent m.sticker [M sticker_content Cat image/png [string length $png] 64 64 \
                [M jput [dict get $enc file] url [M jstr $mxc]]]
            until { llength [rows $acc [bobJid]] } [expr {$n + 1}]
            set r [lindex [rows $acc [bobJid]] end]
            lappend out [dict get $r sticker] [dict get $r body] [dict get [lindex [dict get $r attachments] 0] mime]
        } -result {Rose image/png 1 1 1 Cat image/png}

    test matrix-int-a-caption-is-the-files-body \
        {romeo's send_file -caption is one m.file whose body is the caption and filename the name (MSC2530); bob's m.image whose body differs from its filename is a row whose body is the caption} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            set acc [tacky client $ROMEO]
            dmUp $acc "a letter"
            set dir [makeDirectory mxcap]
            set path [file join $dir letter.txt]
            set f [open $path wb]; puts -nonewline $f "good night, good night"; close $f
            set n [bobReadCount]
            tacky message send_file -acc $ROMEO -chat [bobJid] -path $path -caption "parting is such sweet sorrow"
            until { expr {[M jval [bobRead m.room.message] msgtype] eq "m.file"} } 1
            set c [bobRead m.room.message]
            set out [list [M jval $c body] [M jval $c filename] [expr {[bobReadCount] - $n}]]
            set enc [M encrypt_file "picture bytes"]
            set mxc mxc://matrix.org/bobpic
            dict set G media $mxc [blob bob/pic.png [dict get $enc ciphertext]]
            set k [llength [rows $acc [bobJid]]]
            bobEvent m.room.message [M media_content image balcony.png image/png 13 0 0 0 \
                [M jput [dict get $enc file] url [M jstr $mxc]] "" "the balcony"]
            until { llength [rows $acc [bobJid]] } [expr {$k + 1}]
            set r [lindex [rows $acc [bobJid]] end]
            lappend out [dict get $r body] [dict get [lindex [dict get $r attachments] 0] name]
        } -cleanup { removeDirectory mxcap; ::test::mx_int::cleanup } \
          -result {{parting is such sweet sorrow} letter.txt 1 {the balcony} balcony.png}

    test matrix-int-a-reaction-known-by-its-xmpp-id \
        {a reaction this device knows only by the XMPP id of its carbon (as one made on another device): the gateway's <sent/> naming that id, crossing the server, gives it its event id back; one with no such <sent/> asks <event-id/> through the server and redacts the right event} \
        {*}$common \
        -body {
            variable G
            variable ROMEO
            variable C
            variable NS
            set acc [tacky client $ROMEO]
            dmUp $acc "react to this"
            set ts [dict get [lindex [rows $acc [bobJid]] end] timestamp]
            set oidOf {apply {{evid} { dict for {k v} [dict get $::test::mx_int::G sent] { if {$v eq $evid} { return $k } }; return "" }}}
            # One: the <sent/> a gateway sends the account's other devices.
            set before [dict get $G evseq]
            $acc message react -chat [bobJid] -id [row_id_of $acc [bobJid] $ts] -emoji 👍
            until { expr {[dict get $G evseq] > $before} } 1
            set ev1 "\$e[dict get $G evseq]"
            until { $acc matrix Has reactev/$ev1 } 1
            set oid1 [{*}$oidOf $ev1]
            $acc matrix RekeyReaction $ev1 $oid1
            tacky::xmpp::component send $C [j message -to [dict get $G full] {
                j sent -ns $NS -id $oid1 -event $ev1 -room [dict get $G room]
                j no-store -ns urn:xmpp:hints
            }]
            set out [list [until { $acc matrix Has reactev/$ev1 } 1]]
            # Two: no <sent/>; the take-back asks first.
            set before [dict get $G evseq]
            $acc message react -chat [bobJid] -id [row_id_of $acc [bobJid] $ts] -emoji 🎉
            until { expr {[dict get $G evseq] > $before} } 1
            set ev2 "\$e[dict get $G evseq]"
            until { $acc matrix Has reactev/$ev2 } 1
            $acc matrix RekeyReaction $ev2 [{*}$oidOf $ev2]
            $acc message react -chat [bobJid] -id [row_id_of $acc [bobJid] $ts] -emoji 🎉
            lappend out [until { expr {$ev2 in [dict get $G redacts]} } 1] \
                [lsort [dict keys [$acc message messagestore reactionsForMessage [bobJid] $ts]]]
        } -result {1 1 👍}

    # ---- Matrix 1:1 calls (design §10.2) -------------------------------------
    #
    # The call module's call with the Matrix VoIP events as its signalling,
    # across the rig: bob's m.call.* events reach romeo's device as the
    # gateway's <event/> (inside Megolm in an encrypted DM, plain in an
    # unencrypted one) and romeo's go back the same way. The media is
    # tests/client's mock backend, driven with generated SDP.

    variable OFFER "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE audio\r\na=msid-semantic: WMS ours\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:actpass\r\na=mid:audio\r\na=sendrecv\r\na=msid:ours track1\r\n"
    variable ANSWER "v=0\r\no=- 1 1 IN IP4 0.0.0.0\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0 1\r\na=msid-semantic: WMS ours\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:active\r\na=mid:0\r\na=sendrecv\r\na=msid:ours track1\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtpmap:96 VP8/90000\r\na=ice-ufrag:abc\r\na=ice-pwd:xyzxyzxyzxyz\r\na=fingerprint:sha-256 AA:BB\r\na=setup:active\r\na=mid:1\r\na=sendrecv\r\na=msid:ours track2\r\n"
    variable BOB_OFFER "v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE 0 1\r\na=msid-semantic: WMS bobs\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtcp-mux\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:bob1\r\na=ice-pwd:bobpwdbobpwdbobpwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:actpass\r\na=mid:0\r\na=sendrecv\r\na=msid:bobs bobtrack\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=rtcp-mux\r\na=rtpmap:96 VP8/90000\r\na=ice-ufrag:bob1\r\na=ice-pwd:bobpwdbobpwdbobpwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:actpass\r\na=mid:1\r\na=sendrecv\r\na=msid:bobs bobvideo\r\n"
    variable BOB_ANSWER "v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE audio\r\na=msid-semantic: WMS bobs\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=rtcp-mux\r\na=rtpmap:111 opus/48000/2\r\na=ice-ufrag:bob1\r\na=ice-pwd:bobpwdbobpwdbobpwd\r\na=fingerprint:sha-256 CC:DD\r\na=setup:active\r\na=mid:audio\r\na=sendrecv\r\na=msid:bobs bobtrack\r\n"
    variable CallEvents {}

    proc onCall {name ev} {
        variable CallEvents
        lappend CallEvents [list $name {*}$ev]
        set [namespace current]::tick 1
    }

    # The rig as bringUp leaves it, on the mock media backend, romeo's call
    # events in CallEvents.
    proc callsUp {} {
        variable ROMEO
        variable CallEvents {}
        bringUp
        mockmedia::reset
        ::tacky::media open mock
        foreach ev {<Outgoing> <Incoming> <Active> <Ended> <Failed>} {
            tacky listen -tag mxcall calls $ev -acc $ROMEO [list [namespace current]::onCall $ev]
        }
    }

    proc callsDown {} {
        catch {tacky unlisten mxcall}
        cleanup
    }

    proc pc {} { lindex [lindex [mockmedia::calls CreatePeer] end] 0 }

    # Who calls in the clear is another of the gateway's people: a chat with
    # one encrypted line in its history (the archive has bob's, of the cases
    # before) stays encrypted, and a call in the clear does not ring there.
    proc plainDm {who} {
        variable G
        variable BOB
        set BOB "@$who:matrix.org"
        dict set G plain 1
        dict set G room "!plain[clock clicks]:matrix.org"
    }

    # A call event's content: the common fields and the rest.
    proc callContent {callId party args} {
        set c [M jobj call_id [M jstr $callId] party_id [M jstr $party] version [M jstr 1]]
        foreach {k v} $args { set c [M jput $c $k $v] }
        return $c
    }

    # The call events of TYPE bob's side took from romeo's device: {content
    # how} each, how megolm or plain.
    proc callsOf {type} {
        variable G
        lmap c [dict get $G calls] {
            if {[lindex $c 0] ne $type} continue
            lrange $c 1 end
        }
    }

    # The last call event NAME romeo's device raised, without the account
    # and the stamps that vary.
    proc lastCall {name} {
        variable CallEvents
        set e [lindex [lsearch -all -inline -index 0 $CallEvents $name] end]
        if {$e eq ""} { return "" }
        set d [lrange $e 1 end]
        foreach k {-acc -since -duration_ms} { if {[dict exists $d $k]} { dict unset d $k } }
        # Whose call an end was of, and when: a stamp of this last minute is
        # as it should be, any other stays to be seen.
        if {[dict getdef $d -peer ""] eq [bobJid]} { dict set d -peer BOB }
        if {abs([clock microseconds] - [dict getdef $d -timestamp 0]) < 60000000} { dict unset d -timestamp }
        list $name {*}$d
    }

    # What the call left in romeo's chat with bob: {state direction} per
    # call row.
    proc loggedCalls {acc} {
        set out {}
        foreach m [dict get [$acc message messagestore get latest [bobJid]] messages] {
            set c [dict get $m content]
            if {[dict get $c type] ne "call"} continue
            lappend out [list [dict get $c state] [dict get $c direction]]
        }
        return $out
    }

    set callCommon {
        -constraints withServer
        -setup { ::test::mx_int::callsUp }
        -cleanup { ::test::mx_int::callsDown }
    }

    test matrix-int-a-call-to-bob-in-the-encrypted-dm \
        {romeo calls bob in their encrypted DM: the invite (romeo's SDP as it is), the candidates and the end-of-candidates marker cross the server inside Megolm; bob's sealed answer is applied as it came and select_answer names his party; connected is <Active>; romeo's hangup reaches bob as m.call.hangup user_hangup and the row says ended} \
        {*}$callCommon \
        -body {
            variable G
            variable ROMEO
            variable OFFER
            variable BOB_ANSWER
            set acc [tacky client $ROMEO]
            # The DM first, and bob's Megolm session with it.
            $acc message send -chat [bobJid] -body "a call, soon"
            until { expr {"echo: a call, soon" in [bodies $acc [bobJid]]} } 1
            set sid [tacky calls start -acc $ROMEO -to [bobJid]]
            until { llength [mockmedia::calls CreatePeer] } 1
            mockmedia::drive localDescription [pc] $OFFER offer
            until { llength [callsOf m.call.invite] } 1
            lassign [lindex [callsOf m.call.invite] 0] inv how
            set out [list [lastCall <Outgoing>] $how [M jval $inv call_id] [M jval $inv version] \
                [M jval $inv invitee] [expr {[M jval $inv offer sdp] eq $OFFER}] [M jval $inv lifetime]]
            mockmedia::drive iceCandidate [pc] "candidate:1 1 udp 2122260223 192.0.2.1 50000 typ host" audio
            mockmedia::drive gatheringState [pc] complete
            # The batch and the marker: two events or one, by the 200 ms batch.
            set want "candidate:1 1 udp 2122260223 192.0.2.1 50000 typ host generation 0"
            until { expr {"" in [concat {*}[lmap c [callsOf m.call.candidates] {
                lmap x [M jlist [M jget [lindex $c 0] candidates]] { M jval $x candidate }
            }]]} } 1
            set cands [concat {*}[lmap c [callsOf m.call.candidates] {
                lmap x [M jlist [M jget [lindex $c 0] candidates]] { M jval $x candidate }
            }]]
            lappend out $cands [lsort -unique [lmap c [callsOf m.call.candidates] { lindex $c 1 }]]
            bobSends m.call.answer [callContent $sid BOBPARTY answer \
                [M jobj type [M jstr answer] sdp [M jstr $BOB_ANSWER]]]
            until { llength [callsOf m.call.select_answer] } 1
            set applied [lindex [mockmedia::calls SetRemoteDescription] end]
            lassign [lindex [callsOf m.call.select_answer] 0] sel how
            lappend out [expr {[lindex $applied [lsearch -exact $applied -sdp]+1] eq $BOB_ANSWER}] \
                [M jval $sel selected_party_id] $how
            mockmedia::drive connectionState [pc] connected
            until { expr {[lastCall <Active>] ne ""} } 1
            lappend out [lindex [lastCall <Active>] 0]
            tacky calls hangup -acc $ROMEO -sid $sid
            until { llength [callsOf m.call.hangup] } 1
            lassign [lindex [callsOf m.call.hangup] 0] hang how
            lappend out [M jval $hang reason] $how [lastCall <Ended>] [loggedCalls $acc]
            string map [list $sid SID [bobJid] BOB] $out
        } -result {{<Outgoing> -sid SID -to BOB -video 0} megolm SID 1 @bob:matrix.org 1 60000 {{candidate:1 1 udp 2122260223 192.0.2.1 50000 typ host generation 0} {}} megolm 1 BOBPARTY megolm <Active> user_hangup megolm {<Ended> -sid SID -outcome ended -direction out -video 0 -peer BOB} {{ended out}}}

    test matrix-int-bob-declines-romeos-call \
        {bob's sealed m.call.reject to romeo's invite ends romeo's call as declined} \
        {*}$callCommon \
        -body {
            variable ROMEO
            variable OFFER
            set acc [tacky client $ROMEO]
            $acc message send -chat [bobJid] -body "ring ring"
            until { expr {"echo: ring ring" in [bodies $acc [bobJid]]} } 1
            set sid [tacky calls start -acc $ROMEO -to [bobJid]]
            until { llength [mockmedia::calls CreatePeer] } 1
            mockmedia::drive localDescription [pc] $OFFER offer
            until { llength [callsOf m.call.invite] } 1
            bobSends m.call.reject [callContent $sid BOBPARTY]
            until { expr {[lastCall <Ended>] ne ""} } 1
            string map [list $sid SID] [list [lastCall <Ended>] [loggedCalls $acc] \
                [llength [callsOf m.call.hangup]]]
        } -result {{<Ended> -sid SID -outcome declined -direction out -video 0 -peer BOB} {{declined out}} 0}

    test matrix-int-bobs-call-in-a-plain-dm \
        {bob's m.call.invite, the gateway's plain <event/> of an unencrypted DM, rings romeo (<Incoming>, video off the SDP); accept applies bob's offer and romeo's answer reaches bob as a plain m.call.answer; bob's hangup ends it, the row logged} \
        {*}$callCommon \
        -body {
            variable G
            variable ROMEO
            variable BOB_OFFER
            variable ANSWER
            set acc [tacky client $ROMEO]
            plainDm rosaline
            bobPlain m.call.invite [callContent bobcall1 BOBPARTY \
                offer [M jobj type [M jstr offer] sdp [M jstr $BOB_OFFER]] lifetime [M jint 60000]]
            until { expr {[lastCall <Incoming>] ne ""} } 1
            set out [list [lastCall <Incoming>]]
            tacky calls accept -acc $ROMEO -sid bobcall1
            until { llength [mockmedia::calls CreatePeer] } 1
            until { llength [mockmedia::calls SetRemoteDescription] } 1
            set applied [lindex [mockmedia::calls SetRemoteDescription] end]
            lappend out [expr {[lindex $applied [lsearch -exact $applied -sdp]+1] eq $BOB_OFFER}]
            mockmedia::drive localDescription [pc] $ANSWER answer
            until { llength [callsOf m.call.answer] } 1
            lassign [lindex [callsOf m.call.answer] 0] ans how
            lappend out $how [M jval $ans call_id] [expr {[M jval $ans answer sdp] eq $ANSWER}]
            mockmedia::drive connectionState [pc] connected
            until { expr {[lastCall <Active>] ne ""} } 1
            bobPlain m.call.hangup [callContent bobcall1 BOBPARTY reason [M jstr user_hangup]]
            until { expr {[lastCall <Ended>] ne ""} } 1
            lappend out [lastCall <Ended>] [loggedCalls $acc] [llength [callsOf m.call.hangup]] \
                [dict get [$acc matrix state -jid [bobJid]] encrypted]
            string map [list [bobJid] BOB] $out
        } -result {{<Incoming> -sid bobcall1 -from BOB -video 1} 1 plain bobcall1 1 {<Ended> -sid bobcall1 -outcome ended -direction in -video 1 -peer BOB} {{ended in}} 0 0}

    test matrix-int-romeo-declines-bobs-call \
        {romeo rejects bob's ringing call: m.call.reject reaches bob through the gateway, the row says declined} \
        {*}$callCommon \
        -body {
            variable G
            variable ROMEO
            variable BOB_OFFER
            set acc [tacky client $ROMEO]
            plainDm rosaline
            bobPlain m.call.invite [callContent bobcall2 BOBPARTY \
                offer [M jobj type [M jstr offer] sdp [M jstr $BOB_OFFER]] lifetime [M jint 60000]]
            until { expr {[lastCall <Incoming>] ne ""} } 1
            tacky calls reject -acc $ROMEO -sid bobcall2
            until { llength [callsOf m.call.reject] } 1
            lassign [lindex [callsOf m.call.reject] 0] rej how
            list $how [M jval $rej call_id] [lastCall <Ended>] [loggedCalls $acc]
        } -result {plain bobcall2 {<Ended> -sid bobcall2 -outcome declined -direction in -video 1 -peer BOB} {{declined in}}}

    componentDown
}
