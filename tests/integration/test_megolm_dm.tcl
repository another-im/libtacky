# megolm/0 1:1 chats on a real server (docs/protocol/megolm-0.md §5, §6,
# §7): mga and mgb, two libtacky devices, contacts, no gateway.
#
#   megolm-dm-wire            §6 mga turns Megolm on (matrix set_encrypted)
#                             and writes: a chat <message/> to mgb's bare JID
#                             with <event type=m.room.encrypted/> (Megolm
#                             ciphertext), the EME hint, an origin-id and a
#                             fallback body that is not the text; mgb reads it
#   megolm-dm-offered-there   §5.1 the first Megolm event mgb receives, its
#                             chat's OMEMO on, is read and offers the switch
#                             (since 1.3.0: it no longer turns the chat);
#                             switched by mgb's word, its answer goes Megolm
#   megolm-dm-edit            §6 an edit (m.replace) is a correction of the
#                             row on mgb's side, never in the clear
#   megolm-dm-reaction        §6 a reaction (m.reaction) reaches mgb
#   megolm-dm-retraction      §6 an m.room.redaction retracts mgb's row with
#                             its content kept as a revision; nothing deleted
#   megolm-dm-file            §6 a file: EncryptedFile on the sender's XEP-0363
#                             service (https url, ciphertext there), downloaded
#                             and decrypted to the bytes (httpsUpload)
#   megolm-dm-image-preview   §6 a picture with its thumbnail: mgb's row has
#                             the thumbnail (fetched by the library, its own
#                             encrypted file) with no download of the picture
#   megolm-dm-needs-devices   §5.1 Megolm can not be turned on with a contact
#                             that has no device
#   megolm-dm-never-plain     §5.1 once Megolm a chat never goes plain: what
#                             cannot be encrypted fails, and no plain body
#                             leaves
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::testhelpers::megolm
package require tacky::driver
package require tacky::xmpp::client

namespace eval ::test::megolm_dm {
    variable A mga@example.local
    variable B mgb@example.local
    variable TIMEOUT 30000
    ::tcltest::testConstraint httpsUpload [info exists ::env(XMPP_UPLOAD_PORT)]
    # The upload slots on the account's own name (XMPP_UPLOAD_HOST, as
    # tools/rig-megolm.sh sets it), where an automatic download may go.
    ::tcltest::testConstraint uploadOnDomain [expr {[info exists ::env(XMPP_UPLOAD_HOST)]
        && ![regexp {^[0-9.]+$} $::env(XMPP_UPLOAD_HOST)]}]

    proc up {} {
        variable A
        variable B
        foreach acc [list $A $B] { ::mg::purge $acc }
        server_tacky
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        foreach acc [list $A $B] { ::mg::account $acc }
        if {[tacky roster subscription -acc $A -jid $B] ne "both"} {
            server_befriend $A $B
        }
        server_resend_presence $A $B
    }
    proc down {} {
        catch {tacky setting set -key tls_ca_file -value ""}
        ::mg::down
    }

    # Megolm on in the 1:1 chat on ACC's side with PEER: {ok ...} or {error ...}.
    proc on {acc peer} { ::mg::on $acc $peer }

    # mga writes TEXT to mgb in a Megolm chat; mgb's row once it is there.
    proc aSays {text} {
        variable A
        variable B
        [::mg::c $A] message send -chat $B -body $text
        ::mg::waitRow $B $A $text
    }
    proc idOf {acc chat row} { row_id_of [::mg::c $acc] $chat [dict get $row timestamp] }

    set common {
        -constraints {withServer megolm}
        -setup { ::test::megolm_dm::up }
        -cleanup { ::test::megolm_dm::down }
    }

