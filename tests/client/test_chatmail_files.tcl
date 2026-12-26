# Files of Delta Chat's core in tacky_chatmail (tacky/xmpp/networks/deltachat/deltachat.tcl):
# mails of the shape core 2.73.0 really sent (header names, their order and
# the parts, from mails captured between two test accounts), read by client c
# of chatmail_fixture.tcl.
# protocols: openpgp chatmail
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers
package require tacky::chatmailfixture

set ::mf::common [::mf::makeEnv]

namespace eval ::cf {
    variable NS https://ns.another.im/mail/0
    proc bob {} { ::mf::contact c bob@example.org }
}
proc ::cf::hello {} {
    ::mf::up
    ::mf::keys
    ::mf::firstWord e c "hello ann"
    c message send -chat [bob] -body "hi bob"
    ::mf::pump
}
proc ::cf::rows {{chat ""}} {
    if {$chat eq ""} { set chat [bob] }
    lmap r [c message messagestore rows $chat] {
        if {[dict get $r kind] ne "message" || [dict get $r notice] ne "" || [dict get $r attached_ts] != 0
                || [dict get $r body] in {"hello ann" "hi bob"}} continue
        set r
    }
}
proc ::cf::id {} { return [binary encode hex [::tacky::crypto::random 16]]@localhost }
# What the host has of a row's first file: name, type, size and the pixels.
proc ::cf::file {r} {
    set a [lindex [dict get $r attachments] 0]
    lmap k {name mime size width height duration kind} { dict getdef $a $k - }
}
proc ::cf::here {r} { string match p2p:* [dict getdef [lindex [dict get $r attachments] 0] url ""] }

# A mail's MIME as core writes it: H further protected headers {Name value},
# TEXT its text part, FILE {type name bytes} its attachment, "" for none.
proc ::cf::mime {id text {file ""} {h {}} {from bob@example.org}} {
    set out "From: \"bob\" <$from>\r\nMessage-ID: <$id>\r\n"
    set tail "Date: [clock format [clock seconds] -format {%a, %d %b %Y %H:%M:%S +0000} -gmt 1]\r\n"
    append tail "To: \"ann\" <ann@example.net>\r\nSubject: Re: Message from ann@example.net\r\nChat-Version: 1.0\r\n"
    foreach {k v} $h { append tail "$k: $v\r\n" }
    set text [encoding convertto utf-8 $text]
    if {$file eq ""} {
        append out "Content-Type: text/plain; charset=\"utf-8\"; protected-headers=\"v1\"; hp=\"cipher\"\r\n" $tail \
            "Content-Transfer-Encoding: 7bit\r\n\r\n" $text
        return $out
    }
    lassign $file type name bytes
    append out "Content-Type: multipart/mixed; boundary=\"LJxm3bdOQjY5zjpor-D990D8\";\r\n protected-headers=\"v1\"; hp=\"cipher\"\r\n" $tail \
        "\r\n--LJxm3bdOQjY5zjpor-D990D8\r\nContent-Type: text/plain; charset=\"utf-8\"\r\nContent-Transfer-Encoding: 7bit\r\n\r\n" $text \
        "\r\n--LJxm3bdOQjY5zjpor-D990D8\r\nContent-Type: $type\r\nContent-Disposition: attachment; filename=\"$name\"\r\n" \
        "Content-Transfer-Encoding: binary\r\n\r\n" $bytes "\r\n--LJxm3bdOQjY5zjpor-D990D8--\r\n"
    return $out
}
# The stanza the gateway hands c: MIME encrypted to c, signed with SIGN; by
# URL when one is given, its bytes there.
proc ::cf::stanza {id mime {sign bob} {url ""} {from bob@example.org}} {
    variable NS
    if {$sign eq "bob"} { set sign [e ox secret] }
    set ct [::tacky::openpgp encrypt $mime -to [list [c ox public]] {*}[if {$sign ne ""} {list -sign $sign}]]
    if {$url ne ""} { set ::mf::Blobs($url) $ct }
    j message -type chat -from [::mf::contact c $from] -to ann@example.net -id $id {
        j mail -ns $NS -id $id -from $from -chat true {
            j to -body ann@example.net
            if {$url ne ""} {
                j encrypted -url $url -size [string length $ct]
            } else {
                j encrypted -body [binary encode base64 $ct]
            }
        }
        j encryption -ns urn:xmpp:eme:0 -namespace urn:xmpp:openpgp:0 -name OpenPGP
        j body -body "Encrypted message from Delta Chat"
        j origin-id -ns urn:xmpp:sid:0 -id $id
    }
}
proc ::cf::feed {stanza} { c conn feed $stanza; ::mf::pump }
proc ::cf::png {w h} { string cat "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" [binary format IuIu $w $h] "\x08\x06\x00\x00\x00" [string repeat x 200] }
# A JPEG's head: an EXIF block before its frame.
proc ::cf::jpeg {w h} {
    string cat "\xff\xd8" "\xff\xe1" [binary format Su 902] [string repeat e 900] \
        "\xff\xc0" [binary format SucuSuSu 17 8 $h $w] [string repeat x 200]
}

