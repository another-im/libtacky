# XEP-0448 shares against a real server's XEP-0363 store (the https
# upload listener both the Prosody and the ejabberd rig serve on the
# loopback): a file encrypted with aes-256-cbc-pkcs7 as Kaidan (QXmpp)
# encrypts it -- its 32-byte iv, the plain https url as body and OOB --
# uploaded as the ciphertext and announced in Kaidan's stanza, which the
# other side reads as the file named in the share, downloads over https,
# opens and checks against the announced sha-256; and a share in a cipher
# Tacky does not read, which stays an unreadable share and never becomes
# its OOB url (interop #9 C40, since 1.2.5).
package require tcltest
namespace import ::tcltest::*
package require tacky::testhelpers::integration
package require tacky::driver
package require tacky::xmpp::client

# FILE_MATCH (LIBTACKY_RUN_ARGS="-e FILE_MATCH=...") runs only the tests
# it names (a tcltest -match pattern list).
if {[info exists ::env(FILE_MATCH)] && $::env(FILE_MATCH) ne ""} {
    ::tcltest::configure -match $::env(FILE_MATCH)
}

namespace eval ::test::file_int {

    variable HOST "example.local"
    variable TIMEOUT 20000
    variable ROMEO "romeo@example.local"
    variable JULIET "juliet@example.local"

    ::tcltest::testConstraint httpsUpload [info exists ::env(XMPP_UPLOAD_PORT)]

    proc setup {} {
        variable ROMEO
        variable JULIET
        variable HOST
        server_tacky
        tacky setting set -key tls_ca_file -value [server_tls_ca]
        tacky account add -acc $ROMEO -password romeopass -domain $HOST -username romeo
        tacky account add -acc $JULIET -password julietpass -domain $HOST -username juliet
        foreach a [list $ROMEO $JULIET] { tacky account enable -acc $a }
        # Each account's own settle, not a chat's <CatchupDone> before it:
        # romeo's walk still running makes rows a test counts.
        wait_events [list \
            [list message <CatchupDone> -acc $ROMEO -jid ""] \
            [list message <CatchupDone> -acc $JULIET -jid ""]] $::test::file_int::TIMEOUT
        [tacky client $ROMEO] omemo set_enabled -jid $JULIET -value 0
        [tacky client $JULIET] omemo set_enabled -jid $ROMEO -value 0
    }

    proc cleanup {} {
        catch {tacky destroy}
    }

    # Upload $bytes as they are (no encryption of ours) from romeo's
    # account: the https GET url.
    proc upload {name bytes} {
        variable ROMEO
        variable TIMEOUT
        set dir [file join [::tcltest::temporaryDirectory] file-int-[pid]]
        file mkdir $dir
        set p [file join $dir $name]
        set f [open $p wb]; puts -nonewline $f $bytes; close $f
        set var [namespace current]::up
        set $var ""
        [tacky client $ROMEO] file upload -id up[clock microseconds] -path $p -encrypt 0 \
            -command [list apply {{var url} { set $var [list ok $url] }} $var] \
            -onerror [list apply {{var m} { set $var [list error $m] }} $var]
        wait_var $var $TIMEOUT
        lassign [set $var] ok url
        if {$ok ne "ok"} { error "upload: $url" }
        return $url
    }

    # Kaidan 0.16's message for a file at $url (interop run 20261109-153012):
    # body and OOB the plain url, a whole-body fallback, the share's
    # metadata with sha-256 and blake2b-256 of the plaintext (both of this
    # plaintext: BLAKE2b is checked since 1.3.0), the source a
    # XEP-0448 <encrypted/> with base64 key and iv.
    proc kaidanShare {url name plain cipher key iv} {
        variable JULIET
        set sha [binary encode base64 [::tacky::crypto::digest sha-256 $plain]]
        # Since BLAKE2b is verified too (XEP-0414), Kaidan's second hash is the plaintext's own.
        set b2 [binary encode base64 [::tacky::crypto::digest blake2b-256 $plain]]
        j message -to $JULIET -type chat -id kaidan[clock microseconds] {
            j body -body $url
            j x -ns jabber:x:oob { j url -body $url }
            j markable -ns urn:xmpp:chat-markers:0
            j file-sharing -ns urn:xmpp:sfs:0 {
                j file -ns urn:xmpp:file:metadata:0 {
                    j date
                    j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body $sha
                    j hash -ns urn:xmpp:hashes:2 -algo blake2b-256 -body $b2
                    j media-type -body image/png
                    j name -body $name
                    j size -body [string length $plain]
                }
                j sources {
                    j encrypted -ns urn:xmpp:esfs:0 -cipher $cipher {
                        j key -body [binary encode base64 $key]
                        j iv -body [binary encode base64 $iv]
                        j sources -ns urn:xmpp:sfs:0 {
                            j url-data -ns http://jabber.org/protocol/url-data -target $url
                        }
                    }
                }
            }
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
        }
    }

