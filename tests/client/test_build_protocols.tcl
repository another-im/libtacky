# The end-to-end encryption protocols as build options (protocols.mk's WITH_OMEMO,
# WITH_OLM, WITH_OTR, WITH_MTPROTO, WITH_LIVEKIT, WITH_MATRIXRTC,
# WITH_OPENPGP; tacky/core/build.tcl,
# since 1.3.0). Runs in every build: what the library reports is the set
# make built (TACKY_EXPECT_PROTOCOLS, which deps.mk's test-tacky passes),
# and every test of a protocol's absence holds where it is left out, its
# presence where it is built.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::core::wire

namespace eval ::bp {
    variable JBARE juliet@capulet.lit
    variable JFULL juliet@capulet.lit/balcony
    variable RBARE romeo@montague.lit
    variable RFULL romeo@montague.lit/garden
    # A method of each protocol's wire module, with arguments it takes.
    variable METHOD {
        omemo     {omemo device_id}
        olm       {matrix own_keys}
        otr       {otr resources -jid romeo@montague.lit}
        mtproto   {mtproto chats}
        openpgp   {ox status}
        chatmail  {chatmail status}
    }
}

::tcltest::testConstraint expectGiven [expr {[info exists ::env(TACKY_EXPECT_PROTOCOLS)]}]

proc ::bp::built {p} { ::tacky::core::build::has $p }

# The features this client advertises (caps addFeature's list).
proc ::bp::features {cl} {
    set [$cl caps info vars features]
}

# ---- what the library says it carries ---------------------------------------

set ::bp::plain [tacky_env -mock none]

test build-the-reported-set-is-what-make-built \
    {library version's protocols are the WITH_* set make built with, in known's order} \
    -constraints expectGiven {*}$::bp::plain -body {
        set v [tacky library version]
        list [dict get $v protocols] [dict get $v known]
    } -result [list [lindex [array get ::env TACKY_EXPECT_PROTOCOLS] 1] {omemo olm otr mtproto livekit matrixrtc openpgp chatmail}]

test build-library-version-names-the-release \
    {library version answers the release XEP-0092 answers, the protocols tacky::core::build has, and the optional APIs, the Conversations import among them} \
    {*}$::bp::plain -body {
        set v [tacky library version]
        list [expr {[dict get $v version] eq $::tacky::LibraryVersion}] \
            [expr {[dict get $v protocols] eq [::tacky::core::build::protocols]}] \
            [expr {[lsort [dict keys $v]] eq {features known protocols version}}] \
            [expr {"conversations_backup" in [dict get $v features]}] \
            [expr {"trust_room_voice" in [dict get $v features]}]
    } -result {1 1 1 1 1}