# ---- one mail -------------------------------------------------------------------

test chatmail-a-file-without-a-caption-has-no-words {
    a file whose mail has an empty text part (core's own shape): its row has no body, the name is the file's alone; the caption of one that has some is its body
} {*}$::mf::common -body {
    ::cf::hello
    set a [::cf::id]; set b [::cf::id]
    ::cf::feed [::cf::stanza $a [::cf::mime $a "" [list application/octet-stream "notes 1.bin" [string repeat n 5000]]]]
    ::cf::feed [::cf::stanza $b [::cf::mime $b "a file from bob" [list application/octet-stream two.bin 22]]]
    lmap r [::cf::rows] { list [dict get $r body] [lrange [::cf::file $r] 0 2] [::cf::here $r] }
} -result {{{} {{notes 1.bin} application/octet-stream 5000} 1} {{a file from bob} {two.bin application/octet-stream 2} 1}}

test chatmail-a-file-without-a-caption-is-kept-from-the-archive {
    the same mail from an archive's page: a row with no body, once
} {*}$::mf::common -body {
    ::cf::hello
    set a [::cf::id]
    set st [::cf::stanza $a [::cf::mime $a "" [list application/octet-stream notes.bin nnn]]]
    foreach n {1 2} {
        set res [j result -ns urn:xmpp:mam:2 -id arch-f-1 {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp 2026-01-02T03:04:05Z
                j #as-is [dict replace $st ns jabber:client]
            }
        }]
        lassign [c message IngestMamBatch [::cf::bob] [dict create messages [list $res]]] parsed toStore
        c message messagestore store $toStore
        ::mf::pump
    }
    lmap r [::cf::rows] { list [dict get $r body] [dict get $r server_id] [::cf::here $r] }
} -result {{{} arch-f-1 1}}

test chatmail-a-picture-says-its-size {
    core names no width or height in a picture's mail: they are read off the received picture's own first bytes (PNG, JPEG)
} {*}$::mf::common -body {
    ::cf::hello
    foreach f [list [list image/png a.png [::cf::png 240 180]] [list image/jpeg b.jpg [::cf::jpeg 4032 3024]]] {
        set id [::cf::id]
        ::cf::feed [::cf::stanza $id [::cf::mime $id "a picture" $f]]
    }
    lmap r [::cf::rows] { lrange [::cf::file $r] 3 4 }
} -result {{240 180} {4032 3024}}

test chatmail-a-pictures-absurd-size-is-not-taken {
    a side of nothing, one no picture has, and a picture that is cut before its size or is none: no width and no height; the file is there
} {*}$::mf::common -body {
    ::cf::hello
    foreach bytes [list [::cf::png 0 180] [::cf::png 4294967295 2] [::cf::png 70000 70000] \
            [string range [::cf::png 240 180] 0 17] "\xff\xd8\xff\xe1\x00\x00[string repeat \xff 900]" "no picture"] {
        set id [::cf::id]
        ::cf::feed [::cf::stanza $id [::cf::mime $id "a picture" [list image/png a.png $bytes]]]
    }
    lmap r [::cf::rows] { list {*}[lrange [::cf::file $r] 3 4] [::cf::here $r] }
} -result {{0 0 1} {0 0 1} {0 0 1} {0 0 1} {0 0 1} {0 0 1}}