    # Romeo writes $stanza; juliet's next row from him with an attachment.
    proc sendAndReceive {stanza} {
        variable ROMEO
        variable JULIET
        variable TIMEOUT
        set var [namespace current]::arrived
        set $var ""
        set tag [tacky listen message <New> -acc $JULIET -jid $ROMEO [list apply {{var ev} {
            set m [dict get $ev -message]
            if {[llength [dict getdef $m content attachments {}]]} { set $var $m }
        }} $var]]
        [tacky client $ROMEO] write $stanza
        wait_var $var $TIMEOUT
        tacky unlisten $tag
        return [set $var]
    }

    # The rig's OMEMO bots (tests/servers/omemo-bot, with_bot.sh): bot@
    # speaks 0.3 alone (as Gajim), bot-v2@ OMEMO 2 alone (as Kaidan).
    proc envJid {args} {
        foreach v $args {
            if {[info exists ::env($v)] && $::env($v) ne ""} { return $::env($v) }
        }
        return ""
    }
    variable BOT_LEGACY [envJid OMEMO_BOT_LEGACY_JID OMEMO_BOT_JID]
    variable BOT_V2     [envJid OMEMO_BOT_V2_JID]
    ::tcltest::testConstraint botLegacy [expr {$BOT_LEGACY ne ""}]
    ::tcltest::testConstraint botV2 [expr {$BOT_V2 ne ""}]

    # Romeo sends $path to $bot under OMEMO: {filename content-type url} of
    # the upload, the slot request's two read off romeo's own console, the
    # url off his row once the upload is done.
    proc sendToBot {bot path} {
        variable ROMEO
        variable TIMEOUT
        set c [tacky client $ROMEO]
        set var [namespace current]::prepped
        set $var 0
        $c omemo prepare_chat -jid $bot -command [list apply {{var args} { set $var 1 }} $var]
        if {![set $var]} { wait_var $var $TIMEOUT }
        $c omemo set_enabled -jid $bot -value 1
        $c conn console_backlog 2000
        $c conn console 1
        tacky message send_file -acc $ROMEO -chat $bot -path $path
        set url ""
        set deadline [expr {[clock milliseconds] + $TIMEOUT}]
        while {$url eq "" && [clock milliseconds] < $deadline} {
            foreach r [dict get [$c message messagestore get latest $bot] messages] {
                if {![dict get $r is_outgoing]} continue
                foreach a [dict getdef $r content attachments {}] {
                    if {[dict getdef $a url ""] ne ""} { set url [dict get $a url] }
                }
            }
            if {$url eq ""} {
                set t [namespace current]::tick
                set $t 0; after 200 [list set $t 1]; vwait $t
            }
        }
        set fn ""; set ct ""
        foreach e [$c conn console 1] {
            set xml [dict get $e xml]
            if {[string first urn:xmpp:http:upload:0 $xml] < 0 || [string first <request $xml] < 0} continue
            regexp {filename=['"]([^'"]*)['"]} $xml -> fn
            regexp {content-type=['"]([^'"]*)['"]} $xml -> ct
        }
        $c conn console 0
        list $fn $ct $url
    }

    set common {
        -constraints {withServer httpsUpload}
        -setup { ::test::file_int::setup }
        -cleanup { ::test::file_int::cleanup }
    }