    test megolm-dm-wire {§6: mga's text to mgb is one chat message to the bare JID carrying the Megolm event, the EME hint and an origin-id, its body the fallback; mgb reads the text as a matrix row} \
        {*}$common -body {
            variable A
            variable B
            set r [on $A $B]
            set text [::mg::say "o happy dagger"]
            set row [aSays $text]
            set ev [lindex [::mg::eventsOut $A $B] end]
            set json [dict get $ev json]
            list [lindex $r 0] [dict get $ev type] [dict get $ev evtype] [dict get $ev eme] \
                [expr {[dict get $ev origin] ne ""}] \
                [expr {[string first $text [dict get $ev xml]] < 0}] \
                [::mg::M jval $json algorithm] [expr {[::mg::M jval $json session_id] ne ""}] \
                [expr {[::mg::M jval $json device_id] eq [::mg::ownDevice $A]}] \
                [dict get $row encryption] [dict get $row unreadable] \
                [expr {[dict get $row sender_fp] eq [dict get [::mg::own $A] ed25519]}] \
                [dict get [[::mg::c $A] matrix state -jid $B] encrypted]
        } -result [list ok chat m.room.encrypted $::mg::NS 1 1 m.megolm.v1.aes-sha2 1 1 matrix {} 1 1]

    test megolm-dm-offered-there {§5.1: mgb never turned Megolm on; the first Megolm event it receives, its chat's OMEMO on, is read and offers the switch (megolm_offer, since 1.3.0) and changes nothing more; mgb switches, and its answer is a Megolm event mga reads} \
        {*}$common -body {
            variable A
            variable B
            on $A $B
            aSays [::mg::say "first"]
            set st [dict get [[::mg::c $B] matrix state -jid $A] encrypted]
            lappend st [dict get [[::mg::c $B] matrix state -jid $A] megolm_offer]
            on $B $A
            set back [::mg::say "answer"]
            [::mg::c $B] message send -chat $A -body $back
            set row [::mg::waitRow $A $B $back]
            set ev [lindex [::mg::eventsOut $B $A] end]
            list $st [dict get $ev evtype] [expr {[string first $back [dict get $ev xml]] < 0}] \
                [dict get $row encryption]
        } -result {{0 1} m.room.encrypted 1 matrix}

    test megolm-dm-edit {§6: mga's edit of its message is a correction of mgb's row (m.replace inside Megolm), the new text never on the wire in the clear} \
        {*}$common -body {
            variable A
            variable B
            on $A $B
            set text [::mg::say "thus with a kiss"]
            set brow [aSays $text]
            set arow [::mg::rowWith $A $B $text]
            set fixed [::mg::say "thus with a kiss I die"]
            tacky message edit -acc $A -chat $B -id [idOf $A $B $arow] -body $fixed
            ::mg::waitRow $B $A $fixed
            set n [llength [lmap r [::mg::rows $B $A] { if {[dict get $r body] in [list $text $fixed]} { set r } else continue }]]
            set ev [lindex [::mg::eventsOut $A $B] end]
            list $n [expr {[string first $fixed [dict get $ev xml]] < 0}] [dict get $ev evtype] \
                [dict get [::mg::rowWith $B $A $fixed] encryption]
        } -result {1 1 m.room.encrypted matrix}

    test megolm-dm-reaction {§6: mgb's reaction to mga's message (m.reaction inside Megolm) is on mga's row} \
        {*}$common -body {
            variable A
            variable B
            on $A $B
            set text [::mg::say "react"]
            set brow [aSays $text]
            on $B $A
            tacky message react -acc $B -chat $A -id [idOf $B $A $brow] -emoji "❤"
            set ts [dict get [::mg::rowWith $A $B $text] timestamp]
            ::mg::waitUntil {[dict size [[::mg::c $A] message messagestore reactionsForMessage $B $ts]] > 0}
            set ev [lindex [::mg::eventsOut $B $A] end]
            list [dict keys [[::mg::c $A] message messagestore reactionsForMessage $B $ts]] [dict get $ev evtype] \
                [expr {[string first "❤" [dict get $ev xml]] < 0}]
        } -result [list "❤" m.room.encrypted 1]