test build-matrixrtc-only-with-olm \
    {MatrixRTC is known and never built without Olm (its call keys go over Olm's to-device messages)} \
    {*}$::bp::plain -body {
        list [expr {"matrixrtc" in [::tacky::core::build::known]}] \
            [expr {![::tacky::core::build::has matrixrtc] || [::tacky::core::build::has olm]}]
    } -result {1 1}

test build-matrixrtc-only-over-livekit \
    {MatrixRTC is never built without the LiveKit client its calls run on, and its package is the LiveKit binding's: where both are built, tacky::matrixrtc's session is a tacky::livekit one} \
    {*}$::bp::plain -body {
        set over 1
        if {[::tacky::core::build::has matrixrtc] && [info exists ::tacky::core::build::compiled] == 0} {
            package require tacky::matrixrtc
            set s [::tacky::matrixrtc session new]
            set over [expr {[::tacky::livekit session state $s] eq "idle"}]
            ::tacky::matrixrtc session free $s
        }
        list [expr {"livekit" in [::tacky::core::build::known]}] \
            [expr {![::tacky::core::build::has matrixrtc] || [::tacky::core::build::has livekit]}] $over
    } -result {1 1 1}

test build-matrix-state-is-answered-without-olm \
    {in a build without Olm `matrix state` is answered, so that a host can say which of a gateway's chats are encrypted; the module's other methods are refused} \
    {*}[tacky_env -mock conn -account user@test.example.com] -body {
        set was [::bp::built olm]
        dict set ::tacky::core::build::Have olm 0
        try {
            list [dict get [tacky matrix state -acc user@test.example.com -jid bob@test.example.com] encrypted] \
                [catch {tacky matrix own_keys -acc user@test.example.com} - o] [dict get $o -errorcode]
        } finally {
            dict set ::tacky::core::build::Have olm $was
        }
    } -result {0 1 {TACKY NOT_BUILT olm}}

test build-an-unknown-protocol-is-an-error \
    {has and refuse name the known protocols for a word that is none} \
    -body {
        list [catch {::tacky::core::build::has nosuch} m] $m
    } -result {1 {tacky::core::build: no protocol "nosuch" (one of omemo, olm, otr, mtproto, livekit, matrixrtc, openpgp, chatmail)}}

# ---- a method of a protocol not built ---------------------------------------

foreach {p call} $::bp::METHOD {
    test build-$p-method-answers-not-built-or-goes-on \
        "a method of $p's module answers {TACKY NOT_BUILT $p} where $p is not built, and is routed on where it is" \
        {*}$::bp::plain -body {
            set code [catch {tacky {*}$call -acc nobody@example.org} msg opts]
            set ec [dict getdef $opts -errorcode {}]
            if {[::bp::built $p]} {
                list $code [expr {[lrange $ec 0 1] ne {TACKY NOT_BUILT}}]
            } else {
                list $code $ec [string match "[lrange $call 0 1]: this build has no *WITH_[string toupper $p]=0*" $msg]
            }
        } -result [expr {[::bp::built $p] ? {1 1} : [list 1 [list TACKY NOT_BUILT $p] 1]}]
}

test build-a-notify-to-a-protocol-not-built-is-dropped \
    {over the wire a tokenless frame for a protocol left out is dropped with a log line, not raised} \
    {*}$::bp::plain -body {
        if {[info commands ::tacky::backend] eq ""} { interp alias {} ::tacky::backend {} tacky }
        set out {}
        try {
            foreach p [::tacky::core::build::known] {
                if {[::bp::built $p] || $p in {livekit matrixrtc}} continue
                set call [dict get $::bp::METHOD $p]
                set members [list acc [::tacky::core::json::string nobody@example.org]]
                foreach {k v} [lrange $call 2 end] {
                    lappend members [string range $k 1 end] [::tacky::core::json::string $v]
                }
                set frame [::tacky::core::json::array [::tacky::core::json::string [lindex $call 0]] \
                    [::tacky::core::json::string [lindex $call 1]] [::tacky::core::json::object {*}$members]]
                lappend out [catch {::tacky::core::wire::dispatch $frame}]
            }
        } finally {
            interp alias {} ::tacky::backend {}
        }
        expr {[llength $out] == 0 || [lsort -unique $out] eq "0" ? 1 : $out}
    } -result 1

# ---- nothing of a protocol not built on the wire ----------------------------

set ::bp::client [tacky_env -mock conn -capture-emit 1 \
    -backend-client {-host capulet.lit -port 5222 -username juliet -password pass -resource balcony} \
    -extra-setup {
        if {[info commands ::tacky::backend] eq ""} { interp alias {} ::tacky::backend {} tacky }
        [c store] commit [list [::tacky::core::storage::op_roster_put [c account_id] $::bp::RBARE \
            -subscription both -name Romeo]]
        c conn configure -bound-jid $::bp::JFULL
    } -extra-cleanup {
        foreach k {otr_enabled mtproto_enabled olm_enabled} {
            catch {[c cget -owner] setting set -key $k -value ""}
        }
        catch {interp alias {} ::tacky::backend {}}
    }]

test build-advertised-features-follow-the-build \
    {OMEMO's +notify, OTR's (XEP-0378's only, never https://ns.another.im/otr/0) and MTProto's features are advertised, and MTProto's and MatrixRTC's modules installed, only where the protocol is built} \
    {*}$::bp::client -body {
        set f [::bp::features c]
        list [expr {"eu.siacs.conversations.axolotl.devicelist+notify" in $f}] \
             [expr {"urn:xmpp:omemo:2:devices+notify" in $f}] \
             [expr {"https://ns.another.im/otr/0" ni $f}] \
             [expr {"urn:xmpp:otr:0" in $f}] \
             [expr {"https://ns.another.im/mtproto/1" in $f}] \
             [c has mtproto] [c has matrixrtc]
    } -result [list [::bp::built omemo] [::bp::built omemo] 1 [::bp::built otr] [::bp::built mtproto] [::bp::built mtproto] \
                   [::bp::built matrixrtc]]

test build-a-setting-does-not-turn-on-a-protocol-not-built \
    {otr_enabled, mtproto_enabled and olm_enabled at 1 advertise nothing of a protocol left out} \
    {*}$::bp::client -body {
        foreach k {otr_enabled mtproto_enabled olm_enabled} {
            [c cget -owner] setting set -key $k -value 1
        }
        set f [::bp::features c]
        list [expr {[::bp::built otr] || ("https://ns.another.im/otr/0" ni $f && "urn:xmpp:otr:0" ni $f)}] \
             [expr {[::bp::built mtproto] || "https://ns.another.im/mtproto/1" ni $f}] \
             [expr {[::bp::built olm] || ![c matrix Enabled]}]
    } -result {1 1 1}

test build-no-omemo-node-is-asked-or-published-without-omemo \
    {a build without OMEMO neither fetches nor publishes a device list or a bundle when the session is ready} \
    -constraints omemoOff {*}$::bp::client -body {
        c conn fire_ready 0
        update
        set hits 0
        foreach s [c conn get_written] {
            if {[regexp {axolotl|urn:xmpp:omemo:} $s]} { incr hits }
        }
        set hits
    } -result 0

test build-an-omemo-message-without-omemo-is-the-notice \
    {where OMEMO is not built an OMEMO message is the foreign-encryption notice, nothing of it read} \
    -constraints omemoOff {*}$::bp::client -body {
        c conn fire_ready 0
        c conn feed [j message -from $::bp::RFULL -to $::bp::JFULL -type chat -id om1 {
            j encrypted -ns eu.siacs.conversations.axolotl {
                j header -sid 1234 {
                    j key -rid 99 -body [binary encode base64 [string repeat x 40]]
                    j iv -body [binary encode base64 [string repeat y 12]]
                }
                j payload -body [binary encode base64 secret]
            }
            j body -body {I sent you an OMEMO encrypted message but your client doesn't seem to support that.}
        }]
        update
        set row [lindex [c message messagestore rows $::bp::RBARE] 0]
        list [dict get $row encryption] [string match {\[OMEMO\] *cannot read*} [dict get $row body]]
    } -result {unreadable:eu.siacs.conversations.axolotl 1}

test build-an-otr-message-without-otr-is-the-notice \
    {where OTR is not built an OTR data message is the foreign-encryption notice and a query opens nothing} \
    -constraints otrOff {*}$::bp::client -body {
        c conn fire_ready 0
        c conn feed [j message -from $::bp::RFULL -to $::bp::JFULL -type chat -id o1 { j body -body ?OTRv3? }]
        c conn feed [j message -from $::bp::RFULL -to $::bp::JFULL -type chat -id o2 {
            j body -body "?OTR:AAMDcGxhaW4=."
            j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:otr:0 -name OTR
        }]
        update
        set rows [c message messagestore rows $::bp::RBARE]
        set requests [lmap e $::_emitted {
            if {[lrange $e 0 1] ne {otr <Request>}} continue
            set e
        }]
        list [c otr isSecretChat $::bp::RFULL] [llength $requests] \
            [lsort [lmap r $rows { dict get $r encryption }]]
    } -result {0 0 {{} unreadable:urn:xmpp:otr:0}}

test build-an-mtproto-iq-without-mtproto-is-not-understood \
    {where MTProto is not built a secret chat's iq from its gateway is answered as by a client that never heard of it} \
    -constraints mtprotoOff {*}$::bp::client -body {
        c conn fire_ready 0
        c conn clear
        c conn feed [j iq -from romeo+e2e-7@tg.example -to $::bp::JFULL -type set -id mt1 {
            j typing -ns https://ns.another.im/mtproto/1 -on true
        }]
        update
        set iq [lindex [c conn get_written] end]
        list [xsearch $iq -get @type] [xsearch $iq -get @id] [c has mtproto]
    } -result {error mt1 0}

# A store used by a build with Olm, opened by one without it (the default since
# 1.5.0): what is written into a chat that was in Megolm stays here. The Olm of
# a build that has it is taken away for the case.
proc ::bp::without_olm {script} {
    rename ::tacky::core::build::has ::bp::realHas
    proc ::tacky::core::build::has {p} { expr {$p in {olm matrixrtc} ? 0 : [::bp::realHas $p]} }
    set crypto [lindex [c matrix info vars Crypto] 0]
    set was [set $crypto]
    set $crypto 0
    try { uplevel 1 $script } finally {
        set $crypto $was
        rename ::tacky::core::build::has {}
        rename ::bp::realHas ::tacky::core::build::has
    }
}

test build-a-megolm-chat-without-olm-takes-nothing-in-the-clear \
    {chats an earlier build kept as Megolm's, by a room's row, by a session of the room, by the messages in them alone, a contact's and a room's: send, send_file, edit, react and forward are refused {TACKY NOT_BUILT olm} and no message leaves; a chat beside them, and a Matrix room that is not encrypted, go on as ever} \
    {*}[tacky_env -mock conn -bound-jid user@example.com/r -backend-client {
        -host example.com -port 5222 -username user -password pass -resource r
    }] -body {
        set jr [lindex [c.matrix.chatrooms info vars JidRoom] 0]
        foreach {jid room row} {
            row@example.org !row {jid row@example.org native 1 encrypted 1}
            session@example.org !session {}
            open@example.org !open {jid open@example.org encrypted 0}
        } {
            if {$row ne ""} { c matrix Put room/$room $row }
            dict set $jr $jid $room
        }
        c matrix Put megolm_in/!session/S1 {first_index 0}
        foreach {chat enc} {rows@example.org matrix hall@muc.example.org?join matrix plain@example.org {}} {
            c message messagestore store [list [dict create timestamp [clock microseconds] chat_jid $chat \
                from_jid [regsub {\?join$} $chat {}] from_resource x body before server_id s-$chat own_id "" origin_id "" \
                wire_id "" encryption $enc server_status "" remote_status "" retracted 0 edited 0]]
        }
        c conn clear
        set out {}
        set path [makeFile "x" bp.txt]
        ::bp::without_olm {
            foreach chat {row@example.org session@example.org rows@example.org hall@muc.example.org?join} {
                set codes {}
                foreach call [list [list c message send -chat $chat -body secret] \
                        [list c message send_file -chat $chat -path $path -mime text/plain]] {
                    lappend codes [expr {[catch $call err o] ? [dict get $o -errorcode] : "sent"}]
                }
                lappend out {*}[lsort -unique $codes]
            }
            set id [row_id_of c rows@example.org [dict get [lindex [c message messagestore rows rows@example.org] 0] timestamp]]
            foreach call [list [list c message react -chat rows@example.org -id $id -emoji x] \
                    [list c message forward -chat plain@example.org -to row@example.org \
                        -id [row_id_of c plain@example.org [dict get [lindex [c message messagestore rows plain@example.org] 0] timestamp]]]] {
                lappend out [expr {[catch $call err o] ? [dict get $o -errorcode] : "went"}]
            }
            update
            lappend out [llength [lsearch -all -inline -index 1 [c conn get_written] message]]
            foreach chat {open@example.org plain@example.org} {
                lappend out [catch {c message send -chat $chat -body hello} err o]
            }
        }
        set out
    } -result {{TACKY NOT_BUILT olm} {TACKY NOT_BUILT olm} {TACKY NOT_BUILT olm} {TACKY NOT_BUILT olm} {TACKY NOT_BUILT olm} {TACKY NOT_BUILT olm} 0 0 0}

test build-mls-is-gone {MLS is not in 1.3 to 1.5 (parked for 2.0): no protocol, no module, nothing advertised} \
    {*}$::bp::client -body {
        c conn fire_ready 0
        list [expr {"mls" in [::tacky::core::build::known]}] [c has mls] \
            [expr {"https://ns.another.im/mls/0" in [::bp::features c]}]
    } -result {0 0 0}

test build-openpgp-off-in-a-build-without-it {a build without OpenPGP, the account's openpgp_enabled at 1: no ox module, nothing advertised, an OpenPGP message the foreign-encryption notice} \
    {*}$::bp::client -body {
        set was [::bp::built openpgp]
        dict set ::tacky::core::build::Have openpgp 0
        c setting put openpgp_enabled 1
        c conn fire_ready 0
        set f [::bp::features c]
        c conn feed [j message -type chat -from romeo@montague.lit/garden -to juliet@capulet.lit/balcony -id ox1 {
            j openpgp -ns urn:xmpp:openpgp:0 -body aGVsbG8=
            j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
            j body -body "Encrypted message (OpenPGP)"
        }]
        set r [lindex [c message messagestore rows romeo@montague.lit] end]
        set has [c has ox]
        dict set ::tacky::core::build::Have openpgp $was
        list $has [expr {"urn:xmpp:openpgp:0" in $f}] [expr {"urn:xmpp:openpgp:0:public-keys+notify" in $f}] \
            [dict get $r encryption]
    } -result {0 0 0 unreadable:urn:xmpp:openpgp:0}

test build-a-setting-of-a-module-not-built-is-refused {openpgp_enabled or chatmail_enabled 1 in a build without the module: {TACKY NOT_BUILT ...}, nothing written; 0 and empty are taken} \
    {*}$::bp::client -body {
        lmap {key p} {openpgp_enabled openpgp chatmail_enabled chatmail} {
            set was [::bp::built $p]
            dict set ::tacky::core::build::Have $p 0
            catch {c setting set -key $key -value 1} - opts
            set out [list [dict get $opts -errorcode] [catch {c setting get -key $key} v] $v]
            lappend out [catch {c setting set -key $key -value 0}] [catch {c setting set -key $key -value ""}]
            dict set ::tacky::core::build::Have $p $was
            set out
        }
    } -result {{{TACKY NOT_BUILT openpgp} 0 {} 0 0} {{TACKY NOT_BUILT chatmail} 0 {} 0 0}}

test build-chatmail-off-in-a-build-without-it {a build without Delta Chat, the account's chatmail_enabled at 1: no module of it, nor the OpenPGP one it would bring, and nothing advertised; never built without OpenPGP} \
    {*}$::bp::client -body {
        set was [::bp::built chatmail]
        dict set ::tacky::core::build::Have chatmail 0
        c setting put chatmail_enabled 1
        c conn fire_ready 0
        set f [::bp::features c]
        dict set ::tacky::core::build::Have chatmail $was
        list [c has chatmail] [c has ox] [expr {"https://ns.another.im/mail/0" in $f}] \
            [expr {!$was || [::bp::built openpgp]}]
    } -result {0 0 0 1}
