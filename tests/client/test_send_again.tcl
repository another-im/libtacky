# What a message of ours says is the same however it leaves: at once, as
# `send` and its kin write it, or later, made again from its stored row
# (message.tcl RetrySend, RowParts) -- parked for keys, behind an earlier
# line, after a lost stream, on the user's retry. Each kind, in the clear and
# under each encryption: what goes inside it, what stands beside it, in which
# order. One thing is left out of a second writing, a reply's quote for
# readers without XEP-0461: the row keeps the words alone.
#
# Nothing is encrypted here: the sealer (SealAs) is a stand-in that keeps what
# it was given and answers the elements of the versions asked for.
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers

namespace eval ::again {
    variable acc user@test.example.com
    variable BOB bob@example.com
    # The versions the stand-in seals in, and all it was given: {body nodes}.
    variable Seals {}
    variable Given {}
    variable Png "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    variable Hash [binary encode base64 [string repeat A 32]]
    variable Keyed "aesgcm://up.example/a.png#[string repeat 0a 12][string repeat 1b 32]"
}
set common [tacky_env -mock conn -account $::again::acc]

# The stand-in: an element a version, which says which of what it was given it
# holds.
proc ::again::seal {encMode method chatJid body nodes} {
    variable Seals; variable Given
    set n [llength $Given]
    lappend Given [list $body $nodes]
    lmap v $Seals {
        switch -- $v {
            v2 { j encrypted -ns urn:xmpp:omemo:2 -body $n }
            legacy { j encrypted -ns eu.siacs.conversations.axolotl -body $n }
            openpgp { j openpgp -ns urn:xmpp:openpgp:0 -body $n }
        }
    }
}

# Run BODY in bob's chat under HOW: clear, or a list of versions.
proc ::again::under {how body} {
    variable Seals; variable BOB
    set m $::_client
    $m omemo set_enabled -jid $BOB -value [expr {$how ni {clear openpgp}}]
    if {$how eq "openpgp"} { $m setting set -key openpgp.chat.$BOB -value 1 }
    set Seals $how
    mock_rename ::tacky_message SealAs SealAs.real
    mock_proc ::tacky_message SealAs {encMode method chatJid args} {
        ::again::seal $encMode $method $chatJid {*}$args
    }
    try { uplevel 1 $body } finally {
        mock_rename ::tacky_message SealAs {}
        mock_rename ::tacky_message SealAs.real SealAs
    }
}

proc ::again::messages {} {
    lmap s [$::_client conn get_written] { if {[dict get $s tag] ne "message"} continue; set s }
}

# STANZA as a reader has it: {body inside beside}, each node as text. In the
# clear nothing is inside.
proc ::again::shape {stanza} {
    variable Given
    set held ""
    set beside [lmap c [dict get $stanza children] {
        if {[dict get $c tag] in {encrypted openpgp}} {
            set held [lindex $Given [dict get $c body]]
            dict set c body ""
        }
        ::tacky::core::xml::write $c
    }]
    list [lindex $held 0] [lmap n [lindex $held 1] { ::tacky::core::xml::write $n }] $beside
}