    test megolm-dm-retraction {§6: mga retracts its message: an m.room.redaction inside Megolm; mgb's row is retracted with its text kept as a revision and no row is gone} \
        {*}$common -body {
            variable A
            variable B
            on $A $B
            set text [::mg::say "a plague"]
            set brow [aSays $text]
            set n [llength [::mg::rows $B $A]]
            set arow [::mg::rowWith $A $B $text]
            set bid [idOf $B $A $brow]
            tacky message retract -acc $A -chat $B -id [idOf $A $B $arow]
            ::mg::waitUntil {[dict get [lindex [lmap r [::mg::rows $B $A] {
                if {[dict get $r timestamp] == [dict get $brow timestamp]} { set r } else continue }] 0] retracted] == 1}
            set ev [lindex [::mg::eventsOut $A $B] end]
            list [expr {[llength [::mg::rows $B $A]] == $n}] [dict get $ev evtype] \
                [lindex [lmap v [tacky message revisions -acc $B -chat $A -id $bid] { dict get $v body }] 0]
        } -match glob -result {1 m.room.encrypted {a plague *}}

    test megolm-dm-file {§6: mga's file goes as an EncryptedFile: the ciphertext on the server's upload service under an https url, the key inside Megolm; mgb downloads it and gets the bytes} \
        -constraints {withServer megolm httpsUpload} -setup { ::test::megolm_dm::up } -cleanup { ::test::megolm_dm::down } -body {
            variable A
            variable B
            variable TIMEOUT
            on $A $B
            set dir [file join [::tcltest::temporaryDirectory] megolm-dm-[pid]]
            file mkdir $dir
            set bytes [string repeat "two households both alike in dignity " 300]
            set p [file join $dir verona.txt]
            set f [open $p wb]; puts -nonewline $f $bytes; close $f
            [::mg::c $A] message send_file -chat $B -path $p
            set withFile {
                set out ""
                foreach r [::mg::rows $::test::megolm_dm::B $::test::megolm_dm::A] {
                    if {[dict get $r attachments] ni {"" "{}"}} { set out $r }
                }
                set out
            }
            if {[catch {::mg::waitUntil "\[apply {{} [list $withFile]}\] ne {}" $TIMEOUT} err]} {
                error "$err; mga's rows [lmap r [::mg::rows $A $B] { dict filter $r key body attachments server_status fail_reason }][::mg::dump]"
            }
            set m [apply [list {} $withFile]]
            set aurl [dict get [lindex [dict get $m attachments] 0] url]
            set ::megolm_dm_got ""
            [::mg::c $B] file download -url $aurl \
                -command {apply {{args} { set ::megolm_dm_got ok }}} \
                -onerror {apply {{e} { set ::megolm_dm_got $e }}}
            # The callback may come at once (the file fetched already).
            ::mg::waitUntil {$::megolm_dm_got ne ""} 90000
            set back [[::mg::c $B] file read -url $aurl]
            set ev [lindex [::mg::eventsOut $A $B] end]
            file delete -force $dir
            list $::megolm_dm_got [expr {$back eq $bytes}] [dict get $m encryption] [dict get $ev evtype] \
                [expr {[string first "verona.txt" [dict get $ev xml]] < 0}] [string match megolm+https://* $aurl]
        } -result {ok 1 matrix m.room.encrypted 1 1}

    test megolm-dm-image-preview {§6: mga sends a picture with the host's thumbnail; the thumbnail goes as its own encrypted file (thumbnail_file) and mgb's row of it gets it as a data: URI with its width and height, fetched by the library under the automatic-download rule (a contact, the account's own upload service), with no download of the picture asked} \
        -constraints {withServer megolm httpsUpload uploadOnDomain} -setup { ::test::megolm_dm::up } -cleanup { ::test::megolm_dm::down } -body {
            variable A
            variable B
            variable TIMEOUT
            on $A $B
            set dir [file join [::tcltest::temporaryDirectory] megolm-dm-img-[pid]]
            file mkdir $dir
            set p [file join $dir balcony.png]
            set f [open $p wb]; puts -nonewline $f [string repeat "a picture of a balcony " 400]; close $f
            # A PNG by its signature and header: what the receiver's sniff takes.
            set thumb "data:image/png;base64,[binary encode base64 "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR[string repeat \x07 500]"]"
            [::mg::c $A] message send_file -chat $B -path $p -mime image/png -width 640 -height 480 \
                -thumb $thumb -thumb-width 64 -thumb-height 48
            set thumbed {
                set out ""
                foreach r [::mg::rows $::test::megolm_dm::B $::test::megolm_dm::A] {
                    set a [lindex [dict get $r attachments] 0]
                    if {$a ne "" && [dict getdef $a name ""] eq "balcony.png" && [dict getdef $a thumb ""] ne ""} { set out $r }
                }
                set out
            }
            if {[catch {::mg::waitUntil "\[apply {{} [list $thumbed]}\] ne {}" $TIMEOUT} err]} {
                error "$err; mgb's rows [lmap r [::mg::rows $B $A] { dict filter $r key body attachments encryption }][::mg::dump]"
            }
            set m [apply [list {} $thumbed]]
            set a [lindex [dict get $m attachments] 0]
            set url [dict get $a url]
            file delete -force $dir
            list [expr {[dict get $a thumb] eq $thumb}] [dict get $a thumb_width] [dict get $a thumb_height] \
                [dict get $m encryption] [string match megolm+https://* $url] \
                [dict get [[::mg::c $B] file describe -url $url] downloaded]
        } -result {1 64 48 matrix 1 0}

    test megolm-dm-needs-devices {§5.1: Megolm cannot be turned on with a contact that has no device (the OMEMO bot, which speaks no megolm/0): matrix state says can_encrypt 0, reason no_devices, and a send stays as it was} \
        -constraints {withServer megolm} -setup { ::test::megolm_dm::up } -cleanup { ::test::megolm_dm::down } -body {
            variable A
            set bot [expr {[info exists ::env(OMEMO_BOT_JID)] ? $::env(OMEMO_BOT_JID) : "bot@example.local"}]
            # The bot's node read (the state asks for it): until it is.
            ::mg::waitUntil {[dict get [[::mg::c $A] matrix state -jid $bot] reason] ne ""} 15000
            set st [[::mg::c $A] matrix state -jid $bot]
            list [dict get $st encrypted] [dict get $st can_encrypt] [dict get $st reason]
        } -result {0 0 no_devices}

    test megolm-dm-never-plain {§5.1: once Megolm, the chat never goes plain: with mgb's devices gone from its node (listed gone 1) a send is still a Megolm event, to nobody of mgb's, and nothing leaves in the clear} \
        {*}$common -body {
            variable A
            variable B
            on $A $B
            aSays [::mg::say "before"]
            # mgb's devices leave its node (§2.3: a device gone), and mga
            # hears it (+notify).
            set dev [::mg::ownDevice $B]
            tacky account disable -acc $B
            # The device's item retracted from mgb's node (with notify):
            # the device is gone (§2.3).
            ::mg::retract $B $dev
            ::mg::touch $B
            ::mg::waitUntil {[lsearch -exact [lmap d [[::mg::c $A] matrix devices -mxid [::mg::userId $B]] {
                if {[dict get $d gone]} { dict get $d device_id } else continue }] $dev] >= 0} 20000
            set n [llength [::mg::eventsOut $A $B]]
            set text [::mg::say "into the void"]
            catch {[::mg::c $A] message send -chat $B -body $text}
            ::mg::settle 3000
            set plain [::mg::wire $A out "*<body>$text</body>*"]
            list [llength $plain] [expr {[llength [::mg::eventsOut $A $B]] > $n}] \
                [dict get [[::mg::c $A] matrix state -jid $B] encrypted]
        } -result {0 1 1}
}

namespace delete ::test::megolm_dm
cleanupTests