    test file-int-kaidan-cbc-share-is-downloaded-and-matches-its-hash \
        {romeo's Kaidan-shaped aes-256-cbc share reaches juliet as one attachment named as announced (never the url's last segment, no caption), and her download over https decrypts to bytes whose sha-256 is the announced one} \
        {*}$common -body {
            variable JULIET
            set plain [string repeat "a picture Kaidan sent " 500]
            set key [::tacky::crypto::random 32]
            set iv32 [::tacky::crypto::random 32]
            set ct [::tacky::crypto::aes_cbc_encrypt $key [string range $iv32 0 15] $plain]
            set url [upload 5tguSQyso9 $ct]
            set m [sendAndReceive [kaidanShare $url pic-kaidan.png $plain \
                urn:xmpp:ciphers:aes-256-cbc-pkcs7:0 $key $iv32]]
            set atts [dict get $m content attachments]
            set a [lindex $atts 0]
            set aurl [dict get $a url]
            set var [namespace current]::landed
            set $var ""
            set acc [tacky client $JULIET]
            $acc file download -url $aurl \
                -command [list apply {{var args} { set $var ok }} $var] \
                -onerror [list apply {{var m} { set $var $m }} $var]
            wait_var $var $::test::file_int::TIMEOUT
            set back [$acc file read -url $aurl]
            list [llength $atts] [dict get $a name] [dict get $a size] [dict get $m content caption] \
                [string match aescbc://127.0.0.1:*/* $aurl] [set $var] \
                [expr {[::tacky::crypto::digest sha-256 $back] eq [::tacky::crypto::digest sha-256 $plain]}] \
                [dict get [$acc file describe -url $aurl] verified]
        } -result {1 pic-kaidan.png 11000 {} 1 ok 1 1}

    test file-int-cbc-share-whose-bytes-were-changed-is-refused \
        {a cbc share whose uploaded ciphertext does not decrypt to the announced hash is refused, nothing kept} \
        {*}$common -body {
            variable JULIET
            set plain [string repeat "other bytes " 200]
            set key [::tacky::crypto::random 32]
            set iv [::tacky::crypto::random 16]
            set ct [::tacky::crypto::aes_cbc_encrypt $key $iv [string repeat "not that " 200]]
            set url [upload swapped.bin $ct]
            set m [sendAndReceive [kaidanShare $url swapped.png $plain \
                urn:xmpp:ciphers:aes-256-cbc-pkcs7:0 $key $iv]]
            set aurl [dict get [lindex [dict get $m content attachments] 0] url]
            set var [namespace current]::landed
            set $var ""
            set acc [tacky client $JULIET]
            $acc file download -url $aurl \
                -command [list apply {{var args} { set $var ok }} $var] \
                -onerror [list apply {{var m} { set $var $m }} $var]
            wait_var $var $::test::file_int::TIMEOUT
            list [set $var] [dict get [$acc file describe -url $aurl] downloaded]
        } -result {{hash mismatch} 0}

    # Since 1.4.0 a file sent in a chat without OMEMO goes up in the clear,
    # as its message goes: an https url, never an aesgcm:// one whose key
    # would travel in the clear beside it (from 1.2.9 to 1.4.0-rc4
    # file_never_plain, on by default, encrypted it). At 1 the setting is
    # no longer read.
    test file-int-plain-chat-file-goes-up-in-the-clear \
        {in a plain chat romeo's file reaches juliet as an https share with its hash and OOB, file_never_plain 1 notwithstanding, nothing aesgcm:// on the wire, and her download opens to the same bytes} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set dir [file join [::tcltest::temporaryDirectory] file-int-np-[pid]]
            file mkdir $dir
            set plain [string repeat "never in the clear " 400]
            set p [file join $dir np.png]
            set f [open $p wb]; puts -nonewline $f $plain; close $f
            set var [namespace current]::arrived
            set $var ""
            set tag [tacky listen message <New> -acc $JULIET -jid $ROMEO [list apply {{var ev} {
                set m [dict get $ev -message]
                if {[llength [dict getdef $m content attachments {}]]} { set $var $m }
            }} $var]]
            tacky setting set -key file_never_plain -value 1
            try {
                [tacky client $ROMEO] message send_file -chat $JULIET -path $p
                wait_var $var $::test::file_int::TIMEOUT
            } finally {
                tacky setting set -key file_never_plain -value ""
            }
            tacky unlisten $tag
            set m [set $var]
            set aurl [dict get [lindex [dict get $m content attachments] 0] url]
            set raw [[tacky client $JULIET] message raw_xml -chat $ROMEO -id [row_id_of [tacky client $JULIET] $ROMEO [dict get $m timestamp]]]
            set var [namespace current]::landed
            set $var ""
            set acc [tacky client $JULIET]
            $acc file download -url $aurl \
                -command [list apply {{var args} { set $var ok }} $var] \
                -onerror [list apply {{var m} { set $var $m }} $var]
            wait_var $var $::test::file_int::TIMEOUT
            set back [$acc file read -url $aurl]
            list [string match https://127.0.0.1:*/*/np.png $aurl] [dict get $m encryption] \
                [expr {[string first urn:xmpp:hashes:2 $raw] >= 0}] \
                [expr {[string first jabber:x:oob $raw] >= 0}] [string first aesgcm $raw] \
                [set $var] [expr {$back eq $plain}]
        } -result {1 {} 1 1 -1 ok 1}

    # Since 1.3.0 there is no personal storage: `-personal 1`, as a host
    # written for it still passes, is ignored, and the file goes to the
    # server's XEP-0363 service like any other.
    test file-int-personal-goes-to-the-upload-service \
        {romeo's `file upload -personal 1` goes up to the rig's XEP-0363 service, whose url gives back the same bytes, and `file services` names that service alone} \
        {*}$common -body {
            variable ROMEO
            variable TIMEOUT
            set dir [file join [::tcltest::temporaryDirectory] file-int-pers-[pid]]
            file mkdir $dir
            set plain [string repeat "a saved note's file " 300]
            set p [file join $dir saved.txt]
            set f [open $p wb]; puts -nonewline $f $plain; close $f
            set c [tacky client $ROMEO]
            set var [namespace current]::up
            set $var ""
            $c file upload -id pers[clock microseconds] -path $p -encrypt 0 -personal 1 \
                -command [list apply {{var url} { set $var [list ok $url] }} $var] \
                -onerror [list apply {{var m} { set $var [list error $m] }} $var]
            wait_var $var $TIMEOUT
            lassign [set $var] ok url
            set var [namespace current]::landed
            set $var ""
            $c file download -url $url \
                -command [list apply {{var args} { set $var ok }} $var] \
                -onerror [list apply {{var m} { set $var $m }} $var]
            wait_var $var $TIMEOUT
            set back [$c file read -url $url]
            set s [$c file services]
            list $ok [string match https://127.0.0.1:*/*/saved.txt $url] [set $var] \
                [expr {$back eq $plain}] [lsort [dict keys $s]] [expr {[dict get $s upload] ne ""}]
        } -result {ok 1 ok 1 {discovered upload upload_max} 1}

    # A picture in a plain chat goes up in the clear (since 1.4.0) with
    # everything a plain share carries: its https url, the XEP-0447 share
    # and SIMS with the thumbnails (thumb-png named first) and the hash.
    # Juliet's row has a thumbnail and the picture's size before anything
    # is fetched. (From 1.3.0 to 1.4.0-rc4 file_never_plain's aesgcm://
    # share carried the tiny PNG alone; test_never_plain.tcl keeps that
    # form for an aesgcm:// url a host hands over.)
    test file-int-plain-chat-tiny-thumbnail \
        {in a plain chat romeo's picture sent with thumb-png reaches juliet as an https share with a thumbnail and the picture's size, the hash and XEP-0447 on the wire, nothing aesgcm://} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set tiny {data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAMAAAADCAIAAADZSiLoAAAAA3NCSVQICAjb4U/gAAAAIUlEQVQImWPU1m4IYWAI+c/AwhDCAAEsDKEMDAwMDP8ZAEhTBC+NgREaAAAAAElFTkSuQmCC}
            set jpeg "data:image/jpeg;base64,[binary encode base64 [string repeat j 300]]"
            set dir [file join [::tcltest::temporaryDirectory] file-int-tt-[pid]]
            file mkdir $dir
            set p [file join $dir tt.png]
            set f [open $p wb]; puts -nonewline $f [string repeat "tiny thumb " 200]; close $f
            set var [namespace current]::arrivedTT
            set $var ""
            set tag [tacky listen message <New> -acc $JULIET -jid $ROMEO [list apply {{var ev} {
                set m [dict get $ev -message]
                if {[llength [dict getdef $m content attachments {}]]} { set $var $m }
            }} $var]]
            [tacky client $ROMEO] message send_file -chat $JULIET -path $p -mime image/png \
                -thumb $jpeg -thumb-width 160 -thumb-height 90 -thumb-png $tiny \
                -width 640 -height 480
            wait_var $var $::test::file_int::TIMEOUT
            tacky unlisten $tag
            set m [set $var]
            file delete -force $dir
            set a [lindex [dict get $m content attachments] 0]
            set raw [[tacky client $JULIET] message raw_xml -chat $ROMEO -id [row_id_of [tacky client $JULIET] $ROMEO [dict get $m timestamp]]]
            list [string match https://* [dict get $a url]] \
                [expr {[dict getdef $a thumb ""] ne ""}] \
                [dict getdef $a width 0] [dict getdef $a height 0] \
                [expr {[string first urn:xmpp:sims:1 $raw] >= 0}] \
                [expr {[string first urn:xmpp:hashes:2 $raw] >= 0}] \
                [expr {[string first urn:xmpp:sfs:0 $raw] >= 0}] [string first aesgcm $raw]
        } -result {1 1 640 480 1 1 1 -1}

    # Since 1.3.0-beta5: a composer's file put up the moment it is picked
    # (`message upload_file`), with no row and nothing sent, then sent by
    # its url once the user presses Send; the other side opens the same
    # bytes. In this plain chat it went up in the clear, as `upload_encrypt`
    # says (since 1.4.0; file_never_plain encrypted it before).
    test file-int-upload-file-then-send-by-url \
        {romeo's file put up with upload_file writes no row and sends nothing; send_file -url with its answer then reaches juliet, who opens the same bytes} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            set dir [file join [::tcltest::temporaryDirectory] file-int-uf-[pid]]
            file mkdir $dir
            set plain [string repeat "picked, not sent yet " 300]
            set p [file join $dir uf.png]
            set f [open $p wb]; puts -nonewline $f $plain; close $f
            set c [tacky client $ROMEO]
            set rows [namespace current]::ownRowsUF
            set $rows 0
            set own [tacky listen message <New> -acc $ROMEO -jid $JULIET [list apply {{var ev} {
                incr $var
            }} $rows]]
            set var [namespace current]::staged
            set $var ""
            $c message upload_file -chat $JULIET -path $p -name uf.png -id -4242 \
                -command [list apply {{var d} { set $var [list ok $d] }} $var] \
                -onerror [list apply {{var m} { set $var [list error $m] }} $var]
            wait_var $var $::test::file_int::TIMEOUT
            lassign [set $var] ok up
            tacky unlisten $own
            set arrived [namespace current]::arrivedUF
            set $arrived ""
            set tag [tacky listen message <New> -acc $JULIET -jid $ROMEO [list apply {{var ev} {
                set m [dict get $ev -message]
                if {[llength [dict getdef $m content attachments {}]]} { set $var $m }
            }} $arrived]]
            $c message send_file -chat $JULIET -url [dict get $up url] -name uf.png \
                -size [string length $plain] -mime image/png -hash [dict get $up hash]
            wait_var $arrived $::test::file_int::TIMEOUT
            tacky unlisten $tag
            set aurl [dict get [lindex [dict get [set $arrived] content attachments] 0] url]
            set var [namespace current]::landedUF
            set $var ""
            set acc [tacky client $JULIET]
            $acc file download -url $aurl \
                -command [list apply {{var args} { set $var ok }} $var] \
                -onerror [list apply {{var m} { set $var $m }} $var]
            wait_var $var $::test::file_int::TIMEOUT
            set back [$acc file read -url $aurl]
            list $ok [set $rows] [dict get $up encrypt] \
                [$c message upload_encrypt -chat $JULIET] \
                [expr {$aurl eq [dict get $up url]}] [string match https://127.0.0.1:*/* $aurl] \
                [expr {[dict get $up hash] eq [binary encode base64 [::tacky::crypto::digest sha-256 $plain]]}] \
                [set $var] [expr {$back eq $plain}]
        } -result {ok 0 0 0 1 1 1 ok 1}

    # Forge #39 (since 1.2.14): a file the host keeps under an ASCII name of
    # its own goes out under the user's, Cyrillic: the slot asks for it, the
    # server percent-encodes it into the url, and the other side shows the
    # letters and opens the same bytes. (No space: ejabberd's slot names one
    # "_", the server's choice, not ours.)
    # MongooseIM (to 6.13.0) signs a name the url must escape twice escaped,
    # and its S3 store refuses the PUT with 403: the file goes under a plain
    # name there (uploads.tcl PlainNamePut), so its url does not name it.
    test file-int-unicode-name-survives \
        {a file sent with a Cyrillic -name reaches juliet under that name, its url naming it too, and opens to the same bytes} \
        {*}$common -constraints {withServer httpsUpload} -body {
            variable ROMEO
            variable JULIET
            set dir [file join [::tcltest::temporaryDirectory] file-int-uni-[pid]]
            file mkdir $dir
            set plain [string repeat "\u0444\u043e\u0442\u043e " 100]
            set p [file join $dir ______.png]
            set f [open $p wb]; puts -nonewline $f [encoding convertto utf-8 $plain]; close $f
            set name "\u0424\u043e\u0442\u043e-\u043e\u0442\u043f\u0443\u0441\u043a\u0430.png"
            set var [namespace current]::arrivedU
            set $var ""
            set tag [tacky listen message <New> -acc $JULIET -jid $ROMEO [list apply {{var ev} {
                set m [dict get $ev -message]
                if {[llength [dict getdef $m content attachments {}]]} { set $var $m }
            }} $var]]
            [tacky client $ROMEO] message send_file -chat $JULIET -path $p -name $name
            wait_var $var $::test::file_int::TIMEOUT
            tacky unlisten $tag
            set m [set $var]
            set a [lindex [dict get $m content attachments] 0]
            set aurl [dict get $a url]
            set var [namespace current]::landedU
            set $var ""
            set acc [tacky client $JULIET]
            $acc file download -url $aurl \
                -command [list apply {{var args} { set $var ok }} $var] \
                -onerror [list apply {{var m} { set $var $m }} $var]
            wait_var $var $::test::file_int::TIMEOUT
            set back [$acc file read -url $aurl]
            list [expr {[dict get $a name] eq $name}] \
                [expr {$::env(TACKY_SERVER) eq "mongoose" ? [regexp {^[0-9a-f]{16}\.png$} [attachment_url_name $aurl]]
                    : [attachment_url_name $aurl] eq $name}] \
                [string first _ [attachment_basename $aurl]] [set $var] \
                [expr {$back eq [encoding convertto utf-8 $plain]}]
        } -result {1 1 -1 ok 1}

    # libtacky#39 under OMEMO between two of ours (since 1.3.0): the
    # server sees a slot and a url of 16 hex digits (+ the extension when a
    # device reads 0.3), never the name; juliet reads the user's name,
    # Cyrillic, from the envelope and opens the same bytes.
    test file-int-omemo-unicode-name-in-the-envelope \
        {romeo's file named in Cyrillic, sent under OMEMO, reaches juliet under that name while neither the slot nor the url names it; the bytes open the same} \
        {*}$common -body {
            variable ROMEO
            variable JULIET
            variable TIMEOUT
            set rc [tacky client $ROMEO]
            set jc [tacky client $JULIET]
            # Each side until it lists the other's device (a fresh rig's
            # accounts publish theirs just after the connect).
            foreach {c peer other} [list $rc $JULIET $jc $jc $ROMEO $rc] {
                set deadline [expr {[clock milliseconds] + $TIMEOUT}]
                while {[set want [$other omemo device_id]] in {"" 0}} {
                    if {[clock milliseconds] > $deadline} { error "$peer has no OMEMO device yet" }
                    set t [namespace current]::tick
                    set $t 0; after 300 [list set $t 1]; vwait $t
                }
                while 1 {
                    set var [namespace current]::prepped
                    set $var 0
                    $c omemo prepare_chat -jid $peer -command [list apply {{var args} { set $var 1 }} $var]
                    if {![set $var]} { wait_var $var $TIMEOUT }
                    if {$want in [$c omemo device_list -jid $peer]} break
                    if {[clock milliseconds] > $deadline} { error "no OMEMO device $want of $peer listed" }
                    set t [namespace current]::tick
                    set $t 0; after 300 [list set $t 1]; vwait $t
                }
                $c omemo set_enabled -jid $peer -value 1
            }
            set dir [file join [::tcltest::temporaryDirectory] file-int-omemo-uni-[pid]]
            file mkdir $dir
            set plain [string repeat "\u0444\u043e\u0442\u043e " 100]
            set p [file join $dir ______.png]
            set f [open $p wb]; puts -nonewline $f [encoding convertto utf-8 $plain]; close $f
            set name "\u0424\u043e\u0442\u043e.png"
            set var [namespace current]::arrivedOU
            set $var ""
            set tag [tacky listen message <New> -acc $JULIET -jid $ROMEO [list apply {{var ev} {
                set m [dict get $ev -message]
                if {[llength [dict getdef $m content attachments {}]]} { set $var $m }
            }} $var]]
            $rc conn console_backlog 2000
            $rc conn console 1
            $rc message send_file -chat $JULIET -path $p -name $name
            if {[catch {wait_var $var $TIMEOUT} err]} {
                tacky unlisten $tag
                puts "omemo-unicode: nothing arrived ($err); romeo's row: [lindex [$rc message messagestore rows $JULIET] end]"
                puts "omemo-unicode: juliet's last row: [lindex [$jc message messagestore rows $ROMEO] end]"
                foreach e [$rc conn console 1] {
                    if {[string match <message* [dict get $e xml]]} { puts "omemo-unicode wire: [string range [dict get $e xml] 0 600]" }
                }
                error $err
            }
            tacky unlisten $tag
            set slot ""
            foreach e [$rc conn console 1] {
                set xml [dict get $e xml]
                if {[string first urn:xmpp:http:upload:0 $xml] < 0 || [string first <request $xml] < 0} continue
                regexp {filename=['"]([^'"]*)['"]} $xml -> slot
            }
            $rc conn console 0
            set m [set $var]
            set a [lindex [dict get $m content attachments] 0]
            set aurl [dict get $a url]
            set got [namespace current]::landedOU
            set $got ""
            $jc file download -url $aurl \
                -command [list apply {{var args} { set $var ok }} $got] \
                -onerror [list apply {{var e} { set $var $e }} $got]
            wait_var $got $TIMEOUT
            set back [$jc file read -url $aurl]
            file delete -force $dir
            regexp {^aesgcm://[^/]+/(?:.*/)?([^/#]*)#} $aurl -> last
            puts "omemo-unicode: slot=$slot url-last=$last encryption=[dict get $m encryption] name=[dict get $a name]"
            list [dict get $m encryption] [expr {[dict get $a name] eq $name}] \
                [regexp {^[0-9a-f]{16}(\.png)?$} $slot] [regexp {^[0-9a-f]{16}(\.png)?$} $last] \
                [set $got] [expr {$back eq [encoding convertto utf-8 $plain]}]
        } -result {omemo 1 1 1 ok 1}

    test file-int-share-in-an-unknown-cipher-is-not-its-oob-url \
        {a XEP-0448 share in a cipher Tacky does not read reaches juliet as that share, unreadable, with no url: never the OOB url beside it} \
        {*}$common -body {
            set plain "chacha bytes"
            set url [upload chacha.bin "ciphertext we cannot open"]
            set m [sendAndReceive [kaidanShare $url secret.png $plain \
                urn:xmpp:ciphers:chacha20-poly1305:0 [string repeat k 32] [string repeat i 12]]]
            set atts [dict get $m content attachments]
            set a [lindex $atts 0]
            list [llength $atts] [dict get $a name] [dict get $a url] [dict getdef $a unreadable -] \
                [dict get $m content caption]
        } -result {1 secret.png {} cipher {}}

    # Since 1.3.0 (the user's rulings of 2026-11-27): an encrypted file's
    # slot never names the file. A message a device reads under OMEMO 0.3,
    # whose readers have only the url, keeps the extension and the type, so
    # Conversations and Gajim still tell a picture; one OMEMO 2 alone seals
    # hides both, the name and type riding inside the envelope.
    test file-int-omemo-slot-hides-the-name \
        {romeo's picture to the 0.3 bot goes up as 16 hex digits .png under image/png; to the OMEMO 2 bot as 16 hex digits under application/octet-stream; neither url nor slot names the file} \
        -constraints {withServer httpsUpload botLegacy botV2} \
        -setup { ::test::file_int::setup } -cleanup { ::test::file_int::cleanup } -body {
            variable BOT_LEGACY
            variable BOT_V2
            set dir [file join [::tcltest::temporaryDirectory] file-int-omemo-[pid]]
            file mkdir $dir
            set out {}
            foreach bot [list $BOT_LEGACY $BOT_V2] {
                # A device of romeo's an earlier suite left on the 0.3 list
                # alone, stopped between the two, reads the url only and
                # rightly has the file keep its type for it: left out here.
                set c [tacky client $::test::file_int::ROMEO]
                foreach row [$c omemo trust_list -jid $::test::file_int::ROMEO] {
                    if {[dict get $row profiles] ne "legacy"} continue
                    tacky omemo trust -acc $::test::file_int::ROMEO -jid $::test::file_int::ROMEO \
                        -device [dict get $row device] -state untrusted
                }
                set p [file join $dir holiday-[clock microseconds].png]
                set f [open $p wb]; puts -nonewline $f [string repeat "png-ish " 200]; close $f
                lassign [sendToBot $bot $p] fn ct url
                lappend out [regsub {^[0-9a-f]{16}} $fn H] $ct \
                    [regexp "/[regsub {\.} $fn {\.}]#" $url] [string first holiday $url]
            }
            file delete -force $dir
            set out
        } -result {H.png image/png 1 -1 H application/octet-stream 1 -1}

    # Since 1.3.0 (anotherim-js issue #183): a resumed download against the
    # rig's own upload service, through tacky::http as `http download
    # -resume` and file.tcl make it: 100000 bytes here and a Range from
    # there under the validator the first GET named, under another
    # validator, and from the end. Whatever the service answers, the file
    # ends whole: a 206 appended, a 200 written from the start. What each
    # service answers, measured on the rigs of 2026-11-30:
    #   - ejabberd 26.09 (mod_http_upload): an ETag (unquoted, mtime and
    #     size), and a 200 with the whole file to every Range: no ranges,
    #     so a resume there is a download from the start;
    #   - Prosody (mod_http_file_share): Last-Modified only, a 206 to a
    #     Range, If-Range not looked at (a 206 under another validator too;
    #     a slot's file never changes under its url), and a 416 with no
    #     Content-Range, which the client takes for "start again". A 206
    #     naming another validator than the If-Range sent is not appended
    #     (refused "bad Content-Range", since FR13 D10): the file stays as
    #     kept, and the http and file modules ask again from 0.
    proc rangeGet {url path offset ifRange} {
        package require tacky::http
        set var [namespace current]::rg
        set $var ""
        set h [tacky::http::open -command [list apply {{var h evs} {
            foreach e $evs { if {[dict get $e type] eq "done"} { set $var $e } }
        }} $var]]
        tacky::http::start $h [dict create id g method GET url $url path $path \
            ca_file [server_tls_ca] offset $offset if_range $ifRange timeout_ms 20000]
        wait_var $var 25000
        tacky::http::close $h
        return [set $var]
    }
    proc cutTo {path n} {
        set f [open $path r+b]; chan truncate $f $n; close $f
    }
    proc slurp {path} {
        set f [open $path rb]; set b [read $f]; close $f; return $b
    }

    test file-int-download-resumes-with-a-range \
        {a download of the upload service's file resumed from 100000 bytes, under its validator, under another and from the end, ends whole each time, and the service answers as measured (ejabberd 200 to every Range, Prosody 206 and a 416; Prosody's 206 under another validator refused, the kept bytes untouched, and asked again from 0)} \
        {*}$common -body {
            set bytes ""
            for {set i 0} {$i < 5} {incr i} { append bytes [::tacky::crypto::random 60000] }
            set url [upload resume.bin $bytes]
            set p [file join [::tcltest::temporaryDirectory] file-int-resume-[pid].bin]
            set whole [rangeGet $url $p 0 ""]
            set v [dict getdef $whole validator ""]
            cutTo $p 100000
            set r206 [rangeGet $url $p 100000 $v]
            set ok206 [expr {[slurp $p] eq $bytes}]
            cutTo $p 100000
            set r200 [rangeGet $url $p 100000 {"not-this-file"}]
            set s200 [dict get $r200 status]
            if {[string match "bad Content-Range: *" [dict get $r200 error]]} {
                set s200 refused
                set kept [expr {[file size $p] == 100000}]
                rangeGet $url $p 0 ""
                if {!$kept} { set s200 refused-but-touched }
            }
            set ok200 [expr {[slurp $p] eq $bytes}]
            set r416 [rangeGet $url $p 300000 $v]
            set ok416 [expr {[slurp $p] eq $bytes}]
            file delete $p
            set seen [list [dict get $whole status] [expr {$v ne ""}] [dict get $r206 status] \
                [dict getdef $r206 offset -] $s200 [dict get $r416 status]]
            set known {ejabberd {200 1 200 0 200 200} prosody {200 1 206 100000 refused 416}}
            set srv [expr {[info exists ::env(XMPP_SERVER)] ? $::env(XMPP_SERVER) : ""}]
            list $ok206 $ok200 $ok416 [expr {![dict exists $known $srv]
                || [dict get $known $srv] eq $seen ? "as measured" : $seen}]
        } -result {1 1 1 {as measured}}
}