test chatmail-how-long-a-recording-is {
    Chat-Duration, milliseconds (core's mimefactory.rs): a voice message's and a video's; a video is no video note for it and music no voice message; nothing below a millisecond or from a day on is taken (core's own bounds)
} {*}$::mf::common -body {
    ::cf::hello
    foreach {type name h} {
        audio/ogg v.ogg {Chat-Voice-Message 1 Chat-Duration 4200}
        video/mp4 v.mp4 {Chat-Duration 61000}
        audio/mpeg m.mp3 {Chat-Duration 180000}
        audio/ogg v.ogg {Chat-Voice-Message 1 Chat-Duration 0}
        audio/ogg v.ogg {Chat-Voice-Message 1 Chat-Duration -5}
        video/mp4 v.mp4 {Chat-Duration 86400000}
        video/mp4 v.mp4 {Chat-Duration 99999999999999999999}
        application/pdf p.pdf {Chat-Duration 4200}
    } {
        set id [::cf::id]
        ::cf::feed [::cf::stanza $id [::cf::mime $id "x" [list $type $name data] $h]]
    }
    lmap r [::cf::rows] { lrange [::cf::file $r] 5 6 }
} -result {{4200 voice} {61000 {}} {0 {}} {0 voice} {0 voice} {0 {}} {0 {}} {0 {}}}

# ---- a file over 140 kB: two mails --------------------------------------------------

