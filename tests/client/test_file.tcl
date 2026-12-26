# Unit tests for tacky_file (XEP-0363 transfers) and attachment parsing/storage.
package require tcltest
namespace import ::tcltest::*

# Writes a value the schema's bounds would refuse (`setting set` checks
# them since the settings table): the readers' own leniency for a value a
# store holds from before, or one written by hand, is what is tested.
proc ::unchecked {script} {
    set saved $::tacky::core::wire::settings
    set ::tacky::core::wire::settings {}
    try { uplevel 1 $script } finally { set ::tacky::core::wire::settings $saved }
}
package require tacky::testhelpers

# A valid 8x8 RGBA PNG, for the tests that need an image file on disk and
# nothing more: Tacky decodes no pictures (thumbnails are the hosts', the
# user's ruling of 2026-09-29), so the bytes only have to be real ones.
set ::png8 [binary decode base64 iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAEklEQVR42mM4ISf3Hx9mGBkKAFNGgMEu7XQKAAAAAElFTkSuQmCC]

set acc user@test.example.com
set file_env [tacky_env -mock conn -account $acc]

# --- pure helpers ---------------------------------------------------------

test file-kind-image {image extensions are detected, others are files} -body {
    list [attachment_kind foo.png] [attachment_kind /a/b/c.JPG] \
         [attachment_kind https://h/x.gif?k=v] [attachment_kind doc.pdf] \
         [attachment_kind noext]
} -result {image image image file file}

test file-read-cache-wasm {the read cache is 32 MiB in the wasm build, 256 MiB elsewhere} -body {
    list [read_cache_bytes Emscripten] [read_cache_bytes Linux] [read_cache_bytes {Windows NT}] \
        [expr {[set ::tacky_file::FILE_READ_CACHE_BYTES] == [read_cache_bytes $::tcl_platform(os)]}]
} -result {33554432 268435456 268435456 1}

test file-mime {mime guessed by extension} -body {
    list [attachment_mime a.png] [attachment_mime a.jpeg] \
         [attachment_mime a.pdf] [attachment_mime a.bin]
} -result {image/png image/jpeg application/pdf application/octet-stream}

# The voice recorders write whatever container the platform encodes: Ogg/Opus
# on Linux, AAC in MP4 elsewhere; a note must not go out as octet-stream.
test file-mime-audio {audio containers a voice note may come in} -body {
    list [attachment_mime note.ogg] [attachment_mime note.opus] \
         [attachment_mime note.m4a] [attachment_mime note.aac] [attachment_mime note.wav]
} -result {audio/ogg audio/ogg audio/mp4 audio/aac audio/wav}

test file-basename-strips-query {basename strips query and fragment} -body {
    list [attachment_basename https://h/path/pic.png?a=1&b=2] \
         [attachment_basename https://h/f.pdf#frag]
} -result {pic.png f.pdf}

# --- aesgcm:// URL helpers (XEP-0454) -------------------------------------

test file-aesgcm-url-roundtrip {aesgcm_url builds a fragment that aesgcm_parse recovers} -body {
    set iv  [binary decode hex "000102030405060708090a0b"]      ;# 12 bytes
    set key [binary decode hex [string repeat "ab" 32]]         ;# 32 bytes
    set url [aesgcm_url "https://up.example/abc/pic.png" $iv $key]
    lassign [aesgcm_parse $url] http riv rkey
    list scheme=[is_aesgcm_url $url] \
         frag=[string match {aesgcm://up.example/abc/pic.png#*} $url] \
         http=$http iv=[expr {$riv eq $iv}] key=[expr {$rkey eq $key}]
} -result {scheme=1 frag=1 http=https://up.example/abc/pic.png iv=1 key=1}

test file-aesgcm-parse-rejects-plain {aesgcm_parse yields "" for a non-aesgcm URL} -body {
    list [is_aesgcm_url https://h/x.png] [aesgcm_parse https://h/x.png]
} -result {0 {}}

# The key is always the trailing 32 bytes, so a sender that used a 16-byte IV
# still parses (interop with older clients).
test file-aesgcm-parse-16byte-iv {parse accepts a 16-byte iv} -body {
    set frag "[string repeat 11 16][string repeat 22 32]"
    lassign [aesgcm_parse "aesgcm://h/x.png#$frag"] http iv key
    list [string length $iv] [string length $key]
} -result {16 32}

# The scheme is matched in any case by is_aesgcm_url, so aesgcm_parse turns
# any case of it into https:// (review 2026-09-29 tcl L6).
test file-aesgcm-parse-any-case-scheme {an AESGCM:// URL parses to its https:// form} -body {
    set frag "[string repeat 11 12][string repeat 22 32]"
    lindex [aesgcm_parse "AESGCM://h/x.png#$frag"] 0
} -result https://h/x.png

test file-aesgcm-parse-takes-a-16-byte-key-after-a-12-byte-iv {a 56-digit fragment is a 12-byte iv and a 16-byte key (XEP-0448 aes-128-gcm); 64 digits stay refused} -body {
    lassign [aesgcm_parse "aesgcm://h/x.png#[string repeat 11 12][string repeat 22 16]"] http iv key
    list $http [string length $iv] [string length $key] \
        [aesgcm_parse "aesgcm://h/x.png#[string repeat 11 16][string repeat 22 16]"]
} -result {https://h/x.png 12 16 {}}

test file-aesgcm-parse-rejects-short-fragment {a fragment shorter than a key is rejected} -body {
    aesgcm_parse "aesgcm://h/x.png#deadbeef"
} -result {}

# The fragment is a peer's: one that is not hex used to raise out of
# `binary decode hex` inside `file download` (a MethodError to the host, no
# transfer) instead of failing the transfer.
test file-aesgcm-parse-rejects-non-hex {an aesgcm url whose fragment is not hex is not an aesgcm url} -body {
    list [aesgcm_parse "aesgcm://h/x.png#[string repeat zz 44]"] \
        [aesgcm_parse "aesgcm://h/x.png#[string repeat 11 12][string repeat 22 31]g0"] \
        [aesgcm_parse "aesgcm://h/x.png#[string repeat 11 12] [string repeat 22 32]"]
} -result {{} {} {}}

test file-aesgcm-parse-rejects-odd-iv {an aesgcm url with an IV of the wrong length is refused} -body {
    set key [string repeat 22 32]
    set out {}
    foreach ivBytes {0 8 10 12 14 16 20} {
        set parsed [aesgcm_parse "aesgcm://h/x.png#[string repeat 11 $ivBytes]$key"]
        lappend out $ivBytes=[expr {$parsed eq "" ? "-" : [string length [lindex $parsed 1]]}]
    }
    set out
} -result {0=- 8=- 10=- 12=12 14=- 16=16 20=-}

# kind/basename ignore the scheme and fragment, so display logic works on the
# aesgcm URL as-is.
test file-aesgcm-kind {attachment kind/basename see through the aesgcm scheme} -body {
    set u "aesgcm://h/path/pic.png#[string repeat aa 44]"
    list [attachment_kind $u] [attachment_basename $u]
} -result {image pic.png}

# sha1 needs a byte string, so URLs with non-ASCII characters (like a Cyrillic
# filename) must be UTF-8 encoded before hashing for the storage path.
test file-unicode-url-hashable {non-ASCII URL can be used for the attachment path} \
    {*}[tacky_env -mock conn -account user@test.example.com] -body {
        set url "https://h/изображение.png"
        set full  [$::_client file AttachPath $url]
        set uncacheRc [catch {$::_client file uncache -url $url}]
        list full=[string match *attachments/*.png $full] \
             uncache=$uncacheRc
    } -result {full=1 uncache=0}

test file-path-extension-any-system-takes {an extension with a character Windows takes in no file name is left out of the path; any other stays, letters of any script included} \
    {*}[tacky_env -mock conn -account user@test.example.com] -body {
        lmap url {https://h/a.jpg:run https://h/a.x|y https://h/a.x*y https://h/a.tar.gz https://h/a.фото https://h/a} {
            file extension [$::_client file AttachPath $url]
        }
    } -result {{} {} {} .gz .фото {}}

# --- XEP-0300 hashes -----------------------------------------------------

test file-hash-algos {the build computes sha-256, sha-512, sha3-256, sha3-512, blake2b-256 and blake2b-512} -body {
    hash_algos
} -result {sha-256 sha-512 sha3-256 sha3-512 blake2b-256 blake2b-512}

# XEP-0414's BLAKE2b (PA1 #17 of r14): RFC 7693 Appendix A's BLAKE2b-512 of
# "abc", BLAKE2b-256 of it as the reference code gives it.
test file-hash-check-takes-a-share-hashed-only-in-blake2b \
    {a share hashed in blake2b-256 or blake2b-512 alone is checked: the right digest is ok, a wrong one a mismatch} -body {
    set b512 [binary encode base64 [binary decode hex \
        ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923]]
    set b256 [binary encode base64 [binary decode hex \
        bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319]]
    list [hash_check [list [list blake2b-512 $b512]] abc] [hash_check [list [list blake2b-256 $b256]] abc] \
        [hash_check [list [list blake2b-256 $b256]] abd] [string length [hash_digest blake2b-256 ""]]
} -result {ok ok mismatch 32}

test file-hash-check-matches-every-function {a peer's hashes are checked in every function we compute} -body {
    set bytes "the file"
    set good {}
    foreach algo [hash_algos] {
        lappend good [list $algo [binary encode base64 [hash_digest $algo $bytes]]]
    }
    set bad [lreplace $good 2 2 [list sha3-256 [binary encode base64 [hash_digest sha3-256 other]]]]
    list [hash_check $good $bytes] [hash_check $bad $bytes] \
        [hash_check [list {md5 AAAA}] $bytes] [hash_check {} $bytes] \
        [hash_check [list {sha-256 not*base64}] $bytes] \
        [hash_check [concat $good [list {md5 AAAA}]] $bytes] \
        [hash_check [list [list blake2b-512 [binary encode base64 [hash_digest blake2b-512 other]]]] $bytes]
} -result {ok mismatch unknown unknown mismatch ok mismatch}

test file-hash-nodes-reads-the-peers-hashes {the <hash/> children of a node, first per function, empty ones dropped} -body {
    set n [j file {
        j hash -ns urn:xmpp:hashes:2 -algo SHA-256 -body " aGFzaA== "
        j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body c2Vjb25k
        j hash -ns urn:xmpp:hashes:2 -algo sha3-256 -body ""
        j hash -ns urn:other -algo sha-512 -body eA==
        j hash -ns urn:xmpp:hashes:2 -algo sha-512 -body eQ==
    }]
    hash_nodes $n
} -result {{sha-256 aGFzaA==} {sha-512 eQ==}}

test file-hash-features-advertised {the client advertises XEP-0300 and each function it computes} \
    {*}[tacky_env -mock conn -account user@test.example.com] -body {
    set feats [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
    set out [expr {"urn:xmpp:hashes:2" in $feats}]
    foreach algo {sha-256 sha-512 sha3-256 sha3-512 blake2b-256 blake2b-512} {
        lappend out [expr {"urn:xmpp:hash-function-text-names:$algo" in $feats}]
    }
    set out
} -result {1 1 1 1 1 1 1}

# --- ExtractAttachments ---------------------------------------------------

test file-extract-oob {XEP-0066 OOB url becomes an attachment} -body {
    set m [j message {
        j body -body "https://up.example/abc/pic.png"
        j x -ns jabber:x:oob { j url -body "https://up.example/abc/pic.png" }
    }]
    set atts [ExtractAttachments $m [xsearch $m body -get body]]
    list [llength $atts] [dict get [lindex $atts 0] url] \
         [dict get [lindex $atts 0] type] [dict get [lindex $atts 0] name]
} -result {1 https://up.example/abc/pic.png image pic.png}

test file-extract-bare-url-no-oob {a body that is just a URL is a link, not an attachment} -body {
    set m [j message { j body -body "https://up.example/x/doc.pdf" }]
    ExtractAttachments $m [xsearch $m body -get body]
} -result {}

test file-extract-oob-url-bodied {OOB attachment is still recognised when the body is the same URL} -body {
    set m [j message {
        j body -body "https://up.example/x/pic.png"
        j x -ns jabber:x:oob { j url -body "https://up.example/x/pic.png" }
    }]
    set atts [ExtractAttachments $m [xsearch $m body -get body]]
    list [llength $atts] [dict get [lindex $atts 0] type]
} -result {1 image}

test file-extract-plain-text {plain text yields no attachments} -body {
    set m [j message { j body -body "hello there" }]
    ExtractAttachments $m [xsearch $m body -get body]
} -result {}

test file-extract-url-in-sentence {a URL embedded in a sentence is not an attachment} -body {
    set m [j message { j body -body "see https://x/y.png please" }]
    ExtractAttachments $m [xsearch $m body -get body]
} -result {}

# OMEMO media: the decrypted body IS the aesgcm:// URL (no OOB), and must be
# recognised as the attachment.
test file-extract-aesgcm-body {an aesgcm:// body with no OOB is an attachment} -body {
    set u "aesgcm://up.example/x/pic.png#[string repeat aa 44]"
    set m [j message { j body -body $u }]
    set atts [ExtractAttachments $m [xsearch $m body -get body]]
    list [llength $atts] [dict get [lindex $atts 0] type] \
         [dict get [lindex $atts 0] name] [dict get [lindex $atts 0] url]
} -result [list 1 image pic.png "aesgcm://up.example/x/pic.png#[string repeat aa 44]"]

# A plaintext https body is still just a link, even now.
test file-extract-aesgcm-only-for-aesgcm {a plain https body is not promoted by the aesgcm rule} -body {
    set m [j message { j body -body "https://up.example/x/pic.png" }]
    ExtractAttachments $m [xsearch $m body -get body]
} -result {}

test file-remote-url-schemes {only http/https/aesgcm urls are ones we fetch} -body {
    set yes {}
    foreach u [list https://up.example/x.png HTTP://up.example/x.png \
                    aesgcm://up.example/x.png] {
        lappend yes [is_remote_attachment_url $u]
    }
    set no {}
    foreach u [list /etc/passwd file:///etc/passwd {data:text/plain,hi} \
                    C:/Windows/win.ini {\\srv\share\x.png} ""] {
        lappend no [is_remote_attachment_url $u]
    }
    list $yes $no
} -result {{1 1 1} {0 0 0 0 0 0}}

# A url we will not fetch is not an attachment at all: left in the row it would
# reach the download path, which serves a readable local file in place.
test file-extract-rejects-unfetchable-oob {an OOB url we cannot fetch is not an attachment} -body {
    set out {}
    foreach u [list /etc/passwd file:///etc/passwd {\\srv\share\x.png}] {
        set m [j message {
            j body -body $u
            j x -ns jabber:x:oob { j url -body $u }
        }]
        lappend out [llength [ExtractAttachments $m [xsearch $m body -get body]]]
    }
    set out
} -result {0 0 0}

test file-display-name-strips-bidi {controls and bidi overrides leave the display name} -body {
    set spoof "https://up.example/x/photo\u202egnp.exe"
    set ctl "https://up.example/x/re\u0007port\u200f.pdf"
    list [string length [attachment_basename $spoof]] \
         [attachment_display_name $spoof] [attachment_display_name $ctl]
} -result {13 photognp.exe report.pdf}

# --- attachment_caption ---------------------------------------------------

proc cap_att {url} { list [dict create url $url type image name x size "" mime ""] }

test file-caption-url-only {a body that is just the attachment URL has an empty caption} -body {
    attachment_caption "https://h/p.png" [cap_att https://h/p.png]
} -result {}

test file-caption-url-whitespace {surrounding whitespace still counts as URL-only} -body {
    attachment_caption "  https://h/p.png  " [cap_att https://h/p.png]
} -result {}

test file-caption-real-text {a body with real text alongside the URL is kept} -body {
    attachment_caption "see this https://h/p.png" [cap_att https://h/p.png]
} -result {see this https://h/p.png}

test file-caption-different-url {a body that is a different URL is kept} -body {
    attachment_caption "https://h/other.png" [cap_att https://h/p.png]
} -result {https://h/other.png}

test file-caption-matches-any {an empty caption when the body matches any one attachment} -body {
    attachment_caption "https://h/b.png" \
        [list [dict create url https://h/a.png type image name a size "" mime ""] \
              [dict create url https://h/b.png type image name b size "" mime ""]]
} -result {}

# --- slot request / response ---------------------------------------------

test file-requestslot-stanza {RequestSlot sends a well-formed XEP-0363 request} {*}$file_env -body {
    $::_client file RequestSlot upload.test.example.com "my file.png" 2048 image/png \
        [list apply {{slot} {}}]
    set iq [lindex [$::_client conn get_written] end]
    set req [xsearch $iq request -ns urn:xmpp:http:upload:0 -get node]
    list [xsearch $iq -get @type] [xsearch $iq -get @to] \
         [xsearch $req -get @filename] [xsearch $req -get @size] \
         [xsearch $req -get @content-type]
} -result {get upload.test.example.com {my file.png} 2048 image/png}

test file-slot-parse {slot result yields put/get URLs and headers} {*}$file_env -body {
    set iq [j iq -type result {
        j slot -ns urn:xmpp:http:upload:0 {
            j put -url "https://up.example/PUT/pic.png" {
                j header -name Authorization -body "Bearer xyz"
            }
            j get -url "https://dl.example/GET/pic.png"
        }
    }]
    set ::_slot ""
    $::_client file OnSlotResult [list apply {{s} {set ::_slot $s}}] $iq
    set ::_slot
} -result {https://up.example/PUT/pic.png https://dl.example/GET/pic.png {Authorization {Bearer xyz}} {}}

# XEP-0363 §4.1 and §4.2 (review 2026-09-29 tcl L4, L5): both URLs are
# https, and the client strips newlines from the header values.
# delete_upload (xsf/xeps pull request 1584): FEATURES the service's, ANSWER the
# iq's error condition or "" for a result.
proc file_delete_try {features url answer} {
    set f $::_client.file
    $::_client conn fire_disconnect gone
    $::_client conn configure -bound-jid user@test.example.com/r
    $::_client conn fire_ready 0
    $::_client conn clear
    set ::_del ""
    $::_client file delete_upload -url $url -command {apply {r { set ::_del [list ok $r] }}} -onerror {apply {e { set ::_del [list error $e] }}}
    set sent {}
    for {set i 0} {$i < 6 && $::_del eq ""} {incr i} {
        set w [$::_client conn get_written]
        $::_client conn clear
        foreach st $w {
            if {[dict get $st tag] ne "iq"} continue
            set to [xsearch $st -get @to]; set id [xsearch $st -get @id]
            set del [lindex [xsearch $st delete -ns urn:xmpp:http:upload:delete:0] 0]
            if {$del ne ""} {
                lappend sent $to [xsearch $st -get @type] [xsearch $del -get @url]
                if {$answer eq ""} { set r [j iq -type result -id $id -from $to] } else {
                    set r [j iq -type error -id $id -from $to { j error -type cancel {
                        j $answer -ns urn:ietf:params:xml:ns:xmpp-stanzas
                        j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Not  yours"
                    } }]
                }
            } elseif {[llength [xsearch $st query -ns http://jabber.org/protocol/disco#items]]} {
                set r [j iq -type result -id $id -from $to { j query -ns http://jabber.org/protocol/disco#items { j item -jid upload.test.example.com } }]
            } elseif {[llength [xsearch $st query -ns http://jabber.org/protocol/disco#info]]} {
                set r [j iq -type result -id $id -from $to { j query -ns http://jabber.org/protocol/disco#info {
                    if {$to eq "upload.test.example.com"} { foreach x $features { j feature -var $x } }
                } }]
            } else continue
            $::_client conn feed $r
        }
        update
    }
    list $sent $::_del
}

test file-delete-upload {the account's service, where it says that it deletes, is asked with the https address without the key; gone already is done, a refusal has its words; a service that does not say so is asked nothing, and what is no upload's address neither} {*}$file_env -body {
    set up urn:xmpp:http:upload:0
    set both [list $up urn:xmpp:http:upload:delete:0]
    set key aesgcm://dl.example/GET/x.png#00112233
    list [file_delete_try $both $key ""] [file_delete_try $both https://dl.example/GET/x.png item-not-found] \
        [file_delete_try $both $key forbidden] [file_delete_try $up $key ""] [file_delete_try {} $key ""] \
        [file_delete_try $both http://dl.example/x ""] [file_delete_try $both https://dl.example/ ""]
} -result {{{upload.test.example.com set https://dl.example/GET/x.png} {ok {}}} {{upload.test.example.com set https://dl.example/GET/x.png} {ok {}}} {{upload.test.example.com set https://dl.example/GET/x.png} {error {delete refused: forbidden: Not yours}}} {{} {error unsupported}} {{} {error unsupported}} {{} {error {not the address of an upload}}} {{} {error {not the address of an upload}}}}

test file-slot-over-plain-http-is-no-slot {a slot whose put or get URL is not https yields no slot, and says why} {*}$file_env -body {
    lmap urls {{http://up.example/PUT https://dl.example/GET} {https://up.example/PUT http://dl.example/GET}
               {https://up.example/PUT ftp://dl.example/GET}} {
        lassign $urls put get
        set iq [j iq -type result {
            j slot -ns urn:xmpp:http:upload:0 {
                j put -url $put
                j get -url $get
            }
        }]
        set ::_slot NONE
        $::_client file OnSlotResult [list apply {{s} {set ::_slot $s}}] $iq
        set ::_slot
    }
} -result [lrepeat 3 {{} {} {} {slot refused: not an https URL}}]

test file-slot-header-values-lose-newlines {CR and LF in a slot header value are stripped, not passed on} {*}$file_env -body {
    set iq [j iq -type result {
        j slot -ns urn:xmpp:http:upload:0 {
            j put -url https://up.example/PUT {
                j header -name Authorization -body "Bearer a\r\nb\nc"
            }
            j get -url https://dl.example/GET
        }
    }]
    set ::_slot ""
    $::_client file OnSlotResult [list apply {{s} {set ::_slot $s}}] $iq
    lindex $::_slot 2
} -result {Authorization {Bearer abc}}

test file-slot-headers-allowlisted {only Authorization, Cookie and Expires are forwarded from a slot; any other header name is dropped} {*}$file_env -body {
    set iq [j iq -type result -from upload.test.example.com -id s2 {
        j slot -ns urn:xmpp:http:upload:0 {
            j put -url https://up.test/put {
                j header -name Cookie -body "session=abc"
                j header -name Host -body evil.example
                j header -name X-Forwarded-For -body 10.0.0.1
                j header -name expires -body 3600
                j header -name Authorization -body "Bearer xyz"
                j header -name Content-Length -body 0
            }
            j get -url https://up.test/get
        }
    }]
    set ::_slot ""
    $::_client file OnSlotResult [list apply {{s} {set ::_slot $s}}] $iq
    lindex $::_slot 2
} -result {Cookie session=abc expires 3600 Authorization {Bearer xyz}}

test file-slot-error-yields-its-condition {a non-result slot reply yields no slot and the stanza error's condition, with the service's words when it has some} {*}$file_env -body {
    set out {}
    foreach err [list \
            [j error -type cancel { j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas }] \
            [j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "File too large"
                j file-too-large -ns urn:xmpp:http:upload:0 { j max-file-size -body 20000 }
            }] \
            [j error -type modify {
                j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j file-too-large -ns urn:xmpp:http:upload:0
            }] \
            [j error -type wait {
                j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j retry -ns urn:xmpp:http:upload:0 -stamp 2026-09-30T20:00:00Z
            }] \
            [j error -type wait {
                j resource-constraint -ns urn:ietf:params:xml:ns:xmpp-stanzas
                j text -ns urn:ietf:params:xml:ns:xmpp-stanzas -body "Your storage\n is full (1 GiB)"
            }] \
            [j error -type cancel]] {
        set ::_slot NONE
        $::_client file OnSlotResult [list apply {{s} {set ::_slot $s}}] \
            [j iq -type error { j #as-is $err }]
        lappend out $::_slot
    }
    set out
} -result {{{} {} {} {slot refused: not-acceptable}} {{} {} {} {slot refused: file-too-large max-file-size=20000}} {{} {} {} {slot refused: file-too-large}} {{} {} {} {slot refused: resource-constraint}} {{} {} {} {slot refused: resource-constraint: Your storage is full (1 GiB)}} {{} {} {} {slot refused: unknown}}}


# --- service discovery ----------------------------------------------------

test file-maxfilesize {ReadMaxFileSize reads max-file-size from the disco#info form} {*}$file_env -body {
    set iq [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info {
            j feature -var urn:xmpp:http:upload:0
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:http:upload:0 }
                j field -var max-file-size { j value -body 5242880 }
            }
        }
    }]
    $::_client file ReadMaxFileSize $iq
} -result 5242880

test file-maxfilesize-only-from-the-upload-form {a max-file-size in a form of another FORM_TYPE, or of none, is not the limit} {*}$file_env -body {
    set out {}
    foreach formType {urn:example:other "" urn:xmpp:http:upload:0} {
        set iq [j iq -type result {
            j query -ns http://jabber.org/protocol/disco#info {
                j feature -var urn:xmpp:http:upload:0
                j x -ns jabber:x:data -type result {
                    if {$formType ne ""} {
                        j field -var FORM_TYPE -type hidden { j value -body $formType }
                    }
                    j field -var max-file-size { j value -body 1000 }
                }
            }
        }]
        lappend out [$::_client file ReadMaxFileSize $iq]
    }
    set out
} -result {0 0 1000}

test file-maxfilesize-form-type-must-be-hidden {an upload form whose FORM_TYPE field is not type='hidden' (text-single, or no type) sets no limit, XEP-0068 §4.3 (interop #29 B7-11)} {*}$file_env -body {
    set out {}
    foreach type {text-single "" hidden} {
        set iq [j iq -type result {
            j query -ns http://jabber.org/protocol/disco#info {
                j feature -var urn:xmpp:http:upload:0
                j x -ns jabber:x:data -type result {
                    if {$type eq ""} {
                        j field -var FORM_TYPE { j value -body urn:xmpp:http:upload:0 }
                    } else {
                        j field -var FORM_TYPE -type $type { j value -body urn:xmpp:http:upload:0 }
                    }
                    j field -var max-file-size { j value -body 1000 }
                }
            }
        }]
        lappend out [$::_client file ReadMaxFileSize $iq]
    }
    set out
} -result {0 0 1000}

test file-discoinfo-match {OnDiscoInfo selects a component advertising the upload feature} {*}$file_env -body {
    set iq [j iq -type result -from upload.test.example.com {
        j query -ns http://jabber.org/protocol/disco#info {
            j feature -var urn:xmpp:http:upload:0
        }
    }]
    set ::_svc NONE
    $::_client file DiscoverService [list apply {{s} {set ::_svc $s}}]
    $::_client file OnDiscoInfo upload.test.example.com {} $iq
    set ::_svc
} -result upload.test.example.com

test file-discoinfo-no-match {OnDiscoInfo without the feature and no more candidates yields ""} {*}$file_env -body {
    set iq [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info {
            j feature -var some:other:ns
        }
    }]
    set ::_svc NONE
    $::_client file DiscoverService [list apply {{s} {set ::_svc $s}}]
    $::_client file OnDiscoInfo comp.test.example.com {} $iq
    set ::_svc
} -result {}

# Two uploads racing the first probe must not each run their own disco round.
test file-discover-coalesces {a second probe request joins the one in flight} \
    {*}$file_env -body {
    set ::_svc {}
    $::_client conn clear
    set cb [list apply {{s} {lappend ::_svc $s}}]
    $::_client file DiscoverService $cb
    $::_client file DiscoverService $cb
    set items [llength [$::_client conn get_written]]
    $::_client file OnDiscoItems [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#items {
            j item -jid upload.test.example.com
        }
    }]
    set infos [llength [$::_client conn get_written]]
    $::_client file OnDiscoInfo upload.test.example.com {} [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info {
            j feature -var urn:xmpp:http:upload:0
        }
    }]
    list $items $infos $::_svc
} -result {1 2 {upload.test.example.com upload.test.example.com}}

# iq.tcl keeps a request across a drop, so the walk a drop cut off still gets
# its answers; they must not settle the probe the drop reset (review
# 2026-09-29 tcl M2), or every upload fails "no upload service advertised"
# until the next drop. The waiter of the cut-off probe asks again at once
# (2026-10-29: it used to be dropped, its upload stuck until the stall
# watch), and a later one joins that new probe.
test file-discover-answer-from-before-a-drop-is-dropped \
    {the disco#items answer to a probe a disconnect cut off neither resolves nor blocks the next probe} \
    {*}$file_env -body {
    set ::_svc {}
    $::_client conn clear
    $::_client file DiscoverService [list apply {{s} {lappend ::_svc old:$s}}]
    set id [xsearch [lindex [$::_client conn get_written] end] -get @id]
    set domain [xsearch [lindex [$::_client conn get_written] end] -get @to]
    set before [llength [$::_client conn get_written]]
    $::_client file OnDisconnect
    set reasked [expr {[llength [$::_client conn get_written]] - $before}]
    set id2 [xsearch [lindex [$::_client conn get_written] end] -get @id]
    $::_client conn feed [j iq -type result -id $id -from $domain {
        j query -ns http://jabber.org/protocol/disco#items {}
    }]
    set before [llength [$::_client conn get_written]]
    $::_client file DiscoverService [list apply {{s} {lappend ::_svc new:$s}}]
    set joined [expr {[llength [$::_client conn get_written]] - $before}]
    $::_client conn feed [j iq -type result -id $id2 -from $domain {
        j query -ns http://jabber.org/protocol/disco#items {}
    }]
    # The domain's own disco#info (probed first) answers without uploads.
    set info [lindex [$::_client conn get_written] end]
    $::_client conn feed [j iq -type result -id [xsearch $info -get @id] -from $domain {
        j query -ns http://jabber.org/protocol/disco#info {}
    }]
    list $reasked [expr {$id2 ne $id}] $joined $::_svc
} -result {1 1 0 {old: new:}}

test file-discover-asks-the-account-domain-first \
    {the account's domain is probed for the upload feature before the disco#items it listed, and once only when it lists itself: an upload service on the VirtualHost itself (Prosody's mod_http_file_share) is found, and the items after it are not asked} \
    {*}$file_env -body {
    set ::_svc NONE
    $::_client conn clear
    $::_client file DiscoverService [list apply {{s} {set ::_svc $s}}]
    $::_client file OnDiscoItems [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#items {
            j item -jid muc.test.example.com
            j item -jid test.example.com
        }
    }]
    set first [lindex [$::_client conn get_written] end]
    $::_client conn feed [j iq -type result -id [xsearch $first -get @id] -from test.example.com {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category server -type im
            j feature -var urn:xmpp:http:upload:0
        }
    }]
    list [xsearch $first -get @to] [xsearch $first query -get ns] \
        [llength [$::_client conn get_written]] $::_svc
} -result {test.example.com http://jabber.org/protocol/disco#info 2 test.example.com}

# RV26 L11: a disco#items the server refuses or never answers still leaves
# the domain itself to ask (Prosody's mod_http_file_share on the
# VirtualHost); what is not found then is not kept, as before.
proc file_items_error {} {
    set items [lindex [$::_client conn get_written] end]
    $::_client conn feed [j iq -type error -id [xsearch $items -get @id] -from test.example.com {
        j error -type cancel { j service-unavailable -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
}

test file-discover-items-error-still-asks-the-domain \
    {a refused disco#items still asks the account's domain, whose upload service is found} \
    {*}$file_env -body {
    set ::_svc NONE
    $::_client conn clear
    $::_client file DiscoverService [list apply {{s} {set ::_svc $s}}]
    file_items_error
    set info [lindex [$::_client conn get_written] end]
    $::_client conn feed [j iq -type result -id [xsearch $info -get @id] -from test.example.com {
        j query -ns http://jabber.org/protocol/disco#info {
            j feature -var urn:xmpp:http:upload:0
        }
    }]
    list [xsearch $info -get @to] [xsearch $info query -get ns] $::_svc
} -result {test.example.com http://jabber.org/protocol/disco#info test.example.com}

test file-discover-items-error-without-a-domain-service-is-not-kept \
    {a refused disco#items and a domain without uploads answer "" and keep nothing: the next upload asks again} \
    {*}$file_env -body {
    set ::_svc {}
    $::_client conn clear
    $::_client file DiscoverService [list apply {{s} {lappend ::_svc first:$s}}]
    file_items_error
    set info [lindex [$::_client conn get_written] end]
    $::_client conn feed [j iq -type result -id [xsearch $info -get @id] -from test.example.com {
        j query -ns http://jabber.org/protocol/disco#info {}
    }]
    set before [llength [$::_client conn get_written]]
    $::_client file DiscoverService [list apply {{s} {lappend ::_svc second:$s}}]
    list $::_svc [expr {[llength [$::_client conn get_written]] - $before}]
} -result {first: 1}

# --- one slot service ------------------------------------------------------
#
# Since 1.3.0 every file goes to the account's XEP-0363 service: the personal
# storage (https://ns.another.im/storage/0), its `keep` command and the
# `-personal` option are gone. `-personal` is still taken for one release and
# ignored with a log line.

# Discovery over muc, a service that also advertises the retired storage
# feature, and a plain upload item after it: the first XEP-0363 item is the
# service, whatever else it advertises.
proc file_seed_services {} {
    $::_client conn clear
    $::_client file DiscoverService [list apply {{s} {}}]
    $::_client file OnDiscoItems [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#items {
            j item -jid muc.test.example.com
            j item -jid upload.test.example.com
            j item -jid storage.test.example.com
        }
    }]
    $::_client file OnDiscoInfo muc.test.example.com {upload.test.example.com storage.test.example.com} \
        [j iq -type result {
            j query -ns http://jabber.org/protocol/disco#info {
                j feature -var http://jabber.org/protocol/muc
            }
        }]
    $::_client file OnDiscoInfo upload.test.example.com {storage.test.example.com} [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info {
            j feature -var urn:xmpp:http:upload:0
            j feature -var https://ns.another.im/storage/0
            j x -ns jabber:x:data -type result {
                j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:http:upload:0 }
                j field -var max-file-size { j value -body 1000 }
            }
        }
    }]
}

proc file_slot_targets {} {
    set tos {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st request -ns urn:xmpp:http:upload:0 -get node] ne ""} {
            lappend tos [xsearch $st -get @to]
        }
    }
    return $tos
}

proc file_disco_info_targets {} {
    set tos {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st query -ns http://jabber.org/protocol/disco#info -get node] ne ""} {
            lappend tos [xsearch $st -get @to]
        }
    }
    return $tos
}

proc file_personal_log {record} { lappend ::fp_log [dict get $record -text] }

test file-discover-stops-at-the-first-upload-service {the first item advertising XEP-0363 is the upload service, the retired storage feature beside it notwithstanding: the items after it are not asked, and `services` names it and its limit alone} {*}$file_env -body {
    file_seed_services
    list [file_disco_info_targets] [$::_client file services]
} -result {{test.example.com upload.test.example.com} {upload upload.test.example.com upload_max 1000 discovered 1}}

test file-personal-is-ignored {-personal, gone with the personal storage, is still taken and ignored: a slot and an upload with -personal 1 go to the XEP-0363 service like any other, and the option is named once in the log for each call} {*}$file_env -body {
    file_seed_services
    $::_client conn clear
    set ::fp_log {}
    set saved [list [jlog cget -logproc] [jlog cget -defaultlevel]]
    jlog configure -logproc file_personal_log -defaultlevel debug
    set path [file join [tcltest::temporaryDirectory] fp-[pid].png]
    set f [open $path wb]; puts -nonewline $f [string repeat x 10]; close $f
    try {
        $::_client file slot -name a.png -size 10 -personal 1 -command [list apply {{s} {}}]
        $::_client file slot -name b.png -size 10 -personal 0 -command [list apply {{s} {}}]
        set code [catch {$::_client file upload -id fp1 -path $path -personal 1 \
            -command [list apply {{u} {}}]} m]
        update
    } finally {
        jlog configure -logproc [lindex $saved 0] -defaultlevel [lindex $saved 1]
        file delete -- $path
    }
    list $code [file_slot_targets] \
        [llength [lsearch -all -inline $::fp_log {file slot: -personal is gone*}]] \
        [llength [lsearch -all -inline $::fp_log {file upload: -personal is gone*}]]
} -result {0 {upload.test.example.com upload.test.example.com upload.test.example.com} 1 1}

test file-personal-passes-the-wire {a frame still carrying `personal` is admitted for `file upload` and `file slot`: the schema no longer names it, and the wire passes an argument it does not name on to the method} -body {
    package require tacky::core::wire
    list [::tacky::core::wire::refusal file upload {acc user@test.example.com encrypt 0 id 1 path /x personal 1}] \
        [::tacky::core::wire::refusal file slot {acc user@test.example.com mime a/b name a size 1 personal 1}]
} -result {{} {}}

test file-over-the-limit-fails-locally {the service's max-file-size is the quota, checked here: a slot or an upload over it fails `file exceeds server limit (SIZE > MAX)` and no slot is asked, -personal 1 or not} {*}$file_env -body {
    file_seed_services
    $::_client conn clear
    set ::fp_why {}
    set path [file join [tcltest::temporaryDirectory] fp-big-[pid].bin]
    set f [open $path wb]; puts -nonewline $f [string repeat x 2000]; close $f
    try {
        $::_client file slot -name big.bin -size 2000 -personal 1 -command [list apply {{s} {}}] \
            -onerror [list apply {{w} { lappend ::fp_why $w }}]
        $::_client file upload -id fp2 -path $path -personal 1 -command [list apply {{u} {}}] \
            -onerror [list apply {{w} { lappend ::fp_why $w }}]
        update
    } finally {
        file delete -- $path
    }
    list $::fp_why [file_slot_targets]
} -result {{{file exceeds server limit (2000 > 1000)} {file exceeds server limit (2000 > 1000)}} {}}

test file-keep-is-gone {`file keep`, the storage service's command, is no method any more} {*}$file_env -body {
    file_seed_services
    $::_client conn clear
    list [catch {$::_client file keep -url https://x/y.png -command [list apply {{u} {}}]}] \
        [llength [$::_client conn get_written]]
} -result {1 0}

# --- storage round-trip ---------------------------------------------------

# The stored dict has no `path`, as rows written before it existed do not: the
# read path fills it in rather than letting a reader hit a missing key.
test file-store-roundtrip {messagestore preserves the attachments column} {*}$file_env -body {
    set att [list [dict create \
        url https://h/p.png type image name p.png size 10 mime image/png]]
    set m [dict create timestamp 5000000 chat_jid bob@example.com \
        from_jid bob@example.com body https://h/p.png server_id sid-1 \
        own_id "" raw_xml "" attachments $att]
    $::_client message messagestore store [list $m]
    set got [lindex [dict get \
        [$::_client message messagestore get latest bob@example.com] messages] 0]
    dict get $got content attachments
} -result {{url https://h/p.png path {} type image name p.png size 10 mime image/png\
 thumb {} thumb_width 0 thumb_height 0 kind {} duration 0}}

test file-store-caption-derived {messagestore derives an empty caption for a URL-only body} {*}$file_env -body {
    set att [list [dict create \
        url https://h/p.png type image name p.png size 10 mime image/png]]
    set m [dict create timestamp 5100000 chat_jid bob@example.com \
        from_jid bob@example.com body https://h/p.png server_id sid-2 \
        own_id "" raw_xml "" attachments $att]
    $::_client message messagestore store [list $m]
    set got [lindex [$::_client message messagestore get ids bob@example.com [list 5100000]] 0]
    dict get $got content caption
} -result {}

test file-store-caption-keeps-text {messagestore keeps a body with real text as the caption} {*}$file_env -body {
    set att [list [dict create \
        url https://h/p.png type image name p.png size 10 mime image/png]]
    set m [dict create timestamp 5200000 chat_jid bob@example.com \
        from_jid bob@example.com body "look here https://h/p.png" server_id sid-3 \
        own_id "" raw_xml "" attachments $att]
    $::_client message messagestore store [list $m]
    set got [lindex [$::_client message messagestore get ids bob@example.com [list 5200000]] 0]
    dict get $got content caption
} -result {look here https://h/p.png}

# --- upload lifecycle / optimistic send -----------------------------------

proc up_ms {args} {
    $::_client message messagestore {*}$args
}
proc up_store_uploading {jid ts} {
    up_ms store [list [dict create timestamp $ts chat_jid $jid \
        from_jid me@x body "" server_id "" own_id $ts raw_xml "" \
        attachments [list [dict create url "" path /tmp/a.png type image \
            name a.png size 4 mime image/png]] \
        server_status uploading]]
}
proc up_status {jid ts} {
    dict get [lindex [up_ms get ids $jid [list $ts]] 0] server_status
}

test file-markuploaded-promotes {markUploaded promotes uploading -> pending with the remote URL} {*}$file_env -body {
    up_store_uploading bob@example.com 7000000
    up_ms markUploaded bob@example.com 7000000 https://h/a.png "<message/>" \
        [list [dict create url https://h/a.png type image name a.png \
            size 4 mime image/png]]
    set m [lindex [up_ms get ids bob@example.com [list 7000000]] 0]
    list [dict get $m server_status] \
        [dict get [lindex [dict get $m content attachments] 0] url]
} -result {pending https://h/a.png}

proc up_fail_reason {jid ts} {
    dict get [lindex [up_ms get ids $jid [list $ts]] 0] fail_reason
}

test file-markuploadfailed {markUploadFailed sets the row to failed, naming the upload} {*}$file_env -body {
    up_store_uploading bob@example.com 7100000
    up_ms markUploadFailed bob@example.com 7100000
    list [up_status bob@example.com 7100000] [up_fail_reason bob@example.com 7100000]
} -result {failed upload}

test file-markuploading-retry {markUploading flips failed back to uploading and clears the reason} {*}$file_env -body {
    up_store_uploading bob@example.com 7150000
    up_ms markUploadFailed bob@example.com 7150000
    up_ms markUploading bob@example.com 7150000
    list [up_status bob@example.com 7150000] [up_fail_reason bob@example.com 7150000]
} -result {uploading {}}

test file-failstaleuploads {failStaleUploads turns leftover uploading rows into failed, naming the upload} {*}$file_env -body {
    up_store_uploading bob@example.com 7200000
    up_ms failStaleUploads
    list [up_status bob@example.com 7200000] [up_fail_reason bob@example.com 7200000]
} -result {failed upload}

test file-sendfile-optimistic-row {send_file stores the message immediately as uploading} {*}$file_env -body {
    set tmp /tmp/uptest_[pid].bin
    set f [open $tmp w]; puts -nonewline $f "data"; close $f
    # Upload stalls at discovery (mock server never replies) -> stays uploading.
    tacky message send_file -acc $acc -chat bob@example.com -path $tmp
    set msgs [dict get \
        [$::_client message messagestore get latest bob@example.com] messages]
    set m [lindex $msgs 0]
    set att [lindex [dict get $m content attachments] 0]
    set res [list [llength $msgs] [dict get $m server_status] \
        url=[dict get $att url] [dict get $att path]]
    file delete $tmp
    set res
} -result [list 1 uploading url= [file join /tmp uptest_[pid].bin]]

test file-sendfile-answers-the-row-timestamp {send_file answers the stored row's timestamp, with a path and with a url alike} {*}$file_env -body {
    set tmp /tmp/upts_[pid].bin
    set f [open $tmp w]; puts -nonewline $f "data"; close $f
    $::_client omemo set_enabled -jid bob@example.com -value 0
    set byPath [tacky message send_file -acc $acc -chat bob@example.com -path $tmp]
    set rowPath [lindex [$::_client message messagestore rows bob@example.com] 0]
    set byUrl [$::_client message send_file -chat carol@example.com \
        -url https://dl.example/GET/pic.png -name pic.png -size 2048 -mime image/png]
    set rowUrl [lindex [$::_client message messagestore rows carol@example.com] 0]
    file delete $tmp
    list [expr {$byPath == [dict get $rowPath timestamp]}] \
         [expr {$byUrl == [dict get $rowUrl timestamp]}]
} -result {1 1}

# origin_id is a reply-target key, so a share's row needs it like a send's does.
test file-sendfile-records-its-origin-id {a share's row carries an origin id} {*}$file_env -body {
    set tmp /tmp/uporigin_[pid].bin
    set f [open $tmp w]; puts -nonewline $f "data"; close $f
    tacky message send_file -acc $acc -chat bob@example.com -path $tmp
    set row [lindex [$::_client message messagestore rows bob@example.com] 0]
    set ownId [dict get $row own_id]
    set originId [dict get $row origin_id]
    file delete $tmp
    expr {$ownId ne "" && $originId eq $ownId}
} -result 1

# Collect server_status off every message <Status> fired during $script.
proc up_patch_statuses {script} {
    set ::_up_patches {}
    set tag [tacky listen message <Status> {apply {{ev} {
        if {[dict exists $ev -server_status]} {
            lappend ::_up_patches [dict get $ev -server_status]
        }
    }}}]
    uplevel 1 $script
    tacky unlisten $tag
    set ::_up_patches
}

test file-upload-success-patches-pending {a completed upload emits a <Status> flipping the row to pending} {*}$file_env -body {
    up_store_uploading bob@example.com 7300000
    up_patch_statuses {
        $::_client message OnUploaded bob@example.com 7300000 7300000 \
            [ShareAttachment -path /tmp/a.png] "" https://h/a.png
    }
} -result pending

# The url reaches the live row too: a host that dropped its local copy when
# the upload landed fetches the picture back by it, and the
# <Status> that follows carries no attachment (2026-09-27).
test file-upload-success-announces-the-row-with-its-url {a completed upload emits the row as <Edited> with the url on its attachment, before the <Status>} {*}$file_env -body {
    up_store_uploading bob@example.com 7320000
    set ::_seen {}
    set t1 [tacky listen message <Edited> {apply {{ev} { lappend ::_seen [list Edited $ev] }}}]
    set t2 [tacky listen message <Status> {apply {{ev} { lappend ::_seen [list Status $ev] }}}]
    $::_client message OnUploaded bob@example.com 7320000 7320000 \
        [ShareAttachment -path /tmp/a.png] "" https://h/a.png
    tacky unlisten $t1; tacky unlisten $t2
    set row [dict get [lindex [lindex $::_seen 0] 1] -message]
    list [lmap e $::_seen {lindex $e 0}] \
        [dict get [lindex [dict get $row content attachments] 0] url] [dict get $row server_status]
} -result {{Edited Status} https://h/a.png pending}

# Without the markers remote_status can never leave 'sent'.
test file-upload-share-asks-for-markers {the plaintext share requests receipts and markers} {*}$file_env -body {
    up_store_uploading bob@example.com 7350000
    $::_client conn clear
    $::_client message OnUploaded bob@example.com 7350000 7350000 \
        [ShareAttachment -path /tmp/a.png] "" https://h/a.png
    set stanza [lindex [$::_client conn get_written] end]
    set oob [lindex [xsearch $stanza x -ns jabber:x:oob] 0]
    list [xsearch $oob url -gather body] \
        [llength [xsearch $stanza request -ns urn:xmpp:receipts]] \
        [llength [xsearch $stanza markable -ns urn:xmpp:chat-markers:0]]
} -result {https://h/a.png 1 1}

# The share goes out off the send path, so it has to mark itself in flight or
# the reconnect retry sends the row a second time.
test file-upload-share-not-resent-by-retry {RetryPending leaves a just-sent share alone} {*}$file_env -body {
    up_store_uploading bob@example.com 7360000
    $::_client conn clear
    $::_client message OnUploaded bob@example.com 7360000 7360000 \
        [ShareAttachment -path /tmp/a.png] "" https://h/a.png
    set afterSend [llength [$::_client conn get_written]]
    $::_client message RetryPending
    list $afterSend [llength [$::_client conn get_written]]
} -result {1 1}

test file-upload-failure-patches-failed {a failed upload emits a <Status> flipping the row to failed} {*}$file_env -body {
    up_store_uploading bob@example.com 7400000
    up_patch_statuses {
        $::_client message OnUploaded bob@example.com 7400000 7400000 \
            [ShareAttachment -path /tmp/a.png] "" ""
    }
} -result failed

test file-retryupload-patches-uploading {retry_upload emits a <Status> flipping the failed row back to uploading} {*}$file_env -body {
    # A readable source file lets the retry stall at slot discovery (the mock
    # server never replies) instead of failing straight back on an unreadable
    # path, so the only transition is failed -> uploading.
    set f [open /tmp/a.png w]; puts -nonewline $f data; close $f
    up_store_uploading bob@example.com 7500000
    up_ms markUploadFailed bob@example.com 7500000
    set res [up_patch_statuses {
        tacky message retry_upload -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com 7500000]
    }]
    file delete /tmp/a.png
    set res
} -result uploading

# A host redrawing from <Status> alone sets and clears the reason too.
test file-upload-status-carries-fail-reason {a failed upload's <Status> names the upload; the retry's clears it} {*}$file_env -body {
    set f [open /tmp/a.png w]; puts -nonewline $f data; close $f
    up_store_uploading bob@example.com 7600000
    set ::_up_reasons {}
    set tag [tacky listen message <Status> {apply {{ev} {
        if {[dict exists $ev -fail_reason]} { lappend ::_up_reasons [dict get $ev -fail_reason] }
    }}}]
    $::_client message OnUploaded bob@example.com 7600000 7600000 \
        [ShareAttachment -path /tmp/a.png] "" ""
    tacky message retry_upload -acc $acc -chat bob@example.com -id [row_id $acc bob@example.com 7600000]
    tacky unlisten $tag
    file delete /tmp/a.png
    set ::_up_reasons
} -result {upload {}}

# --- transfer events / download ---------------------------------------------
#
# Sandbox the cache so generated files land in /tmp, not the real ~/.cache.
# Restored at the end of the file.

proc up_readb {path} {
    set f [open $path rb]
    try { return [read $f] } finally { close $f }
}

# Scratch dir for source files; the backend uses its own transient roots.
set ::_upcache [file join /tmp tacky_upcache_[pid]]
file mkdir $::_upcache

test file-encrypt-to-temp {EncryptToTemp writes ciphertext that media_decrypt recovers} \
    {*}[tacky_env -mock conn -account $acc] -body {
        set src [file join $::_upcache plain.bin]
        file mkdir [file dirname $src]
        set plain [string repeat "abc123\x00\xff" 64]
        set f [open $src wb]; puts -nonewline $f $plain; close $f
        lassign [$::_client file EncryptToTemp $src] tmp key iv
        set ct [up_readb $tmp]
        set back [::tacky::omemo::media_decrypt $key $iv $ct]
        file delete -- $tmp
        list overhead=[expr {[string length $ct] - [string length $plain]}] \
             keylen=[string length $key] ivlen=[string length $iv] \
             ok=[expr {$back eq $plain}]
    } -result {overhead=16 keylen=32 ivlen=12 ok=1}

test file-progress-throttle {ProgressCb emits a <Update> on ~1% steps and at completion} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set id [$::_client file NewTransfer download http://h/x.png]
        $::_client file ProgressCb $id tok 500 1000    ;# 50%   -> emit
        $::_client file ProgressCb $id tok 505 1000    ;# 50.5% -> throttled
        $::_client file ProgressCb $id tok 1000 1000   ;# 100%  -> emit
        set n 0
        foreach e $::_emitted {
            if {[lindex $e 0] eq "file" && [lindex $e 1] eq "<Update>"} { incr n }
        }
        set n
    } -result 2

# Thumbnails are the host's (2026-09-29): an image resolves like any file,
# and its <Update> names no thumbnail and leaves nothing in the cache dir.
test file-download-local-image-no-thumbnail {download of a local image resolves to the file, with no thumbnail} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set src [file join $::_upcache big.png]
        file mkdir [file dirname $src]
        set f [open $src wb]
        puts -nonewline $f $::png8
        close $f
        set ::_local ""
        $::_client file download -path $src \
            -command [list apply {{p} {set ::_local $p}}]
        set ev2 {}
        foreach e $::_emitted {
            if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Update>"} continue
            set ev2 [lrange $e 2 end]
        }
        list local=[expr {$::_local eq $src}] state=[dict get $ev2 -state] \
             localpath=[expr {[dict get $ev2 -localpath] eq $src}] \
             thumbkeys=[llength [lsearch -all -glob [dict keys $ev2] *thumb*]] \
             cache=[file exists [file join [$::_client cget -cache-dir] attachments thumb]]
    } -result {local=1 state=done localpath=1 thumbkeys=0 cache=0}

test file-uncache {uncache deletes the downloaded original} {*}$file_env -body {
    set url https://h/uncache.png
    set full  [$::_client file AttachPath $url]
    file mkdir [file dirname $full]
    close [open $full w]
    $::_client file uncache -url $url
    file exists $full
} -result 0

# Thumbnails a host drew, kept in the account's store (file set_thumbnail,
# get_thumbnail): the bytes come back whole, newline and NUL included,
# with the mime and the original's size; a source with none answers empty.
test file-thumbnail-roundtrip {a kept thumbnail comes back as it was given} {*}$file_env -body {
    set url aesgcm://h/t/round.jpg#[string repeat ab 44]
    set img "RIFF\x00\x01\nWEBP\xff"
    $::_client file set_thumbnail -url $url -data $img -mime image/webp -width 4000 -height 3000
    set got [$::_client file get_thumbnail -url $url]
    list same=[expr {[dict get $got data] eq $img}] [dict get $got mime] \
         [dict get $got width] [dict get $got height] \
         [$::_client file get_thumbnail -url https://h/t/none.png]
} -result {same=1 image/webp 4000 3000 {data {} mime {} width 0 height 0}}

test file-thumbnail-replaced {a second set for the same source replaces the first} {*}$file_env -body {
    set url https://h/t/again.png
    $::_client file set_thumbnail -url $url -data one -mime image/png -width 1 -height 1
    $::_client file set_thumbnail -url $url -data second -mime image/jpeg -width 2 -height 2
    set got [$::_client file get_thumbnail -url $url]
    list [dict get $got data] [dict get $got mime] [dict get $got width]
} -result {second image/jpeg 2}

test file-thumbnail-refusals {empty, oversized, non-image and source-less thumbnails are refused} {*}$file_env -body {
    set url https://h/t/bad.png
    lmap call [list \
        [list -url $url -data ""] \
        [list -url $url -data [string repeat x 262145]] \
        [list -url $url -data x -mime text/html] \
        [list -url $url -data x -width -1] \
        [list -data x]] {
        catch {$::_client file set_thumbnail {*}$call} err
        regsub {^file set_thumbnail: } $err {}
    }
} -result {{-data is empty} {262145 bytes, at most 262144} {-mime must be an image type, got "text/html"} {-width must be a non-negative integer} {-url or -path is required}}

test file-thumbnail-uncache {uncache drops the thumbnail with the file} {*}$file_env -body {
    set url https://h/t/gone.png
    $::_client file set_thumbnail -url $url -data img
    $::_client file uncache -url $url
    dict get [$::_client file get_thumbnail -url $url] data
} -result {}

# The cap: the least recently used go first, and a get counts as a use
# once its stamp is older than the refresh period.
test file-thumbnail-cap-drops-oldest {over the cap, the least recently used thumbnails are dropped} {*}$file_env -body {
    set saved [list $::tacky_file::FILE_THUMB_CACHE_BYTES $::tacky_file::FILE_THUMB_REFRESH]
    set ::tacky_file::FILE_THUMB_CACHE_BYTES 30
    set ::tacky_file::FILE_THUMB_REFRESH -1
    try {
        set accId [$::_client account_id]
        set store [$::_client store]
        foreach {name age} {a 30 b 20 c 10} {
            $::_client file set_thumbnail -url https://h/cap/$name -data [string repeat $name 10]
            # Back-date it: the stamps are seconds, the test is not.
            set hash [attachment_url_hash https://h/cap/$name]
            set stamp [expr {[clock seconds] - $age}]
            $store commit [list [::tacky::core::storage::op_module_put_text $accId thumbnail_meta $hash "10 $stamp"]]
        }
        # Re-read the index with those stamps; then a is used, so b is oldest.
        set [$::_client.file.drawnthumbs info vars ThumbLoaded] 0
        $::_client file get_thumbnail -url https://h/cap/a
        $::_client file set_thumbnail -url https://h/cap/d -data dddddddddd
        lmap name {a b c d} {
            expr {[dict get [$::_client file get_thumbnail -url https://h/cap/$name] data] ne ""}
        }
    } finally {
        lassign $saved ::tacky_file::FILE_THUMB_CACHE_BYTES ::tacky_file::FILE_THUMB_REFRESH
    }
} -result {1 0 1 1}

# An outgoing attachment still uploading carries its local source path as the
# url. uncache must never touch the original file.
test file-uncache-keeps-local-source {uncache leaves a local source file untouched} {*}$file_env -body {
    set src [file join $::_upcache mine.png]
    set f [open $src wb]
    puts -nonewline $f $::png8
    close $f
    $::_client file download -path $src
    $::_client file uncache -path $src
    list srcKept=[file exists $src] same=[expr {[up_readb $src] eq $::png8}]
} -result {srcKept=1 same=1}

test file-paths-split {originals go to the data dir, not the cache dir} {*}$file_env -body {
    set url https://h/split.png
    set data  [$::_client cget -data-dir]
    set cache [$::_client cget -cache-dir]
    list data=[string match $data/* [$::_client file AttachPath $url]] \
         cache=[string match $cache/* [$::_client file AttachPath $url]] \
         distinct=[expr {$data ne $cache}]
} -result {data=1 cache=0 distinct=1}

# A transient tacky must never put ratchet state or history on disk.
test file-transient-db-in-memory {transient accounts get an ephemeral store} \
    {*}[tacky_env -mock conn -account user@test.example.com] -body {
        $::_client cget -store-path
    } -result {}

# --- Autofetch policy -----------------------------------------------------

proc af_contact {jid {sub both}} {
    $::_client roster StoreItem [j item -jid $jid -subscription $sub]
}

proc af_policy {v} { unchecked {tacky setting set -key attachment_autofetch -value $v} }

# Terminal state and error of the last file <Update> (needs -capture-emit).
proc af_last {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Update>"} continue
        set ev [lrange $e 2 end]
        set out [list [dict get $ev -state] [dict get $ev -error]]
    }
    return $out
}

test file-autofetch-defaults {unset settings mean contacts, capped at 5 MB} \
    {*}$file_env -body {
        af_contact friend@test.example.com both
        set unset [list \
            [$::_client file AutofetchAllowed stranger@elsewhere.example] \
            [$::_client file AutofetchAllowed friend@test.example.com] \
            [$::_client file AutofetchMax]]
        tacky setting set -key attachment_autofetch_max -value 0
        list $unset stored=[$::_client file AutofetchMax]
    } -result {{0 1 5242880} stored=0}

test file-autofetch-contacts {contacts policy admits only a subscribed contact} \
    {*}$file_env -body {
        af_policy contacts
        af_contact friend@test.example.com both
        af_contact pending@test.example.com none
        list friend=[$::_client file AutofetchAllowed friend@test.example.com/phone] \
             pending=[$::_client file AutofetchAllowed pending@test.example.com] \
             stranger=[$::_client file AutofetchAllowed stranger@elsewhere.example] \
             nofrom=[$::_client file AutofetchAllowed ""]
    } -result {friend=1 pending=0 stranger=0 nofrom=0}

# Since 1.2.5 a contact is a mutual one (the user, 2026-11-09: "auto
# download from contacts should work if it's mutual contact"): subscription
# both. Half a subscription -- we see their presence (to) or they see ours
# (from) -- is not enough, nor an outgoing request still waiting.
test file-autofetch-contacts-mutual-only {contacts policy admits subscription both alone; to, from and a pending ask are refused, by AutofetchRefusal too} \
    {*}$file_env -body {
        af_policy contacts
        af_contact both@test.example.com both
        af_contact to@test.example.com to
        af_contact from@test.example.com from
        $::_client roster StoreItem [j item -jid ask@test.example.com -subscription none -ask subscribe]
        set out {}
        foreach who {both to from ask} {
            lappend out $who=[$::_client file AutofetchAllowed $who@test.example.com/phone]
        }
        foreach who {both to from} {
            lappend out [$::_client file AutofetchRefusal \
                https://upload.test.example.com/x.png $who@test.example.com]
        }
        af_policy anyone
        lappend out anyone=[$::_client file AutofetchAllowed to@test.example.com]
        set out
    } -result {both=1 to=0 from=0 ask=0 {} autofetch-blocked autofetch-blocked anyone=1}

# MUC images need "anyone" picked deliberately; there is no room exemption.
test file-autofetch-muc-not-a-contact {contacts policy does not autofetch a room} \
    {*}$file_env -body {
        af_policy contacts
        set room room@conference.test.example.com
        set underContacts [$::_client file AutofetchAllowed $room/nick]
        af_policy anyone
        list contacts=$underContacts \
             anyone=[$::_client file AutofetchAllowed $room/nick]
    } -result {contacts=0 anyone=1}

# Since 1.2.2 the policy takes contacts (unset), never and anyone; the
# older `everyone` is contacts, not anyone (the user, 2026-11-08), and so
# is any value it does not know.
test file-autofetch-policy-values {anyone admits a stranger; everyone, an unknown value and unset read as contacts; never admits nobody} \
    {*}$file_env -body {
        af_contact friend@test.example.com both
        set out {}
        foreach v {anyone everyone EVERYONE always "" contacts never} {
            af_policy $v
            lappend out [list $v [$::_client file AutofetchPolicy] \
                stranger=[$::_client file AutofetchAllowed stranger@elsewhere.example] \
                friend=[$::_client file AutofetchAllowed friend@test.example.com] \
                [$::_client file AutofetchRefusal \
                    https://upload.test.example.com/x.png stranger@elsewhere.example]]
        }
        set out
    } -result {{anyone anyone stranger=1 friend=1 {}} {everyone contacts stranger=0 friend=1 autofetch-blocked} {EVERYONE contacts stranger=0 friend=1 autofetch-blocked} {always contacts stranger=0 friend=1 autofetch-blocked} {{} contacts stranger=0 friend=1 autofetch-blocked} {contacts contacts stranger=0 friend=1 autofetch-blocked} {never never stranger=0 friend=0 autofetch-blocked}}

# A room's sender is room/nick, never a roster item: judged by the real JID
# the room shows behind the nick (since 1.3.0-beta6; the user, 2026-11-22:
# "in MUCs, even from my contacts I don't receive images automatically,
# and that's a bug"; from 1.2.2 no occupant counted), never by the nick
# itself. A room's private message comes from the same room/nick. More in
# test_file_senders.tcl.
proc af_occupant {room nick {real ""} {self 0}} {
    set item [list -role participant -affiliation member]
    if {$real ne ""} { lappend item -jid $real }
    $::_client conn feed [j presence -from $room/$nick {
        j x -ns http://jabber.org/protocol/muc#user {
            j item {*}$item
            if {$self} { j status -code 110 }
        }
    }]
}

test file-autofetch-room-occupant-who-is-a-contact {contacts policy admits a room occupant whose real JID the room shows to be a mutual contact, and our own nick; an anonymous occupant, a stranger, a nick no one holds and the room itself are refused} \
    {*}$file_env -body {
        af_policy contacts
        af_contact friend@test.example.com both
        set room room@muc.test.example.com
        $::_client muc join -jid $room -nick me
        af_occupant $room me user@test.example.com/res 1
        af_occupant $room fr friend@test.example.com/phone
        af_occupant $room masked
        af_occupant $room stranger stranger@elsewhere.example/x
        list friend=[$::_client file AutofetchAllowed $room/fr] \
             self=[$::_client file AutofetchAllowed $room/me] \
             anonymous=[$::_client file AutofetchAllowed $room/masked] \
             stranger=[$::_client file AutofetchAllowed $room/stranger] \
             gone=[$::_client file AutofetchAllowed $room/nobody] \
             room=[$::_client file AutofetchAllowed $room] \
             direct=[$::_client file AutofetchAllowed friend@test.example.com/phone]
    } -result {friend=1 self=1 anonymous=0 stranger=0 gone=0 room=0 direct=1}

# Since 1.2.2 a service of our own server counts as a contact (the user,
# 2026-11-08): no localpart, no resource, the account's domain or a
# subdomain (the sticker catalogue's pubsub service, a pack sheet served
# from there). Another server's service, a user of ours who is no
# contact, a service JID with a resource and a look-alike domain are not.
test file-autofetch-own-server-service-is-a-contact {contacts policy admits our own server's services (pubsub.<domain>, the domain itself), not another server's, a stranger of ours, a resource or a look-alike} \
    {*}$file_env -body {
        af_policy contacts
        set out {}
        foreach from {pubsub.test.example.com test.example.com PubSub.Test.Example.COM
                      pubsub.elsewhere.example stranger@test.example.com
                      pubsub.test.example.com/bot nottest.example.com} {
            lappend out $from=[$::_client file AutofetchAllowed $from]
        }
        lappend out [$::_client file AutofetchRefusal \
            https://upload.test.example.com/s.webp pubsub.test.example.com]
        af_policy never
        lappend out never=[$::_client file AutofetchAllowed pubsub.test.example.com]
        set out
    } -result {pubsub.test.example.com=1 test.example.com=1 PubSub.Test.Example.COM=1 pubsub.elsewhere.example=0 stranger@test.example.com=0 pubsub.test.example.com/bot=0 nottest.example.com=0 {} never=0}

# Strangers never auto-download, wherever the file is (the user, 2026-10-27;
# until then our own server's files came from anyone): the sender is judged
# first, then the host -- our own server's, or any with foreign hosts on.
# Our own account counts as a contact (another device of ours).
test file-autofetch-refusal-strangers-never {a stranger's file is refused on our own server too; a contact's or our own on our server is fetched, elsewhere with foreign hosts on} \
    {*}$file_env -body {
        af_policy contacts
        af_contact friend@test.example.com both
        set out {}
        lappend out gatewayStranger=[$::_client file AutofetchRefusal \
            https://tg.test.example.com/media/a.jpg 777@tg.test.example.com]
        lappend out uploadStranger=[$::_client file AutofetchRefusal \
            https://upload.test.example.com/x.png stranger@elsewhere.example]
        lappend out uploadContact=[$::_client file AutofetchRefusal \
            https://upload.test.example.com/x.png friend@test.example.com]
        lappend out uploadSelf=[$::_client file AutofetchRefusal \
            https://upload.test.example.com/x.png user@test.example.com/phone]
        lappend out foreignStranger=[$::_client file AutofetchRefusal \
            https://cdn.elsewhere.example/x.png stranger@elsewhere.example]
        lappend out foreignContact=[$::_client file AutofetchRefusal \
            https://cdn.elsewhere.example/x.png friend@test.example.com]
        tacky setting set -key attachment_autofetch_foreign -value 1
        lappend out openedStranger=[$::_client file AutofetchRefusal \
            https://cdn.elsewhere.example/x.png stranger@elsewhere.example]
        lappend out openedContact=[$::_client file AutofetchRefusal \
            https://cdn.elsewhere.example/x.png friend@test.example.com]
        tacky setting set -key attachment_autofetch_foreign -value 0
        af_policy never
        lappend out never=[$::_client file AutofetchRefusal \
            https://upload.test.example.com/x.png friend@test.example.com]
    } -result {gatewayStranger=autofetch-blocked uploadStranger=autofetch-blocked uploadContact= uploadSelf= foreignStranger=autofetch-blocked foreignContact=autofetch-foreign openedStranger=autofetch-blocked openedContact= never=autofetch-blocked}

test file-autofetch-old-host-list-ignored {an autofetch_hosts setting left by an older version lets no host through the gate} \
    {*}$file_env -body {
        af_policy never
        tacky setting set -key autofetch_hosts \
            -value "<hosts xmlns='https://ns.another.im/autofetch/0'><host name='cdn.elsewhere.example'/></hosts>"
        tacky setting set -key autofetch_hosts_ts -value [clock microseconds]
        set out {}
        lappend out never=[$::_client file AutofetchRefusal \
            https://cdn.elsewhere.example/x.png stranger@elsewhere.example]
        af_policy contacts
        lappend out contacts=[$::_client file AutofetchRefusal \
            https://cdn.elsewhere.example/x.png stranger@elsewhere.example]
        lappend out redirect=[$::_client file AutofetchHostAllowed https://cdn.elsewhere.example/y]
        lappend out verb=[catch {tacky autofetch hosts}]
        tacky setting set -key autofetch_hosts -value ""
        tacky setting set -key autofetch_hosts_ts -value ""
        set out
    } -result {never=autofetch-blocked contacts=autofetch-blocked redirect=0 verb=1}

test file-autofetch-never {never policy refuses even a contact} {*}$file_env -body {
    af_policy never
    af_contact friend@test.example.com both
    $::_client file AutofetchAllowed friend@test.example.com
} -result 0

test file-autofetch-blocked-download {a gated autofetch goes idle without touching the network} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        af_policy contacts
        set url https://h/tracker.png
        $::_client file download -url $url -auto 1 \
            -from stranger@elsewhere.example
        set full [$::_client file AttachPath $url]
        list [af_last] onDisk=[file exists $full] \
             part=[file exists $full.part]
    } -result {{idle {}} onDisk=0 part=0}

# The gate sits below the on-disk lookups, so a tightened policy must not
# blank an image that is already local.
test file-autofetch-local-still-resolves {a local source resolves even under never} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        af_policy never
        set src [file join $::_upcache already.png]
        set f [open $src wb]
        puts -nonewline $f $::png8
        close $f
        set ::_local NONE
        $::_client file download -path $src -auto 1 \
            -from stranger@elsewhere.example \
            -command [list apply {{p} {set ::_local $p}}]
        list [af_last] local=[expr {$::_local eq $src}]
    } -result {{done {}} local=1}

test file-autofetch-manual-not-gated {a download without -auto ignores the policy} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        af_policy never
        set src [file join $::_upcache manual.png]
        set f [open $src wb]
        puts -nonewline $f $::png8
        close $f
        set ::_local NONE
        $::_client file download -path $src \
            -command [list apply {{p} {set ::_local $p}}]
        list [af_last] local=[expr {$::_local eq $src}]
    } -result {{done {}} local=1}

# --- Autofetch size cap ---------------------------------------------------

proc af_transfer {max} {
    return [$::_client file NewTransfer download https://h/big.png "" $max]
}

test file-autofetch-max-honest-length {an over-cap Content-Length aborts at once} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set id [af_transfer 1000]
        $::_client file ProgressCb $id "" 0 2000
        af_last
    } -result {idle {}}

# A server that understates or omits Content-Length is caught by the bytes.
test file-autofetch-max-lying-length {an over-cap byte count aborts mid-stream} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set id [af_transfer 1000]
        $::_client file ProgressCb $id "" 400 0
        set early [af_last]
        $::_client file ProgressCb $id "" 1400 0
        list early $early late [af_last]
    } -result {early {active {}} late {idle {}}}

test file-autofetch-max-under-cap {a transfer within the cap is left alone} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set id [af_transfer 1000]
        $::_client file ProgressCb $id "" 900 900
        af_last
    } -result {active {}}

test file-autofetch-max-unset-means-unlimited {maxbytes 0 never aborts} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set id [$::_client file NewTransfer download https://h/nolimit.png]
        $::_client file ProgressCb $id "" 999999999 999999999
        af_last
    } -result {active {}}

# A 200 whose bytes never make it into place: reporting done would hand the
# caller a localpath with no file behind it. http::status and ncode read the
# token as a plain array, so a stand-in one needs no request.
test file-download-rename-failure-reports-failed \
    {a completed download that cannot be moved into place fails, not done} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set url http://h/gone.png
        set id [$::_client file NewTransfer download $url]
        set full [$::_client file AttachPath $url]
        # No .part on disk, so nothing can be moved into place (a plain
        # share with no hash to check is not read first). The result dict
        # is what the transfer object hands -command on a finished GET.
        $::_client file OnDownloaded $id $full t1 {status ok code 200}
        list [lindex [af_last] 0] \
             [string match {at rest: *} [lindex [af_last] 1]] \
             [file exists $full]
    } -result {failed 1 0}

# --- at-rest decryption (PlainPath) -----------------------------------

test file-plainpath-decrypts-recorded-key \
    {PlainPath decrypts a ciphertext file using its attachment_key row; a file with no row is returned unchanged} \
    {*}$file_env -body {
        set plain "attachment bytes"
        set enc [::tacky::omemo::media_encrypt $plain]
        set hash deadbeefhash
        set full [file join [$::_client file Root -data-dir] attachments $hash.bin]
        file mkdir [file dirname $full]
        set fh [open $full wb]; puts -nonewline $fh [dict get $enc ct]; close $fh
        set iv [dict get $enc iv]
        set key [dict get $enc key]
        $::_client file StoreAttachKey $hash $iv $key
        set scratch [$::_client file PlainPath $full]
        set fh [open $scratch rb]; set got [read $fh]; close $fh

        set plainFull [file join [$::_client file Root -data-dir] attachments plain.bin]
        set fh [open $plainFull wb]; puts -nonewline $fh "already plain"; close $fh
        set unchanged [$::_client file PlainPath $plainFull]

        list [expr {$scratch ne $full}] $got [expr {$unchanged eq $plainFull}]
    } -result {1 {attachment bytes} 1}

# --- At rest: OMEMO files stay ciphertext ----------------------------------
#
# A download is landed the way OnDownloaded sees one from the transfer
# object -- the bytes
# in the .part file, the result dict of a finished GET -- so the at-rest
# rules act on a real file without a TLS server in the suite.

proc land {url bytes {cmd ""} {from ""}} {
    set id [$::_client file NewTransfer download $url]
    $::_client file SetTransfer $id from $from
    set parsed [aesgcm_parse $url]
    if {$parsed ne ""} {
        lassign $parsed - iv key
        $::_client file SetTransfer $id mediakey $key
        $::_client file SetTransfer $id mediaiv $iv
    }
    set cbc [aescbc_parse $url]
    if {$cbc ne ""} {
        lassign $cbc - iv key
        $::_client file SetTransfer $id cbckey $key
        $::_client file SetTransfer $id cbciv $iv
    }
    if {$cmd ne ""} { $::_client file AddWaiter $id $cmd "" }
    set full [$::_client file AttachPath $url]
    # As `download` sets it: the .part is the transfer's to delete.
    $::_client file SetTransfer $id tmpfile $full.part
    file mkdir [file dirname $full]
    set fh [open $full.part wb]; puts -nonewline $fh $bytes; close $fh
    $::_client file OnDownloaded $id $full t1 {status ok code 200}
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "file" && [lindex $e 1] eq "<Update>"} { set out [lrange $e 2 end] }
    }
    return $out
}

# The 8x8 PNG, encrypted as XEP-0454 does it: {plainPng ciphertext aesgcmUrl}.
proc image_share {{name pic.png}} {
    set png $::png8
    set enc [::tacky::omemo::media_encrypt $png]
    set url [aesgcm_url https://up.test.example.com/share/$name [dict get $enc iv] [dict get $enc key]]
    return [list $png [dict get $enc ct] $url]
}

# A loopback listener that accepts and never answers, so a transfer stays
# active until cancelled.
proc silent_start {} {
    set ::_silent_conns {}
    set srv [socket -server {apply {{ch a p} {lappend ::_silent_conns $ch}}} -myaddr 127.0.0.1 0]
    return [list $srv [lindex [fconfigure $srv -sockname] 2]]
}
proc silent_stop {srv} {
    foreach c $::_silent_conns { catch {close $c} }
    catch {close $srv}
}

proc af_last_event {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "file" && [lindex $e 1] eq "<Update>"} { set out [lrange $e 2 end] }
    }
    return $out
}

# --- Autofetch host gate (attachment_autofetch_foreign) --------------------

test file-url-host {the host of an attachment url, without userinfo, port or case} -body {
    list [attachment_url_host https://Upload.Example.ORG:5443/a/b.png] \
         [attachment_url_host "aesgcm://u:p@files.example.org/x#abc"] \
         [attachment_url_host {https://[::1]:8080/x}] \
         [attachment_url_host /local/path.png] \
         [attachment_url_host ftp://h/x]
} -result {upload.example.org files.example.org {[::1]} {} {}}

test file-host-within {a host is within a domain on a label boundary only} -body {
    list [host_within example.org example.org] \
         [host_within upload.example.org example.org] \
         [host_within a.b.example.org example.org] \
         [host_within notexample.org example.org] \
         [host_within example.org.evil example.org] \
         [host_within "" example.org] [host_within h ""]
} -result {1 1 1 0 0 0 0}

test file-autofetch-foreign-blocked {an automatic fetch from a host outside the account's domain ends idle} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        af_policy anyone
        set url https://cdn.elsewhere.example/tracker.png
        $::_client file download -url $url -auto 1 -from friend@test.example.com
        set full [$::_client file AttachPath $url]
        list [af_last] onDisk=[file exists $full] part=[file exists $full.part]
    } -result {{idle {}} onDisk=0 part=0}

test file-autofetch-foreign-own-domain-allowed {our own server and its subdomains pass the host gate; the setting opens it} \
    {*}$file_env -body {
        list own=[$::_client file AutofetchHostAllowed https://test.example.com/x.png] \
             sub=[$::_client file AutofetchHostAllowed https://upload.test.example.com/x.png] \
             aes=[$::_client file AutofetchHostAllowed "aesgcm://upload.test.example.com/x.png#[string repeat aa 44]"] \
             not=[$::_client file AutofetchHostAllowed https://nottest.example.com/x.png] \
             other=[$::_client file AutofetchHostAllowed https://elsewhere.example/x.png] \
             opened=[apply {{} {
                 tacky setting set -key attachment_autofetch_foreign -value 1
                 $::_client file AutofetchHostAllowed https://elsewhere.example/x.png}}]
    } -result {own=1 sub=1 aes=1 not=0 other=0 opened=1}

test file-autofetch-foreign-manual-not-gated {a download without -auto ignores the host gate} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [silent_start] srv port
        set url http://127.0.0.1:$port/manual.png
        $::_client file download -url $url -auto 1 -from friend@test.example.com
        set gated [af_last]
        $::_client file download -url $url
        set started [af_last]
        $::_client file cancel -url $url
        silent_stop $srv
        list [lindex $gated 0] [lindex $started 0]
    } -result {idle active}

# The final audit of 2026-10-27, M5: with foreign hosts on, a contact's
# share is fetched from anywhere on the public internet only (httptransfer.tcl
# -public: https, no address of this machine or the LAN); our own server's
# keeps the plain dial (it may be on the LAN or this machine); a tap is never
# gated.
test file-autofetch-beyond-our-server-is-public-only \
    {an automatic fetch of a contact's file from a foreign host goes as a public-only transfer, one from our own server and a manual one do not} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        af_policy contacts
        af_contact friend@test.example.com both
        tacky setting set -key attachment_autofetch_foreign -value 1
        set ::afp_reqs {}
        set spy [list apply {{cmd op} {
            if {[lindex $cmd 1] eq "request"} { lappend ::afp_reqs [lrange $cmd 2 end] }
        }}]
        set xfers [tacky_transfer info instances]
        foreach x $xfers { trace add execution $x enter $spy }
        try {
            foreach {url auto} {
                http://127.0.0.1:1/a.png 1
                https://cdn.elsewhere.example/b.png 1
                https://upload.test.example.com/c.png 1
                http://127.0.0.1:1/d.png 0
            } {
                if {$auto} {
                    $::_client file download -url $url -auto 1 -from friend@test.example.com
                } else {
                    $::_client file download -url $url
                }
                update
                catch {$::_client file cancel -url $url}
            }
        } finally {
            foreach x $xfers { trace remove execution $x enter $spy }
            tacky setting set -key attachment_autofetch_foreign -value 0
        }
        lmap r $::afp_reqs {
            list [dict get $r -url] [dict getdef $r -public 0]
        }
    } -result {{http://127.0.0.1:1/a.png 1} {https://cdn.elsewhere.example/b.png 1} {https://upload.test.example.com/c.png 0} {http://127.0.0.1:1/d.png 0}}

# The delta audit of 2026-10-27, D1: the redirect rule of an automatic
# fetch follows a hop within our own server as it began; one beyond it only
# with foreign hosts on, and then public-only from there (`public`), so our
# own server cannot redirect a fetch to this machine or the LAN.
test file-autofetch-redirect-beyond-our-server-is-public-only \
    {AutofetchHop: our own server 1, a foreign host 0 with foreign hosts off and public with them on} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set out {}
        foreach u {https://upload.test.example.com/a http://127.0.0.1:1/b https://cdn.elsewhere.example/c} {
            lappend out [$::_client file AutofetchHop $u]
        }
        tacky setting set -key attachment_autofetch_foreign -value 1
        try {
            foreach u {https://upload.test.example.com/a http://127.0.0.1:1/b https://cdn.elsewhere.example/c} {
                lappend out [$::_client file AutofetchHop $u]
            }
        } finally {
            tacky setting set -key attachment_autofetch_foreign -value 0
        }
        set out
    } -result {1 0 0 1 public public}

# The mode is the setting keep_attachments_decrypted alone, off by default:
# neither backend's old option nor a value the old setting left in the store
# changes anything.
test file-at-rest-mode-switches-are-ignored \
    {an OMEMO download stays ciphertext with its key row whatever -decrypt-on-the-fly or a stored attachment_decrypt_on_the_fly says} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1 -backend-args {-decrypt-on-the-fly 0}] -body {
        tacky setting set -key attachment_decrypt_on_the_fly -value 0
        lassign [image_share] png ct url
        set ev [land $url $ct]
        set full [$::_client file AttachPath $url]
        list enc=[dict get $ev -encrypted] ondisk=[expr {[up_readb $full] eq $ct}] \
            keyrow=[expr {[$::_client file AttachKeyRow [$::_client file UrlHash $url]] ne {}}] \
            read=[expr {[$::_client file read -url $url] eq $png}]
    } -result {enc=1 ondisk=1 keyrow=1 read=1}

test file-download-aesgcm-on-the-fly \
    {an OMEMO download stays ciphertext on disk with a key row; read, describe, export and plain_copy decrypt it in memory} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [image_share] png ct url
        set ::_cb NONE
        set ev [land $url $ct [list apply {{p} {set ::_cb $p}}]]
        set full [$::_client file AttachPath $url]
        set hash [$::_client file UrlHash $url]
        set res [list state=[dict get $ev -state] enc=[dict get $ev -encrypted] \
            localpath=[expr {[dict get $ev -localpath] eq ""}] \
            cb=[expr {$::_cb eq ""}] \
            ondisk=[expr {[up_readb $full] eq $ct}] \
            keyrow=[expr {[$::_client file AttachKeyRow $hash] ne {}}]]
        lappend res read=[expr {[$::_client file read -url $url] eq $png}] \
            slice=[expr {[$::_client file read -url $url -offset 1 -length 3] eq [string range $png 1 3]}]
        set desc [$::_client file describe -url $url]
        lappend res describe=[join [list [dict get $desc downloaded] [dict get $desc encrypted] \
            [expr {[dict get $desc localpath] eq ""}]] ,]
        set dest [file join $::_upcache exported.png]
        lappend res export=[$::_client file export -url $url -to $dest] \
            exported=[expr {[up_readb $dest] eq $png}]
        set copy [$::_client file plain_copy -url $url]
        lappend res copy=[expr {$copy ne $full && [up_readb $copy] eq $png}]
        set res
    } -result {state=done enc=1 localpath=1 cb=1 ondisk=1 keyrow=1 read=1 slice=1 describe=1,1,1 export=ok exported=1 copy=1}

test file-download-plain-on-the-fly {a plain (non-OMEMO) download is plaintext on disk} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set url https://up.test.example.com/plain/doc.pdf
        set ev [land $url "just bytes"]
        set full [$::_client file AttachPath $url]
        list [dict get $ev -state] enc=[dict get $ev -encrypted] \
            localpath=[expr {[dict get $ev -localpath] eq $full}] \
            ondisk=[expr {[up_readb $full] eq "just bytes"}] \
            keyrow=[expr {[$::_client file AttachKeyRow [$::_client file UrlHash $url]] eq {}}]
    } -result {done enc=0 localpath=1 ondisk=1 keyrow=1}

proc keep_decrypted {v} { tacky setting set -key keep_attachments_decrypted -value $v }

# The at-rest walk runs in steps on the event loop (sweep.tcl SweepStep):
# let the clients' walks finish.
proc drain_sweeps {args} {
    for {set i 0} {$i < 10000} {incr i} {
        set busy 0
        foreach c $args { if {[$c file Sweeping]} { set busy 1 } }
        if {!$busy} return
        update
    }
    error "sweep did not finish"
}

test file-keep-decrypted-setting-is-off-by-default \
    {OMEMO files stay ciphertext unless keep_attachments_decrypted is 1} \
    {*}$file_env -body {
        set a [$::_client file OnTheFly]
        keep_decrypted 1
        set b [$::_client file OnTheFly]
        keep_decrypted 0
        set c [$::_client file OnTheFly]
        keep_decrypted ""
        list $a $b $c [$::_client file OnTheFly]
    } -result {1 0 1 1}

test file-download-aesgcm-keep-decrypted \
    {keeping decrypted, an OMEMO download is plaintext on disk with its path and no key row} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        keep_decrypted 1
        lassign [image_share] png ct url
        set ::_cb NONE
        set ev [land $url $ct [list apply {{p} {set ::_cb $p}}]]
        set full [$::_client file AttachPath $url]
        set hash [$::_client file UrlHash $url]
        set d [$::_client file describe -url $url]
        list state=[dict get $ev -state] enc=[dict get $ev -encrypted] \
            localpath=[expr {[dict get $ev -localpath] eq $full}] \
            cb=[expr {$::_cb eq $full}] \
            ondisk=[expr {[up_readb $full] eq $png}] \
            keyrow=[expr {[$::_client file AttachKeyRow $hash] eq {}}] \
            read=[expr {[$::_client file read -url $url] eq $png}] \
            describe=[dict get $d encrypted],[expr {[dict get $d localpath] eq $full}] \
            verified=[dict get $ev -verified]
    } -result {state=done enc=0 localpath=1 cb=1 ondisk=1 keyrow=1 read=1 describe=0,1 verified=1}

test file-keep-decrypted-tampered-download-is-refused \
    {keeping decrypted, an OMEMO download whose GCM tag fails is still refused and nothing kept} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        keep_decrypted 1
        lassign [image_share] png ct url
        binary scan $ct c* vals
        lset vals 20 [expr {([lindex $vals 20] ^ 0x01) & 0xff}]
        set ev [land $url [binary format c* $vals]]
        set full [$::_client file AttachPath $url]
        list [dict get $ev -state] [string match "decrypt:*" [dict get $ev -error]] \
            [file exists $full] [file exists $full.part]
    } -result {failed 1 0 0}

test file-p2p-land-follows-the-setting \
    {a JET file lands as ciphertext with its key row by default and as its plaintext keeping decrypted} \
    {*}$file_env -body {
        set res {}
        foreach v {"" 1} name {a.bin b.bin} {
            keep_decrypted $v
            set plain "direct bytes of $name"
            set key [string repeat k 32]; set iv [string repeat i 12]
            set part [file join $::_upcache $name.part]
            set fh [open $part wb]
            puts -nonewline $fh [::tacky::omemo::media_encrypt_with $key $iv $plain]
            close $fh
            set out [$::_client file p2p_land -part $part -name $name -key $key -iv $iv]
            set url [dict get $out url]
            set full [$::_client file AttachPath $url]
            lappend res [list enc=[dict get $out encrypted] \
                path=[expr {[dict get $out localpath] eq $full}] \
                plain=[expr {[up_readb $full] eq $plain}] \
                keyrow=[expr {[$::_client file AttachKeyRow [$::_client file UrlHash $url]] ne {}}] \
                read=[expr {[$::_client file read -url $url] eq $plain}]]
        }
        set res
    } -result {{enc=1 path=0 plain=0 keyrow=1 read=1} {enc=0 path=1 plain=1 keyrow=0 read=1}}

# The setting flips: a sweep brings every cached OMEMO file of the account
# in line, both ways. Turned on, every file with a key row is decrypted in
# place; turned off, the aesgcm ones are sealed again under their url's own
# key, so they become the share's ciphertext. A JET file has no key in its
# url and stays plaintext once decrypted.
test file-keep-decrypted-sweep-both-ways \
    {turning keep_attachments_decrypted on decrypts the cached OMEMO files and drops their key rows; turning it off seals them again} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [image_share] png ct url
        land $url $ct
        set full [$::_client file AttachPath $url]
        set hash [$::_client file UrlHash $url]
        $::_client message messagestore store [list [dict create timestamp 1 \
            chat_jid peer@test.example.com from_jid peer@test.example.com body "" \
            server_id "" own_id "" raw_xml "" \
            attachments [list [dict create url $url type image name pic.png size "" mime image/png]]]]
        set key [string repeat k 32]; set iv [string repeat i 12]
        set part [file join $::_upcache jet.bin.part]
        set fh [open $part wb]
        puts -nonewline $fh [::tacky::omemo::media_encrypt_with $key $iv "jet bytes"]
        close $fh
        set p2p [dict get [$::_client file p2p_land -part $part -name jet.bin -key $key -iv $iv] url]
        set p2pFull [$::_client file AttachPath $p2p]
        # Read once, so the read cache holds the plaintext of a sealed file.
        $::_client file read -url $url
        set store [$::_client store]
        set accId [$::_client account_id]
        set res [list sealed=[expr {[up_readb $full] eq $ct}]]

        keep_decrypted 1
        drain_sweeps $::_client
        lappend res plain=[expr {[up_readb $full] eq $png}] \
            keyrow=[expr {[$::_client file AttachKeyRow $hash] eq {}}] \
            p2p=[expr {[up_readb $p2pFull] eq "jet bytes"}] \
            flag=[expr {[$store module_get_text $accId file sealed] eq ""}]
        # A plain file now: a download resolves to its path, describe agrees.
        $::_client file download -url $url
        lappend res path=[expr {[dict get [af_last_event] -localpath] eq $full}] \
            describe=[dict get [$::_client file describe -url $url] encrypted] \
            read=[expr {[$::_client file read -url $url] eq $png}]

        keep_decrypted 0
        drain_sweeps $::_client
        set row [$::_client file AttachKeyRow $hash]
        lappend res resealed=[expr {[up_readb $full] eq $ct}] \
            urlkey=[expr {$row eq [lrange [aesgcm_parse $url] 1 2]}] \
            read=[expr {[$::_client file read -url $url] eq $png}] \
            describe=[dict get [$::_client file describe -url $url] encrypted] \
            p2p=[expr {[up_readb $p2pFull] eq "jet bytes"}] \
            flag=[$store module_get_text $accId file sealed]
        set res
    } -result {sealed=1 plain=1 keyrow=1 p2p=1 flag=1 path=1 describe=0 read=1 resealed=1 urlkey=1 read=1 describe=1 p2p=1 flag=1}

# file <Sweep> (since 1.2.0): where the walk stands, told after each step,
# the last time with done equal to total, so a host can show it.
proc af_sweep_events {} {
    set out {}
    foreach e $::_emitted {
        if {[lindex $e 0] eq "file" && [lindex $e 1] eq "<Sweep>"} { lappend out [lrange $e 2 end] }
    }
    return $out
}

proc af_sealed_share {} {
    lassign [image_share] png ct url
    land $url $ct
    $::_client message messagestore store [list [dict create timestamp 1 \
        chat_jid peer@test.example.com from_jid peer@test.example.com body "" \
        server_id "" own_id "" raw_xml "" \
        attachments [list [dict create url $url type image name pic.png size "" mime image/png]]]]
    list $png $ct $url
}

test file-sweep-tells-its-progress \
    {each walk tells file <Sweep> with its mode, the last time with done equal to total} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [af_sealed_share] png ct url
        set ::_emitted {}
        keep_decrypted 1
        drain_sweeps $::_client
        set un [lindex [af_sweep_events] end]
        set ::_emitted {}
        keep_decrypted 0
        drain_sweeps $::_client
        set se [lindex [af_sweep_events] end]
        list [dict get $un -mode] [expr {[dict get $un -done] == [dict get $un -total]}] [dict get $un -total] \
            [dict get $se -mode] [expr {[dict get $se -done] == [dict get $se -total]}] [dict get $se -total]
    } -result {unseal 1 1 seal 1 1}

test file-unseal-walk-cut-short-walks-again-at-the-next-start \
    {keeping decrypted, a client built while key rows are left (a walk a restart cut short) unseals them again} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [af_sealed_share] png ct url
        set full [$::_client file AttachPath $url]
        set hash [$::_client file UrlHash $url]
        keep_decrypted 1
        # The process gone before the walk's first step.
        $::_client file SweepCancel
        set res [list before=[expr {[up_readb $full] eq $ct}]]
        set ::_emitted {}
        # What the module's construction runs.
        $::_client file SealOnce
        drain_sweeps $::_client
        lappend res plain=[expr {[up_readb $full] eq $png}] \
            keyrow=[expr {[$::_client file AttachKeyRow $hash] eq {}}] \
            told=[dict get [lindex [af_sweep_events] end] -mode]
        # Nothing left: the next start walks nothing.
        set ::_emitted {}
        $::_client file SealOnce
        lappend res again=[$::_client file Sweeping] events=[llength [af_sweep_events]]
    } -result {before=1 plain=1 keyrow=1 told=unseal again=0 events=0}

test file-unseal-walk-drops-a-key-row-whose-file-is-gone \
    {unsealing, a key row with no cached file is dropped, so the next start has nothing to walk} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [af_sealed_share] png ct url
        set full [$::_client file AttachPath $url]
        set hash [$::_client file UrlHash $url]
        file delete -- $full
        keep_decrypted 1
        drain_sweeps $::_client
        list keyrow=[expr {[$::_client file AttachKeyRow $hash] eq {}}] \
            rows=[llength [[$::_client store] module_prefix [$::_client account_id] attachment_key]]
    } -result {keyrow=1 rows=0}

test file-keep-decrypted-straggler-is-unsealed-on-first-access \
    {keeping decrypted, a ciphertext OMEMO file the sweep missed is decrypted when it is first described} \
    {*}$file_env -body {
        # On first, so the sweep has nothing to find.
        keep_decrypted 1
        lassign [image_share] png ct url
        set full [$::_client file AttachPath $url]
        file mkdir [file dirname $full]
        set fh [open $full wb]; puts -nonewline $fh $ct; close $fh
        set hash [$::_client file UrlHash $url]
        lassign [aesgcm_parse $url] - iv key
        $::_client file StoreAttachKey $hash $iv $key
        set d [$::_client file describe -url $url]
        list enc=[dict get $d encrypted] path=[expr {[dict get $d localpath] eq $full}] \
            plain=[expr {[up_readb $full] eq $png}] \
            keyrow=[expr {[$::_client file AttachKeyRow $hash] eq {}}]
    } -result {enc=0 path=1 plain=1 keyrow=1}

test file-unseal-of-a-file-another-account-decrypted \
    {a file another account of the install already decrypted only loses this account's key row and reads as its plaintext} \
    {*}$file_env -body {
        lassign [image_share] png ct url
        set full [$::_client file AttachPath $url]
        file mkdir [file dirname $full]
        # The url's own key row, as SealOnce and downloads record it, over
        # the plaintext the other account's sweep left.
        set fh [open $full wb]; puts -nonewline $fh $png; close $fh
        set hash [$::_client file UrlHash $url]
        lassign [aesgcm_parse $url] - iv key
        $::_client file StoreAttachKey $hash $iv $key
        keep_decrypted 1
        set d [$::_client file describe -url $url]
        list enc=[dict get $d encrypted] plain=[expr {[up_readb $full] eq $png}] \
            keyrow=[expr {[$::_client file AttachKeyRow $hash] eq {}}] \
            read=[expr {[$::_client file read -url $url] eq $png}]
    } -result {enc=0 plain=1 keyrow=1 read=1}

# A corrupt or truncated ciphertext fails to decrypt just as a file another
# account already unsealed does, and used to be taken for that plaintext,
# keeping its verified record (the files audit, 8): the hashes the url's
# shares advertised judge it now, and with none it is no longer verified.
test file-unseal-does-not-take-a-corrupt-ciphertext-for-plaintext \
    {keeping decrypted, a sealed file that no longer decrypts is refused when it fails its advertised hash, and loses its verified record when there is none} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set res {}
        foreach name {hashed.png bare.png} {
            lassign [image_share $name] png ct url
            land $url $ct
            set full [$::_client file AttachPath $url]
            set hash [$::_client file UrlHash $url]
            if {$name eq "hashed.png"} {
                $::_client file ExpectHashes -url $url -hashes [list [list sha-256 \
                    [binary encode base64 [hash_digest sha-256 $png]]]] -from bob@example.com
            }
            set short [string range $ct 0 end-5]
            set fh [open $full wb]; puts -nonewline $fh $short; close $fh
            lappend res [$::_client file Verified $hash]
            keep_decrypted 1
            set r [catch {$::_client file describe -url $url} d]
            lappend res $r row=[expr {[$::_client file AttachKeyRow $hash] ne {}}] \
                [$::_client file Verified $hash] same=[expr {[up_readb $full] eq $short}]
            keep_decrypted ""
        }
        set res
    } -result {1 1 row=1 1 same=1 1 0 row=0 0 same=1}

# The keep-decrypted era left plaintext OMEMO files: the first client built
# for the account seals them all (SealOnce), under the url's own key, and
# records that it did; a later one does not walk the history again, and a
# file planted after is sealed on its first access instead (Settle).
proc plant_omemo_plaintext {url bytes} {
    set full [$::_client file AttachPath $url]
    file mkdir [file dirname $full]
    set fh [open $full wb]; puts -nonewline $fh $bytes; close $fh
    $::_client message messagestore store [list [dict create timestamp [clock microseconds] \
        chat_jid peer@test.example.com from_jid peer@test.example.com body "" \
        server_id "" own_id "" raw_xml "" \
        attachments [list [dict create url $url type image name [file tail $full] size "" mime image/png]]]]
    return $full
}
proc start_client {name} {
    tacky_client $name -store [$::_client store] \
        -host test.example.com -port 5222 -username user -password pass -resource res \
        -data-dir [$::_client cget -data-dir] -cache-dir [$::_client cget -cache-dir] \
        -owner [$::_client cget -owner]
}

test file-plaintext-omemo-files-are-sealed-once-at-start \
    {a client started over plaintext OMEMO files from before seals them to the share's ciphertext with key rows, read and describe unchanged; the next start does not rescan} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1 \
        -extra-cleanup {catch {::_c2 destroy}; catch {::_c3 destroy}}] -body {
        lassign [image_share] png ct url
        set full [plant_omemo_plaintext $url $png]
        set hash [$::_client file UrlHash $url]
        set plainUrl https://up.test.example.com/plain/old.png
        set plainFull [plant_omemo_plaintext $plainUrl "plain bytes"]
        # As a store from before the flag existed.
        set store [$::_client store]
        set accId [$::_client account_id]
        $store commit [list [::tacky::core::storage::op_module_delete $accId file sealed]]
        start_client ::_c2
        drain_sweeps ::_c2
        set res [list ondisk=[expr {[up_readb $full] eq $ct}] \
            keyrow=[expr {[::_c2 file AttachKeyRow $hash] ne {}}] \
            read=[expr {[::_c2 file read -url $url] eq $png}] \
            describe=[dict get [::_c2 file describe -url $url] encrypted] \
            plain=[expr {[up_readb $plainFull] eq "plain bytes"}] \
            flag=[$store module_get_text $accId file sealed]]
        ::_c2 destroy
        lassign [image_share later.png] png2 ct2 url2
        set full2 [plant_omemo_plaintext $url2 $png2]
        start_client ::_c3
        lappend res rescanned=[expr {[up_readb $full2] ne $png2}]
        lappend res settled=[dict get [::_c3 file describe -url $url2] encrypted] \
            ondisk2=[expr {[up_readb $full2] eq $ct2}] \
            read2=[expr {[::_c3 file read -url $url2] eq $png2}]
        ::_c3 destroy
        set res
    } -result {ondisk=1 keyrow=1 read=1 describe=1 plain=1 flag=1 rescanned=0 settled=1 ondisk2=1 read2=1}

# The walk used to run inside the client's constructor and inside the
# `setting set` that flipped the mode, every file at once: a large cache
# blocked the first start after an upgrade (the files audit, 6, and the wire
# audit, 6). It runs in steps on the event loop now; the flag is set only
# when a walk got through every file, so a client gone half way walks again
# on its next start.
test file-at-rest-walk-runs-on-the-event-loop \
    {a client's first start and a flip of keep_attachments_decrypted return before the files are walked, which then happens in steps; a walk cut short leaves the flag unset} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1 \
        -extra-cleanup {catch {::_c2 destroy}; catch {::_c3 destroy}}] -body {
        # The fixture's client walks the same account: its walk (of nothing)
        # would set the flag under ::_c2's.
        $::_client file SweepCancel
        set store [$::_client store]
        set accId [$::_client account_id]
        set shares {}
        for {set i 0} {$i < 9} {incr i} {
            lassign [image_share walk$i.png] png ct url
            lappend shares [plant_omemo_plaintext $url $png] $ct $url
        }
        $store commit [list [::tacky::core::storage::op_module_delete $accId file sealed]]
        set sealed {apply {{shares} {
            set n 0
            foreach {full ct url} $shares { if {[up_readb $full] eq $ct} { incr n } }
            return $n
        }}}
        start_client ::_c2
        set res [list started=[{*}$sealed $shares] busy=[::_c2 file Sweeping] \
            flag=[expr {[$store module_get_text $accId file sealed] eq ""}]]
        # One step's worth, then the client goes.
        set ::_stepped 0
        after idle {set ::_stepped 1}
        vwait ::_stepped
        set part [{*}$sealed $shares]
        lappend res partial=[expr {$part > 0 && $part < 9}]
        ::_c2 destroy
        lappend res flag=[expr {[$store module_get_text $accId file sealed] eq ""}]
        start_client ::_c3
        drain_sweeps ::_c3
        lappend res all=[{*}$sealed $shares] flag=[$store module_get_text $accId file sealed]
        ::_c3 destroy
        # The flip: `setting set` returns with the files as they were.
        keep_decrypted 1
        lappend res flipped=[{*}$sealed $shares] busy=[$::_client file Sweeping]
        drain_sweeps $::_client
        lappend res after=[{*}$sealed $shares]
        set res
    } -result {started=0 busy=1 flag=1 partial=1 flag=1 all=9 flag=1 flipped=9 busy=1 after=0}

# Files kept before alpha2 have no verified record, so every one showed
# verified=0 though an alpha1 keep-decrypted download had its GCM tag checked
# (the files audit, 7). The walk that seals them, or finds them sealed under
# the url's key, records them checked; a file recorded unchecked stays so.
test file-seal-records-old-files-verified \
    {sealing a plaintext OMEMO file from before the verified record, or finding one already the share's ciphertext, records it verified; one recorded unchecked stays unverified} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1 \
        -extra-cleanup {catch {::_c2 destroy}}] -body {
        $::_client file SweepCancel
        set store [$::_client store]
        set accId [$::_client account_id]
        lassign [image_share old.png] png ct url
        set full [plant_omemo_plaintext $url $png]
        lassign [image_share sealed.png] png2 ct2 url2
        set full2 [plant_omemo_plaintext $url2 $png2]
        set fh [open $full2 wb]; puts -nonewline $fh $ct2; close $fh
        lassign [image_share unchecked.png] png3 ct3 url3
        plant_omemo_plaintext $url3 $png3
        $::_client file RecordUnchecked [$::_client file UrlHash $url3]
        set before [list [$::_client file Verified [$::_client file UrlHash $url]]]
        $store commit [list [::tacky::core::storage::op_module_delete $accId file sealed]]
        start_client ::_c2
        drain_sweeps ::_c2
        lappend before {*}[lmap u [list $url $url2 $url3] {dict get [::_c2 file describe -url $u] verified}]
    } -result {0 1 1 0}

test file-start-keeping-decrypted-seals-nothing \
    {a client started while keep_attachments_decrypted is on leaves plaintext OMEMO files as they are and clears the sealed flag, so the next start with it off seals them} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1 \
        -extra-cleanup {catch {::_c2 destroy}; catch {::_c3 destroy}}] -body {
        lassign [image_share] png ct url
        set full [plant_omemo_plaintext $url $png]
        set hash [$::_client file UrlHash $url]
        set store [$::_client store]
        set accId [$::_client account_id]
        keep_decrypted 1
        $store commit [list [::tacky::core::storage::op_module_put_text $accId file sealed 1]]
        start_client ::_c2
        set res [list plain=[expr {[up_readb $full] eq $png}] \
            keyrow=[expr {[::_c2 file AttachKeyRow $hash] eq {}}] \
            flag=[expr {[$store module_get_text $accId file sealed] eq ""}]]
        ::_c2 destroy
        # Off again, written straight to the store so no client sweeps:
        # the next start seals.
        [tacky storage store] commit [list \
            [::tacky::core::storage::op_app_put setting keep_attachments_decrypted 0]]
        start_client ::_c3
        drain_sweeps ::_c3
        lappend res sealed=[expr {[up_readb $full] eq $ct}] \
            read=[expr {[::_c3 file read -url $url] eq $png}] \
            flag=[$store module_get_text $accId file sealed]
        ::_c3 destroy
        set res
    } -result {plain=1 keyrow=1 flag=1 sealed=1 read=1 flag=1}

test file-seal-keeps-a-file-already-sealed {a file already the share's ciphertext (another account of the install sealed it) only gets its key row, never a second layer} \
    {*}$file_env -body {
        lassign [image_share] png ct url
        set full [$::_client file AttachPath $url]
        file mkdir [file dirname $full]
        set fh [open $full wb]; puts -nonewline $fh $ct; close $fh
        set d [$::_client file describe -url $url]
        list enc=[dict get $d encrypted] same=[expr {[up_readb $full] eq $ct}] \
            read=[expr {[$::_client file read -url $url] eq $png}]
    } -result {enc=1 same=1 read=1}

# Two accounts of one install hold one cached file per url. A file one of
# them sealed under a key of its own (alpha1's on-the-fly seal, or storage
# encrypt before it took the url's key) does not open under the url's key,
# and the other account, with no row, used to take it for plaintext and put
# a second layer on it, so neither could read it (the files audit, MAJOR 1).
# It takes the first account's row instead; and when the first account
# unseals the file, the rows that were its own go from the other too.
test file-seal-adopts-a-row-another-account-sealed-under \
    {an account with no row for a file another account sealed under a key of its own takes that row, both read it, and keeping decrypted unseals it for both} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [image_share] png ct url
        set full [$::_client file AttachPath $url]
        set hash [$::_client file UrlHash $url]
        file mkdir [file dirname $full]
        set enc [::tacky::omemo::media_encrypt $png]
        set fh [open $full wb]; puts -nonewline $fh [dict get $enc ct]; close $fh
        $::_client file StoreAttachKey $hash [dict get $enc iv] [dict get $enc key]
        tacky account add -acc bob@test.example.com
        set b [tacky client bob@test.example.com]
        set d [$b file describe -url $url]
        set res [list enc=[dict get $d encrypted] \
            same=[expr {[up_readb $full] eq [dict get $enc ct]}] \
            bRead=[expr {![catch {$b file read -url $url} x] && $x eq $png}] \
            aRead=[expr {![catch {$::_client file read -url $url} x] && $x eq $png}] \
            adopted=[expr {[$b file AttachKeyRow $hash] eq [$::_client file AttachKeyRow $hash]}]]
        keep_decrypted 1
        drain_sweeps $::_client $b
        lappend res plain=[expr {[up_readb $full] eq $png}] \
            aRow=[expr {[$::_client file AttachKeyRow $hash] eq {}}] \
            bRow=[expr {[$b file AttachKeyRow $hash] eq {}}] \
            bRead=[expr {![catch {$b file read -url $url} x] && $x eq $png}]
        set res
    } -result {enc=1 same=1 bRead=1 aRead=1 adopted=1 plain=1 aRow=1 bRow=1 bRead=1}

test file-settle-seals-straggler {a plaintext OMEMO file from the keep-decrypted era is sealed on its first access} \
    {*}$file_env -body {
        set url "aesgcm://up.example/x/old.bin#[string repeat ab 12][string repeat cd 32]"
        set full [$::_client file AttachPath $url]
        file mkdir [file dirname $full]
        set fh [open $full wb]; puts -nonewline $fh "old plaintext"; close $fh
        set d [$::_client file describe -url $url]
        set hash [dict get $d hash]
        list enc=[dict get $d encrypted] changed=[expr {[up_readb $full] ne "old plaintext"}] \
            keyrow=[expr {[$::_client file AttachKeyRow $hash] ne {}}] \
            read=[expr {[$::_client file read -url $url] eq "old plaintext"}]
    } -result {enc=1 changed=1 keyrow=1 read=1}

# Older XEP-0454 senders put a 16-byte iv in the url: a plaintext file of
# such a share is sealed under it like any other, and a download of one lands
# and reads (tackyomemo's media_encrypt_with used to take a 12-byte iv only,
# so every access of the file failed "invalid argument").
test file-settle-seals-a-straggler-with-a-16-byte-iv \
    {a plaintext OMEMO file whose url carries a 16-byte iv is sealed under it on first access and reads back} \
    {*}$file_env -body {
        set url "aesgcm://up.example/x/old16.bin#[string repeat ab 16][string repeat cd 32]"
        set full [$::_client file AttachPath $url]
        file mkdir [file dirname $full]
        set fh [open $full wb]; puts -nonewline $fh "old plaintext"; close $fh
        set r [catch {$::_client file describe -url $url} d]
        lassign [aesgcm_parse $url] - iv key
        list $r [expr {$r ? $d : [dict get $d encrypted]}] \
            sealed=[expr {![catch {::tacky::omemo::media_decrypt $key $iv [up_readb $full]} p]
                && $p eq "old plaintext"}] \
            read=[expr {![catch {$::_client file read -url $url} b] && $b eq "old plaintext"}]
    } -result {0 1 sealed=1 read=1}

test file-download-with-a-16-byte-iv-lands \
    {an OMEMO download whose url carries a 16-byte iv lands, both at rest modes, and reads} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set res {}
        foreach v {"" 1} name {a16.png b16.png} {
            keep_decrypted $v
            set key [string repeat k 32]; set iv [string repeat i 16]
            set ct [::tacky::omemo::media_encrypt_with $key $iv $::png8]
            set url [aesgcm_url https://up.test.example.com/share/$name $iv $key]
            set ev [land $url $ct]
            lappend res [dict get $ev -state] [expr {[$::_client file read -url $url] eq $::png8}]
        }
        set res
    } -result {done 1 done 1}

test file-read-cache-and-uncache {read keeps one decrypt per file until uncache, which also drops the key row} \
    {*}$file_env -body {
        set url "aesgcm://up.example/x/cached.png#[string repeat ab 12][string repeat cd 32]"
        set full [$::_client file AttachPath $url]
        set png $::png8
        set enc [::tacky::omemo::media_encrypt $png]
        file mkdir [file dirname $full]
        set fh [open $full wb]; puts -nonewline $fh [dict get $enc ct]; close $fh
        set hash [$::_client file UrlHash $url]
        $::_client file StoreAttachKey $hash [dict get $enc iv] [dict get $enc key]
        set a [$::_client file read -url $url]
        set res [list read=[expr {$a eq $png}] \
            cached=[expr {[$::_client file read -url $url] eq $png && [llength [$::_client file ReadOrderList]] == 1}]]
        $::_client file uncache -url $url
        lappend res gone=[expr {![file exists $full]}] \
            keyrow=[expr {[$::_client file AttachKeyRow $hash] eq {}}] \
            cache=[llength [$::_client file ReadOrderList]]
        set res
    } -result {read=1 cached=1 gone=1 keyrow=1 cache=0}

test file-read-crosses-the-json-wire {tackyd-json carries the raw bytes of `file read` as one base64 string} \
    {*}$file_env -body {
        package require tacky::core::wire
        # 0.15.0-alpha1 on the desktop: no picture showed, every picture
        # request failed with "dict element in braces followed by ..." -- the
        # wire schema said the verb answers {bytes b64} while it answers
        # the bytes themselves, so the encoder read PNG data as a dict.
        set src [file join $::_upcache wire.png]
        set png $::png8
        set fh [open $src wb]; puts -nonewline $fh $png; close $fh
        set rj [::tacky::core::wire::jsonify convert file/read [$::_client file read -path $src]]
        list read=[expr {[binary decode base64 [::tacky::core::json::parse $rj]] eq $png}] \
            strings=[expr {[string index $rj 0] eq "\""}]
    } -result {read=1 strings=1}

test file-read-not-on-disk-errors {read of a source not on disk is an error, not empty bytes} \
    {*}$file_env -body {
        catch {$::_client file read -url https://up.example/nothing.png} err
        set err
    } -result {file is not on disk}

# --- cancel ---------------------------------------------------------------
#
# ::http::reset runs the request's -command callback before it returns, so only
# a request really on the wire pins down the reason a caller sees. These serve
# one over a loopback socket.

# `mode` is silent (accept and never answer, so the transfer stays active) or
# slow (headers claiming $clen bytes, then a trickle that never ends).
proc cx_start {mode {clen 0}} {
    set ::_cx_conns {}
    set ::_cx_afters {}
    set srv [socket -server [list cx_accept $mode $clen] -myaddr 127.0.0.1 0]
    return [list $srv [lindex [fconfigure $srv -sockname] 2]]
}

proc cx_accept {mode clen ch addr port} {
    lappend ::_cx_conns $ch
    fconfigure $ch -translation binary -blocking 0
    if {$mode eq "silent"} return
    lappend ::_cx_afters [after 10 [list cx_head $ch $clen]]
}

proc cx_head {ch clen} {
    catch {
        puts -nonewline $ch "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\n"
        puts -nonewline $ch "Content-Length: $clen\r\n\r\n"
        flush $ch
    }
    cx_body $ch
}

proc cx_body {ch} {
    if {[catch {puts -nonewline $ch [string repeat x 65536]; flush $ch}]} return
    lappend ::_cx_afters [after 20 [list cx_body $ch]]
}

proc cx_stop {srv} {
    foreach a $::_cx_afters { catch {after cancel $a} }
    foreach c $::_cx_conns { catch {close $c} }
    catch {close $srv}
}

# Run the event loop until the transfer reaches a terminal state.
proc cx_settle {} {
    for {set i 0} {$i < 300} {incr i} {
        if {[lindex [af_last] 0] in {done failed}} break
        after 10 {set ::_cx_tick 1}
        vwait ::_cx_tick
    }
    return [af_last]
}

test file-cancel-in-flight-download {cancelling a live download ends idle, not on the transport error} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [cx_start silent] srv port
        set url http://127.0.0.1:$port/slow.png
        set ::_cx_cb NONE
        $::_client file download -url $url \
            -command [list apply {{p} {set ::_cx_cb $p}}]
        set started [af_last]
        $::_client file cancel -url $url
        set full [$::_client file AttachPath $url]
        set res [list started=[lindex $started 0] [af_last] \
            cb=[expr {$::_cx_cb eq ""}] part=[file exists $full.part]]
        cx_stop $srv
        set res
    } -result {started=active {idle {}} cb=1 part=0}

test file-cancel-in-flight-upload {cancelling an upload stalled at discovery ends it idle} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set src [file join $::_upcache cancelme.bin]
        set f [open $src wb]
        puts -nonewline $f [string repeat z 4096]
        close $f
        set ::_cx_cb NONE
        $::_client file upload -id 9100000 -path $src \
            -command [list apply {{u} {set ::_cx_cb $u}}]
        $::_client file cancel -id 9100000
        list [af_last] cb=[expr {$::_cx_cb eq ""}]
    } -result {{idle {}} cb=1}

# A host's bridge that lost the bytes on the way (Android's file_put handed
# over an empty file) sent empty attachments without a word; a file of no
# bytes is refused with a clear error now, before any slot or row.
test file-empty-file-is-refused-for-sharing {file upload and message send_file refuse a file of no bytes, before a slot is asked or a row stored} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set src [file join $::_upcache empty.png]
        close [open $src wb]
        set ::_cx_cb NONE
        $::_client conn clear
        $::_client file upload -id 9100001 -path $src \
            -command [list apply {{u} {set ::_cx_cb $u}}]
        set res [list [af_last] cb=[expr {$::_cx_cb eq ""}]]
        $::_client omemo set_enabled -jid erin@example.com -value 0
        lappend res [catch {$::_client message send_file -chat erin@example.com -path $src} m] $m \
            rows=[up_ms count erin@example.com] written=[llength [$::_client conn get_written]]
    } -result {{failed {file is empty}} cb=1 1 {send_file: the file is empty: empty.png} rows=0 written=0}

# One transfer serves every caller that asked for the url, so cancelling has to
# resolve them all.
test file-cancel-coalesced-download {cancelling a shared download resolves every caller} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [cx_start silent] srv port
        set url http://127.0.0.1:$port/shared.png
        set ::_cx_first NONE
        set ::_cx_second NONE
        $::_client file download -url $url \
            -command [list apply {{p} {set ::_cx_first $p}}]
        $::_client file download -url $url \
            -command [list apply {{p} {set ::_cx_second $p}}]
        $::_client file cancel -url $url
        set res [list [af_last] first=[expr {$::_cx_first eq ""}] \
            second=[expr {$::_cx_second eq ""}]]
        cx_stop $srv
        set res
    } -result {{idle {}} first=1 second=1}

# A host's download answers once: the path, or an error. A failure or a
# cancel is the error (-onerror), never "" to -command; without -onerror, as
# our own callers ask, "" is still the answer.
test file-download-failure-reaches-onerror {a download that fails answers -onerror with the reason, and -command never} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set src [file join $::_upcache elsewhere-too.png]
        set ::_dl {}
        $::_client file download -url $src \
            -command [list apply {{p} {lappend ::_dl ok $p}}] \
            -onerror [list apply {{e} {lappend ::_dl err $e}}]
        list [af_last] $::_dl
    } -result {{failed {unsupported url scheme}} {err {unsupported url scheme}}}

test file-download-cancel-reaches-onerror {cancelling a shared download answers each caller's -onerror with cancelled, and a caller without one hears ""} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [cx_start silent] srv port
        set url http://127.0.0.1:$port/shared-err.png
        set ::_dl {}
        $::_client file download -url $url \
            -command [list apply {{p} {lappend ::_dl first-ok $p}}] \
            -onerror [list apply {{e} {lappend ::_dl first-err $e}}]
        $::_client file download -url $url \
            -command [list apply {{p} {lappend ::_dl second-ok $p}}]
        $::_client file cancel -url $url
        set res [list [af_last] $::_dl]
        cx_stop $srv
        set res
    } -result {{idle {}} {first-err cancelled second-ok {}}}

test file-download-held-back-answers-empty {an automatic download the policy holds back answers "" to -command, not an error} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        af_policy contacts
        set ::_dl {}
        $::_client file download -url https://h/held.png -auto 1 \
            -from stranger@elsewhere.example \
            -command [list apply {{p} {lappend ::_dl ok $p}}] \
            -onerror [list apply {{e} {lappend ::_dl err $e}}]
        list [af_last] $::_dl
    } -result {{idle {}} {ok {}}}

test file-cancel-unknown-transfer {cancelling something that isn't running does nothing} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        $::_client file cancel -id 4242
        $::_client file cancel -url https://h/never-started.png
        af_last
    } -result {}

# The size cap aborts the same way cancel does, so its state has to survive
# the http callback too.
test file-autofetch-max-live-request {an over-cap fetch on the wire ends idle, not failed} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        af_policy anyone
        tacky setting set -key attachment_autofetch_max -value 4096
        lassign [cx_start slow 100000000] srv port
        set url http://127.0.0.1:$port/big.png
        $::_client file download -url $url -auto 1 \
            -from friend@test.example.com
        set res [cx_settle]
        set full [$::_client file AttachPath $url]
        lappend res part=[file exists $full.part] onDisk=[file exists $full]
        cx_stop $srv
        set res
    } -result {idle {} part=0 onDisk=0}

proc up_last_url {} {
    set out ""
    foreach e $::_emitted {
        if {[lindex $e 0] ne "file" || [lindex $e 1] ne "<Update>"} continue
        set out [dict get [lrange $e 2 end] -url]
    }
    return $out
}

# The hole the url/path split closes: a peer's url that happens to name a
# readable local file used to be served off disk and rendered inline.
test file-download-url-is-never-a-path {a local file named by -url is refused, not served} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set src [file join $::_upcache elsewhere.png]
        set f [open $src wb]
        puts -nonewline $f $::png8
        close $f
        set ::_local NONE
        $::_client file download -url $src \
            -command [list apply {{p} {set ::_local $p}}]
        list [af_last] local=$::_local
    } -result {{failed {unsupported url scheme}} local=}

test file-download-malformed-aesgcm-fails-the-transfer {a download of an aesgcm url whose fragment is not hex fails the transfer, no error to the host} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set ::_mal NONE
        set url "aesgcm://up.test.example.com/x/pic.png#[string repeat zz 44]"
        set r [catch {$::_client file download -url $url \
            -command [list apply {{p} {set ::_mal $p}}]} err]
        list $r [af_last] local=$::_mal
    } -result {0 {failed {malformed aesgcm url}} local=}

# The GUI matches an update to the attachment that asked for it, so a path-only
# transfer has to come back under the path.
test file-download-path-gone-no-url {a -path whose file is gone fails under its own name} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set gone [file join $::_upcache never-written.png]
        $::_client file download -path $gone
        list [af_last] echoed=[expr {[up_last_url] eq $gone}]
    } -result {{failed {file not readable}} echoed=1}

# A send carries both, and the file is only the better source while it lasts.
test file-download-path-gone-falls-back-to-url {a send whose local file is gone fetches its url} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [cx_start serve] srv port
        set url http://127.0.0.1:$port/mine.png
        $::_client file download -url $url \
            -path [file join $::_upcache never-written.png]
        set res [cx_settle]
        lappend res onDisk=[file exists [$::_client file AttachPath $url]]
        cx_stop $srv
        set res
    } -result {done {} onDisk=1}

# --- the client going (tacky_client shutdown) -------------------------------

test file-shutdown-fails-upload-row {a share still uploading when the client goes is marked failed, while the message module is still there to hear it} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set tmp [file join $::_upcache row.bin]
        set f [open $tmp w]; puts -nonewline $f "data"; close $f
        # Upload stalls at discovery (the mock server never answers the probe).
        tacky message send_file -acc $acc -chat bob@example.com -path $tmp
        set m [lindex [dict get \
            [$::_client message messagestore get latest bob@example.com] messages] 0]
        $::_client shutdown "account disabled"
        set status ""
        foreach e $::_emitted {
            if {[lrange $e 0 1] eq {message <Status>}} {
                set status [dict get [lrange $e 2 end] -server_status]
            }
        }
        list [af_last] $status [up_status bob@example.com [dict get $m timestamp]]
    } -result {{failed {account disabled}} failed failed}

test file-shutdown-fails-download {a download waiting when the client goes fails with the reason, and nothing of it is left in flight} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set ::_dl_err NONE
        set id [$::_client file NewTransfer download http://127.0.0.1:9/going.png]
        $::_client file AddWaiter $id {} [list apply {{e} {set ::_dl_err $e}}]
        $::_client shutdown "account disabled"
        # Its id is free again: a live transfer's would be refused.
        list [af_last] $::_dl_err \
            [expr {[$::_client file NewTransfer download http://127.0.0.1:9/again.png $id] eq $id}]
    } -result {{failed {account disabled}} {account disabled} 1}

file delete -force -- $::_upcache

# --- slots for a host that uploads its own bytes ---------------------------
#
# `file slot` is the XMPP half of `upload` on its own, for a client whose HTTP
# is better than any we could carry to it -- a browser's, in practice. These
# tests are that half end to end: the same disco and the same IQ, answered as
# a dict rather than by a PUT.

proc slot_resolve_service {{max 0}} {
    $::_client file DiscoverService [list apply {{s} {}}]
    set info [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info {
            j feature -var urn:xmpp:http:upload:0
        }
    }]
    if {$max > 0} {
        set info [j iq -type result {
            j query -ns http://jabber.org/protocol/disco#info {
                j feature -var urn:xmpp:http:upload:0
                j x -ns jabber:x:data -type result {
                    j field -var FORM_TYPE -type hidden { j value -body urn:xmpp:http:upload:0 }
                    j field -var max-file-size { j value -body $max }
                }
            }
        }]
    }
    $::_client file OnDiscoInfo upload.test.example.com {} $info
}

# Answer the slot IQ the way the server would: fed in through the connection,
# addressed to the id that was asked with. Not by calling the parse method --
# the whole chain from `iq request` down to the caller's -command is what these
# tests are about, and `message upload_slot` adds a key on the way back.
proc slot_answer {} {
    set id [xsearch [lindex [$::_client conn get_written] end] -get @id]
    $::_client conn feed [j iq -type result -id $id \
        -from upload.test.example.com {
            j slot -ns urn:xmpp:http:upload:0 {
                j put -url "https://up.example/PUT/pic.png" {
                    j header -name Authorization -body "Bearer xyz"
                }
                j get -url "https://dl.example/GET/pic.png"
            }
        }]
}

test file-slot-answers-a-dict {slot discovers, asks and answers put/get/headers} \
    {*}$file_env -body {
    slot_resolve_service 5242880
    set ::_got NONE
    $::_client file slot -name pic.png -size 2048 -mime image/png \
        -command [list apply {{d} {set ::_got $d}}]
    set req [xsearch [lindex [$::_client conn get_written] end] \
        request -ns urn:xmpp:http:upload:0 -get node]
    set asked [list [xsearch $req -get @filename] [xsearch $req -get @size] \
        [xsearch $req -get @content-type]]
    slot_answer
    list $asked [dict get $::_got put_url] [dict get $::_got get_url] \
         [dict get $::_got headers] [dict get $::_got max_file_size]
} -result [list {pic.png 2048 image/png} https://up.example/PUT/pic.png \
    https://dl.example/GET/pic.png {Authorization {Bearer xyz}} 5242880]

test file-slot-is-an-object-on-the-wire {a host gets the slot as an object, its headers a list and its limit a number: through 1.5.0-rc1 it was one string} \
    {*}$file_env -body {
    slot_resolve_service 5242880
    set ::_got NONE
    $::_client file slot -name pic.png -size 2048 -mime image/png \
        -command [list apply {{d} {set ::_got $d}}]
    slot_answer
    set json [::tacky::core::wire::jsonify convert file/slot $::_got string]
    list [regexp {"headers":\["Authorization","Bearer xyz"\]} $json] [regexp {"max_file_size":5242880[,\}]} $json] \
        [dict keys [::tacky::core::json::parse $json]]
} -result {1 1 {put_url get_url headers max_file_size content_type}}

# The mime is the caller's to leave out; a browser has one from the File but a
# `File` picked out of a paste often does not.
test file-slot-guesses-mime {a slot with no -mime takes one from the name} \
    {*}$file_env -body {
    slot_resolve_service
    $::_client file slot -name doc.pdf -size 10 \
        -command [list apply {{d} {}}]
    xsearch [xsearch [lindex [$::_client conn get_written] end] \
        request -ns urn:xmpp:http:upload:0 -get node] -get @content-type
} -result application/pdf

test file-slot-without-a-service-errors {no upload component reaches -onerror} \
    {*}$file_env -body {
    $::_client file DiscoverService [list apply {{s} {}}]
    $::_client file OnDiscoItems [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#items {}
    }]
    # The domain itself, probed first, has no upload feature either.
    $::_client file OnDiscoInfo test.example.com {} [j iq -type result {
        j query -ns http://jabber.org/protocol/disco#info { j identity -category server -type im }
    }]
    set ::_why NONE
    $::_client file slot -name a.png -size 10 \
        -command [list apply {{d} {set ::_why WRONG}}] \
        -onerror [list apply {{w} {set ::_why $w}}]
    set ::_why
} -result {no upload service advertised by server}

# Refused here rather than on the PUT: the server would reject it too, but
# only after the caller had sent every byte.
test file-slot-over-the-limit-errors {a file past max-file-size never asks} \
    {*}$file_env -body {
    slot_resolve_service 1024
    $::_client conn clear
    set ::_why NONE
    $::_client file slot -name big.bin -size 2048 \
        -command [list apply {{d} {set ::_why WRONG}}] \
        -onerror [list apply {{w} {set ::_why $w}}]
    list $::_why [llength [$::_client conn get_written]]
} -result {{file exceeds server limit (2048 > 1024)} 0}

test file-slot-refusal-reaches-the-host {a slot the service refuses reaches the caller's -onerror with the condition and the limit} \
    {*}$file_env -body {
    slot_resolve_service
    set ::_why NONE
    $::_client file slot -name big.bin -size 30000 \
        -command [list apply {{d} {set ::_why WRONG}}] \
        -onerror [list apply {{w} {set ::_why $w}}]
    set id [xsearch [lindex [$::_client conn get_written] end] -get @id]
    $::_client conn feed [j iq -type error -id $id -from upload.test.example.com {
        j error -type modify {
            j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j file-too-large -ns urn:xmpp:http:upload:0 { j max-file-size -body 20000 }
        }
    }]
    set ::_why
} -result {slot refused: file-too-large max-file-size=20000}

test file-slot-needs-a-name {a slot with no filename is refused} {*}$file_env -body {
    set ::_why NONE
    $::_client file slot -size 10 -onerror [list apply {{w} {set ::_why $w}}]
    set ::_why
} -result {a slot needs a filename}

# XEP-0363 has no slot for nothing; `upload` refuses an empty file and so
# does this door onto it, before anything goes out.
test file-slot-empty-is-refused {a slot for 0 bytes is refused before any <request/>} \
    {*}$file_env -body {
    slot_resolve_service
    $::_client conn clear
    set ::_why NONE
    $::_client file slot -name e.txt -size 0 \
        -command [list apply {{d} {set ::_why WRONG}}] \
        -onerror [list apply {{w} {set ::_why $w}}]
    list $::_why [llength [$::_client conn get_written]]
} -result {{file is empty} 0}

# --- message upload_slot ----------------------------------------------------

test message-uploadslot-plaintext {with file_never_plain 0 a plaintext chat asks for the file's own size and type} \
    {*}$file_env -body {
    slot_resolve_service
    $::_client omemo set_enabled -jid bob@example.com -value 0
    tacky setting set -key file_never_plain -value 0
    try {
        $::_client conn clear
        set ::_got NONE
        $::_client message upload_slot -chat bob@example.com -name pic.png -size 2048 \
            -command [list apply {{d} {set ::_got $d}}]
        set req [xsearch [lindex [$::_client conn get_written] end] \
            request -ns urn:xmpp:http:upload:0 -get node]
        slot_answer
    } finally {
        tacky setting set -key file_never_plain -value ""
    }
    list [xsearch $req -get @filename] [xsearch $req -get @size] \
         [xsearch $req -get @content-type] [dict get $::_got encrypt] \
         [dict get $::_got content_type]
} -result {pic.png 2048 image/png 0 image/png}

# file_never_plain (1.2.9 to 1.4.0-rc4: a plaintext chat's host encrypted
# into the slot too) is no longer read: at 1 the slot is the file's own.
test message-uploadslot-plaintext-never-plain {with file_never_plain 1 (no longer read since 1.4.0) a plaintext chat's slot is the file's own and says no encrypt, as its message goes in the clear} \
    {*}$file_env -body {
    slot_resolve_service
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client conn clear
    set ::_got NONE
    tacky setting set -key file_never_plain -value 1
    try {
        $::_client message upload_slot -chat bob@example.com -name pic.png -size 2048 \
            -command [list apply {{d} {set ::_got $d}}]
    } finally {
        tacky setting set -key file_never_plain -value ""
    }
    set req [xsearch [lindex [$::_client conn get_written] end] \
        request -ns urn:xmpp:http:upload:0 -get node]
    slot_answer
    list [xsearch $req -get @size] [xsearch $req -get @content-type] \
         [xsearch $req -get @filename] \
         [dict get $::_got encrypt] [dict get $::_got content_type]
} -result {2048 image/png pic.png 0 image/png}

# XEP-0454 is AES-256-GCM and the tag rides with the ciphertext, so what goes
# up is 16 bytes longer than the file. The server enforces the size it was
# told against the body it receives, so it has to be told that one. Since
# 1.3.0 neither the name nor the type is the file's: a random name with no
# extension and application/octet-stream, which the host's PUT states
# (`content_type`).
test message-uploadslot-omemo {an OMEMO chat asks for the ciphertext's size under a random name and says so: a chat some device reads under OMEMO 0.3 (or whose lists are not all in) keeps the file's extension and type; OMEMO 2 alone hides both, application/octet-stream} -constraints omemoBuilt \
    {*}$file_env -body {
    slot_resolve_service
    $::_client omemo set_enabled -jid bob@example.com -value 1
    set out {}
    foreach alone {0 1} {
        mock_rename ::tacky_omemo EnvelopeAlone EnvelopeAlone.real
        mock_proc ::tacky_omemo EnvelopeAlone {chatJid} [list return $alone]
        try {
            $::_client conn clear
            set ::_got NONE
            $::_client message upload_slot -chat bob@example.com -name Pic.PNG -size 2048 \
                -command [list apply {{d} {set ::_got $d}}]
            set req [xsearch [lindex [$::_client conn get_written] end] \
                request -ns urn:xmpp:http:upload:0 -get node]
            slot_answer
        } finally {
            mock_rename ::tacky_omemo EnvelopeAlone {}
            mock_rename ::tacky_omemo EnvelopeAlone.real EnvelopeAlone
        }
        set fn [xsearch $req -get @filename]
        lappend out [expr {[regexp {^[0-9a-f]{16}\.png$} $fn] ? "hex.png"
                : [regexp {^[0-9a-f]{16}$} $fn] ? "hex" : $fn}] [xsearch $req -get @size] \
            [xsearch $req -get @content-type] [dict get $::_got encrypt] \
            [dict get $::_got content_type]
    }
    set out
} -result {hex.png 2064 image/png 1 image/png hex 2064 application/octet-stream 1 application/octet-stream}

# The tag would make an empty file 16 bytes, a size a service grants.
test message-uploadslot-empty-is-refused {an empty file is refused before the tag is added and before any <request/>, plaintext or OMEMO} \
    {*}$file_env -body {
    slot_resolve_service
    set out {}
    foreach enc {0 1} {
        $::_client omemo set_enabled -jid bob@example.com -value $enc
        $::_client conn clear
        set ::_why NONE
        $::_client message upload_slot -chat bob@example.com -name e.txt -size 0 \
            -command [list apply {{d} {set ::_why WRONG}}] \
            -onerror [list apply {{w} {set ::_why $w}}]
        lappend out $::_why [llength [$::_client conn get_written]]
    }
    set out
} -result {{file is empty} 0 {file is empty} 0}

# A chat at a gateway the account is registered with whose own service
# takes uploads (since 1.2.11): the gateway's slot, of the file's own size,
# and no encryption; an OMEMO chat there
# keeps to the account's own service, encrypted.
# The gateway's domain is asked first whether it is one: answered with
# the gateway identity (a gateway's answer), when that is the last iq out.
proc slot_gw_answer_domain {{category gateway}} {
    set iq [lindex [$::_client conn get_written] end]
    if {[xsearch $iq -get @to] ne "tg.example.org"} return
    $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from tg.example.org [format {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category %s -type sms
        }
    } $category]]
}

proc slot_gw_answer_info {} {
    slot_gw_answer_domain
    set iq [lindex [$::_client conn get_written] end]
    $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from 42@tg.example.org {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category account -type registered
            j feature -var urn:xmpp:http:upload:0
        }
    }]
    return [xsearch $iq -get @to]
}

test message-uploadslot-at-a-gateway-is-the-gateways-and-plain \
    {a plaintext chat with a user behind a registered gateway whose JID lists uploads asks that JID for a slot of the file's size and says encrypt 0} \
    {*}$file_env -body {
    slot_resolve_service
    $::_client roster StoreItem [j item -jid tg.example.org -subscription both]
    $::_client omemo set_enabled -jid 42@tg.example.org -value 0
    $::_client conn clear
    set ::_got NONE
    $::_client message upload_slot -chat 42@tg.example.org -name pic.png -size 2048 \
        -command [list apply {{d} {set ::_got $d}}]
    set asked [slot_gw_answer_info]
    set req [lindex [$::_client conn get_written] end]
    $::_client conn feed [j iq -type result -id [xsearch $req -get @id] -from 42@tg.example.org {
        j slot -ns urn:xmpp:http:upload:0 {
            j put -url "https://up.example.org/tg/u/pic.png"
            j get -url "https://dl.example/GET/pic.png"
        }
    }]
    list $asked [xsearch $req -get @to] [xsearch $req request -get @size] \
        [dict get $::_got encrypt] [dict get $::_got get_url]
} -result {42@tg.example.org 42@tg.example.org 2048 0 https://dl.example/GET/pic.png}

# A1-L17 of the tackygram 0.5 audit: a host PUTs a gateway's slot itself,
# with no public-only rule, so a slot whose PUT host is neither the
# gateway's (its domain, the one above it) nor the server's is not handed
# over: the account's own service instead.
test message-uploadslot-gateway-slot-on-a-foreign-host-is-ours \
    {a gateway's slot whose PUT goes to a host of neither the gateway nor the server leaves upload_slot to the account's own service} \
    {*}$file_env -body {
    slot_resolve_service
    $::_client roster StoreItem [j item -jid tg.example.org -subscription both]
    $::_client omemo set_enabled -jid 42@tg.example.org -value 0
    set out {}
    foreach put {https://intranet.corp/upload https://10.0.0.5/put https://tg.example.org.evil.net/x} {
        $::_client conn clear
        set ::_got NONE
        $::_client message upload_slot -chat 42@tg.example.org -name pic.png -size 2048 \
            -command [list apply {{d} {set ::_got $d}}]
        slot_gw_answer_info
        set iq [lindex [$::_client conn get_written] end]
        $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from 42@tg.example.org {
            j slot -ns urn:xmpp:http:upload:0 {
                j put -url $put
                j get -url "https://dl.example/GET/pic.png"
            }
        }]
        set req [lindex [$::_client conn get_written] end]
        slot_answer
        lappend out [xsearch $req -get @to] [dict get $::_got encrypt]
    }
    set out
} -result {upload.test.example.com 0 upload.test.example.com 0 upload.test.example.com 0}

test message-uploadslot-at-a-gateway-in-omemo-is-ours-and-encrypted \
    {an OMEMO chat at a gateway asks the account's own service for the ciphertext's slot, the gateway not asked} \
    -constraints omemoBuilt {*}$file_env -body {
    slot_resolve_service
    $::_client roster StoreItem [j item -jid tg.example.org -subscription both]
    $::_client omemo set_enabled -jid 42@tg.example.org -value 1
    $::_client conn clear
    set ::_got NONE
    $::_client message upload_slot -chat 42@tg.example.org -name pic.png -size 2048 \
        -command [list apply {{d} {set ::_got $d}}]
    set req [lindex [$::_client conn get_written] end]
    slot_answer
    list [llength [$::_client conn get_written]] [xsearch $req -get @to] \
        [xsearch $req request -get @size] [dict get $::_got encrypt]
} -result {1 upload.test.example.com 2064 1}

test message-uploadslot-gateway-without-uploads-is-ours \
    {a gateway user whose JID lists no uploads leaves the slot to the account's own service, in the clear as the chat's message goes} \
    {*}$file_env -body {
    slot_resolve_service
    $::_client roster StoreItem [j item -jid tg.example.org -subscription both]
    $::_client omemo set_enabled -jid 42@tg.example.org -value 0
    $::_client conn clear
    set ::_got NONE
    $::_client message upload_slot -chat 42@tg.example.org -name pic.png -size 2048 \
        -command [list apply {{d} {set ::_got $d}}]
    slot_gw_answer_domain
    set iq [lindex [$::_client conn get_written] end]
    $::_client conn feed [j iq -type result -id [xsearch $iq -get @id] -from 42@tg.example.org {
        j query -ns http://jabber.org/protocol/disco#info {
            j identity -category account -type registered
        }
    }]
    set req [lindex [$::_client conn get_written] end]
    slot_answer
    list [xsearch $req -get @to] [xsearch $req request -get @size] [dict get $::_got encrypt]
} -result {upload.test.example.com 2048 0}

test message-uploadslot-gateway-refusing-is-ours \
    {a gateway that refuses the slot leaves it to the account's own service; over the gateway's limit is said as it is} \
    {*}$file_env -body {
    slot_resolve_service
    $::_client roster StoreItem [j item -jid tg.example.org -subscription both]
    $::_client omemo set_enabled -jid 42@tg.example.org -value 0
    $::_client conn clear
    set ::_got NONE
    $::_client message upload_slot -chat 42@tg.example.org -name pic.png -size 2048 \
        -command [list apply {{d} {set ::_got $d}}]
    slot_gw_answer_info
    set iq [lindex [$::_client conn get_written] end]
    $::_client conn feed [j iq -type error -id [xsearch $iq -get @id] -from 42@tg.example.org {
        j error -type auth { j forbidden -ns urn:ietf:params:xml:ns:xmpp-stanzas }
    }]
    set req [lindex [$::_client conn get_written] end]
    slot_answer
    set first [list [xsearch $req -get @to] [dict get $::_got encrypt]]
    # The gateway's answer is the session's: asked once.
    $::_client conn clear
    set ::_why NONE
    $::_client file SlotAt tg.example.org 100 big.png 4096 "" \
        [list apply {{d} {set ::_why WRONG}}] [list apply {{w} {set ::_why $w}}] gateway
    list $first $::_why [llength [$::_client conn get_written]]
} -result {{upload.test.example.com 0} {file exceeds gateway limit (4096 > 100)} 0}

# R1-24 of the gateway review: the gateway's own <file-too-large/>
# is the host's error, the own service not asked: the file would bounce
# at the gateway.
test message-uploadslot-gateway-file-too-large-is-the-end \
    {a gateway refusing upload_slot's slot as file-too-large fails it with the gateway's limit, no slot of the own service asked} \
    {*}$file_env -body {
    slot_resolve_service
    $::_client roster StoreItem [j item -jid tg.example.org -subscription both]
    $::_client omemo set_enabled -jid 42@tg.example.org -value 0
    $::_client conn clear
    set ::_why NONE
    $::_client message upload_slot -chat 42@tg.example.org -name pic.png -size 2048 \
        -command [list apply {{d} {set ::_why WRONG}}] \
        -onerror [list apply {{w} {set ::_why $w}}]
    slot_gw_answer_info
    set iq [lindex [$::_client conn get_written] end]
    $::_client conn feed [j iq -type error -id [xsearch $iq -get @id] -from 42@tg.example.org {
        j error -type modify {
            j not-acceptable -ns urn:ietf:params:xml:ns:xmpp-stanzas
            j file-too-large -ns urn:xmpp:http:upload:0 { j max-file-size -body 1000 }
        }
    }]
    list $::_why [expr {[lindex [$::_client conn get_written] end] eq $iq}]
} -result {{file exceeds gateway limit (2048 > 1000)} 1}

# M-11 of the tackygram 0.5 audit: a host that PUT into the gateway's slot
# itself and failed asks again with -own 1: the account's own service,
# encrypted as the chat's rules say, the gateway not asked.
test message-uploadslot-own-at-a-gateway-is-ours \
    {upload_slot -own 1 for a plaintext chat at a gateway asks the account's own service, in the clear, the gateway never asked} \
    {*}$file_env -body {
    slot_resolve_service
    $::_client roster StoreItem [j item -jid tg.example.org -subscription both]
    $::_client omemo set_enabled -jid 42@tg.example.org -value 0
    $::_client conn clear
    set ::_got NONE
    $::_client message upload_slot -chat 42@tg.example.org -name pic.png -size 2048 -own 1 \
        -command [list apply {{d} {set ::_got $d}}]
    set req [lindex [$::_client conn get_written] end]
    slot_answer
    list [llength [$::_client conn get_written]] [xsearch $req -get @to] \
        [xsearch $req request -get @size] [dict get $::_got encrypt]
} -result {1 upload.test.example.com 2048 0}

# --- send_file with the bytes already up ------------------------------------

test message-sendfile-url-sends-the-share {a finished upload becomes the same OOB share} \
    {*}$file_env -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client conn clear
    $::_client message send_file -chat bob@example.com \
        -url https://dl.example/GET/pic.png -name pic.png -size 2048 -mime image/png
    set stanza [lindex [$::_client conn get_written] end]
    set oob [lindex [xsearch $stanza x -ns jabber:x:oob] 0]
    list [xsearch $stanza body -get body] [xsearch $oob url -gather body]
} -result {https://dl.example/GET/pic.png https://dl.example/GET/pic.png}

# The row is the row a local upload leaves behind, minus the path we never had.
test message-sendfile-url-stores-the-row {the stored row carries the name, size and type} \
    {*}$file_env -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client message send_file -chat carol@example.com \
        -url https://dl.example/GET/pic.png -name pic.png -size 2048 -mime image/png
    set row [lindex [up_ms get ids carol@example.com \
        [list [up_ms maxTimestamp carol@example.com]]] 0]
    set att [lindex [dict get $row content attachments] 0]
    list [dict get $row server_status] [dict get $att url] [dict get $att path] \
         [dict get $att name] [dict get $att size] [dict get $att type]
} -result {pending https://dl.example/GET/pic.png {} pic.png 2048 image}

# Everything the caller left out is read off the url, which is the same reading
# an incoming share gets -- and is what this row becomes to the recipient.
test message-sendfile-url-infers-from-the-url {name, mime and kind fall back to the url} \
    {*}$file_env -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client message send_file -chat dave@example.com \
        -url https://dl.example/GET/report.pdf
    set row [lindex [up_ms get ids dave@example.com \
        [list [up_ms maxTimestamp dave@example.com]]] 0]
    set att [lindex [dict get $row content attachments] 0]
    list [dict get $att name] [dict get $att mime] [dict get $att type]
} -result {report.pdf application/pdf file}

# --- XEP-0385 SIMS + XEP-0264 thumbnails ----------------------------------
#
# The one kind of thumbnail Tacky handles: one that arrives in the stanza,
# so a picture draws with no HTTP request at all. That is what makes it worth
# a whole envelope -- the autofetch policy stops meaning a grey box for anyone
# outside the roster, and rendering a message tells the sender's chosen host
# nothing.

# A one-pixel WebP is not needed: nothing here decodes, and the checks are
# about which bytes travel where.
set thumb_b64 /9j/4AAQSkZJRgABAQAA
set thumb_uri "data:image/jpeg;base64,$thumb_b64"

proc sims_message {args} {
    array set o {-uri https://dl.example/GET/pic.png -name pic.png \
        -mime image/png -size 20480 -thumb "" -tmime image/jpeg \
        -cid "" -width 160 -height 90 -bob 1}
    array set o $args
    set cid $o(-cid)
    if {$cid eq "" && $o(-thumb) ne ""} {
        set cid [::tacky::bob::cid [binary decode base64 $o(-thumb)]]
    }
    j message -from bob@example.com {
        j body -body $o(-uri)
        j x -ns jabber:x:oob { j url -body $o(-uri) }
        j reference -ns urn:xmpp:reference:0 -type data {
            j media-sharing -ns urn:xmpp:sims:1 {
                j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                    if {$o(-mime) ne ""} { j media-type -body $o(-mime) }
                    if {$o(-name) ne ""} { j name -body $o(-name) }
                    if {$o(-size) ne ""} { j size -body $o(-size) }
                    if {$cid ne ""} {
                        j thumbnail -ns urn:xmpp:thumbs:1 -uri "cid:$cid" \
                            -media-type $o(-tmime) \
                            -width $o(-width) -height $o(-height)
                    }
                }
                j sources {
                    j reference -ns urn:xmpp:reference:0 -type data -uri $o(-uri)
                }
            }
        }
        if {$cid ne "" && $o(-bob) && $o(-thumb) ne ""} {
            j data -ns urn:xmpp:bob -cid $cid -type $o(-tmime) -body $o(-thumb)
        }
    }
}

test sims-extract {a SIMS share yields the url, name, size and media type} -body {
    set a [lindex [ExtractAttachments [sims_message] ""] 0]
    list [dict get $a url] [dict get $a name] [dict get $a size] \
         [dict get $a mime] [dict get $a type] [dict get $a thumb]
} -result {https://dl.example/GET/pic.png pic.png 20480 image/png image {}}

test sims-thumbnail-becomes-a-data-uri {an inline BOB thumbnail is rendered without a request} -body {
    set a [lindex [ExtractAttachments [sims_message -thumb $thumb_b64] ""] 0]
    list [dict get $a thumb] [dict get $a thumb_width] [dict get $a thumb_height]
} -result [list $thumb_uri 160 90]

# SIMS wins over the OOB carrying the same url, or the row would have the file
# twice -- and the copy without the thumbnail might be the one drawn.
test sims-preferred-over-oob {a stanza with both yields one attachment} -body {
    llength [ExtractAttachments [sims_message -thumb $thumb_b64] ""]
} -result 1

# The url is the one thing SIMS must supply. A share whose only source is
# something we would never fetch is not an attachment at all: left in the row
# it reaches the download path, which serves a readable local file in place.
test sims-without-a-fetchable-source {a share with no usable source is not an attachment} -body {
    ExtractAttachments [sims_message -uri /etc/passwd] ""
} -result {}

test sims-falls-back-to-oob {a stanza with no SIMS still reads its OOB} -body {
    set m [j message {
        j body -body "https://up.example/x/pic.png"
        j x -ns jabber:x:oob { j url -body "https://up.example/x/pic.png" }
    }]
    dict get [lindex [ExtractAttachments $m ""] 0] url
} -result https://up.example/x/pic.png

# A `cid:` names bytes; if they are not in the stanza we do not go and ask.
# Issuing the IQ XEP-0231 also allows would tell the sender we read it.
test sims-thumbnail-needs-its-bytes-inline {a cid with no <data/> leaves no thumbnail} -body {
    set a [lindex [ExtractAttachments [sims_message -thumb $thumb_b64 -bob 0] ""] 0]
    dict get $a thumb
} -result {}

test sims-thumbnail-refuses-a-remote-uri {an http thumbnail is not fetched on render} -body {
    set a [lindex [ExtractAttachments \
        [sims_message -cid "" -thumb "" ] ""] 0]
    set m [sims_message -thumb $thumb_b64]
    # Rewrite the thumbnail's uri to an http one, leaving everything else.
    dict get [lindex [ExtractAttachments [string map \
        [list "cid:" "https://evil.example/"] $m] ""] 0] thumb
} -result {}

test sims-thumbnail-refuses-a-type-we-would-not-draw {a non-image thumbnail is dropped} -body {
    set a [lindex [ExtractAttachments \
        [sims_message -thumb $thumb_b64 -tmime text/html] ""] 0]
    dict get $a thumb
} -result {}

test sims-thumbnail-cap {a thumbnail past the cap is dropped} -body {
    thumb_data_uri image/png [string repeat A [expr {[thumb_max_bytes] * 2}]]
} -result {}

test sims-outgoing-thumbnail-cap {a thumbnail past the cap never goes on the wire (XEP-0264 5, interop C15): thumb_data_parts refuses it; one at the cap passes} -body {
    list [thumb_data_parts "data:image/png;base64,[string repeat A [expr {[thumb_max_bytes] * 2}]]"] \
         [llength [thumb_data_parts "data:image/png;base64,[string repeat A 87380]"]]
} -result {{} 2}

test sims-outgoing-thumbnail-never-webp {a WebP thumbnail never goes on the wire (Dino refuses one, interop #34 M32): thumb_data_parts refuses it outgoing, takes it for a received description (0); JPEG and PNG pass} -body {
    list [thumb_data_parts "data:image/webp;base64,UklGRg=="] \
         [thumb_data_parts "data:IMAGE/WEBP;base64,UklGRg=="] \
         [thumb_data_parts "data:image/webp;base64,UklGRg==" 0] \
         [thumb_data_parts "data:image/jpeg;base64,/9j/"] \
         [thumb_data_parts "data:image/png;base64,iVBO"]
} -result {{} {} {image/webp UklGRg==} {image/jpeg /9j/} {image/png iVBO}}

test sims-thumbnail-rejects-non-base64 {a fragment that is not base64 is dropped} -body {
    list [thumb_data_uri image/png "not base64!"] \
         [thumb_data_parts "data:image/png;base64,not base64!"] \
         [thumb_data_parts "data:text/html;base64,SGk="]
} -result {{} {} {}}

# --- sending one ----------------------------------------------------------

test sims-send-emits-the-envelope {a plaintext share carries SIMS beside its OOB} \
    {*}$file_env -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client conn clear
    $::_client message send_file -chat bob@example.com \
        -url https://dl.example/GET/pic.png -name pic.png -size 2048 \
        -mime image/png -thumb $thumb_uri -thumb-width 160 -thumb-height 90
    set stanza [lindex [$::_client conn get_written] end]
    set ms [lindex [xsearch $stanza reference -ns urn:xmpp:reference:0 \
        media-sharing -ns urn:xmpp:sims:1] 0]
    set thumb [lindex [xsearch $ms file thumbnail -ns urn:xmpp:thumbs:1] 0]
    set bob [lindex [xsearch $stanza data -ns urn:xmpp:bob] 0]
    list [xsearch $ms file name -get body] [xsearch $ms file size -get body] \
         [xsearch $ms file media-type -get body] \
         [xsearch $ms sources reference -get @uri] \
         [xsearch $thumb -get @media-type] [xsearch $thumb -get @width] \
         [expr {[xsearch $thumb -get @uri] eq "cid:[xsearch $bob -get @cid]"}] \
         [xsearch $bob -get body]
} -result [list pic.png 2048 image/png https://dl.example/GET/pic.png \
    image/jpeg 160 1 $thumb_b64]

# The whole point of the envelope, checked as one thing: what we send is what
# we read, so our own two clients agree without either of them being the
# definition.
test sims-send-is-read-back {our own share parses to the attachment it was built from} \
    {*}$file_env -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client conn clear
    $::_client message send_file -chat bob@example.com \
        -url https://dl.example/GET/pic.png -name pic.png -size 2048 \
        -mime image/png -thumb $thumb_uri -thumb-width 160 -thumb-height 90
    set a [lindex [ExtractAttachments \
        [lindex [$::_client conn get_written] end] ""] 0]
    list [dict get $a url] [dict get $a name] [dict get $a size] \
         [dict get $a mime] [dict get $a thumb] \
         [dict get $a thumb_width] [dict get $a thumb_height]
} -result [list https://dl.example/GET/pic.png pic.png 2048 image/png \
    $thumb_uri 160 90]

test sims-send-without-a-thumbnail {a share with no thumbnail emits no BOB} \
    {*}$file_env -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client conn clear
    $::_client message send_file -chat bob@example.com \
        -url https://dl.example/GET/doc.pdf -name doc.pdf -size 99 -mime application/pdf
    set stanza [lindex [$::_client conn get_written] end]
    list [llength [xsearch $stanza data -ns urn:xmpp:bob]] \
         [llength [xsearch $stanza reference -ns urn:xmpp:reference:0 \
             media-sharing -ns urn:xmpp:sims:1 file thumbnail -ns urn:xmpp:thumbs:1]] \
         [xsearch $stanza reference -ns urn:xmpp:reference:0 \
             media-sharing -ns urn:xmpp:sims:1 sources reference -get @uri]
} -result {0 0 https://dl.example/GET/doc.pdf}

# A thumbnail the row somehow holds but that is not one we would have made is
# refused at the last point before a wire.
test sims-send-refuses-a-bad-thumbnail {an unusable thumbnail emits no BOB} \
    {*}$file_env -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client conn clear
    $::_client message send_file -chat bob@example.com \
        -url https://dl.example/GET/pic.png -name pic.png -size 2048 \
        -mime image/png -thumb "data:text/html;base64,SGk=" -thumb-width 1 -thumb-height 1
    llength [xsearch [lindex [$::_client conn get_written] end] data -ns urn:xmpp:bob]
} -result 0

# SIMS does not require a filename and an upload url need not carry one, so
# the media type has to be able to decide the kind on its own.
test sims-kind-from-media-type {an extensionless share is an image by its media type} -body {
    set a [lindex [ExtractAttachments \
        [sims_message -uri https://dl.example/AbCdEf -name "" -mime image/png] ""] 0]
    list [dict get $a type] [dict get $a mime]
} -result {image image/png}

# XEP-0264's width/height are optional; a sender that did not measure says
# nothing rather than claiming a zero-pixel thumbnail.
test sims-send-omits-unmeasured-dimensions {a thumbnail with no size carries no attributes} \
    {*}$file_env -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client conn clear
    $::_client message send_file -chat bob@example.com \
        -url https://dl.example/GET/pic.png -name pic.png -size 2048 \
        -mime image/png -thumb $thumb_uri
    set t [lindex [xsearch [lindex [$::_client conn get_written] end] \
        reference -ns urn:xmpp:reference:0 media-sharing -ns urn:xmpp:sims:1 \
        file thumbnail -ns urn:xmpp:thumbs:1] 0]
    list [dict get $t attrs] [dict exists $t attrs width]
} -result [list [list uri "cid:[::tacky::bob::cid [binary decode base64 $thumb_b64]]" \
    media-type image/jpeg] 0]

# A plain XEP-0066 share states no media type, and empty is the one value a
# client cannot use: a browser handed an octet-stream image offers to save it
# rather than show it.
test oob-attachment-guesses-its-media-type {an OOB share carries a usable mime} -body {
    set m [j message {
        j body -body "https://up.example/x/pic.png"
        j x -ns jabber:x:oob { j url -body "https://up.example/x/pic.png" }
    }]
    set a [lindex [ExtractAttachments $m ""] 0]
    list [dict get $a mime] [dict get $a type]
} -result {image/png image}

# --- XEP-0447 Stateless File Sharing, XEP-0448 encryption for it -----------
#
# The plain share names its url in <url-data/>; the encrypted one carries the
# key and iv as base64 and the https url of the ciphertext inside
# <encrypted/>, and comes out as the aesgcm:// url the download path opens.

proc sfs_message {args} {
    array set o {-url https://dl.example/GET/pic.png -name pic.png \
        -mime image/png -size 20480 -thumb "" -tmime image/jpeg -oob 0 \
        -body "" -fallback 0 -encrypted "" -disposition inline -hashes {}}
    array set o $args
    set cid ""
    if {$o(-thumb) ne ""} { set cid [::tacky::bob::cid [binary decode base64 $o(-thumb)]] }
    j message -from bob@example.com -type chat {
        if {$o(-body) ne ""} { j body -body $o(-body) }
        if {$o(-fallback)} {
            j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
        }
        if {$o(-oob)} { j x -ns jabber:x:oob { j url -body $o(-url) } }
        j file-sharing -ns urn:xmpp:sfs:0 -disposition $o(-disposition) {
            j file -ns urn:xmpp:file:metadata:0 {
                if {$o(-mime) ne ""} { j media-type -body $o(-mime) }
                if {$o(-name) ne ""} { j name -body $o(-name) }
                if {$o(-size) ne ""} { j size -body $o(-size) }
                foreach h $o(-hashes) {
                    j hash -ns urn:xmpp:hashes:2 -algo [lindex $h 0] -body [lindex $h 1]
                }
                if {$cid ne ""} {
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri "cid:$cid" \
                        -media-type $o(-tmime) -width 160 -height 90
                }
            }
            j sources {
                if {$o(-encrypted) ne ""} {
                    j #as-is $o(-encrypted)
                } else {
                    j url-data -ns http://jabber.org/protocol/url-data -target $o(-url)
                }
            }
        }
        if {$cid ne ""} {
            j data -ns urn:xmpp:bob -cid $cid -type $o(-tmime) -body $o(-thumb)
        }
    }
}

set sfs_key [binary decode hex [string repeat ab 32]]
set sfs_iv  [binary decode hex 000102030405060708090a0b]
proc esfs_node {args} {
    array set o [list -cipher urn:xmpp:ciphers:aes-256-gcm-nopadding:0 \
        -key [binary encode base64 $::sfs_key] -iv [binary encode base64 $::sfs_iv] \
        -target https://dl.example/GET/pic.png.enc]
    array set o $args
    j encrypted -ns urn:xmpp:esfs:0 -cipher $o(-cipher) {
        j key -body $o(-key)
        j iv -body $o(-iv)
        j sources -ns urn:xmpp:sfs:0 {
            j url-data -ns http://jabber.org/protocol/url-data -target $o(-target)
        }
    }
}

# An esfs source is fetched as https:// through its aesgcm:// form, so an
# http one is no source at all (review 2026-09-29 tcl L6).
test esfs-url-takes-https-sources-only {an http:// esfs source yields no aesgcm URL; https:// does} -body {
    list [esfs_url [esfs_node -target http://dl.example/GET/pic.png.enc]] \
        [string match aesgcm://dl.example/GET/pic.png.enc#* [esfs_url [esfs_node]]]
} -result {{} 1}

test sfs-extract {a XEP-0447 share yields the url, name, size and media type} -body {
    set a [lindex [ExtractAttachments [sfs_message] ""] 0]
    list [dict get $a url] [dict get $a name] [dict get $a size] \
         [dict get $a mime] [dict get $a type] [dict get $a thumb]
} -result {https://dl.example/GET/pic.png pic.png 20480 image/png image {}}

test sfs-thumbnail-becomes-a-data-uri {the share's inline thumbnail is rendered without a request} -body {
    set a [lindex [ExtractAttachments [sfs_message -thumb $thumb_b64] ""] 0]
    list [dict get $a thumb] [dict get $a thumb_width] [dict get $a thumb_height]
} -result [list $thumb_uri 160 90]

test sfs-preferred-over-oob {a stanza with both yields one attachment, the share's} -body {
    set atts [ExtractAttachments [sfs_message -oob 1 -body https://dl.example/GET/pic.png] \
        https://dl.example/GET/pic.png]
    list [llength $atts] [dict get [lindex $atts 0] size]
} -result {1 20480}

test sfs-without-a-fetchable-source {a share whose only source we would not fetch is not an attachment} -body {
    ExtractAttachments [sfs_message -url file:///etc/passwd] ""
} -result {}

test sfs-two-shares-are-two-attachments {every <file-sharing/> is its own attachment} -body {
    set m [j message -from bob@example.com {
        j file-sharing -ns urn:xmpp:sfs:0 {
            j file -ns urn:xmpp:file:metadata:0 { j name -body a.png }
            j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://h/a.png }
        }
        j file-sharing -ns urn:xmpp:sfs:0 {
            j file -ns urn:xmpp:file:metadata:0 { j name -body b.pdf }
            j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://h/b.pdf }
        }
    }]
    lmap a [ExtractAttachments $m ""] { list [dict get $a name] [dict get $a type] }
} -result {{a.png image} {b.pdf file}}

test sfs-encrypted-source-is-an-aesgcm-url {a XEP-0448 source becomes the aesgcm:// url the download path opens} -body {
    set a [lindex [ExtractAttachments [sfs_message -encrypted [esfs_node]] ""] 0]
    lassign [aesgcm_parse [dict get $a url]] http iv key
    list [is_aesgcm_url [dict get $a url]] $http [expr {$iv eq $::sfs_iv}] [expr {$key eq $::sfs_key}] \
        [dict get $a name] [dict get $a type]
} -result {1 https://dl.example/GET/pic.png.enc 1 1 pic.png image}

test sfs-encrypted-16-byte-iv-is-accepted {an older sender's 16-byte iv still parses} -body {
    set iv16 [binary decode hex [string repeat 11 16]]
    set a [lindex [ExtractAttachments [sfs_message \
        -encrypted [esfs_node -iv [binary encode base64 $iv16]]] ""] 0]
    string length [lindex [aesgcm_parse [dict get $a url]] 1]
} -result 16

test sfs-encrypted-aes-128-gcm-is-an-aesgcm-url {a XEP-0448 aes-128-gcm source becomes an aesgcm:// url with a 16-byte key, which parses back and opens} -body {
    set key16 [binary decode hex [string repeat cd 16]]
    set a [lindex [ExtractAttachments [sfs_message -encrypted [esfs_node \
        -cipher urn:xmpp:ciphers:aes-128-gcm-nopadding:0 -key [binary encode base64 $key16]]] ""] 0]
    lassign [aesgcm_parse [dict get $a url]] http iv key
    set sealed [::tacky::omemo::media_encrypt_with $key $iv "aes-128 bytes"]
    list $http [string length $iv] [expr {$key eq $key16}] \
        [::tacky::omemo::media_decrypt $key $iv $sealed]
} -result {https://dl.example/GET/pic.png.enc 12 1 {aes-128 bytes}}

# A XEP-0448 source we cannot open is still the share (since 1.2.5, interop
# #9 C40): an attachment with its name and no url, `unreadable` saying why --
# `source` for a key, iv or source of the wrong shape, `cipher` for a cipher
# this build does not read -- and never the OOB or body url beside it, which
# is the ciphertext's.
proc unreadable_of {atts} {
    lmap a $atts { list [dict get $a url] [dict getdef $a unreadable -] [dict get $a name] }
}

test sfs-encrypted-aes-128-gcm-needs-its-own-sizes {an aes-128-gcm source with a 32-byte key or a 16-byte iv, or an aes-256-gcm one with a 16-byte key, cannot be read} -body {
    set key16 [binary encode base64 [string repeat \x01 16]]
    list [unreadable_of [ExtractAttachments [sfs_message -encrypted [esfs_node -cipher urn:xmpp:ciphers:aes-128-gcm-nopadding:0]] ""]] \
        [unreadable_of [ExtractAttachments [sfs_message -encrypted [esfs_node -cipher urn:xmpp:ciphers:aes-128-gcm-nopadding:0 \
            -key $key16 -iv [binary encode base64 [string repeat \x02 16]]]] ""]] \
        [unreadable_of [ExtractAttachments [sfs_message -encrypted [esfs_node -key $key16]] ""]]
} -result {{{{} source pic.png}} {{{} source pic.png}} {{{} source pic.png}}}

test sfs-encrypted-other-cipher-cannot-be-read {a cipher we do not have is an attachment with no url that says so} -body {
    unreadable_of [ExtractAttachments [sfs_message -encrypted [esfs_node -cipher urn:xmpp:ciphers:chacha20:0]] ""]
} -result {{{} cipher pic.png}}

test sfs-with-an-id-and-no-usable-source-leaves-the-oob-in-charge \
    {a share with an id whose <sources/> name only what we cannot fetch is not pending: the OOB url beside it is the attachment} -body {
    set m [j message -from bob@example.com/phone -type chat {
        j body -body https://up.example/a.png
        j file-sharing -ns urn:xmpp:sfs:0 -id share1 {
            j file -ns urn:xmpp:file:metadata:0 { j name -body a.png }
            j sources { j url-data -ns http://jabber.org/protocol/url-data -target ipfs://Qm1 }
        }
        j x -ns jabber:x:oob { j url -body https://up.example/a.png }
    }]
    lmap a [ExtractAttachments $m https://up.example/a.png] { dict get $a url }
} -result {https://up.example/a.png}

test sfs-with-an-unreadable-esfs-source-is-not-the-oob \
    {a share whose only source is a XEP-0448 one we cannot open is that share, unreadable, and the OOB beside it is not taken} -body {
    set m [j message -from bob@example.com/phone -type chat {
        j body -body https://up.example/a.png
        j file-sharing -ns urn:xmpp:sfs:0 -id share2 {
            j file -ns urn:xmpp:file:metadata:0 { j name -body a.png }
            j sources { j #as-is [esfs_node -cipher urn:xmpp:ciphers:chacha20:0] }
        }
        j x -ns jabber:x:oob { j url -body https://up.example/a.png }
    }]
    unreadable_of [ExtractAttachments $m https://up.example/a.png]
} -result {{{} cipher a.png}}

test sfs-encrypted-bad-key-cannot-be-read {a short key or unparseable base64 is refused, not fetched, and says the source is unusable} -body {
    list [unreadable_of [ExtractAttachments [sfs_message -encrypted [esfs_node -key [binary encode base64 short]]] ""]] \
         [unreadable_of [ExtractAttachments [sfs_message -encrypted [esfs_node -key {not base64!!}]] ""]] \
         [unreadable_of [ExtractAttachments [sfs_message -encrypted [esfs_node -target http://dl.example/x.enc]] ""]]
} -result {{{{} source pic.png}} {{{} source pic.png}} {{{} source pic.png}}}

test sfs-encrypted-never-falls-back-to-oob {a share we cannot open does not hand its OOB url, the ciphertext's, over as a plain file} -body {
    set m [sfs_message -oob 1 -body https://dl.example/GET/pic.png -encrypted [esfs_node -cipher urn:xmpp:ciphers:chacha20:0]]
    unreadable_of [ExtractAttachments $m https://dl.example/GET/pic.png]
} -result {{{} cipher pic.png}}

test sfs-unreadable-share-takes-a-later-source {a <sources/> attached later fills an unreadable share's url and clears unreadable} \
    {*}$file_env -body {
    set ms [list $::_client message messagestore]
    {*}$ms store [list [dict create timestamp 2000000 chat_jid bob@example.com \
        from_jid bob@example.com/phone body "" server_id s-unr own_id "" origin_id m-unr raw_xml "" \
        attachments [ExtractAttachments [j message -from bob@example.com/phone -type chat {
            j file-sharing -ns urn:xmpp:sfs:0 -id share9 {
                j file -ns urn:xmpp:file:metadata:0 { j name -body late.png }
                j sources { j #as-is [esfs_node -cipher urn:xmpp:ciphers:chacha20:0] }
            }
        }] ""]]]
    set before [dict getdef [lindex [dict get [{*}$ms rowAt bob@example.com 2000000] attachments] 0] unreadable -]
    $::_client message ApplySourcesVerdict bob@example.com [dict create target_ts 2000000 \
        sources [list share9 https://dl.example/GET/late.png]]
    set a [lindex [dict get [{*}$ms rowAt bob@example.com 2000000] attachments] 0]
    list $before [dict get $a url] [dict getdef $a unreadable -]
} -result {cipher https://dl.example/GET/late.png -}

# --- XEP-0448 aes-256-cbc-pkcs7 (Kaidan, QXmpp), since 1.2.5 ------------------
#
# The source becomes an aescbc:// url of ours (urls.tcl aescbc_parse): the
# https source and hex(iv) || hex(key) in the fragment. Kaidan 0.16 sends a
# 32-byte iv where XEP-0448 says 128 bits; its first 16 bytes are the iv.

test sfs-encrypted-cbc-is-an-aescbc-url {an aes-256-cbc-pkcs7 source becomes an aescbc:// url with its key and 16-byte iv} -body {
    set iv16 [binary decode hex [string repeat 02 16]]
    set a [lindex [ExtractAttachments [sfs_message -encrypted [esfs_node \
        -cipher urn:xmpp:ciphers:aes-256-cbc-pkcs7:0 -iv [binary encode base64 $iv16]]] ""] 0]
    lassign [aescbc_parse [dict get $a url]] http iv key
    list [is_aescbc_url [dict get $a url]] [is_media_key_url [dict get $a url]] \
        [is_remote_attachment_url [dict get $a url]] $http \
        [expr {$iv eq $iv16}] [expr {$key eq $::sfs_key}] [dict get $a name] [dict getdef $a unreadable -]
} -result {1 1 1 https://dl.example/GET/pic.png.enc 1 1 pic.png -}

test sfs-encrypted-cbc-takes-the-first-16-bytes-of-a-32-byte-iv {Kaidan's 32-byte iv is cut to its first 16 bytes; 12 bytes, or a 16-byte key, cannot be read} -body {
    set iv32 [binary decode hex [string cat [string repeat 03 16] [string repeat 04 16]]]
    set a [lindex [ExtractAttachments [sfs_message -encrypted [esfs_node \
        -cipher urn:xmpp:ciphers:aes-256-cbc-pkcs7:0 -iv [binary encode base64 $iv32]]] ""] 0]
    list [binary encode hex [lindex [aescbc_parse [dict get $a url]] 1]] \
        [unreadable_of [ExtractAttachments [sfs_message -encrypted [esfs_node \
            -cipher urn:xmpp:ciphers:aes-256-cbc-pkcs7:0]] ""]] \
        [unreadable_of [ExtractAttachments [sfs_message -encrypted [esfs_node \
            -cipher urn:xmpp:ciphers:aes-256-cbc-pkcs7:0 -iv [binary encode base64 $iv32] \
            -key [binary encode base64 [string repeat k 16]]]] ""]]
} -result {03030303030303030303030303030303 {{{} source pic.png}} {{{} source pic.png}}}

test aescbc-parse-wants-96-hex-digits {aescbc_parse reads a 16-byte iv and a 32-byte key, nothing else} -body {
    set ok "aescbc://h/x.png#[string repeat 0a 16][string repeat 0b 32]"
    list [llength [aescbc_parse $ok]] [lindex [aescbc_parse $ok] 0] \
        [aescbc_parse "aescbc://h/x.png#[string repeat 0a 12][string repeat 0b 32]"] \
        [aescbc_parse "aescbc://h/x.png#[string repeat zz 48]"] \
        [aescbc_parse "aescbc://h/x.png"] \
        [aescbc_parse "aesgcm://h/x.png#[string repeat 0a 16][string repeat 0b 32]"] \
        [string equal [aescbc_url https://h/x.png [string repeat \x0a 16] [string repeat \x0b 32]] $ok]
} -result {3 https://h/x.png {} {} {} {} 1}

# Kaidan 0.16's message as interop run 20261109-153012 recorded it (OMEMO 2
# envelope opened): the plain https url as body and OOB, a whole-body
# fallback for the share, sha-256 and blake2b-256 of the plaintext (both
# of this test's plaintext here: BLAKE2b is checked since 1.3.0), a cid:
# thumbnail of zero size, and the cbc source with a 32-byte iv. The bytes
# are encrypted here as QXmpp does: AES-256-CBC, PKCS #7, under the iv's
# first 16 bytes.
proc kaidan_cbc_share {plain key iv32 {sha ""}} {
    set url https://upload.example.net:5281/file_share/01a1c0f3/5tguSQyso9
    if {$sha eq ""} { set sha [binary encode base64 [hash_digest sha-256 $plain]] }
    # Of this plaintext, as Kaidan's was of its own: checked since 1.3.0.
    set blake [binary encode base64 [hash_digest blake2b-256 $plain]]
    set ct [::tacky::crypto::aes_cbc_encrypt $key [string range $iv32 0 15] $plain]
    set m [j message -from vm-kaidan@example.net/QXmpp~Eth -to user@test.example.com -type chat {
        j body -body $url
        j encryption -ns urn:xmpp:eme:0 -name OMEMO -namespace urn:xmpp:omemo:2
        j x -ns jabber:x:oob { j url -body $url }
        j data -ns urn:xmpp:bob -cid sha1+da39a3ee5e6b4b0d3255bfef95601890afd80709@bob.xmpp.org
        j markable -ns urn:xmpp:chat-markers:0
        j file-sharing -ns urn:xmpp:sfs:0 {
            j file -ns urn:xmpp:file:metadata:0 {
                j date
                j hash -ns urn:xmpp:hashes:2 -algo sha-256 -body $sha
                j hash -ns urn:xmpp:hashes:2 -algo blake2b-256 -body $blake
                j height -body 240
                j media-type -body image/png
                j name -body pic-193013-kaidan.png
                j size -body [string length $plain]
                j thumbnail -ns urn:xmpp:thumbs:1 -height 0 -media-type application/x-zerosize \
                    -uri cid:sha1+da39a3ee5e6b4b0d3255bfef95601890afd80709@bob.xmpp.org -width 0
                j width -body 320
            }
            j sources {
                j encrypted -ns urn:xmpp:esfs:0 -cipher urn:xmpp:ciphers:aes-256-cbc-pkcs7:0 {
                    j key -body [binary encode base64 $key]
                    j iv -body [binary encode base64 $iv32]
                    j sources -ns urn:xmpp:sfs:0 {
                        j url-data -ns http://jabber.org/protocol/url-data -target $url
                    }
                }
            }
        }
        j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body }
        j origin-id -ns urn:xmpp:sid:0 -id 6919b825-7b27-4426-8dec-0988a6072dc2
    }]
    return [list $m $ct $url]
}

# Parse, record the share's hashes as a received message does, then land the
# ciphertext as the download would: {parsed-message download-event}.
proc kaidan_land {m ct} {
    set parsed [$::_client message ParseMessage $m -chat_jid vm-kaidan@example.net \
        -timestamp 3000000 -server_id ""]
    $::_client message ExpectAttachmentHashes vm-kaidan@example.net vm-kaidan@example.net \
        [dict get $parsed attachments]
    set url [dict get [lindex [dict get $parsed attachments] 0] url]
    list $parsed [land $url $ct "" vm-kaidan@example.net]
}

test file-kaidan-cbc-share-is-the-file-not-its-url \
    {Kaidan's aes-256-cbc share is one attachment named and sized as announced, never the ciphertext url named after its last segment, and no caption} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [kaidan_cbc_share $::png8 [string repeat K 32] [string repeat I 32]] m ct url
        set p [$::_client message ParseMessage $m -chat_jid vm-kaidan@example.net -timestamp 3000001 -server_id ""]
        set atts [dict get $p attachments]
        set a [lindex $atts 0]
        list n=[llength $atts] [dict get $a name] [dict get $a size] [dict get $a mime] \
            cbc=[is_aescbc_url [dict get $a url]] \
            https=[lindex [aescbc_parse [dict get $a url]] 0] \
            named-after-url=[expr {[lsearch -glob [lmap x $atts { dict get $x name }] 5tguSQyso9*] >= 0}] \
            body=[dict get $p body]
    } -result {n=1 pic-193013-kaidan.png 75 image/png cbc=1 https=https://upload.example.net:5281/file_share/01a1c0f3/5tguSQyso9 named-after-url=0 body=}

test file-kaidan-cbc-download-decrypts-to-the-announced-hash \
    {a Kaidan-shaped aes-256-cbc file is decrypted on landing; the plaintext's sha-256 is the announced one, verified, sealed at rest under a key row of its own, and read back} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [kaidan_cbc_share $::png8 [tacky::crypto::random 32] [tacky::crypto::random 32]] m ct url
        lassign [kaidan_land $m $ct] p ev
        set u [dict get [lindex [dict get $p attachments] 0] url]
        set full [$::_client file AttachPath $u]
        set announced [lindex [lsearch -inline -index 0 \
            [hash_nodes [xsearch $m file-sharing file -get node]] sha-256] 1]
        set got [$::_client file read -url $u]
        list [dict get $ev -state] verified=[dict get $ev -verified] enc=[dict get $ev -encrypted] \
            hash=[expr {[binary encode base64 [hash_digest sha-256 $got]] eq $announced}] \
            plain=[expr {$got eq $::png8}] \
            notct=[expr {[up_readb $full] ne $ct}] \
            keyrow=[expr {[$::_client file AttachKeyRow [$::_client file UrlHash $u]] ne {}}] \
            part=[file exists $full.part]
    } -result {done verified=1 enc=1 hash=1 plain=1 notct=1 keyrow=1 part=0}

test file-kaidan-cbc-download-keep-decrypted {keeping decrypted, an aes-256-cbc file is its plaintext on disk with no key row} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        keep_decrypted 1
        lassign [kaidan_cbc_share $::png8 [tacky::crypto::random 32] [tacky::crypto::random 32]] m ct url
        lassign [kaidan_land $m $ct] p ev
        set u [dict get [lindex [dict get $p attachments] 0] url]
        set full [$::_client file AttachPath $u]
        list [dict get $ev -state] enc=[dict get $ev -encrypted] ondisk=[expr {[up_readb $full] eq $::png8}] \
            keyrow=[expr {[$::_client file AttachKeyRow [$::_client file UrlHash $u]] eq {}}]
    } -result {done enc=0 ondisk=1 keyrow=1}

test file-cbc-download-wants-a-matching-hash \
    {an aes-256-cbc file is refused when its plaintext does not match the announced hash, when nothing it announced can be checked, and when its padding fails; nothing kept} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set out {}
        # A hash of other bytes.
        lassign [kaidan_cbc_share $::png8 [tacky::crypto::random 32] [tacky::crypto::random 32] \
            [binary encode base64 [hash_digest sha-256 other]]] m ct url
        lassign [kaidan_land $m $ct] p ev
        set u [dict get [lindex [dict get $p attachments] 0] url]
        lappend out [dict get $ev -state]/[dict get $ev -error] [file exists [$::_client file AttachPath $u]]
        # Flipped ciphertext: garbled plaintext (or padding) never kept.
        lassign [kaidan_cbc_share $::png8 [tacky::crypto::random 32] [tacky::crypto::random 32]] m ct url
        binary scan $ct c* vals
        lset vals 5 [expr {([lindex $vals 5] ^ 0x01) & 0xff}]
        lassign [kaidan_land $m [binary format c* $vals]] p ev
        lappend out [dict get $ev -state]/[dict get $ev -error]
        lassign [kaidan_cbc_share $::png8 [tacky::crypto::random 32] [tacky::crypto::random 32]] m ct url
        lassign [kaidan_land $m [string range $ct 0 end-1]] p ev
        lappend out [dict get $ev -state]/[string match "decrypt:*" [dict get $ev -error]]
        # No hash recorded at all.
        set key [tacky::crypto::random 32]
        set iv [tacky::crypto::random 16]
        set u [aescbc_url https://up.test.example.com/n/x.png $iv $key]
        set ev [land $u [::tacky::crypto::aes_cbc_encrypt $key $iv "no hash"]]
        lappend out [dict get $ev -state]/[dict get $ev -error] \
            [$::_client file AttachKeyRow [$::_client file UrlHash $u]]
    } -result {{failed/hash mismatch} 0 {failed/hash mismatch} failed/1 {failed/decrypt: no hash to check an aes-256-cbc file by} {}}

test file-download-of-an-aescbc-url-fetches-its-https-form \
    {a download of an aescbc:// url asks for its https:// form, the key never in the request; a malformed one fails the transfer} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set ::cbc_reqs {}
        set spy [list apply {{cmd op} {
            if {[lindex $cmd 1] eq "request"} { lappend ::cbc_reqs [dict get [lrange $cmd 2 end] -url] }
        }}]
        set xfers [tacky_transfer info instances]
        foreach x $xfers { trace add execution $x enter $spy }
        set url [aescbc_url https://127.0.0.1:1/c/x.png [string repeat \x01 16] [string repeat \x02 32]]
        try {
            $::_client file download -url $url
            update
            catch {$::_client file cancel -url $url}
        } finally {
            foreach x $xfers { trace remove execution $x enter $spy }
        }
        set bad "aescbc://up.test.example.com/x/pic.png#[string repeat zz 48]"
        set r [catch {$::_client file download -url $bad} err]
        list $::cbc_reqs $r [af_last]
    } -result {https://127.0.0.1:1/c/x.png 0 {failed {malformed aescbc url}}}

test file-aescbc-url-is-redacted {an aescbc:// url's fragment is redacted in logs and traces as an aesgcm:// one's} -body {
    set frag [string repeat 0a 16][string repeat 0b 32]
    list [::tacky::redact::url "fetch aescbc://h/p/x.png#$frag now"] \
        [string first $frag [::tacky::redact::trace "error in aescbc://h/x.png#$frag" "x $frag"]]
} -result {{fetch aescbc://h/p/x.png#<redacted> now} -1}

test sfs-fallback-whole-body {a XEP-0428 fallback for the share with an unranged <body/> is recognised} -body {
    list [sfs_fallback_is_whole_body [sfs_message -fallback 1 -body u]] \
         [sfs_fallback_is_whole_body [sfs_message -body u]] \
         [sfs_fallback_is_whole_body [j message { j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:reply:0 { j body } }]] \
         [sfs_fallback_is_whole_body [j message { j fallback -ns urn:xmpp:fallback:0 -for urn:xmpp:sfs:0 { j body -start 0 -end 3 } }]]
} -result {1 0 0 0}

# ParseMessage: the body that stands in for the share is not a caption, and a
# share with no body at all is still a message.
test sfs-parse-drops-the-fallback-body {the fallback body of an encrypted share does not become a caption} \
    {*}$file_env -body {
        set m [$::_client message ParseMessage \
            [sfs_message -fallback 1 -body https://dl.example/GET/pic.png.enc -encrypted [esfs_node]] \
            -chat_jid bob@example.com -timestamp 1000 -server_id ""]
        list [dict get $m body] [llength [dict get $m attachments]] \
            [is_aesgcm_url [dict get [lindex [dict get $m attachments] 0] url]]
    } -result {{} 1 1}

test sfs-parse-keeps-a-real-caption {a body the fallback does not claim stays as the caption} \
    {*}$file_env -body {
        set m [$::_client message ParseMessage [sfs_message -body "look at this"] \
            -chat_jid bob@example.com -timestamp 1001 -server_id ""]
        list [dict get $m body] [llength [dict get $m attachments]]
    } -result {{look at this} 1}

test sfs-parse-bodyless-share-is-a-message {a share with no body is stored, not dropped as a control stanza} \
    {*}$file_env -body {
        set m [$::_client message ParseMessage [sfs_message] \
            -chat_jid bob@example.com -timestamp 1002 -server_id ""]
        list [expr {$m ne ""}] [dict get $m body] [dict get [lindex [dict get $m attachments] 0] url]
    } -result {1 {} https://dl.example/GET/pic.png}

# Sending: the plaintext share carries XEP-0447 beside OOB and SIMS, says the
# body is its fallback, and reads back as the same attachment.
test sfs-outgoing-share-carries-file-sharing {a plaintext share goes out as OOB, SIMS and XEP-0447, with the body as the fallback of both the OOB and the share} \
    {*}$file_env -body {
        set url https://up.example/GET/pic.png
        set share [dict create url $url path "" type image name pic.png size 1234 \
            mime image/png thumb $thumb_uri thumb_width 160 thumb_height 90 kind "" duration 0]
        set s [$::_client message BuildMessageStanza wire bob@example.com $url o1 \
            chat bob@example.com "" "" "" 0 "" $url $share]
        set fs [lindex [xsearch $s file-sharing -ns urn:xmpp:sfs:0] 0]
        set back [lindex [ExtractAttachments $s $url] 0]
        list [xsearch $fs -get @disposition] \
            [xsearch $fs file name -get body] [xsearch $fs file size -get body] \
            [xsearch $fs file media-type -get body] \
            [xsearch $fs sources url-data -get @target] \
            [string match cid:* [xsearch $fs file thumbnail -ns urn:xmpp:thumbs:1 -get @uri]] \
            [llength [xsearch $s data -ns urn:xmpp:bob]] \
            [lsort [xsearch $s fallback -ns urn:xmpp:fallback:0 -gather @for]] \
            [llength [xsearch $s x -ns jabber:x:oob]] \
            [dict get $back url] [dict get $back size] [dict get $back thumb]
    } -result [list inline pic.png 1234 image/png https://up.example/GET/pic.png 1 1 {jabber:x:oob urn:xmpp:sfs:0} 1 \
        https://up.example/GET/pic.png 1234 $thumb_uri]

test sfs-outgoing-document-is-an-attachment {a file that is not drawn in place is disposition attachment, and a share with no thumbnail names none} \
    {*}$file_env -body {
        set url https://up.example/GET/report.pdf
        set share [dict create url $url path "" type file name report.pdf size 99 \
            mime application/pdf thumb "" thumb_width 0 thumb_height 0 kind "" duration 0]
        set s [$::_client message BuildMessageStanza wire bob@example.com $url o2 \
            chat bob@example.com "" "" "" 0 "" $url $share]
        set fs [lindex [xsearch $s file-sharing -ns urn:xmpp:sfs:0] 0]
        list [xsearch $fs -get @disposition] [llength [xsearch $fs file thumbnail]] \
            [llength [xsearch $s data -ns urn:xmpp:bob]]
    } -result {attachment 0 0}

test sfs-outgoing-hash-when-the-file-is-ours {a share whose file we hold carries its sha-256} \
    {*}$file_env -body {
        set path [makeFile "hello sfs" sfs-hash.txt]
        set url https://up.example/GET/sfs-hash.txt
        set share [dict create url $url path $path type file name sfs-hash.txt size 9 \
            mime text/plain thumb "" thumb_width 0 thumb_height 0 kind "" duration 0]
        set s [$::_client message BuildMessageStanza wire bob@example.com $url o3 \
            chat bob@example.com "" "" "" 0 "" $url $share]
        set h [lindex [xsearch $s file-sharing -ns urn:xmpp:sfs:0] 0]
        set fh [open $path rb]; set bytes [read $fh]; close $fh
        # tcltest keeps one -cleanup per test, and the environment's is it:
        # the file goes here, before the result is read.
        removeFile sfs-hash.txt
        list [xsearch $h file hash -ns urn:xmpp:hashes:2 -get @algo] \
            [expr {[xsearch $h file hash -ns urn:xmpp:hashes:2 -get body] eq [binary encode base64 [::tacky::omemo::sha256 $bytes]]}]
    } -result {sha-256 1}

test sims-outgoing-file-carries-the-hash-and-the-desc {the SIMS <file/> beside the XEP-0447 one carries the same sha-256 and <desc/> (XEP-0385 4.1, interop C13)} \
    {*}$file_env -body {
        set path [makeFile "hello sims" sims-hash.txt]
        set url https://up.example/GET/sims-hash.txt
        set share [dict create url $url path $path type file name sims-hash.txt size 10 \
            mime text/plain thumb "" thumb_width 0 thumb_height 0 kind "" duration 0 desc "the notes"]
        set s [$::_client message BuildMessageStanza wire bob@example.com $url o4 \
            chat bob@example.com "" "" "" 0 "" $url $share]
        set fh [open $path rb]; set bytes [read $fh]; close $fh
        removeFile sims-hash.txt
        set f [lindex [xsearch $s reference -ns urn:xmpp:reference:0 media-sharing -ns urn:xmpp:sims:1 \
            file -ns urn:xmpp:jingle:apps:file-transfer:5] 0]
        set sf [lindex [xsearch $s file-sharing -ns urn:xmpp:sfs:0 file] 0]
        list [xsearch $f hash -ns urn:xmpp:hashes:2 -get @algo] \
            [expr {[xsearch $f hash -ns urn:xmpp:hashes:2 -get body] eq [binary encode base64 [::tacky::omemo::sha256 $bytes]]}] \
            [expr {[xsearch $f hash -ns urn:xmpp:hashes:2 -get body] eq [xsearch $sf hash -ns urn:xmpp:hashes:2 -get body]}] \
            [xsearch $f desc -get body]
    } -result {sha-256 1 1 {the notes}}

# The encrypted share: what rides inside the OMEMO 2 envelope, and that it
# reads back as the same aesgcm:// attachment.
test sfs-encrypted-share-nodes-round-trip {the envelope's share names the key, the iv and the https source, and comes back as the aesgcm url} \
    {*}$file_env -body {
        set aes [aesgcm_url https://up.example/GET/pic.png $::sfs_iv $::sfs_key]
        set share [dict create url $aes path "" type image name pic.png size 1234 \
            mime image/png thumb $thumb_uri thumb_width 160 thumb_height 90 kind "" duration 0]
        set nodes [$::_client message shares sealed $share]
        set m [j message -from me@example.com { j body -body $aes; foreach n $nodes { j #as-is $n } }]
        set enc [lindex [xsearch $m file-sharing sources encrypted -ns urn:xmpp:esfs:0] 0]
        set back [lindex [ExtractAttachments $m $aes] 0]
        list [llength $nodes] [xsearch $enc -get @cipher] \
            [expr {[binary decode base64 [xsearch $enc key -get body]] eq $::sfs_key}] \
            [expr {[binary decode base64 [xsearch $enc iv -get body]] eq $::sfs_iv}] \
            [xsearch $enc sources url-data -get @target] \
            [expr {[dict get $back url] eq $aes}] [dict get $back thumb] [dict get $back size]
    } -result [list 2 urn:xmpp:ciphers:aes-256-gcm-nopadding:0 1 1 https://up.example/GET/pic.png 1 $thumb_uri 1234]

test sfs-encrypted-share-nodes-need-a-key {a plain https url has no key to carry and yields no envelope nodes} \
    {*}$file_env -body {
        $::_client message shares sealed [dict create url https://up.example/GET/pic.png \
            path "" type image name pic.png size 1 mime image/png thumb "" thumb_width 0 thumb_height 0 kind "" duration 0]
    } -result {}

# ---- the share's thumbnail inline as well (XEP-0264 data: URI, since 1.2.5) ----
#
# Dino reads a `data:` thumbnail and nothing else ("Unsupported thumbnail:
# unimplemented uri type" for our `cid:`, interop 184517), so a share of ours
# drew there as a bare download button. Since 1.2.5 the XEP-0447 share of an
# upload carries its thumbnail twice: by `cid:` (the XEP-0231 bytes beside
# it, which our readers take first) and, when it is at most 16 KiB, as a
# `data:` URI -- in the clear in a plain chat, inside the OMEMO 2 envelope in
# an encrypted one. The SIMS <file/> keeps the `cid:` alone.

# The thumbnails of a <file-sharing/>'s metadata, as {uri media-type width height} each.
proc sfs_thumbs {fs} {
    lmap t [xsearch $fs file thumbnail -ns urn:xmpp:thumbs:1] {
        list [xsearch $t -get @uri] [xsearch $t -get @media-type] \
            [xsearch $t -get @width] [xsearch $t -get @height]
    }
}

test sfs-outgoing-share-carries-a-data-thumbnail {a plaintext share's XEP-0447 metadata names the thumbnail by cid and inline as a data: URI with its size; SIMS by cid only} \
    {*}$file_env -body {
        set url https://up.example/GET/pic.png
        set share [dict create url $url path "" type image name pic.png size 1234 \
            mime image/png thumb $thumb_uri thumb_width 160 thumb_height 90 kind "" duration 0]
        set s [$::_client message BuildMessageStanza wire bob@example.com $url o5 \
            chat bob@example.com "" "" "" 0 "" $url $share]
        set fs [lindex [xsearch $s file-sharing -ns urn:xmpp:sfs:0] 0]
        list [sfs_thumbs $fs] \
            [llength [xsearch $s reference -ns urn:xmpp:reference:0 media-sharing \
                -ns urn:xmpp:sims:1 file thumbnail -ns urn:xmpp:thumbs:1]] \
            [llength [xsearch $s data -ns urn:xmpp:bob]]
    } -result [list [list [list cid:[::tacky::bob::cid [binary decode base64 $thumb_b64]] image/jpeg 160 90] \
        [list $thumb_uri image/jpeg 160 90]] 1 1]

test sfs-encrypted-share-nodes-carry-a-data-thumbnail {the share inside the envelope names its thumbnail inline as well, and a reader with only that draws it} \
    {*}$file_env -body {
        set aes [aesgcm_url https://up.example/GET/pic.png $::sfs_iv $::sfs_key]
        set share [dict create url $aes path "" type image name pic.png size 1234 \
            mime image/png thumb $thumb_uri thumb_width 160 thumb_height 90 kind "" duration 0]
        set nodes [$::_client message shares sealed $share]
        set fs [lindex $nodes 0]
        # Without the XEP-0231 bytes (a reader that skips them, or loses
        # them) the inline one is what is drawn.
        set m [j message -from me@example.com { j body -body $aes; j #as-is $fs }]
        set back [lindex [ExtractAttachments $m $aes] 0]
        list [lindex [sfs_thumbs $fs] 1] [dict get $back thumb] \
            [dict get $back thumb_width] [dict get $back thumb_height]
    } -result [list [list $thumb_uri image/jpeg 160 90] $thumb_uri 160 90]

# The cap is the reader's (MergeThumbnail): 21848 base64 characters, which
# hold 16 KiB and, in the last group, up to two bytes more.
test sfs-data-thumbnail-cap {a thumbnail of at most 21848 base64 characters (16 KiB) goes inline as well, one group more goes by cid alone} \
    {*}$file_env -body {
        set url https://up.example/GET/pic.png
        lmap n {16384 16386 16387} {
            set b64 [binary encode base64 [string repeat x $n]]
            set share [dict create url $url path "" type image name pic.png size 99999 \
                mime image/png thumb data:image/jpeg\;base64,$b64 thumb_width 0 thumb_height 0 \
                kind "" duration 0]
            set s [$::_client message BuildMessageStanza wire bob@example.com $url o6-$n \
                chat bob@example.com "" "" "" 0 "" $url $share]
            lmap t [sfs_thumbs [lindex [xsearch $s file-sharing -ns urn:xmpp:sfs:0] 0]] {
                lindex [split [lindex $t 0] :] 0
            }
        }
    } -result {{cid data} {cid data} cid}

test sfs-share-without-a-thumbnail-names-no-data-thumbnail {a share with no usable thumbnail carries no data: URI either} \
    {*}$file_env -body {
        set url https://up.example/GET/pic.png
        set share [dict create url $url path "" type image name pic.png size 1 \
            mime image/png thumb "data:text/html;base64,SGk=" thumb_width 1 thumb_height 1 kind "" duration 0]
        set s [$::_client message BuildMessageStanza wire bob@example.com $url o7 \
            chat bob@example.com "" "" "" 0 "" $url $share]
        llength [xsearch $s file-sharing -ns urn:xmpp:sfs:0 file thumbnail -ns urn:xmpp:thumbs:1]
    } -result 0

# Dino's share (interop 184517, its one thumbnail a tiny PNG as a data: URI,
# no <data/>), in the clear and with an XEP-0448 source: the picture is
# drawn before anything is downloaded.
set dino_thumb {data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAMAAAADCAIAAADZSiLoAAAAA3NCSVQICAjb4U/gAAAAIUlEQVQImWPU1m4IYWAI+c/AwhDCAAEsDKEMDAwMDP8ZAEhTBC+NgREaAAAAAElFTkSuQmCC}
proc dino_share {source} {
    j message -from bob@example.com/dino -type chat {
        j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
            j file -ns urn:xmpp:file:metadata:0 {
                j media-type -body image/png
                j name -body pic.png
                j size -body 4321
                j thumbnail -ns urn:xmpp:thumbs:1 -uri $::dino_thumb \
                    -media-type image/png -width 3 -height 3
            }
            j sources { j #as-is $source }
        }
    }
}
test sfs-peer-data-thumbnail-read-before-download {a peer's data: thumbnail is on the attachment before its download, plain or with an XEP-0448 source} -body {
    lmap src [list [j url-data -ns http://jabber.org/protocol/url-data \
                        -target https://dl.example/GET/pic.png] [esfs_node]] {
        set a [lindex [ExtractAttachments [dino_share $src] ""] 0]
        list [string range [dict get $a url] 0 5] [expr {[dict get $a thumb] eq $::dino_thumb}] \
            [dict get $a thumb_width] [dict get $a thumb_height]
    }
} -result {{https: 1 3 3} {aesgcm 1 3 3}}

# ---- the host's small PNG thumbnail first (send_file -thumb-png, interop #66) ----
#
# Dino 0.5.1's parse_thumbnail takes only data:image/png and uses the first
# thumbnail it reads, so our JPEG ones drew there as a download button.
# A host may give a small PNG beside its thumbnail; wherever the share names
# a thumbnail, its XEP-0447 metadata names that PNG first, with the PNG's own
# size, then the JPEG ones as before. Where no thumbnail goes, nor does it.

# A 64x48 PNG header (signature, IHDR); nothing here decodes past it.
proc png_head_uri {w h} {
    set ihdr [binary format IuIuccccc $w $h 8 2 0 0 0]
    set bytes "\x89PNG\r\n\x1a\n[binary format Iu 13]IHDR$ihdr[binary format Iu 0]"
    return "data:image/png;base64,[binary encode base64 $bytes]"
}

test thumb-png-parts-checks {only a data:image/png of a PNG at most 64 px a side and 8 KiB is taken} -body {
    list [lrange [thumb_png_parts $::dino_thumb] 1 2] \
        [lrange [thumb_png_parts [png_head_uri 64 48]] 1 2] \
        [thumb_png_parts [png_head_uri 65 10]] \
        [thumb_png_parts [png_head_uri 0 10]] \
        [thumb_png_parts [string map {image/png image/jpeg} $::dino_thumb]] \
        [thumb_png_parts $::thumb_uri] \
        [thumb_png_parts "data:image/png;base64,[binary encode base64 [string repeat x 64]]"] \
        [thumb_png_parts "data:image/png;base64,[binary encode base64 [string repeat x 8200]]"] \
        [thumb_png_parts ""]
} -result {{3 3} {64 48} {} {} {} {} {} {} {}}

test sfs-outgoing-share-names-the-png-first {a plaintext share with a host PNG names it first in its XEP-0447 metadata, then the JPEG by cid and inline; SIMS and the BoB keep the JPEG alone; our reader still draws the JPEG} \
    {*}$file_env -body {
        set url https://up.example/GET/pic.png
        set share [dict create url $url path "" type image name pic.png size 1234 \
            mime image/png thumb $thumb_uri thumb_width 160 thumb_height 90 kind "" duration 0 \
            thumb_png $::dino_thumb]
        set s [$::_client message BuildMessageStanza wire bob@example.com $url o8 \
            chat bob@example.com "" "" "" 0 "" $url $share]
        set fs [lindex [xsearch $s file-sharing -ns urn:xmpp:sfs:0] 0]
        set back [lindex [ExtractAttachments $s $url] 0]
        list [sfs_thumbs $fs] \
            [lmap t [xsearch $s reference -ns urn:xmpp:reference:0 media-sharing \
                -ns urn:xmpp:sims:1 file thumbnail -ns urn:xmpp:thumbs:1] { xsearch $t -get @media-type }] \
            [lmap d [xsearch $s data -ns urn:xmpp:bob] { xsearch $d -get @type }] \
            [expr {[dict get $back thumb] eq $thumb_uri}] [dict get $back thumb_width]
    } -result [list [list [list $::dino_thumb image/png 3 3] \
        [list cid:[::tacky::bob::cid [binary decode base64 $thumb_b64]] image/jpeg 160 90] \
        [list $thumb_uri image/jpeg 160 90]] image/jpeg image/jpeg 1 160]

test sfs-encrypted-share-names-the-png-first {inside the envelope the host PNG comes first too, and a reader with no BoB bytes draws the larger JPEG, not the PNG} \
    {*}$file_env -body {
        set aes [aesgcm_url https://up.example/GET/pic.png $::sfs_iv $::sfs_key]
        set big [binary encode base64 [string repeat y 300]]
        set share [dict create url $aes path "" type image name pic.png size 1234 \
            mime image/png thumb data:image/jpeg\;base64,$big thumb_width 160 thumb_height 90 \
            kind "" duration 0 thumb_png $::dino_thumb]
        set nodes [$::_client message shares sealed $share]
        set fs [lindex $nodes 0]
        set m [j message -from me@example.com { j body -body $aes; j #as-is $fs }]
        set back [lindex [ExtractAttachments $m $aes] 0]
        list [lmap t [sfs_thumbs $fs] { lindex $t 1 }] \
            [string match data:image/png* [lindex [sfs_thumbs $fs] 0 0]] \
            [dict get $back thumb] [dict get $back thumb_width]
    } -result [list {image/png image/jpeg image/jpeg} 1 data:image/jpeg\;base64,[binary encode base64 [string repeat y 300]] 160]

test sfs-png-only-where-a-thumbnail-goes {no thumbnail before means no PNG now in XEP-0447: a share without a usable thumbnail names none; an aesgcm:// share in the clear (a host's url) carries only the tiny PNG, in a sourceless SIMS, never the JPEG (since 1.3.0, test_never_plain)} \
    {*}$file_env -body {
        set url https://up.example/GET/pic.png
        set share [dict create url $url path "" type image name pic.png size 1 \
            mime image/png thumb "" thumb_width 0 thumb_height 0 kind "" duration 0 \
            thumb_png $::dino_thumb]
        set s [$::_client message BuildMessageStanza wire bob@example.com $url o9 \
            chat bob@example.com "" "" "" 0 "" $url $share]
        set aes [aesgcm_url https://up.example/GET/pic.png $::sfs_iv $::sfs_key]
        set share2 [dict create url $aes path "" type image name pic.png size 1 \
            mime image/png thumb $thumb_uri thumb_width 160 thumb_height 90 kind "" duration 0 \
            thumb_png $::dino_thumb]
        set s2 [$::_client message BuildMessageStanza wire bob@example.com $aes o10 \
            chat bob@example.com "" "" "" 0 "" $aes $share2]
        list [llength [xsearch $s file-sharing -ns urn:xmpp:sfs:0 file thumbnail -ns urn:xmpp:thumbs:1]] \
            [llength [xsearch $s2 file-sharing -ns urn:xmpp:sfs:0]] \
            [lmap t [xsearch $s2 reference -ns urn:xmpp:reference:0 media-sharing -ns urn:xmpp:sims:1 \
                file thumbnail -ns urn:xmpp:thumbs:1] { xsearch $t -get @media-type }] \
            [string match *image/jpeg* $s2] [llength [xsearch $s2 data -ns urn:xmpp:bob]]
    } -result {0 0 image/png 0 0}

test message-sendfile-keeps-the-png-off-the-host-view {send_file -thumb-png is kept on the row for the wire and not handed back in Attachment} \
    {*}$file_env -body {
    $::_client omemo set_enabled -jid bob@example.com -value 0
    $::_client message send_file -chat erin@example.com \
        -url https://dl.example/GET/pic.png -name pic.png -size 2048 -mime image/png \
        -thumb $::thumb_uri -thumb-width 160 -thumb-height 90 -thumb-png $::dino_thumb
    set row [lindex [up_ms get ids erin@example.com \
        [list [up_ms maxTimestamp erin@example.com]]] 0]
    set att [lindex [dict get $row content attachments] 0]
    list [dict exists $att thumb_png] [expr {[dict get $att thumb] eq $::thumb_uri}]
} -result {0 1}

# ---- a note's length and kind on the wire (XEP-0446 <length/>, SFS inline) ---
#
# Before 2026-09-28 neither `kind` nor `duration` reached the stanza, so a
# voice note from us arrived at another client as a bare audio file, and a
# clip from anyone had no length to draw. Now the share (shares.tcl `sfs`) writes the length
# and `MergeMediaKind` reads it back, with the kind from the disposition.

test file-sfs-writes-length {a share with a duration carries <length/> in milliseconds, and a note is inline} {*}$file_env -body {
    set node [$::_client message shares sfs [dict create url https://dl.example/GET/v.ogg \
        name v.ogg mime audio/ogg size 10 kind voice duration 2300]]
    list [xsearch $node -get @disposition] [xsearch $node file length -get body]
} -result {inline 2300}

test file-sfs-no-length-without-duration {a share without a duration writes no <length/>} {*}$file_env -body {
    set node [$::_client message shares sfs [dict create url https://dl.example/GET/doc.pdf \
        name doc.pdf mime application/pdf size 10]]
    list [xsearch $node -get @disposition] [llength [xsearch $node file length]]
} -result {attachment 0}

test file-sfs-reads-length-and-note-kinds {an inbound inline SFS share: audio is a voice note, video a video note, each with its length} -body {
    set stanza [j message -from bob@example.com -type chat {
        j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
            j file -ns urn:xmpp:file:metadata:0 {
                j media-type -body audio/ogg
                j name -body v.ogg
                j length -body 2300
            }
            j sources -ns urn:xmpp:sfs:0 {
                j url-data -ns http://jabber.org/protocol/url-data -target https://dl.example/GET/v.ogg
            }
        }
        j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
            j file -ns urn:xmpp:file:metadata:0 {
                j media-type -body video/mp4
                j name -body v.mp4
                j length -body 4100
            }
            j sources -ns urn:xmpp:sfs:0 {
                j url-data -ns http://jabber.org/protocol/url-data -target https://dl.example/GET/v.mp4
            }
        }
        j file-sharing -ns urn:xmpp:sfs:0 -disposition attachment {
            j file -ns urn:xmpp:file:metadata:0 {
                j media-type -body video/mp4
                j name -body film.mp4
                j length -body 90000
            }
            j sources -ns urn:xmpp:sfs:0 {
                j url-data -ns http://jabber.org/protocol/url-data -target https://dl.example/GET/film.mp4
            }
        }
    }]
    lmap att [ExtractSfsAttachments $stanza] {
        list [dict get $att name] [dict get $att kind] [dict get $att duration]
    }
} -result {{v.ogg voice 2300} {v.mp4 video_note 4100} {film.mp4 {} 90000}}

# Beside a legacy ciphertext the share is SIMS (shares.tcl simsBare), which has
# no disposition: our reader takes a sourceless SIMS with a <length/> as a
# note. So only a note may carry one there -- a plain clip or song sent
# with its length (the hosts measure every video's) came back to our own
# readers as a video note or a voice note.
proc legacy_sims_back {share} {
    set aes [aesgcm_url https://up.example/GET/[dict get $share name] $::sfs_iv $::sfs_key]
    set node [$::_client message shares simsBare [dict replace $share url $aes]]
    set m [j message -from bob@example.com -type chat { j body -body $aes; j #as-is $node }]
    set att [lindex [ExtractSimsAttachments $m $aes] 0]
    list [llength [xsearch $node media-sharing file length]] [dict get $att kind] [dict get $att duration]
}

test file-legacy-sims-clip-is-no-video-note {a clip with a length beside a legacy ciphertext reads back as a clip, not a video note} \
    {*}$file_env -body {
        legacy_sims_back [dict create name film.mp4 mime video/mp4 size 10 kind "" duration 90000]
    } -result {0 {} 0}

test file-legacy-sims-song-is-no-voice-note {an audio file with a length beside a legacy ciphertext reads back as a file, not a voice note} \
    {*}$file_env -body {
        legacy_sims_back [dict create name song.mp3 mime audio/mpeg size 10 kind "" duration 200000]
    } -result {0 {} 0}

test file-legacy-sims-notes-keep-their-kind {a voice note and a video note beside a legacy ciphertext read back as notes with their length} \
    {*}$file_env -body {
        list [legacy_sims_back [dict create name v.m4a mime audio/mp4 size 10 kind voice duration 2300]] \
             [legacy_sims_back [dict create name c.mp4 mime video/mp4 size 10 kind video_note duration 4100]]
    } -result {{1 voice 2300} {1 video_note 4100}}

test file-sims-audio-with-length-is-a-note {a SIMS share has no disposition: audio with a length is a voice note, video is just a clip} -body {
    list [MergeMediaKind [dict create kind "" mime audio/ogg duration 0] 1500 ""] \
         [dict get [MergeMediaKind [dict create kind "" mime video/mp4 duration 0] 1500 ""] kind] \
         [dict get [MergeMediaKind [dict create kind "" mime audio/ogg duration 0] "" ""] kind] \
         [dict get [MergeMediaKind [dict create kind video_note mime video/mp4 duration 0] 7 attachment] kind]
} -result {{kind voice mime audio/ogg duration 1500} {} {} video_note}

# --- an animation (https://ns.another.im/animation/0 in the <file/>) ------------------------
#
# A GIF that is a silent MP4 (Telegram's, through tackygram) is shared as a
# video attachment; the hint in its XEP-0446 <file/> makes it `animation`,
# drawn playing, muted and looping. Only a video or a GIF picture takes it.

proc anim_share {disposition mime name {hint 1}} {
    return [list $disposition $mime $name $hint]
}

proc anim_stanza {shares} {
    j message -from bob@example.com -type chat {
        foreach s $shares {
            lassign $s disposition mime name hint
            j file-sharing -ns urn:xmpp:sfs:0 -disposition $disposition {
                j file -ns urn:xmpp:file:metadata:0 {
                    j media-type -body $mime
                    j name -body $name
                    j width -body 480
                    j height -body 854
                    j length -body 2400
                    if {$hint} { j animation -ns https://ns.another.im/animation/0 }
                }
                j sources -ns urn:xmpp:sfs:0 {
                    j url-data -ns http://jabber.org/protocol/url-data -target https://dl.example/GET/$name
                }
            }
        }
    }
}

test file-sfs-animation-hint {an SFS share with https://ns.another.im/animation/0 is an animation (a video or a GIF), with its pixels and length; without it a clip; on audio (a voice note by its length, as without it) or a PDF the hint is ignored} -body {
    set stanza [anim_stanza [list \
        [anim_share attachment video/mp4 IMG_5649.MOV] \
        [anim_share attachment image/gif a.gif] \
        [anim_share attachment video/mp4 film.mp4 0] \
        [anim_share attachment audio/ogg s.ogg] \
        [anim_share attachment application/pdf d.pdf]]]
    lmap att [ExtractSfsAttachments $stanza] {
        list [dict get $att name] [dict get $att kind] [dict get $att width] [dict get $att height] [dict get $att duration]
    }
} -result {{IMG_5649.MOV animation 480 854 2400} {a.gif animation 480 854 2400} {film.mp4 {} 480 854 2400} {s.ogg voice 480 854 2400} {d.pdf {} 480 854 2400}}

test file-sfs-animation-beats-inline {an inline video with the hint is an animation, not a video note} -body {
    set att [lindex [ExtractSfsAttachments [anim_stanza [list [anim_share inline video/mp4 g.mp4]]]] 0]
    dict get $att kind
} -result animation

test file-sims-animation-hint {a SIMS share's <file/> with the hint is an animation too} -body {
    set m [j message -from bob@example.com -type chat {
        j body -body https://dl.example/GET/g.mp4
        j reference -ns urn:xmpp:reference:0 -type data {
            j media-sharing -ns urn:xmpp:sims:1 {
                j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                    j media-type -body video/mp4
                    j name -body g.mp4
                    j animation -ns https://ns.another.im/animation/0
                }
                j sources { j reference -ns urn:xmpp:reference:0 -type data -uri https://dl.example/GET/g.mp4 }
            }
        }
    }]
    dict get [lindex [ExtractSimsAttachments $m https://dl.example/GET/g.mp4] 0] kind
} -result animation

# --- sending one (message send_file -animation 1, since 1.3.0) -----------------
#
# The hint is written in every <file/> of the share: XEP-0447's (in the clear,
# inside the OMEMO 2 envelope, a direct file's) and XEP-0385's (beside the
# OOB, beside a legacy ciphertext). Only a GIF, a WebM or an MP4 goes so.

proc anim_newest {client chat} {
    set row [lindex [$client message messagestore get ids $chat \
        [list [$client message messagestore maxTimestamp $chat]]] 0]
    lindex [dict get $row content attachments] 0
}

test file-send-animation-is-read-back-as-one {a WebM sent with -animation 1 carries https://ns.another.im/animation/0 in its XEP-0447 and XEP-0385 <file/>s; our row and a second client's row of the same stanza are kind animation, the media type and name unchanged} \
    {*}$file_env -body {
        $::_client omemo set_enabled -jid bob@test.example.com -value 0
        $::_client conn clear
        $::_client message send_file -chat bob@test.example.com -animation 1 \
            -url https://dl.example/GET/cat.webm -name cat.webm -size 4096 -width 320 -height 240
        set st [lindex [$::_client conn get_written] end]
        set res [list \
            [llength [xsearch $st file-sharing -ns urn:xmpp:sfs:0 file animation -ns https://ns.another.im/animation/0]] \
            [llength [xsearch $st reference media-sharing file animation -ns https://ns.another.im/animation/0]]]
        set mine [anim_newest $::_client bob@test.example.com]
        lappend res [dict get $mine kind] [dict get $mine mime]
        tacky account add -acc bob@test.example.com
        set b [tacky client bob@test.example.com]
        dict set st attrs from user@test.example.com/res
        dict set st attrs to bob@test.example.com
        $b conn feed $st
        set theirs [anim_newest $b user@test.example.com]
        lappend res [dict get $theirs kind] [dict get $theirs mime] [dict get $theirs name] \
            [dict get $theirs width]
    } -result {1 1 animation video/webm animation video/webm cat.webm 320}

test file-send-animation-of-a-gif-path {a GIF on disk sent with -animation 1 is an animation row of type image/gif, uploading} \
    {*}$file_env -body {
        $::_client omemo set_enabled -jid bob@example.com -value 0
        set path [file join [temporaryDirectory] anim-a.gif]
        set fh [open $path wb]; puts -nonewline $fh GIF89a-bytes; close $fh
        $::_client message send_file -chat bob@example.com -path $path -animation 1
        set att [anim_newest $::_client bob@example.com]
        file delete $path
        list [dict get $att kind] [dict get $att mime] [dict get $att type]
    } -result {animation image/gif image}

test file-send-animation-refuses-other-types {-animation 1 on a PDF, a PNG or a voice note is refused in words and nothing is stored or sent; send_album refuses such a file too} \
    {*}$file_env -body {
        $::_client omemo set_enabled -jid dave@example.com -value 0
        $::_client conn clear
        set res {}
        lappend res [catch {$::_client message send_file -chat dave@example.com -animation 1 \
            -url https://dl.example/GET/report.pdf} m] $m
        lappend res [catch {$::_client message send_file -chat dave@example.com -animation 1 \
            -url https://dl.example/GET/p.png -mime image/png} m] $m
        lappend res [catch {$::_client message send_file -chat dave@example.com -animation 1 \
            -url https://dl.example/GET/v.webm -kind voice} m] $m
        lappend res [catch {$::_client message send_album -chat dave@example.com -files [list \
            [dict create url https://dl.example/GET/a.gif animation 1] \
            [dict create url https://dl.example/GET/b.pdf animation 1]]} m] $m
        lappend res [expr {[$::_client message messagestore maxTimestamp dave@example.com] in {{} 0}}] \
            [llength [$::_client conn get_written]]
    } -result {1 {send_file: an animation is a GIF, WebM or MP4 file, not application/pdf} 1 {send_file: an animation is a GIF, WebM or MP4 file, not image/png} 1 {send_file: an animation cannot also be a voice} 1 {send_album: an animation is a GIF, WebM or MP4 file, not application/pdf} 1 0}

test file-share-nodes-carry-the-animation-hint {SfsNode (in the clear, the OMEMO 2 envelope's, a direct file's) and the legacy SIMS beside a ciphertext write the hint for an animation and only for one} \
    {*}$file_env -body {
        set a [dict create url https://dl.example/GET/g.mp4 name g.mp4 mime video/mp4 size 9 kind animation]
        set v [dict replace $a kind ""]
        lmap share [list $a $v] {
            list [llength [xsearch [$::_client message shares sfs $share] file animation -ns https://ns.another.im/animation/0]] \
                [llength [xsearch [$::_client message shares simsBare $share] media-sharing file animation -ns https://ns.another.im/animation/0]]
        }
    } -result {{1 1} {0 0}}


# --- The host that answered ----------------------------------------------------
#
# The builtin client's `done` names the URL that answered after redirects;
# the host gate judged the URL the message named. An automatic fetch a
# redirect carried to a host the gate refuses is dropped at landing; one
# kept within the account's domain, and the user's own download, are kept.

proc af_land_from {url answered auto} {
    set full [$::_client file AttachPath $url]
    file mkdir [file dirname $full]
    catch {file delete -- $full}
    set id [$::_client file NewTransfer download $url]
    $::_client file SetTransfer $id auto $auto
    $::_client file SetTransfer $id tmpfile $full.part
    set fh [open $full.part wb]; puts -nonewline $fh "bytes"; close $fh
    $::_client file OnDownloaded $id $full tok0 [dict create status ok code 200 url $answered]
    list [af_last] onDisk=[file exists $full] part=[file exists $full.part]
}

test file-autofetch-redirected-to-a-foreign-host-is-dropped {an automatic fetch answered by a host outside the account's domain ends idle with nothing on disk} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        af_land_from https://upload.test.example.com/r1.png https://cdn.elsewhere.example/r1.png 1
    } -result {{idle {}} onDisk=0 part=0}

test file-autofetch-redirected-within-the-domain-is-kept {an automatic fetch answered by another host of the account's domain lands} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        af_land_from https://upload.test.example.com/r2.png https://files.test.example.com/r2.png 1
    } -result {{done {}} onDisk=1 part=0}

test file-manual-download-redirected-elsewhere-is-kept {the user's own download keeps the file wherever it was answered from, and a done without a url is judged on nothing} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        list [af_land_from https://upload.test.example.com/r3.png https://cdn.elsewhere.example/r3.png 0] \
             [af_land_from https://upload.test.example.com/r4.png "" 1]
    } -result {{{done {}} onDisk=1 part=0} {{done {}} onDisk=1 part=0}}

# --- Redirects judged before they are dialed (review 2026-09-29 tcl L8) ------
#
# Over the builtin backend with an account on 127.0.0.1, so a local server is
# within the account's domain: it redirects to `localhost`, a host the gate
# refuses. The automatic fetch must end idle without connecting there; the
# user's own download follows the same redirect.

proc rd_server {reply} {
    set ::_rd_accepts($reply) 0
    set srv [socket -server [list apply {{reply ch a p} {
        incr ::_rd_accepts($reply)
        fconfigure $ch -translation binary -blocking 0
        fileevent $ch readable [list apply {{reply ch} {
            append ::_rd_buf($ch) [read $ch]
            if {[string first "\r\n\r\n" $::_rd_buf($ch)] < 0 && ![eof $ch]} return
            fileevent $ch readable {}
            puts -nonewline $ch [subst $reply]
            catch {close $ch}
        }} $reply $ch]
    }} $reply] -myaddr 127.0.0.1 0]
    return [list $srv [lindex [fconfigure $srv -sockname] 2]]
}

proc rd_wait {url} {
    set deadline [expr {[clock milliseconds] + 5000}]
    while {[clock milliseconds] < $deadline} {
        if {[lindex [af_last] 0] in {idle done failed}} break
        set ::_rd_tick 0; after 20 {set ::_rd_tick 1}; vwait ::_rd_tick
    }
    return [af_last]
}

set rd_env [tacky_env -mock conn -account user@127.0.0.1 -capture-emit 1]

test file-autofetch-foreign-redirect-is-never-dialed \
    {an automatic fetch redirected outside the account's domain ends idle and the foreign host gets no connection} \
    {*}$rd_env -body {
        af_policy anyone
        lassign [rd_server "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"] s2 p2
        set ::_rd_to http://localhost:$p2/far.png
        lassign [rd_server "HTTP/1.1 302 Found\r\nLocation: \$::_rd_to\r\nContent-Length: 0\r\n\r\n"] s1 p1
        set url http://127.0.0.1:$p1/near.png
        $::_client file download -url $url -auto 1 -from friend@127.0.0.1
        set last [rd_wait $url]
        set full [$::_client file AttachPath $url]
        set far [array get ::_rd_accepts "HTTP/1.1 200*"]
        close $s1; close $s2
        list $last [lindex $far 1] [file exists $full] [file exists $full.part]
    } -result {{idle {}} 0 0 0}

test file-manual-download-follows-a-foreign-redirect \
    {the user's own download follows a redirect to any host and lands} \
    {*}$rd_env -body {
        lassign [rd_server "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"] s2 p2
        set ::_rd_to http://localhost:$p2/far2.png
        lassign [rd_server "HTTP/1.1 302 Found\r\nLocation: \$::_rd_to\r\nContent-Length: 0\r\n\r\n"] s1 p1
        set url http://127.0.0.1:$p1/near2.png
        $::_client file download -url $url
        set last [rd_wait $url]
        close $s1; close $s2
        list $last [expr {[lindex [array get ::_rd_accepts "HTTP/1.1 200*"] 1] >= 1}]
    } -result {{done {}} 1}

# The disk cache for plain media (the user, 2026-11-28: "pictures take ~5 s
# to load even when encryption is off; the cache doesn't seem to work"): a
# plain (non-OMEMO) picture once downloaded is answered from disk by every
# later `download` -- the host's own again, and an automatic one -- with no
# second request, the file plaintext at rest as a plain download is.
test file-plain-media-is-a-disk-hit-the-second-time \
    {a plain picture downloaded once is served from disk on the next download, a tap's or an automatic one, with no second request to its host} \
    {*}$rd_env -body {
        lassign [rd_server "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: 8\r\n\r\npngbytes"] s1 p1
        set url http://127.0.0.1:$p1/plain-hit.png
        $::_client file download -url $url
        set first [rd_wait $url]
        set full [$::_client file AttachPath $url]
        set ::_hit {}
        $::_client file download -url $url -command {apply {{p} {lappend ::_hit tap $p}}}
        $::_client file download -url $url -auto 1 -from friend@127.0.0.1 \
            -command {apply {{p} {lappend ::_hit auto $p}}}
        set deadline [expr {[clock milliseconds] + 5000}]
        while {[llength $::_hit] < 4 && [clock milliseconds] < $deadline} {
            set ::_rd_tick 0; after 20 {set ::_rd_tick 1}; vwait ::_rd_tick
        }
        set accepts [lindex [array get ::_rd_accepts "HTTP/1.1 200*"] 1]
        close $s1
        list $first $accepts [lmap {k p} $::_hit {list $k [expr {$p eq $full}]}] \
            [expr {[up_readb $full] eq "pngbytes"}] [dict get [$::_client file describe -url $url] encrypted]
    } -result {{done {}} 1 {{tap 1} {auto 1}} 1 0}

# Strangers never auto-download (the user, 2026-10-27), not even from our
# own server; a contact's file there lands.
test file-autofetch-own-server-file-from-a-stranger-waits \
    {under contacts, a stranger's file on our own server waits for a tap; a contact's is fetched by itself} \
    {*}$rd_env -body {
        af_policy contacts
        lassign [rd_server "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"] s1 p1
        set url http://127.0.0.1:$p1/gw.png
        $::_client file download -url $url -auto 1 -from stranger@elsewhere.example
        set stranger [rd_wait $url]
        set url2 http://127.0.0.1:$p1/gw2.png
        af_contact friend@elsewhere.example both
        $::_client file download -url $url2 -auto 1 -from friend@elsewhere.example
        set friend [rd_wait $url2]
        close $s1
        list $stranger $friend
    } -result {{idle {}} {done {}}}

# --- What a download is checked against before it is kept -----------------
#
# The audit of 2026-09-30: an OMEMO download kept as ciphertext was filed with its
# tag unchecked, and the hash a share advertised was never read.

proc flip_byte {bytes at} {
    binary scan $bytes c* vals
    lset vals $at [expr {([lindex $vals $at] ^ 0x01) & 0xff}]
    return [binary format c* $vals]
}

proc sha_pair {algo bytes} { list $algo [binary encode base64 [hash_digest $algo $bytes]] }

test file-download-aesgcm-tampered "an OMEMO download whose GCM tag fails is refused, nothing kept, no key row" \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    lassign [image_share] png ct url
    set ev [land $url [flip_byte $ct 20]]
    set full [$::_client file AttachPath $url]
    list [dict get $ev -state] [string match "decrypt:*" [dict get $ev -error]] \
        [file exists $full] [file exists $full.part] \
        [$::_client file AttachKeyRow [$::_client file UrlHash $url]]
} -result {failed 1 0 0 {}}

test file-download-checks-the-advertised-hash {a download whose bytes do not hash to what its share said is refused; a matching one is kept} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    set url https://up.test.example.com/h/doc.pdf
    $::_client file ExpectHashes -url $url -hashes [list [sha_pair sha-256 "the real bytes"]]
    set bad [land $url "other bytes"]
    set badKept [file exists [$::_client file AttachPath $url]]
    set good [land $url "the real bytes"]
    list [dict get $bad -state]/[dict get $bad -error] $badKept [dict get $good -state]
} -result {{failed/hash mismatch} 0 done}

# What a forward tells of a file (issue #131, shares.tcl withHash).
test file-forward-hashes {the hashes told of a file forwarded: before a download the share's own sender's, sha-1 too, less a function named twice, an unknown one and one of the wrong length; none that a download did not match, until one does; once here the SHA-256 of the plaintext, sealed at rest or not, leaving no plaintext behind} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    lassign [image_share] png ct url
    set alice alice@example.com
    set sha1 [list sha-1 [binary encode base64 [string repeat x 20]]]
    set out {}
    $::_client file ExpectHashes -url $url -from mallory@example.com -hashes [list [sha_pair sha-512 bogus]]
    lappend out [$::_client file ForwardHashes $url $alice]
    $::_client file ExpectHashes -url $url -from $alice -hashes [list $sha1 {md5 AAAA} {sha3-512 AAAA} {sha-256 ???} \
        [sha_pair sha-512 a]]
    $::_client file ExpectHashes -url $url -from $alice -hashes [list [sha_pair sha-512 b]]
    lappend out [expr {[$::_client file ForwardHashes $url $alice/phone] eq [list $sha1]}] \
        [$::_client file ForwardHashes $url ""]
    # The two sha-512 fail it; the sha-1 judged nothing but went with them.
    lappend out [dict get [land $url $ct "" $alice] -state] [$::_client file ForwardHashes $url $alice]
    lassign [image_share other.png] png2 ct2 url2
    set real [sha_pair sha-256 $png2]
    $::_client file ExpectHashes -url $url2 -from $alice -hashes [list $real]
    lappend out [expr {[$::_client file ForwardHashes $url2 $alice] eq [list $real]}]
    $::_client file NoteHashVerdict $url2 [list $real] mismatch
    lappend out [$::_client file ForwardHashes $url2 $alice]
    lappend out [dict get [land $url2 $ct2 "" $alice] -state] [$::_client file FailedHashes $url2]
    set sealed [expr {[$::_client file AttachKeyRow [$::_client file UrlHash $url2]] ne {}}]
    lappend out $sealed [expr {[$::_client file ForwardHashes $url2 ""] eq [list $real]}]
    set full [$::_client file AttachPath $url2]
    lappend out [glob -nocomplain -directory [$::_client file ScratchRoot] *]
    keep_decrypted 1
    lappend out [expr {[$::_client file ForwardHashes $url2 ""] eq [list $real]}] [expr {[up_readb $full] eq $ct2}]
    keep_decrypted ""
    set out
} -result {{} 1 {} failed {} 1 {} done {} 1 1 {} 1 1}

# The review of issue #131: a forward read the file whole each time.
proc fh_counted {script} {
    set ::fh_reads 0
    foreach p {::tacky::omemo::media_digest_file ::sha256_file_b64 ::read_file} {
        rename $p ${p}_real
        proc $p args "incr ::fh_reads; uplevel 1 \[list ${p}_real {*}\$args\]"
    }
    try { uplevel 1 $script } finally {
        foreach p {::tacky::omemo::media_digest_file ::sha256_file_b64 ::read_file} {
            rename $p {}
            rename ${p}_real $p
        }
    }
    return $::fh_reads
}
proc fh_hash {url} { lindex [$::_client file ForwardHashes $url alice@example.com] 0 }

test file-forward-hash-is-the-downloads {the SHA-256 a forward tells is taken as the download is checked: in the one pass that opens a sealed share, sha-1 alone advertised, with no plaintext written; the sender's own for a plain file that matched it; a forward then reads nothing} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    lassign [image_share] png ct url
    $::_client file ExpectHashes -url $url -from alice@example.com \
        -hashes [list [list sha-1 [binary encode base64 [string repeat x 20]]]]
    set out [fh_counted { set ev [land $url $ct "" alice@example.com] }]
    lappend out [dict get $ev -state] \
        [fh_counted { set told [list [fh_hash $url] [fh_hash $url]] }] \
        [expr {$told eq [lrepeat 2 [sha_pair sha-256 $png]]}]
    set url2 https://up.test.example.com/h/doc.pdf
    $::_client file ExpectHashes -url $url2 -from alice@example.com \
        -hashes [list [sha_pair sha-512 "the bytes"] [sha_pair sha-256 "the bytes"]]
    land $url2 "the bytes" "" alice@example.com
    lappend out [fh_counted { set told [fh_hash $url2] }] [expr {$told eq [sha_pair sha-256 "the bytes"]}]
    # A copy that fails later is not vouched for by the old record.
    $::_client file ExpectHashes -url $url2 -from alice@example.com -hashes [list [sha_pair sha-512 "x"]]
    land $url2 "other bytes" "" alice@example.com
    lappend out [$::_client file Sha256Of $url2]
    $::_client file uncache -url $url
    lappend out [$::_client file Sha256Of $url]
} -result {1 done 0 1 0 1 {} {}}

test file-forward-hash-of-an-older-file-is-read-once {a file kept before its hash was is read once however often it is forwarded, as it lies on disk: sealed under its row, a plaintext still to be sealed (left so), one another account sealed, and our own file; no scratch copy is made} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    set out {}
    foreach kind {sealed plaintext rowless own} {
        lassign [image_share $kind.png] png ct url
        land $url $ct
        $::_client file RecordSha256 $url ""
        set full [$::_client file AttachPath $url]
        set hash [$::_client file UrlHash $url]
        if {$kind in {plaintext rowless}} { $::_client file DropAttachKey $hash }
        if {$kind eq "plaintext"} { set f [open $full wb]; puts -nonewline $f $png; close $f }
        set path ""
        if {$kind eq "own"} { file delete $full; set path $full.own; set f [open $path wb]; puts -nonewline $f $png; close $f }
        set before [if {$path eq ""} {up_readb $full}]
        set row [$::_client file AttachKeyRow $hash]
        set told [$::_client file ForwardHashes $url "" $path]
        lappend out [expr {$told eq [list [sha_pair sha-256 $png]]}] \
            [fh_counted { $::_client file ForwardHashes $url "" $path }] \
            [expr {$row eq [$::_client file AttachKeyRow $hash] && ($path ne "" || [up_readb $full] eq $before)}]
    }
    lappend out [set [$::_client.file.reading info vars ScratchDir]]
} -result {1 0 1 1 0 1 1 0 1 1 0 1 {}}

# Attachment.verified: the <Update>, `file describe` and `message media`
# say alike whether a kept download's bytes were checked.
proc verified_facts {url ev} {
    $::_client message messagestore store [list [dict create timestamp 1000000 \
        chat_jid bob@example.com from_jid bob@example.com/pc body $url server_id s1 own_id "" \
        raw_xml "" attachments [list [dict create url $url path "" type file name [file tail $url] \
            size 4 mime application/octet-stream thumb "" thumb_width 0 thumb_height 0 kind "" duration 0]]]]
    set att [lindex [dict get [lindex [$::_client message media -chat bob@example.com] 0] content attachments] 0]
    list [dict get $ev -state] [dict get $ev -verified] \
        [dict get [$::_client file describe -url $url] verified] [dict get $att verified]
}

test file-download-with-an-advertised-hash-is-verified {a download whose bytes match the hash its share advertised is kept verified} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    set url https://up.test.example.com/h/signed.pdf
    $::_client file ExpectHashes -url $url -hashes [list [sha_pair sha-256 "the real bytes"]]
    verified_facts $url [land $url "the real bytes"]
} -result {done 1 1 1}

test file-download-without-an-advertised-hash-is-unverified {a plain download whose share gave no hash is kept, unverified, and so is one hashed only in a function we lack} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    set url https://up.test.example.com/h/plain.pdf
    set a [verified_facts $url [land $url "some bytes"]]
    set url2 https://up.test.example.com/h/odd.pdf
    $::_client file ExpectHashes -url $url2 -hashes {{md5 AAAA}}
    set ev [land $url2 "other bytes"]
    list $a [dict get $ev -state]/[dict get $ev -verified] \
        [dict get [$::_client file describe -url $url2] verified]
} -result {{done 0 0 0} done/0 0}

# A user's download has no size cap, and every plain one was read whole
# into memory on landing (the files audit, 5): one with no hash to check it
# by is kept without reading it now.
test file-plain-download-without-a-hash-is-not-read {a plain download lands without its bytes being read whole: with no advertised hash it is not read, with one it is hashed in pieces} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set ::_reads 0
        rename ::read_file ::_real_read_file
        proc ::read_file {path} {
            if {[string match *.part $path]} { incr ::_reads }
            ::_real_read_file $path
        }
        try {
            set url https://up.test.example.com/h/big.mp4
            set a [dict get [land $url "movie bytes"] -state]
            set unread $::_reads
            set url2 https://up.test.example.com/h/hashed.mp4
            $::_client file ExpectHashes -url $url2 -hashes [list [sha_pair sha-256 "movie"]]
            set b [dict get [land $url2 "movie"] -state]
        } finally {
            rename ::read_file {}
            rename ::_real_read_file ::read_file
        }
        list $a $unread [expr {[up_readb [$::_client file AttachPath $url]] eq "movie bytes"}] \
            $b $::_reads
    } -result {done 0 1 done 0}

test file-download-of-an-omemo-share-is-verified-by-its-tag {an aesgcm download whose GCM tag holds is verified with no hash advertised} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    lassign [image_share other.png] png2 ct2 url2
    set b [dict get [land $url2 $ct2] -verified]
    set c [dict get [$::_client file describe -url $url2] verified]
    $::_client file uncache -url $url2
    list $b $c [dict get [$::_client file describe -url $url2] verified]
} -result {1 1 0}

test file-download-checks-the-plaintext-of-an-encrypted-share {an OMEMO share's advertised hash is of its plaintext} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    lassign [image_share] png ct url
    $::_client file ExpectHashes -url $url -hashes [list [sha_pair sha3-256 $png]]
    set ok [dict get [land $url $ct] -state]
    $::_client file uncache -url $url
    lassign [image_share other.png] png2 ct2 url2
    $::_client file ExpectHashes -url $url2 -hashes [list [sha_pair sha3-256 $ct2]]
    set wrong [land $url2 $ct2]
    list $ok [dict get $wrong -state]/[dict get $wrong -error]
} -result {done {failed/hash mismatch}}

test file-expect-hashes-accumulates {two shares that disagree about a url's hash make its download refuse} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    set url https://up.test.example.com/h/two.bin
    $::_client file ExpectHashes -url $url -hashes [list [sha_pair sha-256 "bytes"]]
    $::_client file ExpectHashes -url $url -hashes [list [sha_pair sha-256 "bytes"]]
    set one [llength [$::_client file ExpectedHashes $url]]
    $::_client file ExpectHashes -url $url -hashes [list [sha_pair sha-256 "forged"]]
    set ev [land $url "bytes"]
    list $one [llength [$::_client file ExpectedHashes $url]] [dict get $ev -state] \
        [$::_client file ExpectedHashes p2p:00/x.png]
} -result {1 2 failed {}}

# Anyone can repeat a url, so one sender's hashes never judge another's
# share: a stranger who named a url with a bogus <hash/> made its download
# refuse for good (the files audit, 4). The share being downloaded is what
# counts: its sender's hashes when the download names it (-from), and with
# no sender named, none of a named sender's (JudgingHashes).
proc record_shared_hashes {url} {
    $::_client file ExpectHashes -url $url -hashes [list [sha_pair sha-256 "the bytes"]] \
        -from alice@example.com
    $::_client file ExpectHashes -url $url -hashes [list [sha_pair sha-256 "bogus"]] \
        -from room@conf.example.com/mallory
}
test file-expect-hashes-are-kept-per-sender \
    {a stranger's bogus hash for a url does not refuse a download of another sender's share of it, and still refuses one of the stranger's} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set url https://up.test.example.com/h/shared.bin
        set res {}
        foreach from {alice@example.com/phone room@conf.example.com/mallory carol@example.com} {
            record_shared_hashes $url
            set ev [land $url "the bytes" "" $from]
            lappend res [dict get $ev -state]/[dict get $ev -verified]
            catch {$::_client file uncache -url $url}
        }
        record_shared_hashes $url
        # A share with no hash of its own is not judged by a stranger's.
        set url2 https://up.test.example.com/h/nohash.bin
        $::_client file ExpectHashes -url $url2 -hashes [list [sha_pair sha-256 "bogus"]] \
            -from mallory@example.com
        set ev [land $url2 "real bytes" "" bob@example.com]
        lappend res [dict get $ev -state]/[dict get $ev -verified] \
            [llength [$::_client file ExpectedHashes $url]] \
            [llength [$::_client file ExpectedHashes $url alice@example.com]]
    } -result {done/1 failed/0 done/0 done/0 2 1}

# The audit of 2026-10-02: a download that names no sender took every
# sender's hashes together, so a stranger's bogus one refused a share that
# gave none. With no sender named it is judged only by hashes recorded with
# no sender; a named sender's leave it kept, unverified.
test file-download-without-a-sender-is-not-refused-by-a-strangers-hash \
    {a download that names no sender is kept unverified when only a named sender's hash for its url mismatches, and is not vouched for by one that matches} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set url https://up.test.example.com/h/nosender.bin
        $::_client file ExpectHashes -url $url -hashes [list [sha_pair sha-256 "bogus"]] \
            -from mallory@example.com
        set a [land $url "real bytes"]
        set url2 https://up.test.example.com/h/nosender2.bin
        $::_client file ExpectHashes -url $url2 -hashes [list [sha_pair sha-256 "real bytes"]] \
            -from mallory@example.com
        set b [land $url2 "real bytes"]
        list [dict get $a -state]/[dict get $a -verified] \
            [file exists [$::_client file AttachPath $url]] \
            [dict get $b -state]/[dict get $b -verified]
    } -result {done/0 1 done/0}

test file-uncache-drops-the-urls-advertised-hashes \
    {uncache drops the hashes a url's shares advertised, the record from before they were kept per sender too, so a later download is not judged by them} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set url https://up.test.example.com/h/forgotten.bin
        $::_client file ExpectHashes -url $url -hashes [list [sha_pair sha-256 "bogus"]] \
            -from mallory@example.com
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] attachment_hash [$::_client file UrlHash $url] \
            [list [sha_pair sha-256 "old bogus"]]]]
        set before [llength [$::_client file ExpectedHashes $url]]
        $::_client file uncache -url $url
        set ev [land $url "real bytes" "" mallory@example.com]
        list $before [$::_client file ExpectedHashes $url] [dict get $ev -state]/[dict get $ev -verified]
    } -result {2 {} done/0}

test file-expect-hashes-of-a-record-from-before-per-sender {a url's hashes recorded before they were kept per sender still judge a download that names no sender, and do not refuse one that names a sender with none} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set url https://up.test.example.com/h/old.bin
        [$::_client store] commit [list [::tacky::core::storage::op_module_put_text \
            [$::_client account_id] attachment_hash [$::_client file UrlHash $url] \
            [list [sha_pair sha-256 "old bytes"]]]]
        set a [land $url "other bytes"]
        set b [land $url "other bytes" "" bob@example.com]
        list [dict get $a -state] [dict get $b -state]/[dict get $b -verified]
    } -result {failed done/0}

test sfs-received-hash-is-checked-on-download {the <hash/> of an incoming XEP-0447 share is what its download is checked against, and the row does not carry it} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    set url https://dl.example/GET/report.pdf
    $::_client conn feed [sfs_message -url $url -name report.pdf -mime application/pdf \
        -body $url -hashes [list [sha_pair sha-256 "the report"]]]
    set row [lindex [$::_client message messagestore rows bob@example.com] 0]
    set att [lindex [dict get $row attachments] 0]
    set ev [land $url "a forgery" "" bob@example.com/pc]
    list [dict exists $att hashes] [dict get $ev -state]/[dict get $ev -error]
} -result {0 {failed/hash mismatch}}

test sims-received-hash-is-checked-on-download {the <hash/> of an incoming XEP-0385 share is checked too} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    set url https://dl.example/GET/sims.pdf
    $::_client conn feed [j message -from bob@example.com -type chat {
        j body -body $url
        j reference -ns urn:xmpp:reference:0 -type data {
            j media-sharing -ns urn:xmpp:sims:1 {
                j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                    j name -body sims.pdf
                    j hash -ns urn:xmpp:hashes:2 -algo sha-256 \
                        -body [lindex [sha_pair sha-256 "the file"] 1]
                }
                j sources { j reference -ns urn:xmpp:reference:0 -type data -uri $url }
            }
        }
    }]
    list [dict get [land $url "not the file" "" bob@example.com] -state] \
        [dict get [land $url "the file" "" bob@example.com] -state]
} -result {failed done}

# --- Keys never reach a log (XEP-0454, ROBOTS.md rule 6) --------------------

test file-log-url-redacts-an-aesgcm-fragment {an aesgcm:// URL's key is never shown, nor any URL's path} -body {
    set frag [string repeat ab 44]
    list [log_url aesgcm://h/p/x.png#$frag] [log_url https://h/p/x.png#top] \
        [log_redact "fetch of aesgcm://h/x.png#$frag failed, and AESGCM://g/y#$frag too"] \
        [::tacky_bg::redact "download -url aesgcm://h/x.png#$frag -command {cb}"]
} -result {aesgcm://h/… https://h/… {fetch of aesgcm://h/x.png#<redacted> failed, and AESGCM://g/y#<redacted> too} {download -url aesgcm://h/x.png#<redacted> -command {cb}}}

# L-20 of the tackygram 0.5 audit: a gateway's media link is a signed token
# valid for a year, and an upload's or storage URL's path is its
# capability; a log line names the scheme and host alone.
test file-log-url-shows-scheme-and-host-only {a URL in a log line is its scheme, host and port: no path, query, fragment or user} -body {
    list [log_url https://tg.example.org:5444/tg/m/AAECAwQFBgcICQ/pic.jpg] \
        [log_url HTTPS://up.example.org/slot/abc?sig=x] [log_url https://user:pw@h.example] \
        [log_url https://h.example/] [log_url mxc://matrix.org/abc] [log_url "not a url"] [log_url ""]
} -result {https://tg.example.org:5444/… https://up.example.org/… https://h.example https://h.example/… mxc://matrix.org/… <url> <url>}

# One redaction serves the log lines, the traces and the stanza dumps
# (log_redact, log.tcl), so it ends where the URL does in each of them: in
# XML text and attributes, a JSON string, a Tcl list. The text after the URL
# is kept, and a URL already redacted is not redacted again.
test file-log-redact-ends-with-the-url {the fragment is cut at the end of the URL in XML, JSON and a list, and redacting twice changes nothing} -body {
    set frag [string repeat ab 44]
    set xml "<body>aesgcm://h/x.png#$frag</body><x url='aesgcm://h/y#$frag'/>"
    set json "\{\"url\":\"aesgcm://h/x.png#$frag\",\"n\":1\}"
    set lst "-url {aesgcm://h/x.png#$frag} -next 1"
    set once [lmap t [list $xml $json $lst] {log_redact $t}]
    list {*}$once [expr {[lmap t $once {log_redact $t}] eq $once}] \
        [expr {[::tacky_bg::redact $xml] eq [lindex $once 0]}]
} -result [list "<body>aesgcm://h/x.png#<redacted></body><x url='aesgcm://h/y#<redacted>'/>" \
    "\{\"url\":\"aesgcm://h/x.png#<redacted>\",\"n\":1\}" \
    "-url {aesgcm://h/x.png#<redacted>} -next 1" 1 1]

# The key travels in other spellings of the URL too: a JSON string that
# escapes its slashes, a percent-encoded URL (a query parameter, a link
# handed on), in any case of the scheme and of the hex escapes. Each is
# redacted, the fragment (or its encoded `%23` form) and nothing more.
test file-log-redact-takes-every-spelling-of-the-url {an escaped, a percent-encoded and an upper-case aesgcm URL lose their key, and a second pass changes nothing} -body {
    set frag [string repeat ab 44]
    set texts [list \
        "AesGcm://h/x.png#$frag next" \
        "\"url\":\"aesgcm:\\/\\/h\\/x.png#$frag\"" \
        "open?u=aesgcm%3A%2F%2Fh%2Fx.png%23$frag&n=1" \
        "open?u=AESGCM%3a%2f%2fh%2fx.png%23$frag" \
        "u=aesgcm%3A%2F%2Fh%2Fx.png#$frag"]
    set once [lmap t $texts {log_redact $t}]
    list {*}$once [regexp $frag $once] [expr {[lmap t $once {log_redact $t}] eq $once}]
} -result [list "AesGcm://h/x.png#<redacted> next" \
    "\"url\":\"aesgcm:\\/\\/h\\/x.png#<redacted>\"" \
    "open?u=aesgcm%3A%2F%2Fh%2Fx.png%23<redacted>&n=1" \
    "open?u=AESGCM%3a%2f%2fh%2fx.png%23<redacted>" \
    "u=aesgcm%3A%2F%2Fh%2Fx.png#<redacted>" 0 1]

test file-download-log-lines-carry-no-key {the lines a redirected OMEMO download logs name its URL without the key} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    lassign [image_share] png ct url
    set key [binary encode hex [lindex [aesgcm_parse $url] 2]]
    set savedProc [jlog cget -logproc]
    set savedLevel [jlog cget -defaultlevel]
    set ::_logged {}
    jlog configure -logproc {apply {{opts} {lappend ::_logged [dict get $opts -text]}}} \
        -defaultlevel debug
    try {
        # The answer came from another host (a redirect the user's own
        # download followed): logged, with the URL.
        set id [$::_client file NewTransfer download $url]
        lassign [aesgcm_parse $url] - iv k
        $::_client file SetTransfer $id mediakey $k
        $::_client file SetTransfer $id mediaiv $iv
        set full [$::_client file AttachPath $url]
        file mkdir [file dirname $full]
        set fh [open $full.part wb]; puts -nonewline $fh $ct; close $fh
        $::_client file OnDownloaded $id $full t1 {status ok code 200 url https://cdn.other.example/x}
        # And an automatic fetch refused a foreign redirect.
        set id [$::_client file NewTransfer download $url]
        $::_client file OnDownloaded $id $full t2 \
            [list status error code 0 error "redirect refused: https://evil.example/x"]
    } finally {
        jlog configure -logproc $savedProc -defaultlevel $savedLevel
    }
    set mentions 0
    set leaks 0
    foreach line $::_logged {
        if {[string match "*up.test.example.com*" $line]} { incr mentions }
        if {[string first $key $line] >= 0} { incr leaks }
    }
    list [expr {$mentions >= 2}] $leaks
} -result {1 0}

test file-refused-slot-url-is-logged-without-its-path {a refused plain-http slot is logged by scheme and host only} \
    {*}[tacky_env -mock conn -account $acc] -body {
    set savedProc [jlog cget -logproc]
    set ::_logged {}
    jlog configure -logproc {apply {{opts} {lappend ::_logged [dict get $opts -text]}}}
    try {
        $::_client file OnSlotResult {apply {{slot} {}}} [j iq -type result {
            j slot -ns urn:xmpp:http:upload:0 {
                j put -url http://up.example/secret-token/PUT?v=hmac
                j get -url https://dl.example/GET
            }
        }]
    } finally {
        jlog configure -logproc $savedProc
    }
    set ::_logged
} -result {{upload slot: refused, not an https URL: http://up.example/…}}

# --- XEP-0446's date, desc, width and height ---------------------------------

test sfs-metadata-written-and-read-back {a share's date, description and original size go out in its XEP-0446 metadata and come back on the attachment} \
    {*}$file_env -body {
    set url https://up.example/GET/photo.jpg
    set share [dict create url $url path "" type image name photo.jpg size 4321 \
        mime image/jpeg thumb "" thumb_width 0 thumb_height 0 kind "" duration 0 \
        date 1790000000 desc "The balcony, at night" width 4032 height 3024 sfs_id sfs-abc]
    set s [$::_client message BuildMessageStanza wire bob@example.com $url o7 \
        chat bob@example.com "" "" "" 0 "" $url $share]
    set fs [lindex [xsearch $s file-sharing -ns urn:xmpp:sfs:0] 0]
    set back [lindex [ExtractAttachments $s $url] 0]
    list [xsearch $fs -get @id] [xsearch $fs file date -get body] [xsearch $fs file desc -get body] \
        [xsearch $fs file width -get body] [xsearch $fs file height -get body] \
        [dict get $back date] [dict get $back desc] [dict get $back width] [dict get $back height] \
        [dict get $back sfs_id]
} -result {sfs-abc 2026-09-21T14:13:20Z {The balcony, at night} 4032 3024 1790000000 {The balcony, at night} 4032 3024 sfs-abc}

test sfs-metadata-left-out-when-unknown {a share that knows no date, description or size says nothing of them} \
    {*}$file_env -body {
    set url https://up.example/GET/doc.pdf
    set share [dict create url $url path "" type file name doc.pdf size 10 mime application/pdf \
        thumb "" thumb_width 0 thumb_height 0 kind "" duration 0]
    set s [$::_client message BuildMessageStanza wire bob@example.com $url o8 \
        chat bob@example.com "" "" "" 0 "" $url $share]
    set fs [lindex [xsearch $s file-sharing -ns urn:xmpp:sfs:0] 0]
    set back [lindex [ExtractAttachments $s $url] 0]
    list [llength [xsearch $fs file date]] [llength [xsearch $fs file desc]] \
        [llength [xsearch $fs file width]] [xsearch $fs -get @id] \
        [dict get $back date] [dict get $back desc] [dict get $back width] [dict get $back height]
} -result {0 0 0 {} 0 {} 0 0}

test sfs-metadata-read-strictly {a date with an offset is read as UTC, and nonsense in any of the four is left out} \
    -body {
    set m [j message -from bob@example.com -type chat {
        j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
            j file -ns urn:xmpp:file:metadata:0 {
                j name -body a.png
                j date -body 2026-09-21T16:13:20+02:00
                j width -body -5
                j height -body tall
            }
            j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://h/a.png }
        }
    }]
    set a [lindex [ExtractAttachments $m ""] 0]
    set m2 [j message -from bob@example.com -type chat {
        j file-sharing -ns urn:xmpp:sfs:0 -disposition inline {
            j file -ns urn:xmpp:file:metadata:0 { j name -body b.png; j date -body yesterday }
            j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://h/b.png }
        }
    }]
    set b [lindex [ExtractAttachments $m2 ""] 0]
    list [dict get $a date] [dict get $a width] [dict get $a height] [dict get $b date]
} -result {1790000000 0 0 0}

test sims-metadata-date-and-desc {a XEP-0385 share's <date/> and <desc/> reach the attachment} -body {
    set m [j message -from bob@example.com -type chat {
        j reference -ns urn:xmpp:reference:0 -type data {
            j media-sharing -ns urn:xmpp:sims:1 {
                j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                    j name -body notes.pdf
                    j date -body 2026-09-21T14:13:20Z
                    j desc -body "Meeting notes"
                }
                j sources { j reference -ns urn:xmpp:reference:0 -type data -uri https://h/notes.pdf }
            }
        }
    }]
    set a [lindex [ExtractAttachments $m ""] 0]
    list [dict get $a date] [dict get $a desc]
} -result {1790000000 {Meeting notes}}

test sendfile-carries-the-hosts-metadata {send_file's width, height and desc and the file's date reach the row and the share} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    file mkdir $::_upcache
    set path [file join $::_upcache meta.png]
    set f [open $path wb]; puts -nonewline $f $::png8; close $f
    file mtime $path 1790000000
    $::_client message send_file -chat bob@example.com -path $path \
        -width 8 -height 8 -desc "A tiny square"
    set row [lindex [$::_client message messagestore rows bob@example.com] 0]
    set att [lindex [dict get $row attachments] 0]
    list [dict get $att width] [dict get $att height] [dict get $att desc] [dict get $att date] \
        [string match sfs-* [dict get $att sfs_id]]
} -result {8 8 {A tiny square} 1790000000 1}

# Forge #39: a host keeps the bytes under a name of its own (the app's shell
# one of ASCII, "______.png" for a Cyrillic name); the user's name, -name,
# is the one the row, the share and the upload slot carry.
test sendfile-keeps-a-unicode-name {send_file -name names the row and the slot, not the host's file, in a chat without OMEMO, file_never_plain 0 or 1 (no longer read since 1.4.0; its message is in the clear)} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    file mkdir $::_upcache
    set path [file join $::_upcache ______.png]
    set f [open $path wb]; puts -nonewline $f $::png8; close $f
    slot_resolve_service
    $::_client omemo set_enabled -jid bob@example.com -value 0
    set out {}
    foreach never {0 1} {
        tacky setting set -key file_never_plain -value $never
        try {
            $::_client conn clear
            $::_client message send_file -chat bob@example.com -path $path \
                -name "\u0424\u043e\u0442\u043e.png"
        } finally {
            tacky setting set -key file_never_plain -value ""
        }
        set row [lindex [$::_client message messagestore rows bob@example.com] end]
        set att [lindex [dict get $row attachments] 0]
        set req ""
        foreach st [$::_client conn get_written] {
            set r [xsearch $st request -ns urn:xmpp:http:upload:0 -get node]
            if {$r ne ""} { set req $r }
        }
        set slotName [xsearch $req -get @filename]
        lappend out [expr {[dict get $att name] eq "\u0424\u043e\u0442\u043e.png"}] \
            [dict get $att mime] \
            [expr {$slotName eq "\u0424\u043e\u0442\u043e.png" ? "name"
                : [regexp {^[0-9a-f]{16}$} $slotName] ? "hidden" : $slotName}] \
            [xsearch $req -get @content-type]
    }
    set out
} -result {1 image/png name image/png 1 image/png name image/png}

# libtacky#39 under OMEMO (UPN's rule, since 1.3.0): the slot of a sealed
# chat's file never names it -- 16 hex digits, + the extension where a
# device reads OMEMO 0.3 -- while the row keeps the user's name for the
# envelope.
test sendfile-unicode-name-under-omemo {send_file -name "\u0424\u043e\u0442\u043e.png" in an OMEMO chat asks for a slot of 16 hex digits .png (a 0.3 device among the readers) or 16 hex digits (OMEMO 2 alone), never the name; the row keeps the name} -constraints omemoBuilt \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    file mkdir $::_upcache
    set path [file join $::_upcache ______.png]
    set f [open $path wb]; puts -nonewline $f $::png8; close $f
    slot_resolve_service
    $::_client omemo set_enabled -jid bob@example.com -value 1
    set out {}
    foreach alone {0 1} {
        mock_rename ::tacky_omemo EnvelopeAlone EnvelopeAlone.real
        mock_proc ::tacky_omemo EnvelopeAlone {chatJid} [list return $alone]
        try {
            $::_client conn clear
            $::_client message send_file -chat bob@example.com -path $path \
                -name "\u0424\u043e\u0442\u043e.png"
        } finally {
            mock_rename ::tacky_omemo EnvelopeAlone {}
            mock_rename ::tacky_omemo EnvelopeAlone.real EnvelopeAlone
        }
        set row [lindex [$::_client message messagestore rows bob@example.com] end]
        set att [lindex [dict get $row attachments] 0]
        set req ""
        foreach st [$::_client conn get_written] {
            set r [xsearch $st request -ns urn:xmpp:http:upload:0 -get node]
            if {$r ne ""} { set req $r }
        }
        set fn [xsearch $req -get @filename]
        lappend out [expr {[dict get $att name] eq "\u0424\u043e\u0442\u043e.png"}] \
            [expr {[regexp {^[0-9a-f]{16}\.png$} $fn] ? "hex.png"
                : [regexp {^[0-9a-f]{16}$} $fn] ? "hex" : $fn}] \
            [xsearch $req -get @content-type]
    }
    set out
} -result {1 hex.png image/png 1 hex application/octet-stream}

test share-attachment-of-a-path-with-no-extension {a kept copy with no extension (an encrypted upload's url has none since 1.3.0) takes its kind and type from -name, else -mime} -body {
    set a [ShareAttachment -path /tmp/0123456789abcdef -name cat.jpg]
    set b [ShareAttachment -path /tmp/0123456789abcdef -name notes -mime Application/PDF]
    set c [ShareAttachment -path /tmp/pic.png -name x.bin]
    list [dict get $a type] [dict get $a mime] [dict get $b type] [dict get $b mime] \
        [dict get $c type] [dict get $c mime]
} -result {image image/jpeg file application/pdf image image/png}

test file-name-keeps-letters {attachment_file_name keeps any script, takes out what is unsafe} -body {
    list [attachment_file_name "\u041e\u0442\u0447\u0451\u0442 2026.pdf"] \
        [attachment_file_name "../../etc/passwd"] [attachment_file_name "a\\b\\..\\c.txt"] \
        [attachment_file_name ".hidden"] [attachment_file_name "x\u202egnp.exe"] \
        [attachment_file_name "C# notes?.txt"] [attachment_file_name ".."] \
        [string length [encoding convertto utf-8 [attachment_file_name [string repeat \u0416 200].jpeg]]] \
        [file extension [attachment_file_name [string repeat \u0416 200].jpeg]]
} -result [list "\u041e\u0442\u0447\u0451\u0442 2026.pdf" passwd c.txt hidden xgnp.exe "C# notes?.txt" "" 239 .jpeg]

test file-url-name-decodes {a url's percent-encoded UTF-8 name is shown as its letters} -body {
    list [attachment_url_name "https://up.example/x/%D0%A4%D0%BE%D1%82%D0%BE.png"] \
        [attachment_url_name "https://up.example/x/100%25.txt"] \
        [attachment_url_name "https://up.example/x/bad%FF.txt"] \
        [dict get [attachment_dict "https://up.example/x/%D0%A4.png?x=1"] name]
} -result [list "\u0424\u043e\u0442\u043e.png" 100%.txt bad%FF.txt "\u0424.png"]

# --- XEP-0447 §4.2: sources attached later -----------------------------------

proc late_share {id sfsId args} {
    array set o {-from bob@example.com/phone -hashes {}}
    array set o $args
    j message -from $o(-from) -to user@test.example.com -type chat -id $id {
        j body -body "a file is on its way"
        j file-sharing -ns urn:xmpp:sfs:0 -disposition attachment -id $sfsId {
            j file -ns urn:xmpp:file:metadata:0 {
                j name -body later.pdf
                j media-type -body application/pdf
                j size -body 11
                foreach h $o(-hashes) {
                    j hash -ns urn:xmpp:hashes:2 -algo [lindex $h 0] -body [lindex $h 1]
                }
            }
        }
    }
}

proc late_sources {id target sfsId url {from bob@example.com/phone}} {
    j message -from $from -to user@test.example.com -type chat -id $id {
        j attach-to -ns urn:xmpp:message-attaching:1 -id $target
        j sources -ns urn:xmpp:sfs:0 -id $sfsId {
            j url-data -ns http://jabber.org/protocol/url-data -target $url
        }
    }
}

proc late_att {} {
    lindex [dict get [lindex [$::_client message messagestore rows bob@example.com] 0] attachments] 0
}

test sfs-late-sources-fill-the-share {a share with an id and no source is a row whose url a later <sources/> from its author fills} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    $::_client conn feed [late_share m1 f1]
    set before [late_att]
    set ::_emitted {}
    $::_client conn feed [late_sources m2 m1 f1 https://dl.example/GET/later.pdf]
    set after [late_att]
    list [dict get $before url] [dict get $before sfs_id] [dict get $before name] \
        [dict get $after url] [llength [$::_client message messagestore rows bob@example.com]] \
        [llength [lsearch -all -index 1 $::_emitted <Edited>]]
} -result {{} f1 later.pdf https://dl.example/GET/later.pdf 1 1}

test sfs-late-sources-need-the-author {sources for a share from anyone but its author, or naming another share id, change nothing} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    $::_client conn feed [late_share m1 f1]
    $::_client conn feed [late_sources m2 m1 f1 https://evil.example/x.pdf mallory@example.com/x]
    $::_client conn feed [late_sources m3 m1 f2 https://dl.example/GET/other.pdf]
    list [dict get [late_att] url] [llength [$::_client message messagestore rows bob@example.com]]
} -result {{} 1}

test sfs-late-sources-never-replace-a-url {a share that already has its source keeps it} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    $::_client conn feed [j message -from bob@example.com/phone -to user@test.example.com -type chat -id m1 {
        j body -body https://dl.example/GET/first.pdf
        j file-sharing -ns urn:xmpp:sfs:0 -disposition attachment -id f1 {
            j file -ns urn:xmpp:file:metadata:0 { j name -body first.pdf }
            j sources { j url-data -ns http://jabber.org/protocol/url-data -target https://dl.example/GET/first.pdf }
        }
    }]
    $::_client conn feed [late_sources m2 m1 f1 https://dl.example/GET/swapped.pdf]
    dict get [late_att] url
} -result https://dl.example/GET/first.pdf

test sfs-late-sources-not-in-clear-for-an-encrypted-share {an OMEMO share takes no source from a cleartext message} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    set att [dict create url "" path "" type file name s.pdf size 1 mime application/pdf \
        thumb "" thumb_width 0 thumb_height 0 kind "" duration 0 sfs_id f9]
    $::_client message messagestore store [list [dict create timestamp 1790000000000000 \
        chat_jid bob@example.com from_jid bob@example.com from_resource phone body "" \
        server_id "" own_id "" origin_id m9 raw_xml "" encryption omemo attachments [list $att]]]
    $::_client conn feed [late_sources m10 m9 f9 https://dl.example/GET/s.pdf]
    dict get [late_att] url
} -result {}

test sfs-late-sources-carry-the-shares-hash {the hash a sourceless share advertised is what its later url's download is checked against} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    $::_client conn feed [late_share m1 f1 -hashes [list [sha_pair sha-256 "the pdf"]]]
    $::_client conn feed [late_sources m2 m1 f1 https://dl.example/GET/later.pdf]
    list [dict get [land https://dl.example/GET/later.pdf "a forgery" "" bob@example.com] -state] \
        [dict get [land https://dl.example/GET/later.pdf "the pdf" "" bob@example.com] -state]
} -result {failed done}

test sfs-send-late-sources {our own share's sources go out naming its message and its file-sharing id} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    set att [dict create url https://dl.example/GET/mine.pdf path "" type file name mine.pdf size 1 \
        mime application/pdf thumb "" thumb_width 0 thumb_height 0 kind "" duration 0 sfs_id sfs-mine]
    $::_client message messagestore store [list [dict create timestamp 1790000000000000 \
        chat_jid bob@example.com from_jid user@test.example.com from_resource r body "" \
        server_id "" own_id own-1 origin_id own-1 raw_xml "" encryption "" attachments [list $att]]]
    $::_client conn clear
    set n [$::_client message SendLateSources bob@example.com 1790000000000000]
    set st [lindex [$::_client conn get_written] end]
    set back [$::_client message ParseLateSources bob@example.com [dict replace $st attrs \
        [dict merge [dict get $st attrs] {from user@test.example.com/r}]]]
    list $n [xsearch $st -get @to] [xsearch $st attach-to -get @id] \
        [xsearch $st sources -ns urn:xmpp:sfs:0 -get @id] \
        [xsearch $st sources url-data -get @target] [dict get $back sources]
} -result {1 bob@example.com own-1 sfs-mine https://dl.example/GET/mine.pdf {sfs-mine https://dl.example/GET/mine.pdf}}

test sfs-feature-advertised {the client advertises XEP-0447} \
    {*}[tacky_env -mock conn -account $acc] -body {
    expr {"urn:xmpp:sfs:0" in [xsearch [$::_client caps BuildQueryNode] feature -gather @var]}
} -result 1

# --- XEP-0231: the cid checked, ours served, theirs fetched and kept ---------

test bob-check-takes-only-what-the-cid-says {bytes are taken only when they hash to their cid, in sha1 or a XEP-0300 function, strictly base64 and under the cap (::tacky::bob::check; the type a thumbnail may have is bob keep's, below)} -body {
    set b [binary decode base64 $thumb_b64]
    set sha1 [::tacky::bob::cid $b]
    set sha256 "sha-256+[binary encode hex [hash_digest sha-256 $b]]@bob.xmpp.org"
    set out {}
    foreach {cid b64 max} [list \
            $sha1 $thumb_b64 [thumb_max_bytes] \
            $sha256 $thumb_b64 [thumb_max_bytes] \
            [::tacky::bob::cid other] $thumb_b64 [thumb_max_bytes] \
            $sha1 "$thumb_b64***" [thumb_max_bytes] \
            $sha1 $thumb_b64 10 \
            "md5+00@bob.xmpp.org" $thumb_b64 [thumb_max_bytes] \
            "not-a-cid" $thumb_b64 [thumb_max_bytes]] {
        lappend out [expr {![catch {::tacky::bob::check $cid $b64 $max} r] && $r eq $b}]
    }
    list $out [::tacky::bob::valid $sha1] [::tacky::bob::valid $sha256] [::tacky::bob::valid md5+00@bob.xmpp.org]
} -result {{1 1 0 0 0 0 0} 1 1 0}

test sims-thumbnail-whose-bytes-are-not-its-cid-is-refused {an inline <data/> that does not hash to the cid the thumbnail names is not drawn} -body {
    set m [sims_message -thumb $thumb_b64]
    # The same cid, other bytes.
    set kids {}
    foreach k [dict get $m children] {
        if {[dict get $k tag] eq "data"} { dict set k body [binary encode base64 "not the thumbnail"] }
        lappend kids $k
    }
    dict set m children $kids
    dict get [lindex [ExtractAttachments $m ""] 0] thumb
} -result {}

# Thumbnail publishing (jinglefile.tcl's own gate before `$client bob put`):
# a thumbnail is only ever one thumb_data_uri would not refuse.
proc bob_publish {mime b64} {
    if {[thumb_data_uri $mime $b64] eq ""} { return "" }
    return [$::_client bob put [string tolower $mime] [binary decode base64 -strict $b64]]
}

test bob-serves-our-published-cids {a cid we published is served with its max-age; any other is item-not-found} \
    {*}[tacky_env -mock conn -account $acc] -body {
    set cid [bob_publish image/webp $thumb_b64]
    set refused [bob_publish image/svg+xml $thumb_b64]
    $::_client conn clear
    $::_client conn feed [j iq -type get -id b1 -from bob@example.com/phone -to $::acc/r {
        j data -ns urn:xmpp:bob -cid $cid
    }]
    set ok [lindex [$::_client conn get_written] end]
    $::_client conn feed [j iq -type get -id b2 -from bob@example.com/phone -to $::acc/r {
        j data -ns urn:xmpp:bob -cid [::tacky::bob::cid "someone else's"]
    }]
    set no [lindex [$::_client conn get_written] end]
    list [expr {$cid eq [::tacky::bob::cid [binary decode base64 $thumb_b64]]}] $refused \
        [xsearch $ok -get @type] [xsearch $ok data -get @cid] [xsearch $ok data -get @type] \
        [xsearch $ok data -get @max-age] [expr {[xsearch $ok data -get body] eq $thumb_b64}] \
        [xsearch $no -get @type] [xsearch $no error * -get tag]
} -result [list 1 {} result [::tacky::bob::cid [binary decode base64 $thumb_b64]] image/webp 86400 1 error item-not-found]

proc bob_answer {cid b64 {maxAge ""} {answerCid ""}} {
    if {$answerCid eq ""} { set answerCid $cid }
    set q ""
    foreach st [$::_client conn get_written] {
        if {[dict get $st tag] eq "iq" && [xsearch $st data -ns urn:xmpp:bob -get @cid] eq $cid} { set q $st }
    }
    set age [expr {$maxAge eq "" ? {} : [list -max-age $maxAge]}]
    $::_client conn feed [j iq -type result -id [xsearch $q -get @id] -from [xsearch $q -get @to] {
        j data -ns urn:xmpp:bob -cid $answerCid -type image/webp {*}$age -body $b64
    }]
    return $q
}

test bob-fetch-checks-and-keeps {a fetched blob is checked against its cid and kept for its max-age; max-age 0 is not kept} \
    {*}[tacky_env -mock conn -account $acc] -body {
    set cid [::tacky::bob::cid [binary decode base64 $thumb_b64]]
    set ::_got NONE
    $::_client bob fetch bob@example.com/phone $cid {apply {{b} {set ::_got $b}}}
    set q [bob_answer $cid $thumb_b64 60]
    set first [list [xsearch $q -get @type] [xsearch $q -get @to] [xsearch $q data -get @cid] \
        [expr {[lindex $::_got 1] eq $thumb_b64}] [expr {[$::_client bob get $cid] ne {}}]]
    # Kept: a second fetch asks nobody.
    $::_client conn clear
    set ::_got NONE
    $::_client bob fetch bob@example.com/phone $cid {apply {{b} {set ::_got $b}}}
    update
    lappend first [llength [$::_client conn get_written]] [expr {$::_got ne {}}]
    # Other bytes under the cid, and max-age 0.
    set cid2 [::tacky::bob::cid wanted]
    set ::_got NONE
    $::_client bob fetch bob@example.com/phone $cid2 {apply {{b} {set ::_got $b}}}
    bob_answer $cid2 $thumb_b64
    set forged $::_got
    set b [binary decode base64 $thumb_b64]
    $::_client file uncache -url https://nothing
    set cid3 "sha-256+[binary encode hex [hash_digest sha-256 $b]]@bob.xmpp.org"
    set ::_got NONE
    $::_client bob fetch bob@example.com/phone $cid3 {apply {{b} {set ::_got $b}}}
    bob_answer $cid3 $thumb_b64 0
    list $first $forged [expr {$::_got ne {}}] [$::_client bob get $cid3]
} -result {{get bob@example.com/phone sha1+* 1 1 0 1} {} 1 {}} -match glob

test bob-fetch-answer-naming-another-cid-is-refused {an answer whose <data/> names another cid than asked is no answer} \
    {*}[tacky_env -mock conn -account $acc] -body {
    set b [binary decode base64 $thumb_b64]
    set ::_got NONE
    $::_client bob fetch bob@example.com/phone [::tacky::bob::cid asked] {apply {{b} {set ::_got $b}}}
    bob_answer [::tacky::bob::cid asked] $thumb_b64 60 [::tacky::bob::cid $b]
    list $::_got [$::_client bob get [::tacky::bob::cid $b]]
} -result {{} {}}

test bob-kept-blob-expires {a kept blob past its max-age is gone} \
    {*}[tacky_env -mock conn -account $acc] -body {
    set b [binary decode base64 $thumb_b64]
    set node [j data -ns urn:xmpp:bob -cid [::tacky::bob::cid $b] -type image/webp -max-age 1 -body $thumb_b64]
    set kept [$::_client bob keep $node]
    set now [expr {[$::_client bob get [::tacky::bob::cid $b]] ne {}}]
    after 2100
    list [expr {$kept ne {}}] $now [$::_client bob get [::tacky::bob::cid $b]]
} -result {1 1 {}}

proc bob_asks {} {
    set out {}
    foreach st [$::_client conn get_written] {
        if {[xsearch $st data -ns urn:xmpp:bob -get node] ne ""} { lappend out $st }
    }
    return $out
}

# S31 (the audit of 2026-10-08): a peer's max-age is taken for a day at most,
# a <data/> with no type is refused, and expired blobs are swept on a keep
# rather than only when their own cid is read again.
test bob-keep-clamps-sweeps-and-needs-a-type \
    {a kept blob lives at most BOB_MAX_AGE, one without a type is refused, and an expired row is swept by the next keep} \
    {*}[tacky_env -mock conn -account $acc] -body {
    set b [binary decode base64 $thumb_b64]
    set cid [::tacky::bob::cid $b]
    set store [$::_client store]
    set id [$::_client account_id]
    # An expired row some earlier session kept.
    set stale [::tacky::bob::cid stale]
    $store commit [list [::tacky::core::storage::op_module_put_text $id bob $stale \
        [list image/webp AAAA [expr {[clock seconds] - 10}]]]]
    set untyped [$::_client bob keep [j data -ns urn:xmpp:bob -cid $cid -max-age 60 -body $thumb_b64]]
    set kept [$::_client bob keep [j data -ns urn:xmpp:bob -cid $cid -type image/webp \
        -max-age 999999999 -body $thumb_b64]]
    set expires [lindex [$store module_get_text $id bob $cid] 2]
    list $untyped [expr {$kept ne {}}] \
        [expr {$expires <= [clock seconds] + $::tacky_bob::BOB_MAX_AGE}] \
        [$store module_get_text $id bob $stale]
} -result {{} 1 1 {}}

# N18: fetches in flight to one bare JID are capped; past the cap a fetch
# answers {} without asking, and one answered frees its slot.
test bob-fetches-in-flight-per-peer-are-capped \
    {past BOB_FETCH_MAX_PER_PEER fetches in flight to one bare JID, another answers {} at once with no IQ} \
    {*}[tacky_env -mock conn -account $acc] -body {
    set saved $::tacky_bob::BOB_FETCH_MAX_PER_PEER
    set ::tacky_bob::BOB_FETCH_MAX_PER_PEER 2
    try {
        $::_client conn clear
        set ::_got {}
        foreach {res word} {phone a laptop b phone c} {
            $::_client bob fetch bob@example.com/$res [::tacky::bob::cid $word] \
                [list apply {{w b} {lappend ::_got $w $b}} $word]
        }
        update
        set asked [llength [bob_asks]]
        set capped $::_got
        bob_answer [::tacky::bob::cid a] $thumb_b64 60
        $::_client bob fetch bob@example.com/phone [::tacky::bob::cid d] {}
        list $asked $capped [llength [bob_asks]]
    } finally {
        set ::tacky_bob::BOB_FETCH_MAX_PER_PEER $saved
    }
} -result {2 {c {}} 3}


proc thumb_share_no_data {id {from bob@example.com/phone}} {
    set cid [::tacky::bob::cid [binary decode base64 $::thumb_b64]]
    j message -from $from -to $::acc -type chat -id $id {
        j body -body https://dl.example/GET/pic.png
        j reference -ns urn:xmpp:reference:0 -type data {
            j media-sharing -ns urn:xmpp:sims:1 {
                j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                    j name -body pic.png
                    j media-type -body image/png
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri cid:$cid -media-type image/webp \
                        -width 160 -height 90
                }
                j sources { j reference -ns urn:xmpp:reference:0 -type data -uri https://dl.example/GET/pic.png }
            }
        }
    }
}

test bob-thumbnail-not-inlined-is-fetched-from-a-contact {a contact's thumbnail named by a cid the message did not carry is fetched from the sending resource and put on the row} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    $::_client roster StoreItem [j item -jid bob@example.com -subscription both]
    $::_client conn feed [j presence -from bob@example.com/phone -to $::acc]
    $::_client conn clear
    $::_client conn feed [thumb_share_no_data m1]
    set q ""
    foreach st [$::_client conn get_written] {
        if {[xsearch $st data -ns urn:xmpp:bob -get node] ne ""} { set q $st }
    }
    set before [dict get [lindex [dict get [lindex [$::_client message messagestore rows bob@example.com] 0] attachments] 0] thumb]
    bob_answer [xsearch $q data -get @cid] $thumb_b64 60
    set att [lindex [dict get [lindex [$::_client message messagestore rows bob@example.com] 0] attachments] 0]
    list [xsearch $q -get @to] [xsearch $q data -ns urn:xmpp:bob -get @cid] $before \
        [string match data:image/webp* [dict get $att thumb]] [dict get $att thumb_width] \
        [dict exists $att thumb_cid]
} -result [list bob@example.com/phone [::tacky::bob::cid [binary decode base64 $thumb_b64]] {} 1 160 0]

test bob-thumbnail-not-fetched-for-a-stranger-or-an-offline-resource {no IQ goes to a stranger, or to a contact's resource that is not online} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    $::_client conn clear
    $::_client conn feed [thumb_share_no_data m1]
    set stranger [llength [bob_asks]]
    $::_client roster StoreItem [j item -jid bob@example.com -subscription both]
    $::_client conn clear
    $::_client conn feed [thumb_share_no_data m2 bob@example.com/laptop]
    list $stranger [llength [bob_asks]]
} -result {0 0}

test bob-thumbnail-of-an-encrypted-message-is-never-fetched {a cid only an OMEMO or Matrix payload named, or one sealed or unreadable here, puts no clear XEP-0231 IQ on the wire, live or held; a plain one still does (interop #29 batch 7d)} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    $::_client roster StoreItem [j item -jid bob@example.com -subscription both]
    $::_client conn feed [j presence -from bob@example.com/phone -to $::acc]
    set cid [::tacky::bob::cid [binary decode base64 $::thumb_b64]]
    set att [dict create url https://dl.example/GET/pic.png thumb_cid $cid thumb_cid_type image/webp]
    set out {}
    foreach key {decrypted matrix_decrypted omemo_sealed omemo_unreadable unreadable {}} {
        $::_client conn clear
        set m [j message -type chat -from bob@example.com/phone -id m-$key]
        if {$key ne ""} { dict set m $key 1 }
        dict set att thumb_cid [::tacky::bob::cid "pic $key"]
        set got [$::_client message FetchThumbnails bob@example.com $m [list -origin_id m-$key] [list $att]]
        update
        lappend out [llength [bob_asks]] [dict exists [lindex $got 0] thumb_cid]
    }
    set out
} -result {0 0 0 0 0 0 0 0 0 0 1 0}

# A share naming its thumbnail by $cid, as bob's phone sends it.
proc thumb_share_cid {id cid {from bob@example.com/phone}} {
    j message -from $from -to $::acc -type chat -id $id {
        j body -body https://dl.example/GET/$id.png
        j reference -ns urn:xmpp:reference:0 -type data {
            j media-sharing -ns urn:xmpp:sims:1 {
                j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                    j name -body $id.png
                    j media-type -body image/png
                    j thumbnail -ns urn:xmpp:thumbs:1 -uri cid:$cid -media-type image/webp \
                        -width 160 -height 90
                }
                j sources { j reference -ns urn:xmpp:reference:0 -type data -uri https://dl.example/GET/$id.png }
            }
        }
    }
}

# A new account's first walk (the fresh session's MAM query, answered with
# $msgNodes as one page that is the whole archive), each sender a contact
# online.
proc thumb_first_walk {msgNodes} {
    $::_client conn configure -bound-jid $::acc/res
    $::_client conn fire_ready 0
    # Each sender a contact, its sending resource online.
    foreach node $msgNodes {
        set from [xsearch $node -get @from]
        $::_client roster StoreItem [j item -jid [jid bare $from] -subscription both]
        $::_client conn feed [j presence -from $from -to $::acc]
    }
    # The walk pages back from the newest, 50 rows a page as it asks; the
    # oldest page is the archive's start. Message $n is $n seconds newer
    # than the one before it.
    set base [expr {[tacky::clock seconds] - 3600}]
    set total [llength $msgNodes]
    set ::_thumbAsksInPage 0
    for {set hi $total} {$hi > 0} {incr hi -50} {
        set lo [expr {max($hi - 50, 0)}]
        set iq ""
        foreach st [$::_client conn get_written] {
            if {[xsearch $st query -ns urn:xmpp:mam:2] ne ""} { set iq $st }
        }
        set qid [xsearch $iq query -ns urn:xmpp:mam:2 -get @queryid]
        for {set n $lo} {$n < $hi} {incr n} {
            set node [lindex $msgNodes $n]
            set stamp [clock format [expr {$base + $n}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC]
            $::_client mam onResultMessage [j message -from $::acc {
                j result -ns urn:xmpp:mam:2 -id a$n -queryid $qid {
                    j forwarded -ns urn:xmpp:forward:0 {
                        j delay -ns urn:xmpp:delay -stamp $stamp
                        j #as-is $node
                    }
                }
            }]
        }
        set ::_thumbAsksInPage [llength [bob_asks]]
        set last [expr {$hi - 1}]
        $::_client iq feed [j iq -type result -id [dict get $iq attrs id] {
            j fin -ns urn:xmpp:mam:2 -complete [expr {$lo == 0}] {
                j set -ns http://jabber.org/protocol/rsm { j first -body a$lo; j last -body a$last }
            }
        }]
        update
    }
}

# Which 200 are kept is not asserted: a first walk pages back from the
# newest, and the hold keeps the last 200 it was handed, which are then the
# oldest messages' (a finding of 2026-11-27, not yet triaged).
test bob-thumbnails-of-an-archive-walk-are-asked-at-its-settle-capped \
    {the thumbnails a walk's archived rows name are asked once the walk has settled, not page by page, and at most MaxHeldThumbs of them (the review's L-RVL4)} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    # One sender each: bob.tcl asks one peer for at most a few at a time
    # and drops the rest, which would hide the hold's own cap.
    thumb_first_walk [lmap i [lseq 250] {
        thumb_share_cid m$i [::tacky::bob::cid "pic $i"] peer$i@example.com/phone
    }]
    set asks [bob_asks]
    list $::_thumbAsksInPage [llength $asks] \
        [llength [lsort -unique [lmap st $asks { xsearch $st data -get @cid }]]]
} -result {0 200 200}

test bob-thumbnail-of-an-encrypted-archived-message-is-never-asked \
    {a cid only an OMEMO payload in a walk's archive page named is not asked at the walk's settle; a plain row's beside it is (interop #29 batch 7d)} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
    mock_rename ::tacky_omemo decryptForwarded decryptForwarded.real
    mock_proc ::tacky_omemo decryptForwarded {msgNode {ts ""} {skip 0}} {
        if {[xsearch $msgNode encrypted] eq ""} { return $msgNode }
        set node [thumb_share_cid sealed [::tacky::bob::cid "pic sealed"]]
        dict set node decrypted 1
        dict set node sender_fp ""
        return $node
    }
    try {
        thumb_first_walk [list \
            [j message -from bob@example.com/phone -to $::acc -type chat -id sealed {
                j encrypted -ns eu.siacs.conversations.axolotl { j payload -body AAAA }
            }] \
            [thumb_share_cid plain [::tacky::bob::cid "pic plain"]]]
    } finally {
        mock_rename ::tacky_omemo decryptForwarded {}
        mock_rename ::tacky_omemo decryptForwarded.real decryptForwarded
    }
    lmap st [bob_asks] { expr {[xsearch $st data -get @cid] eq [::tacky::bob::cid "pic plain"]} }
} -result {1}

test bob-features-advertised {the client advertises XEP-0231 and XEP-0264} \
    {*}[tacky_env -mock conn -account $acc] -body {
    set feats [xsearch [$::_client caps BuildQueryNode] feature -gather @var]
    list [expr {"urn:xmpp:bob" in $feats}] [expr {"urn:xmpp:thumbs:1" in $feats}]
} -result {1 1}

# A plain file is hashed from disk in pieces, never read whole: read_file is
# made to fail while each runs.
proc file_without_whole_reads {script} {
    rename ::read_file ::read_file_kept
    proc ::read_file {path} { error "read whole: $path" }
    try { uplevel 1 $script } finally {
        rename ::read_file {}
        rename ::read_file_kept ::read_file
    }
}

test file-hashes-of-a-large-plain-file-are-checked-without-reading-it-whole \
    {a file larger than one piece matches its hash and refuses another, with no whole read} \
    {*}$file_env -body {
        set bytes [string repeat [binary format c* {1 2 3 250}] 70000]
        set path [file join $::_upcache big.bin]
        set fh [open $path wb]; puts -nonewline $fh $bytes; close $fh
        set good [list [list sha-256 [binary encode base64 [::tacky::omemo::sha256 $bytes]]]]
        set bad [list [list sha-256 [binary encode base64 [::tacky::omemo::sha256 x]]]]
        file_without_whole_reads {
            list [hash_file_check $good $path] [hash_file_check $bad $path] \
                [expr {[sha256_file_b64 $path] eq [lindex $good 0 1]}]
        }
    } -result {ok mismatch 1}

test file-a-plain-p2p-file-lands-without-being-read-whole \
    {a direct file without a key lands under the url of its sha-256, hashed in pieces} \
    {*}$file_env -body {
        set bytes [string repeat [binary format c* {9 8 7 6}] 70000]
        set part [file join $::_upcache plain.bin.part]
        set fh [open $part wb]; puts -nonewline $fh $bytes; close $fh
        set out [file_without_whole_reads {
            $::_client file p2p_land -part $part -name plain.bin
        }]
        list [expr {[dict get $out url] eq "p2p:[binary encode hex [::tacky::omemo::sha256 $bytes]]/plain.bin"}] \
            [expr {[up_readb [dict get $out localpath]] eq $bytes}]
    } -result {1 1}

# $script with no whole-file read and no one-call GCM: what goes through
# it streams (the r12 round, forge #112/#113).
proc file_streamed_only {script} {
    foreach c {::tacky::crypto::aead_open ::tacky::crypto::aead_seal} {
        rename $c ${c}_kept
        proc $c {args} { error "one-call gcm" }
    }
    try { uplevel 1 [list file_without_whole_reads $script] } finally {
        foreach c {::tacky::crypto::aead_open ::tacky::crypto::aead_seal} {
            rename $c {}
            rename ${c}_kept $c
        }
    }
}

test file-media-files-are-sealed-and-opened-in-pieces \
    {media_encrypt_file and media_decrypt_file are the one-call cipher a piece at a time; a bad tag leaves nothing} \
    {*}$file_env -body {
        set bytes [string repeat [binary format c* {5 6 7 8 9}] 300000]
        set key [::tacky::omemo::random 32]
        set iv [::tacky::omemo::random 12]
        set plain [file join $::_upcache m.bin]
        set fh [open $plain wb]; puts -nonewline $fh $bytes; close $fh
        file_streamed_only {
            ::tacky::omemo::media_encrypt_file $key $iv $plain $plain.enc
            ::tacky::omemo::media_decrypt_file $key $iv $plain.enc $plain.back
            ::tacky::omemo::media_decrypt_file $key $iv $plain.enc
        }
        set ct [up_readb $plain.enc]
        set out [list [expr {$ct eq [::tacky::omemo::media_encrypt_with $key $iv $bytes]}] \
            [expr {[up_readb $plain.back] eq $bytes}]]
        set fh [open $plain.enc wb]; puts -nonewline $fh [string replace $ct end end [expr {[string index $ct end] eq "x" ? "y" : "x"}]]; close $fh
        lappend out [catch {::tacky::omemo::media_decrypt_file $key $iv $plain.enc $plain.bad} why] $why \
            [file exists $plain.bad] [file exists $plain.bad.part]
    } -result {1 1 1 {authentication failed} 0 0}

test file-export-writes-a-sealed-or-plain-file-in-pieces \
    {file export of an OMEMO file kept sealed, of a plain one and of our own path never holds the file whole} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [image_share] png ct url
        land $url $ct {}
        set dest [file join $::_upcache out.png]
        set own [file join $::_upcache own.bin]
        set fh [open $own wb]; puts -nonewline $fh [string repeat ab 100000]; close $fh
        file_streamed_only {
            $::_client file export -url $url -to $dest
            $::_client file export -url https://nowhere.example/x -path $own -to $dest.own
        }
        list [expr {[up_readb $dest] eq $png}] [expr {[up_readb $dest.own] eq [string repeat ab 100000]}] \
            [file exists $dest.part]
    } -result {1 1 0}

test file-export-leaves-a-users-part-file-alone \
    {file export to a folder holding the user's own "<name>.part" leaves that file as it was; the scratch file has a name of its own and is gone after; the saved file gets a new file's mode (the umask's), not the scratch file's 0600; a bad tag leaves no scratch file either} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [image_share] png ct url
        land $url $ct {}
        set dest [file join $::_upcache saved.png]
        set fh [open $dest.part wb]; puts -nonewline $fh mine; close $fh
        $::_client file export -url $url -to $dest
        set out [list [up_readb $dest.part] [expr {[up_readb $dest] eq $png}] \
            [llength [glob -nocomplain -directory $::_upcache saved.png.*.part]]]
        # The saved file has a new file's mode (umask applied), not 0600;
        # under umask 027 that is 640, so the umask is seen, not assumed.
        if {$::tcl_platform(platform) eq "unix"} {
            set probe [file join $::_upcache probe.mode]
            close [open $probe w]
            set want [format %o [expr {[file attributes $probe -permissions] & 0o777}]]
            file delete $probe
            lappend out [expr {[format %o [expr {[file attributes $dest -permissions] & 0o777}]] eq $want}] \
                [expr {$want ne "600"}]
            lappend out [llength [glob -nocomplain -directory $::_upcache .saved.png.*.mode]]
            # A file of the library's own (the cache's) stays 0600.
            write_file_atomic [file join $::_upcache own.bin] abc
            lappend out [format %o [expr {[file attributes [file join $::_upcache own.bin] -permissions] & 0o777}]]
        } else {
            lappend out 1 1 0 600
        }
        set key [::tacky::omemo::random 32]
        set iv [::tacky::omemo::random 12]
        set enc [file join $::_upcache bad.enc]
        set fh [open $enc wb]; puts -nonewline $fh [string repeat x 64]; close $fh
        lappend out [catch {::tacky::omemo::media_decrypt_file $key $iv $enc $enc.out}] \
            [llength [glob -nocomplain -directory $::_upcache bad.enc.out*]]
    } -result {mine 1 0 1 1 0 600 1 0}

test file-a-jet-p2p-file-lands-without-being-read-whole \
    {a direct file under JET lands checked by its tag a piece at a time, kept sealed on the fly} \
    {*}$file_env -body {
        set bytes [string repeat [binary format c* {3 1 4 1 5}] 60000]
        set key [::tacky::omemo::random 16]
        set iv [::tacky::omemo::random 12]
        set part [file join $::_upcache jet.bin.part]
        set fh [open $part wb]; puts -nonewline $fh [::tacky::omemo::media_encrypt_with $key $iv $bytes]; close $fh
        set out [file_streamed_only {
            $::_client file p2p_land -part $part -name jet.bin -key $key -iv $iv
        }]
        list [dict get $out encrypted] [expr {[$::_client file read -url [dict get $out url]] eq $bytes}]
    } -result {1 1}

test file-sims-and-sfs-size-is-a-byte-count {a SIMS or SFS <size/> of -1, 2^64 or a word leaves the size unknown; 0 and 2^63-1 are kept (interop #29 B7-14)} -body {
    set out {}
    foreach size {-1 18446744073709551616 big 0 9223372036854775807 " 42 "} {
        set m [j message -from bob@example.com -type chat {
            j body -body https://dl.example/GET/f.bin
            j reference -ns urn:xmpp:reference:0 -type data {
                j media-sharing -ns urn:xmpp:sims:1 {
                    j file -ns urn:xmpp:jingle:apps:file-transfer:5 {
                        j name -body f.bin
                        j size -body $size
                    }
                    j sources { j reference -ns urn:xmpp:reference:0 -type data -uri https://dl.example/GET/f.bin }
                }
            }
        }]
        set f [j message -from bob@example.com -type chat {
            j file-sharing -ns urn:xmpp:sfs:0 {
                j file -ns urn:xmpp:file:metadata:0 {
                    j name -body f.bin
                    j size -body $size
                }
                j sources -ns urn:xmpp:sfs:0 {
                    j url-data -ns http://jabber.org/protocol/url-data -target https://dl.example/GET/f.bin
                }
            }
        }]
        lappend out [dict get [lindex [ExtractSimsAttachments $m https://dl.example/GET/f.bin] 0] size] \
            [dict get [lindex [ExtractSfsAttachments $f] 0] size]
    }
    set out
} -result {{} {} {} {} {} {} 0 0 9223372036854775807 9223372036854775807 42 42}

# --- branches no suite entered (the coverage of 2026-12-25) ----------------

# What `file CMD ...` raises, "" for nothing.
proc file_error {args} {
    if {[catch {$::_client file {*}$args} e]} { return $e }
    return ""
}
proc put_file {path bytes} {
    file mkdir [file dirname $path]
    set fh [open $path wb]; puts -nonewline $fh $bytes; close $fh
    return $path
}

test file-a-direct-files-url-is-never-fetched {a p2p: url with no file here fails its download in words, at once; one whose file is here is served, and -auto fetches neither} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set none p2p:[string repeat ab 32]/none.txt
        set here p2p:[string repeat cd 32]/here.txt
        put_file [$::_client file AttachPath $here] words
        set out {}
        foreach u [list $none $here] {
            foreach auto {0 1} {
                set ::_done {}
                $::_client file download -url $u -auto $auto -from bob@example.com \
                    -command {apply {{p} {lappend ::_done [file tail $p]}}} \
                    -onerror {apply {{e} {lappend ::_done $e}}}
                lappend out [lindex $::_done 0]
            }
        }
        lappend out [file_error describe -url $none] [dict get [$::_client file describe -url $none] downloaded]
        string map [list [$::_client file UrlHash $here] HASH] $out
    } -result {{not received on this device} {not received on this device} HASH.txt HASH.txt {} 0}

test file-a-waiter-that-fails-keeps-no-other-waiting {a download's -command that raises is logged, and the next waiter still hears of the file} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set url https://up.test.example.com/x/two.txt
        set id [$::_client file NewTransfer download $url]
        set ::_done {}
        $::_client file AddWaiter $id {error "no such window"} ""
        $::_client file AddWaiter $id {lappend ::_done} ""
        set full [put_file [$::_client file AttachPath $url] words]
        $::_client file Finish $id $full
        list [expr {$::_done eq [list $full]}] [$::_client file live_count]
    } -result {1 0}

test file-our-own-file-by-its-path {describe, plain_copy, read, PlainSize and export take a file of ours by its path as it lies, and prefer it to the url beside it} \
    {*}$file_env -body {
        set mine [put_file [file join $::_upcache mine.txt] "my words"]
        set url https://up.test.example.com/x/other.txt
        put_file [$::_client file AttachPath $url] "other words"
        set to [file join $::_upcache saved.txt]
        set d [$::_client file describe -url $url -path $mine]
        $::_client file export -url $url -path $mine -to $to
        set a [list [dict get $d downloaded] [dict get $d verified] [expr {[dict get $d localpath] eq $mine}] \
            [expr {[$::_client file plain_copy -url $url -path $mine] eq $mine}] \
            [$::_client file read -url $url -path $mine] [$::_client file PlainSize $url $mine] [up_readb $to]]
        # The path gone, the url's copy answers.
        file delete $mine
        $::_client file export -url $url -path $mine -to $to
        lappend a [$::_client file read -url $url -path $mine] [$::_client file PlainSize $url $mine] [up_readb $to] \
            [$::_client file PlainSize https://up.test.example.com/x/none.txt ""] \
            [$::_client file PlainSize data:text/plain,x ""] \
            [file_error export -url $url] [file_error export -url https://up.test.example.com/none -to $to] \
            [file_error plain_copy -url https://up.test.example.com/none]
    } -result {1 1 1 1 {my words} 8 {my words} {other words} 11 {other words} -1 -1 {file export: -to is required} {file is not on disk} {file is not on disk}}

test file-read-cache-bounds {the read cache drops the file read longest ago past its count and past its bytes, and a file larger than all of it is read and not kept} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        unset -nocomplain plain link
        set names {a b c}
        foreach n $names {
            set plain($n) [string repeat $n 100]
            set enc [::tacky::omemo::media_encrypt $plain($n)]
            set link($n) [aesgcm_url https://up.test.example.com/s/$n.bin [dict get $enc iv] [dict get $enc key]]
            land $link($n) [dict get $enc ct]
        }
        set held {{} {
            lmap h [$::_client file ReadOrderList] {
                lindex $::names [lsearch -exact $::hashes $h]
            }
        }}
        set ::names $names
        set ::hashes [lmap n $names { $::_client file UrlHash $link($n) }]
        set keepC $::tacky_file::FILE_READ_CACHE_COUNT
        set keepB $::tacky_file::FILE_READ_CACHE_BYTES
        set out {}
        try {
            set ::tacky_file::FILE_READ_CACHE_COUNT 2
            foreach n {a b a c} { $::_client file read -url $link($n) }
            lappend out [apply $held]
            set ::tacky_file::FILE_READ_CACHE_COUNT 32
            set ::tacky_file::FILE_READ_CACHE_BYTES 250
            $::_client file read -url $link(b)
            lappend out [apply $held]
            set ::tacky_file::FILE_READ_CACHE_BYTES 50
            $::_client file ReadCacheClear
            lappend out [expr {[$::_client file read -url $link(a)] eq $plain(a)}] [apply $held]
        } finally {
            set ::tacky_file::FILE_READ_CACHE_COUNT $keepC
            set ::tacky_file::FILE_READ_CACHE_BYTES $keepB
            unset plain link
        }
        set out
    } -result {{a c} {c b} 1 {}}

test file-cbc-file-sealed-again-when-the-mode-goes-back {an aes-256-cbc file kept decrypted is sealed under a key of its own once the mode is on the fly again; one whose bytes no longer match its share's hash is no plaintext we know, and is left} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set out {}
        foreach spoil {0 1} {
            keep_decrypted 1
            lassign [kaidan_cbc_share $::png8 [tacky::crypto::random 32] [tacky::crypto::random 32]] m ct url
            lassign [kaidan_land $m $ct] p ev
            set u [dict get [lindex [dict get $p attachments] 0] url]
            set full [$::_client file AttachPath $u]
            if {$spoil} { put_file $full "something else" }
            set was [up_readb $full]
            keep_decrypted 0
            drain_sweeps $::_client
            set d [$::_client file describe -url $u]
            lappend out enc=[dict get $d encrypted] same=[expr {[up_readb $full] eq $was}] \
                read=[expr {[$::_client file read -url $u] eq $was}]
        }
        set out
    } -result {enc=1 same=0 read=1 enc=0 same=1 read=1}

test file-a-sealed-file-its-row-does-not-open-stays {keeping decrypted, a file sealed under a row that is not its url's and does not open it is an error to read, its row and its bytes left as they are} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [image_share odd.png] png ct url
        set full [put_file [$::_client file AttachPath $url] "sealed by nobody we know"]
        set hash [$::_client file UrlHash $url]
        $::_client file StoreAttachKey $hash [string repeat i 12] [string repeat k 32]
        keep_decrypted 1
        drain_sweeps $::_client
        list [expr {[file_error describe -url $url] ne ""}] [up_readb $full] \
            [$::_client file AttachKeyRow $hash]
    } -result {1 {sealed by nobody we know} {iiiiiiiiiiii kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk}}

test file-trusted-senders-are-bounded {past SENDERS_MAX trusted senders one more is an error, and one another device adds is not taken; a sender untrusted elsewhere who is not here changes nothing} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set saved $::tacky_file::SENDERS_MAX
        set ::tacky_file::SENDERS_MAX 2
        try {
            $::_client file trust_sender -jid a@example.com
            $::_client file trust_sender -jid b@example.com
            set e [file_error trust_sender -jid c@example.com]
            set list [$::_client file TrustedSenders]
            list $e [lindex [$::_client file SendersTake $list sender/d@example.com {del 0 value {{}}}] 1] \
                [lindex [$::_client file SendersTake $list sender/d@example.com {del 1 value {}}] 1] \
                [lindex [$::_client file SendersTake $list sender/a@example.com {del 1 value {}}] 0] \
                [string match "*too long" [file_error trust_sender -room r@muc.example.com \
                    -occupant_id [string repeat x 200]]]
        } finally { set ::tacky_file::SENDERS_MAX $saved }
    } -result {{file trust_sender: at most 2 trusted senders} 0 0 {{jid b@example.com}} 1}

test file-hash-records-are-bounded {a url named by many senders keeps the first sixteen's hashes; what is no pair of a function and a value is left out} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set url https://up.test.example.com/x/many.bin
        for {set i 0} {$i < 20} {incr i} {
            $::_client file ExpectHashes -url $url -from u$i@example.com \
                -hashes [list [list sha-256 v$i] {lonely} {SHA-512 " w "}]
        }
        set recs [$::_client file HashRecords $url]
        list [dict size $recs] [dict get $recs u0@example.com] [dict exists $recs u16@example.com]
    } -result {16 {{sha-256 v0} {sha-512 w}} 0}

# --- a seal cut short -------------------------------------------------------

# An encrypted Matrix file's {url plaintext}: the url carries no at-rest key,
# so the file is sealed under one of its own (KeepOpened).
proc seal_share {name} {
    set key [string repeat K 32]
    set iv [string repeat I 16]
    set plain "the picture $name"
    set sha [::tacky::crypto::digest sha-256 [::tacky::crypto::aes_ctr $key $iv $plain]]
    list mxc://m.example/$name#[binary encode hex $iv$key$sha] $plain
}
proc seal_plant {path bytes} {
    file mkdir [file dirname $path]
    set fh [open $path wb]; puts -nonewline $fh $bytes; close $fh
}

test file-a-seal-that-cannot-be-written-leaves-the-file-readable {a plaintext file whose sealing fails to be written (a full disk) keeps no key row: it stays as it is, and is sealed and read at the next access} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        lassign [seal_share one] url plain
        set full [$::_client file AttachPath $url]
        set hash [$::_client file UrlHash $url]
        seal_plant $full $plain
        rename write_file_atomic seal_wfa
        proc write_file_atomic args { error "no space left on device" }
        try {
            set out [list [catch {$::_client file read -url $url}] [$::_client file AttachKeyRow $hash]]
        } finally {
            rename write_file_atomic {}
            rename seal_wfa write_file_atomic
        }
        lappend out [catch {$::_client file read -url $url} got] $got \
            sealed=[expr {[up_readb $full] ne $plain}]
    } -result {1 {} 0 {the picture one} sealed=1}

test file-a-seal-cut-before-its-rename-is-finished {a process that ended once a file's new key was recorded and before the sealed copy took its place: the next access, or the walk back to plaintext, finishes it} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set out {}
        foreach name {two three} back {0 1} {
            lassign [seal_share $name] url plain
            set full [$::_client file AttachPath $url]
            set hash [$::_client file UrlHash $url]
            seal_plant $full $plain
            set key [::tacky::crypto::random 32]
            set iv [::tacky::crypto::random 12]
            seal_plant $full.seal.part [::tacky::omemo::media_encrypt_with $key $iv $plain]
            $::_client file StoreAttachKey $hash $iv $key
            if {$back} { keep_decrypted 1; drain_sweeps $::_client }
            lappend out [catch {$::_client file read -url $url} got] $got \
                plain=[expr {[up_readb $full] eq $plain}] left=[file exists $full.seal.part]
        }
        set out
    } -result {0 {the picture two} plain=0 left=0 0 {the picture three} plain=1 left=0}

test file-scratch-copies-are-each-accounts-own {with no memory-backed place for them, one account's end deletes its own plaintext copies and leaves another's; what a process before left is deleted at the first use} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set shm $::tacky_file::SHM
        set ::tacky_file::SHM /nowhere
        try {
            tacky account add -acc bob@test.example.com
            set b [tacky client bob@test.example.com]
            set old [file join [$::_client cget -cache-dir] attachments plain]
            seal_plant [file join $old left.pdf] x
            set files {}
            foreach c [list $::_client $b] {
                set f [file join [$c file ScratchRoot] doc.pdf]
                seal_plant $f x
                lappend files $f
            }
            set out [list [file exists [file join $old left.pdf]] [lmap f $files { file exists $f }]]
            $b destroy
            lappend out [lmap f $files { file exists $f }]
        } finally { set ::tacky_file::SHM $shm }
        set out
    } -result {0 {1 1} {1 0}}

# --- the name a kept file goes by --------------------------------------------

# Written against the digest made in Tcl, the hashes another program's: a kept
# file and its key are found by this name, so it may never change.
test file-url-hash-is-the-sha-1-of-its-utf-8 {the hash a file is kept under is the SHA-1 of the UTF-8 of its url or path, whatever script it is in} -body {
    lmap u {
        "https://h/\u0438\u0437\u043e\u0431\u0440\u0430\u0436\u0435\u043d\u0438\u0435.png"
        "https://up.example/x/a b?c=%D0%A4#\u00e9"
        "aesgcm://h/\u0444\u043e\u0442\u043e \U0001f600.jpg#abababababababababababababababababababababababababababababababababababababababababababab"
        "/home/user/\u0424\u043e\u0442\u043e/\u00e9t\u00e9.png"
        ""
    } { attachment_url_hash [subst -nocommands -novariables $u] }
} -result {50dc946e86b05267b39be4a3a022b0bed9d052d3 427d51d2036f6f1a6179b80d06864a7c21ab2b64 73d03c052e1515e8368ed807ac6c8d980e62aad8 8124a18a527b0a1f3210cc5a831b20289e84205c da39a3ee5e6b4b0d3255bfef95601890afd80709}

test file-a-plain-copy-with-no-owner-to-judge-it-is-sealed {a picture of a Matrix or a Telegram chat kept decrypted is sealed once files are to lie sealed, also where the module that could say it is the plaintext is not there; and reads as before} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set out {}
        foreach {owner url} [list matrix mxc://test.example.com/pic#[string repeat ab 80] mtproto mtproto:1/2/pic.png] {
            keep_decrypted 1
            set full [put_file [$::_client file AttachPath $url] "a readable picture"]
            $::_client ask forget $owner
            keep_decrypted 0
            set got [$::_client file read -url $url]
            lappend out [expr {[string first readable [up_readb $full]] < 0 ? "sealed" : "readable"}] $got
        }
        set out
    } -result {sealed {a readable picture} sealed {a readable picture}}

# --- what a download that lands badly says ------------------------------------

proc land_owned {url answer} {
    list owner [$::_client ask of fileSource $url] answer $answer
}

# The download of $kind's file landed, its .part holding what $bad makes of
# it: `bytes` (they do not open), `hash` (another file's hash was advertised)
# or `disk` (a directory stands where the file goes). Answers {state words
# what is left}, a cause after the words' first part as `*`. A sealed copy
# left with its key (.seal.part, key) is put in place at the next access.
proc land_badly {kind bad mode} {
    set key [string repeat K 32]
    set host https://up.test.example.com/$kind-$bad$mode
    set words "words of a file, sixteen and more"
    set bytes $words
    set fields {}
    switch -- $kind {
        https { set url $host/a.png }
        aesgcm {
            set enc [::tacky::omemo::media_encrypt $words]
            set url [aesgcm_url $host/a.png [dict get $enc iv] [dict get $enc key]]
            set bytes [dict get $enc ct]
            set fields [list mediakey [dict get $enc key] mediaiv [dict get $enc iv]]
        }
        aescbc {
            set iv [string repeat I 16]
            set url [aescbc_url $host/a.png $iv $key]
            set bytes [::tacky::crypto::aes_cbc_encrypt $key $iv $words]
            set fields [list cbckey $key cbciv $iv]
        }
        mtproto  { set url mtproto:$kind$bad$mode; set fields [land_owned $url {}] }
        secret   { set url mtproto:$kind$bad$mode; set fields [land_owned $url {opens 1 key k iv i size 9}] }
        mxc      { set url mxc://test.example.com/$kind$bad$mode; set fields [land_owned $url {asis 1}] }
        mxckeyed { set url mxc://test.example.com/$kind$bad$mode; set fields [land_owned $url {opens 1 key k iv i sha256 s}] }
    }
    set of [if {$bad eq "hash"} {string cat "another file"} else {string cat $words}]
    $::_client file ExpectHashes -url $url -from bob@example.com -hashes \
        [list [list sha-256 [binary encode base64 [hash_digest sha-256 $of]]]]
    set ::land_opens [expr {$bad ne "bytes"}]
    if {$bad eq "bytes"} { set bytes [string range $bytes 0 end-1] }
    set full [$::_client file AttachPath $url]
    file mkdir [file dirname $full]
    if {$bad eq "disk"} {
        foreach part {part plain plain.part seal.part tmp} {
            put_file [file join $full [file tail $full].$part in-the-way] x
        }
    }
    put_file $full.part $bytes
    set id [$::_client file NewTransfer download $url]
    $::_client file SetTransfer $id from bob@example.com
    $::_client file SetTransfer $id tmpfile $full.part
    foreach {k v} $fields { $::_client file SetTransfer $id $k $v }
    $::_client file OnDownloaded $id $full t1 {status ok code 200}
    lassign [af_last] state why
    set left [lmap f [glob -nocomplain -directory [file dirname $full] [file tail $full]*] {
        if {$f eq $full && $bad eq "disk"} continue
        string range [file tail $f] [string length [file tail $full]] end
    }]
    if {[$::_client file AttachKeyRow [$::_client file UrlHash $url]] ne ""} { lappend left key }
    file delete -force -- $full
    list $state [regsub {^(at rest|decrypt|read): .*} $why {\1: *}] $left
}

test file-words-of-a-download-that-lands-badly {each kind of file whose bytes do not open, whose advertised hash is another's, or that cannot be put to rest, in both modes at rest: its state, its words, and what is left of it} \
    -constraints mtprotoBuilt {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set out {}
        foreach m {matrix mtproto} {
            mock_rename ::tacky_$m OpenFile OpenFile.real
            mock_proc ::tacky_$m OpenFile {part args} {
                if {!$::land_opens} { error "not its key" }
                read_file $part
            }
        }
        try {
            foreach mode {0 1} {
                keep_decrypted $mode
                foreach kind {https aesgcm aescbc mtproto secret mxc mxckeyed} {
                    foreach bad {bytes hash disk} {
                        # Written decrypted under a name of its own, which
                        # nothing here can stand in the way of.
                        if {$mode && $bad eq "disk" && $kind ni {https aesgcm mxc}} continue
                        lassign [land_badly $kind $bad $mode] state why left
                        dict lappend out "$kind $bad" [string trim "$state $why $left"]
                    }
                }
            }
        } finally {
            foreach m {matrix mtproto} {
                mock_rename ::tacky_$m OpenFile {}
                mock_rename ::tacky_$m OpenFile.real OpenFile
            }
        }
        join [lmap {k v} $out { string cat "$k: " [join [lsort -unique $v] " | "] }] \n
    } -result [join {
        {https bytes: failed hash mismatch}
        {https hash: failed hash mismatch}
        {https disk: failed at rest: *}
        {aesgcm bytes: failed decrypt: *}
        {aesgcm hash: failed hash mismatch}
        {aesgcm disk: failed at rest: *}
        {aescbc bytes: failed decrypt: *}
        {aescbc hash: failed hash mismatch}
        {aescbc disk: failed at rest: * .seal.part key}
        {mtproto bytes: done  {} | done  {} key}
        {mtproto hash: done  {} | done  {} key}
        {mtproto disk: failed at rest: * .seal.part key}
        {secret bytes: failed decrypt: *}
        {secret hash: done  {} | done  {} key}
        {secret disk: failed decrypt: * .seal.part key}
        {mxc bytes: done  {}}
        {mxc hash: done  {}}
        {mxc disk: failed at rest: *}
        {mxckeyed bytes: failed decrypt: *}
        {mxckeyed hash: done  {} | done  {} key}
        {mxckeyed disk: failed decrypt: * .seal.part key}
    } \n]

# --- what a url is ------------------------------------------------------------

# Each row: the url, its kind, and the questions of old that say yes to it.
test file-url-kinds {the kind of a file's url goes by its scheme, in any letter case, and every question asked of a url (is it OMEMO's, one we fetch, one kept on disk ...) answers by it; what is no file's url has none} -body {
    set asks {aesgcm aescbc media_key remote_attachment mxc megolm_https p2p cached_attachment}
    lmap {url want yes} {
        https://h/a.png          https   {remote_attachment cached_attachment}
        HTTP://h/a.png           https   {remote_attachment cached_attachment}
        AESGCM://h/a.png#00      aesgcm  {aesgcm media_key remote_attachment cached_attachment}
        aescbc://h/a.png#00      aescbc  {aescbc media_key remote_attachment cached_attachment}
        mxc://h/a                mxc     {remote_attachment mxc cached_attachment}
        Megolm+https://h/a#00    mxc     {remote_attachment mxc megolm_https cached_attachment}
        mtproto:1:2              mtproto cached_attachment
        P2P:00/a.png             p2p     {p2p cached_attachment}
        https:/h/a               {}      {}
        https                    {}      {}
        aesgcm:h                 {}      {}
        " https://h/a"           {}      {}
        file:///etc/passwd       {}      {}
        data:image/png,x         {}      {}
        //h/share                {}      {}
        ://h                     {}      {}
        /home/a.png              {}      {}
        ftp://h/a                {}      {}
        {}                       {}      {}
    } {
        set got [lmap q $asks { if {![is_${q}_url $url]} continue; set q }]
        if {[file_url_kind $url] eq $want && $got eq $yes} continue
        list $url [file_url_kind $url] $got
    }
} -result {}

# --- an opened file that never reached its place ------------------------------

# An OMEMO download keeping decrypted is opened beside its place and renamed
# into it.
test file-an-opened-copy-goes-when-it-cannot-be-put-in-place {keeping decrypted, an OMEMO download whose opened copy cannot be renamed into place fails and leaves neither the copy nor the .part} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        keep_decrypted 1
        set enc [::tacky::omemo::media_encrypt "the words"]
        set url [aesgcm_url https://up.test.example.com/s/a.png [dict get $enc iv] [dict get $enc key]]
        set full [$::_client file AttachPath $url]
        # A directory in the file's place, with one under each name the
        # opened copy may have.
        foreach copy {plain plain.part} { file mkdir [file join $full [file tail $full].$copy in-the-way] }
        set id [$::_client file NewTransfer download $url]
        foreach {k v} [list mediakey [dict get $enc key] mediaiv [dict get $enc iv] tmpfile $full.part] {
            $::_client file SetTransfer $id $k $v
        }
        write_file_atomic $full.part [dict get $enc ct]
        $::_client file OnDownloaded $id $full t1 {status ok code 200}
        list [lindex [af_last] 0] [string match "at rest: *" [lindex [af_last] 1]] \
            [lmap f [glob -directory [file dirname $full] *] { if {$f eq $full} continue; file tail $f }]
    } -result {failed 1 {}}

test file-an-opened-copy-a-crash-left-is-swept {an opened copy or a scratch file left beside the kept files by a process that died is deleted when the file module starts once it is old, today's name and the one up to 1.4.6 alike; a young one, a file whose own ending is .plain and a download's .part stay; none is taken for the file itself} \
    {*}[tacky_env -mock conn -account $acc -capture-emit 1] -body {
        set url https://up.test.example.com/s/b.png
        set full [$::_client file AttachPath $url]
        set dir [file dirname $full]
        set old [expr {[clock seconds] - $::tacky_file::STAGE_STALE_S - 60}]
        foreach {name at} [list b.png.plain $old c.png.plain.part $old d.png.77-3.part $old f.png.plain.part.77-4.part $old \
                e.plain $old g.png.part $old h.png.plain.part [clock seconds]] {
            write_file_atomic [file join $dir $name] x
            file mtime [file join $dir $name] $at
        }
        write_file_atomic $full.plain.part x
        set taken [$::_client file CachedFile [$::_client file UrlHash $url]]
        file delete $full.plain.part
        $::_client file SweepStaged
        list $taken [lsort [lmap f [glob -directory $dir *] { file tail $f }]]
    } -result {{} {e.plain g.png.part h.png.plain.part}}