# The kinds: a name and the call that sends one, REPLY the id of a message of
# bob's.
proc ::again::kinds {reply} {
    variable Seals
    variable BOB; variable Png; variable Keyed; variable Hash
    set file [list -name a.png -size 5 -mime image/png]
    set kinds [list \
        plain [list message send -chat $BOB -body hello] \
        thread [list message send -chat $BOB -body hello -thread T1 -thread_parent T0] \
        silent [list message send -chat $BOB -body hello -silent 1] \
        spoiler [list message send -chat $BOB -body hello -spoiler 1 -spoiler_hint why] \
        mention [list message send -chat $BOB -body "@ann hi" -mentions {{begin 0 end 4 uri xmpp:ann@example.com}}] \
        buttons [list message send -chat $BOB -body pick -responses {yes no}] \
        location [list message send_location -jid $BOB -lat 1.5 -lon 2.5 -accuracy 10 -name Here -address There] \
        contact [list message send_contact -jid $BOB -contact_jid ann@example.com -name Ann -tel {+1555}] \
        file [list message send_file -chat $BOB -url https://up.example/a.png {*}$file -thumb $Png -thumb-width 1 -thumb-height 1] \
        file-reply [list message send_file -chat $BOB -url https://up.example/a.png {*}$file -reply_to_id $reply] \
        file-spoiler [list message send_file -chat $BOB -url https://up.example/a.png {*}$file -spoiler 1 -spoiler_hint z -thread T2] \
        file-keyed [list message send_file -chat $BOB -url $Keyed {*}$file] \
        forward [list message forward -chat $BOB -id $reply -to $BOB] \
        poll [list polls send -jid $BOB -question "Q?" -options {a b}] \
        album [list message send_album -chat $BOB -caption trip -files [list \
            [dict create url https://up.example/1.png {*}[string map {- {}} $file] hash $Hash] \
            [dict create url https://up.example/2.png {*}[string map {- {}} $file] hash $Hash]]] \
        direct [list again direct] \
        caption [list again caption] \
        reply [list message send -chat $BOB -body answer -reply_to_id $reply] \
        reply-buttons [list message send -chat $BOB -body pick -responses {yes no} -reply_to_id $reply]]
    # An encrypted one is made from its row at once, its picture once up.
    if {$Seals eq "clear"} {
        lappend kinds sticker [list message send -chat $BOB -body "a cat" -sticker [dict create pack P1 attachment \
            [dict create url https://up.example/s.webp name s.webp type image mime image/webp size 7 width 5 height 5 thumb "" \
                thumb_width 0 thumb_height 0 kind "" duration 0 path ""]]]
    }
    return $kinds
}

# A file that went straight to bob's device: its announcement.
proc ::again::direct {} {
    variable BOB; variable acc
    set path [file join [::tcltest::temporaryDirectory] again.bin]
    set f [open $path w]; puts $f x; close $f
    mock_rename ::tacky_file upload upload.real
    mock_proc ::tacky_file upload {args} {}
    try { set ts [tacky message send_file -acc $acc -chat $BOB -path $path] } finally {
        mock_rename ::tacky_file upload {}
        mock_rename ::tacky_file upload.real upload
    }
    set r [$::_client message messagestore rowAt $BOB $ts]
    $::_client message OnP2pOutcome $BOB [dict get $r own_id] $ts [lindex [dict get $r attachments] 0] "" $path "" \
        ok p2p:sid1 sid1 $BOB/x
}
# A file with words under it: the words' message.
proc ::again::caption {} {
    variable BOB; variable acc
    tacky message send_file -acc $acc -chat $BOB -url https://up.example/c.png -name c.png -size 5 -mime image/png -caption "the words"
}

# The kinds whose second writing is not the first: {name part ...}.
proc ::again::differ {} {
    variable BOB; variable acc
    set m $::_client
    $m message messagestore store [list [dict create timestamp 5000000 chat_jid $BOB from_jid $BOB from_resource x \
        body "his words" server_id s1 own_id "" origin_id o1 server_status ""]]
    set out {}
    dict for {kind cmd} [kinds [row_id $acc $BOB 5000000]] {
        $m conn clear
        if {[lindex $cmd 0] eq "again"} { [lindex $cmd 1] } else {
            tacky {*}[lrange $cmd 0 1] -acc $acc {*}[lrange $cmd 2 end]
        }
        set first [lindex [messages] [expr {$kind eq "caption" ? "end" : 0}]]
        if {$first eq ""} { lappend out [list $kind unsent]; continue }
        set a [shape $first]
        set oid [xsearch $first -get @id]
        $m message ClearWired $oid
        $m conn clear
        $m message RetrySend [$m message messagestore rowByOwnId $BOB $oid]
        set second [lindex [messages] 0]
        if {$second eq "" || [xsearch $second -get @id] ne $oid} { lappend out [list $kind unsent-again]; continue }
        set parts {}
        foreach p {body inside beside} x $a y [shape $second] { if {$x ne $y} { lappend parts $p } }
        if {[llength $parts]} { lappend out [list $kind {*}$parts] }
    }
    return $out
}

foreach {how direct reply} {
    clear beside {beside}
    v2 body {body inside}
    legacy body {body inside beside}
    {legacy v2} body {body inside beside}
    openpgp body {body inside}
} {
    test send-again-says-the-same-[join $how -] \
        "each kind of message ($how), written at once and made again from its row: the same inside, the same beside, in one order; a direct file's words and a reply's quote alone differ" \
        {*}$common -body [list ::again::under $how { ::again::differ }] \
        -result [list [list direct {*}$direct] [list reply {*}$reply] [list reply-buttons {*}$reply]]
}

cleanupTests