namespace eval ::cf { variable Url https://upload.example.org/get/9/encrypted.asc }
# The first mail as core writes it: the text, and which mail brings the file.
proc ::cf::first {id post text args} {
    set o [dict merge [dict create -about {{"size":307200,"viewtype":"File","filename":"dora-300k.bin"}} -sign bob -more {}] $args]
    set h [list Chat-Post-Message-ID <$post>]
    if {[dict get $o -about] ne ""} { lappend h chat-post-message-metadata [dict get $o -about] }
    stanza $id [mime $id $text "" [list {*}$h {*}[dict get $o -more]]] [dict get $o -sign]
}
# The second: an empty text part and the file; by url, as its size has it.
proc ::cf::second {id args} {
    variable Url
    set o [dict merge [dict create -sign bob -url $Url -bytes [string repeat z 307200] -more {}] $args]
    stanza $id [mime $id "" [list application/octet-stream dora-300k.bin [dict get $o -bytes]] \
        [list Chat-Is-Post-Message 1 {*}[dict get $o -more]]] [dict get $o -sign] [dict get $o -url]
}
# Everything a host sees of the chat's rows: the words, the file's name and
# size, whether it is here.
proc ::cf::seen {{chat ""}} {
    lmap r [rows $chat] { list [dict get $r body] [lindex [file $r] 0] [lindex [file $r] 2] [here $r] }
}
# How many arrivals, edits and alerts the host was told of in the chat.
proc ::cf::told {{chat ""}} {
    if {$chat eq ""} { set chat [bob] }
    lmap e {<New> <Edited> <Removed>} {
        llength [lmap d [::mf::events message $e] { if {[dict get $d -jid] ne $chat} continue; set d }]
    }
}
proc ::cf::loud {} {
    [c cget -owner] setting set -key notify_delay_ms -value 0
    [c cget -owner] setting set -key notify_grace_ms -value 0
    set ::_emitted {}
}
# A page of bob's chat from the archive: {id stanza} each, oldest first.
proc ::cf::page {args} {
    set n 0
    set res [lmap {id st} $args {
        set t [clock format [expr {1767322000 + [string range $id end-1 end]}] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
        j result -ns urn:xmpp:mam:2 -id $id {
            j forwarded -ns urn:xmpp:forward:0 {
                j delay -ns urn:xmpp:delay -stamp $t
                j #as-is [dict replace $st ns jabber:client]
            }
        }
    }]
    lassign [c message IngestMamBatch [bob] [dict create messages $res]] parsed toStore
    if {[llength $toStore]} { c message messagestore store $toStore }
    ::mf::pump
}
# The module made anew, as a start makes it: what it remembers is gone.
proc ::cf::again {} {
    c setting set -key chatmail_enabled -value 0
    c setting set -key chatmail_enabled -value 1
    c chatmail OnReady
    ::mf::pump
}

test chatmail-read-says-which-mail-brings-the-file {
    what core puts in the first of two mails, read from the protected headers alone; its description is the sender's word: a name as any file's, a size that is one, nothing else, nothing from a text that is no JSON or is too long
} -body {
    set C ::tacky::xmpp::chatmail
    set ask {{about {protect 1}} {
        set m [::cf::mime a@localhost hi "" [list Chat-Post-Message-ID <b@localhost> {*}[if {$about ne ""} {list Chat-Post-Message-Metadata $about}]]]
        if {!$protect} { set m [string map {{ protected-headers="v1"; hp="cipher"} {}} $m] }
        set r [::tacky::xmpp::chatmail read $m]
        list [dict get $r post_id] [dict get $r post_file]
    }}
    list [apply $ask {{"size":307200,"viewtype":"File","filename":"dora-300k.bin"}}] \
        [apply $ask {{"size":-1,"filename":"../../etc/x\u0000\u0007y","wh":[1,2],"path":"/etc/passwd"}}] \
        [apply $ask {{"size":"99999999999999999999999","filename":".."}}] \
        [apply $ask "\{\"size\":1,\"filename\":\"[string repeat a 9000]\"\}"] \
        [apply $ask "no json"] [apply $ask {}] [apply $ask {{"size":1,"filename":"a"}} 0] \
        [dict get [$C read [::cf::mime a@localhost "" {a/b c.bin x} {Chat-Is-Post-Message 1}]] is_post] \
        [dict get [$C read [::cf::mime a@localhost "" {a/b c.bin x}]] is_post]
} -result {{b@localhost {name dora-300k.bin size 307200}} {b@localhost {name xy size {}}} {b@localhost {name {} size {}}} {b@localhost {name {} size {}}} {b@localhost {name {} size {}}} {b@localhost {name {} size {}}} {{} {name {} size {}}} 1 0}

test chatmail-two-mails-are-one-message {
    the captured pair: the text comes first and says a file of that name and size is to come (no url yet); the file takes its place there: one row at the first's time with the words as its caption, one arrival, one edit, one alert, one unread
} {*}$::mf::common -body {
    ::cf::hello
    ::cf::loud
    set a [::cf::id]; set b [::cf::id]
    ::cf::feed [::cf::first $a $b "300k from dora"]
    set out [list [::cf::seen] [::cf::told]]
    set r [lindex [::cf::rows] 0]
    lappend out [dict getdef [lindex [dict get $r attachments] 0] url -]
    set unread [c message messagestore unreadCount [::cf::bob]]
    ::cf::feed [::cf::second $b]
    lappend out [::cf::seen] [::cf::told] [expr {[dict get [lindex [::cf::rows] 0] timestamp] == [dict get $r timestamp]}] \
        [llength [::mf::events notify <Notify>]] [expr {[c message messagestore unreadCount [::cf::bob]] - $unread}]
    # come again, both of them
    ::cf::feed [::cf::second $b]
    ::cf::feed [::cf::first $a $b "300k from dora"]
    lappend out [::cf::seen] [::cf::told]
} -result {{{{300k from dora} dora-300k.bin 307200 0}} {1 0 0} {} {{{300k from dora} dora-300k.bin 307200 1}} {1 1 0} 1 1 0 {{{300k from dora} dora-300k.bin 307200 1}} {1 1 0}}

test chatmail-the-file-before-its-words {
    the second mail first: a row with the file, and the words become its caption when they come: one arrival, one edit
} {*}$::mf::common -body {
    ::cf::hello
    ::cf::loud
    set a [::cf::id]; set b [::cf::id]
    ::cf::feed [::cf::second $b]
    set out [list [::cf::seen] [::cf::told]]
    ::cf::feed [::cf::first $a $b "300k from dora"]
    lappend out [::cf::seen] [::cf::told] [llength [::mf::events notify <Notify>]]
    ::cf::feed [::cf::first $a $b "300k from dora"]
    ::cf::feed [::cf::second $b]
    lappend out [::cf::seen] [::cf::told]
} -result {{{{} dora-300k.bin 307200 1}} {1 0 0} {{{300k from dora} dora-300k.bin 307200 1}} {1 1 0} 1 {{{300k from dora} dora-300k.bin 307200 1}} {1 1 0}}

test chatmail-a-file-that-never-comes {
    the first mail alone: its words stay, with the file's name and size and no address; words that are an address are no address of the file; one that says nothing of the file still says that one is to come
} {*}$::mf::common -body {
    ::cf::hello
    ::cf::feed [::cf::first [::cf::id] [::cf::id] "https://example.org/x.bin"]
    ::cf::feed [::cf::first [::cf::id] [::cf::id] "words" -about ""]
    ::cf::feed [::cf::first [::cf::id] [::cf::id] ""]
    list [::cf::seen] [lmap r [::cf::rows] { dict getdef [lindex [dict get $r attachments] 0] url - }]
} -result {{{https://example.org/x.bin dora-300k.bin 307200 0} {words {} {} 0} {{} dora-300k.bin 307200 0}} {{} {} {}}}

test chatmail-only-the-same-signer-brings-the-file {
    the file's mail under the promised Message-ID, unsigned, signed with a key nobody knows, or of another contact in their own chat: a message of its own, or none, and the first goes on waiting until the one who wrote it sends it; an unsigned first mail promises nothing
} {*}$::mf::common -body {
    ::cf::hello
    set a [::cf::id]; set b [::cf::id]
    ::cf::feed [::cf::first $a $b "300k from dora"]
    set mallory [::tacky::openpgp keygen X mallory@example.org]
    set out {}
    foreach sign [list "" [dict get $mallory secret]] {
        ::cf::feed [::cf::second $b -sign $sign -bytes evil]
        lappend out [lindex [::cf::seen] 0]
    }
    ::cf::feed [::cf::second $b]
    lappend out [lindex [::cf::seen] 0]
    set x [::cf::id]; set y [::cf::id]
    ::cf::feed [::cf::first $x $y "unsigned" -sign ""]
    ::cf::feed [::cf::second $y]
    lappend out [lmap s [::cf::seen] { if {[lindex $s 0] in {"300k from dora"} || [lindex $s 2] eq "4"} continue; set s }]
} -result {{{300k from dora} dora-300k.bin 307200 0} {{300k from dora} dora-300k.bin 307200 0} {{300k from dora} dora-300k.bin 307200 1} {{unsigned - - 0} {{} dora-300k.bin 307200 1}}}

test chatmail-the-file-over-a-restart {
    the client started anew between the two mails, in either order: one row each time
} {*}$::mf::common -body {
    ::cf::hello
    set a [::cf::id]; set b [::cf::id]
    ::cf::feed [::cf::first $a $b "text first"]
    ::cf::again
    ::cf::feed [::cf::second $b]
    set x [::cf::id]; set y [::cf::id]
    ::cf::feed [::cf::second $y]
    ::cf::again
    ::cf::feed [::cf::first $x $y "file first"]
    ::cf::again
    ::cf::feed [::cf::second $b]
    ::cf::feed [::cf::first $x $y "file first"]
    ::cf::seen
} -result {{{text first} dora-300k.bin 307200 1} {{file first} dora-300k.bin 307200 1}}

test chatmail-two-mails-from-the-archive {
    the pair on one page (the file by url, fetched after the page is filed), then the page again; the words on an older page than the file, as a walk back has them, with a start between: one row, no arrival told
} {*}$::mf::common -body {
    ::cf::hello
    set a [::cf::id]; set b [::cf::id]
    set p [list arch-11 [::cf::first $a $b "one page"] arch-12 [::cf::second $b]]
    set ::_emitted {}
    ::cf::page {*}$p
    set out [list [::cf::seen]]
    ::cf::page {*}$p
    lappend out [::cf::seen]
    set x [::cf::id]; set y [::cf::id]
    ::cf::page arch-08 [::cf::second $y -url https://upload.example.org/get/8/encrypted.asc]
    ::cf::again
    ::cf::page arch-07 [::cf::first $x $y "two pages"]
    lappend out [::cf::seen] [lindex [::cf::told] 0]
} -result {{{{one page} dora-300k.bin 307200 1}} {{{one page} dora-300k.bin 307200 1}} {{{two pages} dora-300k.bin 307200 1} {{one page} dora-300k.bin 307200 1}} 0}

test chatmail-the-file-waits-for-the-network {
    the archive's pair whose file cannot be fetched now: the words stand and say a file is to come; the fetch that succeeds at a later sign-in puts it there
} {*}$::mf::common -body {
    ::cf::hello
    set a [::cf::id]; set b [::cf::id]
    set second [::cf::second $b]
    set ::mf::Status($::cf::Url) 503
    ::cf::page arch-11 [::cf::first $a $b "one page"] arch-12 $second
    set out [list [lindex [::cf::seen] 0]]
    ::cf::again
    unset ::mf::Status($::cf::Url)
    ::cf::again
    lappend out [::cf::seen]
} -result {{{one page} dora-300k.bin 307200 0} {{{one page} dora-300k.bin 307200 1}}}

test chatmail-the-message-is-known-by-the-files-id {
    core knows the message by the second mail's Message-ID (its replies, reactions and deletions name that one): a reaction and a deletion under it reach the one row, one opened from the archive too
} {*}$::mf::common -body {
    ::cf::hello
    set a [::cf::id]; set b [::cf::id]
    ::cf::page arch-11 [::cf::first $a $b "one page"] arch-12 [::cf::second $b]
    set x [::cf::id]; set y [::cf::id]
    ::cf::feed [::cf::first $x $y "live"]
    ::cf::feed [::cf::second $y -url https://upload.example.org/get/8/encrypted.asc]
    set out [lmap id [list $b $y] {
        dict get [c message messagestore rowByTarget [::cf::bob] $id] body
    }]
    set d [::cf::id]
    ::cf::feed [::cf::stanza $d [::cf::mime $d "deleted" "" [list Chat-Delete <$y>]]]
    lappend out [lmap r [::cf::rows] { dict get $r retracted }]
} -result {{one page} live {0 1}}

test chatmail-two-mails-in-a-group {
    the pair of a group's member: one row in the room; the same Message-ID promised by one member and sent by another is that other's own message
} {*}$::mf::common -body {
    ::cf::hello
    set room abcdefghijk@delta.example.net?join
    set carol [::tacky::openpgp keygen X carol@example.com]
    c chatmail SavePeer carol@example.com [dict replace [c chatmail Peer carol@example.com] public_key [dict get $carol public]]
    c chatmail PutGroup abcdefghijk [dict create id abcdefghijk name Team members {ann@example.net bob@example.org carol@example.com} \
        listed_at [clock seconds]]
    set g {Chat-Group-ID abcdefghijk Chat-Group-Name Team}
    set a [::cf::id]; set b [::cf::id]; set x [::cf::id]
    ::cf::feed [::cf::first $a $b "for all" -more $g]
    ::cf::feed [::cf::stanza $b [::cf::mime $b "" {application/octet-stream evil.bin evil} [list Chat-Is-Post-Message 1 {*}$g] carol@example.com] \
        [dict get $carol secret] "" carol@example.com]
    set out [list [lindex [::cf::seen $room] 0]]
    ::cf::feed [::cf::second $b -more $g]
    lappend out [lindex [::cf::seen $room] 0] [llength [::cf::rows $room]] [llength [::cf::rows]]
} -result {{{for all} dora-300k.bin 307200 0} {{for all} dora-300k.bin 307200 1} 2 0}

foreach how {live archive} {
    test chatmail-the-file-in-a-group-waits-for-the-network-$how {
        the pair in a group, whose file cannot be fetched when it comes: the words stand and say a file is to come; the fetch that succeeds at a later sign-in puts it there, and nothing is left in the chat with the member who sent it
    } {*}$::mf::common -body [string map [list %H $how] {
        ::cf::hello
        set room abcdefghijk@delta.example.net?join
        c chatmail PutGroup abcdefghijk [dict create id abcdefghijk name Team members {ann@example.net bob@example.org} \
            listed_at [clock seconds]]
        set g {Chat-Group-ID abcdefghijk Chat-Group-Name Team}
        set a [::cf::id]; set b [::cf::id]
        set ::mf::Status($::cf::Url) 503
        if {"%H" eq "live"} {
            ::cf::feed [::cf::first $a $b "for all" -more $g]
            ::cf::feed [::cf::second $b -more $g]
        } else {
            ::cf::page arch-11 [::cf::first $a $b "for all" -more $g] arch-12 [::cf::second $b -more $g]
        }
        set out [list [::cf::seen $room]]
        ::cf::again
        unset ::mf::Status($::cf::Url)
        ::cf::again
        lappend out [::cf::seen $room] [::cf::seen]
    }] -result {{{{for all} dora-300k.bin 307200 0}} {{{for all} dora-300k.bin 307200 1}} {}}
}

# The received files client c holds (p2p_land puts them where AttachPath says,
# under the data directory).
proc ::cf::kept {{dir ""}} {
    if {$dir eq ""} { set dir [::file dirname [c file AttachPath https://example.org/x]] }
    list {*}[glob -nocomplain -type f -directory $dir *] \
        {*}[concat {*}[lmap d [glob -nocomplain -type d -directory $dir *] { kept $d }]]
}

test chatmail-the-file-of-a-message-taken-back {
    the words retracted, or deleted here, before their file comes: the file shows nowhere and its bytes are not kept, as those of one whose words stand are
} {*}$::mf::common -body {
    ::cf::hello
    set n [llength [::cf::kept]]
    set a [::cf::id]; set b [::cf::id]; set d [::cf::id]
    ::cf::feed [::cf::first $a $b "taken back"]
    ::cf::feed [::cf::stanza $d [::cf::mime $d "deleted" "" [list Chat-Delete <$b>]]]
    ::cf::feed [::cf::second $b -bytes "retracted bytes"]
    set out [lmap r [::cf::rows] { list [dict get $r retracted] [::cf::here $r] }]
    lappend out [expr {[llength [::cf::kept]] - $n}]
    set x [::cf::id]; set y [::cf::id]
    ::cf::feed [::cf::first $x $y "deleted here"]
    c message messagestore deleteRows [::cf::bob] [list [row_id_of c [::cf::bob] [dict get [lindex [::cf::rows] end] timestamp]]]
    ::cf::feed [::cf::second $y -bytes "deleted bytes" -url https://upload.example.org/get/8/encrypted.asc]
    lappend out [llength [::cf::rows]] [expr {[llength [::cf::kept]] - $n}]
    # One that is kept is seen here.
    set x [::cf::id]; set y [::cf::id]
    ::cf::feed [::cf::first $x $y "stands"]
    ::cf::feed [::cf::second $y -bytes "wanted bytes" -url https://upload.example.org/get/7/encrypted.asc]
    lappend out [expr {[llength [::cf::kept]] - $n}]
} -result {{1 0} 0 1 0 1}

test chatmail-another-key-of-the-same-address-brings-no-file {
    the promised Message-ID in a mail signed with a key the address has since: whoever holds the new one is not known to have written the words, so it is a message of its own
} {*}$::mf::common -body {
    ::cf::hello
    set a [::cf::id]; set b [::cf::id]
    ::cf::feed [::cf::first $a $b "300k from dora"]
    set k [::tacky::openpgp keygen X bob@example.org]
    c chatmail SavePeer bob@example.org [dict replace [c chatmail Peer bob@example.org] public_key [dict get $k public]]
    ::cf::feed [::cf::second $b -sign [dict get $k secret] -bytes evil]
    list [::cf::seen] [lmap r [::cf::rows] { expr {[dict get $r sender_fp] ne ""} }]
} -result {{{{300k from dora} dora-300k.bin 307200 0} {{} dora-300k.bin 4 1}} {1 1}}

# ---- a text over the bound ------------------------------------------------------------

test chatmail-a-text-that-is-cut-says-so {
    a text over chatmail::MAX_TEXT: what fits is shown and a last line says that the rest is missing and how long the whole is, in a correction too; one of just that length is whole and says nothing
} {*}$::mf::common -body {
    ::cf::hello
    set max $::tacky::xmpp::chatmail::MAX_TEXT
    set a [::cf::id]; set b [::cf::id]; set d [::cf::id]
    ::cf::feed [::cf::stanza $a [::cf::mime $a [string repeat a $max]]]
    ::cf::feed [::cf::stanza $b [::cf::mime $b [string repeat b [expr {$max + 1}]]]]
    ::cf::feed [::cf::stanza $d [::cf::mime $d "\u270f\ufe0f[string repeat d [expr {2 * $max}]]" "" [list Chat-Edit <$a>]] bob $::cf::Url]
    lmap r [::cf::rows] {
        set lines [split [dict get $r body] \n]
        list [llength $lines] [expr {[string length [lindex $lines 0]] in [list $max [expr {$max - 2}]]}] [lindex $lines 1]
    }
} -result {{2 1 {[The end of this message is missing here: its text has 257 KiB.]}} {2 1 {[The end of this message is missing here: its text has 129 KiB.]}}}

test chatmail-read-says-how-long-a-cut-text-was {
    chatmail::read cuts at the bound its host sets and gives the text part's bytes as `cut`, 0 for a whole one, a signature after it not counted as missing, lines ending in CR LF or not; a long line after a short one, of letters of two bytes, is shown up to the bound
} -body {
    set max $::tacky::xmpp::chatmail::MAX_TEXT
    set ask {{text} {
        set r [::tacky::xmpp::chatmail read [::cf::mime a@localhost $text]]
        list [string length [dict get $r text]] [dict get $r cut] [regexp {^[a-z\n\u00e9]*$} [dict get $r text]]
    }}
    set long "hi\n[string repeat \u00e9 [expr {4 * $max}]]"
    set out [list [apply $ask "hi"] [apply $ask [string repeat a $max]] [apply $ask [string repeat a [expr {$max + 1}]]] \
        [apply $ask $long] [apply $ask "hi\n-- \n[string repeat s [expr {5 * $max}]]"]]
    # 32 lines of letters of four bytes are fewer characters than the bound.
    set r [::tacky::xmpp::chatmail read [::cf::mime a@localhost [string repeat "[string repeat \U1F600 4000]\r\n" 33]]]
    lappend out [list [string length [dict get $r text]] [dict get $r cut]] [apply $ask "[string repeat a $max]\n\n"]
    set ::tacky::xmpp::chatmail::MAX_TEXT [expr {1024 * 1024}]
    lappend out [apply $ask $long]
} -cleanup {
    set ::tacky::xmpp::chatmail::MAX_TEXT $max
} -result {{2 0 1} {131072 0 1} {131072 131073 1} {131072 1048579 1} {2 0 1} {128031 528066} {131072 0 1} {524291 0 1}}

cleanupTests

# ---- in a browser worker --------------------------------------------------------

test chatmail-large-mails-in-a-browser-worker {
    under -transfer memory -transfer-sealed 1, where the page moves only ciphertext the library made or opens itself: a contact's mail by url is fetched and opened, our own over the inline limit is put up and written by url; the page is handed nothing in the clear
} {*}[::mf::makeEnv {} {-transfer memory -transfer-sealed 1}] -body {
    ::cf::hello
    set bytes [string repeat "the letter's bytes " 4000]
    set id [::cf::id]
    ::cf::feed [::cf::stanza $id [::cf::mime $id "look" [list text/plain letter.txt $bytes]] bob https://upload.example.org/get/9/a.pgp]
    set r [lindex [::cf::rows] end]
    set out [list [dict get $r body] [dict get $r unreadable] [::cf::here $r] [lrange [::cf::file $r] 0 2]]
    set ::_emitted {}
    set ::mf::Handled {}
    set path [makeFile "" big.txt]
    set f [open $path wb]; puts -nonewline $f [::tacky::crypto::random 45000][::tacky::crypto::random 45000]; close $f
    c message send_file -chat [::cf::bob] -path $path -name big.txt -mime application/octet-stream
    ::mf::pump
    set m [lindex [::mf::mails c] end]
    set puts [lmap e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Transfer>" || [dict get [lrange $e 2 end] -method] ne "PUT"} continue
        lrange $e 2 end
    }]
    lappend out [llength $puts] [string match https://* [xsearch $m mail encrypted -get @url]] \
        [string match *big.txt* $puts]
} -result {look {} 1 {letter.txt text/plain 76000} 1 1 0}
