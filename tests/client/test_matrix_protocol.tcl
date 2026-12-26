# tacky::xmpp::matrix (tacky/xmpp/encryption/olm/olm-protocol.tcl): Matrix's end-to-end
# encryption, the device's side with no XMPP. Canonical JSON against the
# spec's own examples and a Unicode key order, signing and verifying device
# keys, one-time keys and cross-signing keys, every refusal of the Olm
# plaintext checks and the Megolm room check, the cross-signing chain with a
# forged link, a complete SAS between two engines in one process both ways
# and over both transports, a commitment that does not match, a MAC that
# does not verify, the rotation triggers, and the JSON reader under
# mutation. tacky::olm is the binding when it is built, else
# matrix_olm_standin.tcl; the libolm vectors (fixtures/matrix) run on the
# binding only.
# protocols: olm
package require tcltest
namespace import ::tcltest::*
package require tacky::crypto
package require tacky::matrixolmstandin
package require tacky::olm
package require tacky::xmpp::matrix
fconfigure stdout -encoding utf-8
fconfigure stderr -encoding utf-8

namespace eval ::t {
    namespace import ::tacky::xmpp::matrix::*
    variable NOW 1800000000000
    variable fixtures [file join [file dirname [file normalize [info script]]] fixtures matrix]
}
foreach p {jparse jtext jget jval jhas jput jdel jobj jarr jstr jint jbool jkind jkeys jlist jplain
           canonical sign_json verify_json device_keys check_device_keys one_time_keys_json
           fallback_key_json check_key_object xsign_new xsign_keys xsign_public sign_device_keys
           sign_master check_csk check_chain olm_wrap olm_check olm_event olm_body megolm_wrap
           megolm_check megolm_event megolm_body room_key forwarded_room_key room_key_request
           withheld needs_rotation b64 unb64 device_id txn_id
           encrypt_file decrypt_file media_url media_parse media_content media_of
           encrypted_file sticker_content sticker_of location_content location_of} {
    interp alias {} ::t::$p {} ::tacky::xmpp::matrix::$p
}
interp alias {} ::t::sas {} ::tacky::xmpp::matrix::sas

testConstraint realOlm [expr {!$::tacky::olm::standin::active}]
testConstraint olmFixtures [expr {!$::tacky::olm::standin::active
    && [file exists [file join $::t::fixtures vectors.txt]]}]

proc ::t::code {script} {
    if {![catch {uplevel 1 $script} msg opts]} { return "no error: $msg" }
    return [lrange [dict get $opts -errorcode] 0 2]
}

proc ::t::canon {text} { jtext [jparse $text] }

# ---- media: EncryptedFile and the media contents --------------------------------

proc ::t::mediaFixture {} {
    set out [dict create]
    set fd [open [file join $::t::fixtures media.txt]]
    fconfigure $fd -encoding utf-8
    foreach line [split [read $fd] \n] {
        if {[regexp {^([a-z0-9]+)=(.*)$} $line -> k v]} { dict set out $k $v }
    }
    close $fd
    return $out
}

proc ::t::flipByte {bytes i} {
    scan [string index $bytes $i] %c c
    string replace $bytes $i $i [format %c [expr {$c ^ 1}]]
}

test matrix-protocol-decrypt-file-reads-the-independent-vector \
    {Python's cryptography encrypted 1000 bytes as matrix-js-sdk writes the EncryptedFile (k base64url): decrypt_file gives them back, media_url carries iv, key and hash} -body {
    set f [::t::mediaFixture]
    set t [::t::jparse [dict get $f file]]
    set ct [binary decode hex [dict get $f ciphertext]]
    list [expr {[::t::decrypt_file $t $ct] eq [binary decode hex [dict get $f plaintext]]}] \
        [::t::b64 [::tacky::crypto::digest sha-256 $ct]] [dict get $f sha256] \
        [expr {[::t::media_url [dict get $f mxc] $t] eq "[dict get $f mxc]#[dict get $f iv][dict get $f key][binary encode hex [::t::unb64 [dict get $f sha256]]]"}]
} -result [list 1 LHStlOZMm/owm80hYbdinlp/qf5n9FVDLR2lwBnmwcg LHStlOZMm/owm80hYbdinlp/qf5n9FVDLR2lwBnmwcg 1]

test matrix-protocol-encrypt-file-writes-the-specs-object \
    {encrypt_file: AES-256-CTR under a fresh key, k base64url unpadded, an IV whose low 8 bytes are zero, the hash of the ciphertext, v2, no url; decrypt_file round trips it, the empty file too} -body {
    set plain [::tacky::crypto::random 3000]
    set r [::t::encrypt_file $plain]
    set t [dict get $r file]
    set ct [dict get $r ciphertext]
    set iv [::t::unb64 [::t::jval $t iv]]
    set k [::t::jval $t key k]
    set e [::t::encrypt_file ""]
    list [lsort [::t::jkeys $t]] [::t::jtext [::t::jdel [::t::jdel [::t::jdel $t key k] iv] hashes]] \
        [expr {[::t::unb64 [::t::jval $t hashes sha256]] eq [::tacky::crypto::digest sha-256 $ct]}] \
        [regexp {^[A-Za-z0-9_-]{43}$} $k] [string length $iv] [string range $iv 8 end] \
        [string length $ct] [expr {$ct ne $plain}] \
        [expr {[::t::decrypt_file $t $ct] eq $plain}] \
        [expr {[::t::jval [dict get [::t::encrypt_file $plain] file] key k] ne $k}] \
        [::t::decrypt_file [dict get $e file] [dict get $e ciphertext]] [string length [dict get $e ciphertext]]
} -result [list {hashes iv key v} \
    {{"key":{"alg":"A256CTR","ext":true,"key_ops":["encrypt","decrypt"],"kty":"oct"},"v":"v2"}} \
    1 1 16 [string repeat \x00 8] 3000 1 1 1 {} 0]

test matrix-protocol-decrypt-file-checks-the-hash-first \
    {a flipped ciphertext byte, a hash of other bytes, or a ciphertext cut short is {MATRIX FILE_HASH}, even under a key decrypt_file would refuse; a missing or malformed hash is FILE_KEY} -body {
    set f [::t::mediaFixture]
    set t [::t::jparse [dict get $f file]]
    set ct [binary decode hex [dict get $f ciphertext]]
    list [::t::code {::t::decrypt_file $t [::t::flipByte $ct 500]}] \
        [::t::code {::t::decrypt_file $t [string range $ct 0 end-1]}] \
        [::t::code {::t::decrypt_file [::t::jput $t hashes sha256 [::t::jstr [::t::b64 [::tacky::crypto::digest sha-256 x]]]] $ct}] \
        [::t::code {::t::decrypt_file [::t::jput $t key alg [::t::jstr A128CTR]] [::t::flipByte $ct 0]}] \
        [::t::code {::t::decrypt_file [::t::jdel $t hashes] $ct}] \
        [::t::code {::t::decrypt_file [::t::jput $t hashes sha256 [::t::jstr abc]] $ct}] \
        [::t::code {::t::decrypt_file [::t::jput $t hashes sha256 [::t::jint 1]] $ct}]
} -result {{MATRIX FILE_HASH} {MATRIX FILE_HASH} {MATRIX FILE_HASH} {MATRIX FILE_HASH} {MATRIX FILE_KEY} {MATRIX FILE_KEY} {MATRIX FILE_KEY}}

test matrix-protocol-decrypt-file-refuses-what-is-no-a256ctr-key \
    {with the right hash: alg, kty, v (v1 too, and none), k not 32 bytes or no base64, iv not 16 bytes are {MATRIX FILE_KEY}; k padded or in the standard alphabet, and iv padded, still decrypt} -body {
    set f [::t::mediaFixture]
    set t [::t::jparse [dict get $f file]]
    set ct [binary decode hex [dict get $f ciphertext]]
    set plain [binary decode hex [dict get $f plaintext]]
    set key [binary decode hex [dict get $f key]]
    set refused [lmap bad [list \
            [::t::jput $t key alg [::t::jstr A256GCM]] \
            [::t::jput $t key kty [::t::jstr RSA]] \
            [::t::jput $t v [::t::jstr v1]] \
            [::t::jdel $t v] \
            [::t::jput $t key k [::t::jstr [::t::b64 [string range $key 0 15]]]] \
            [::t::jput $t key k [::t::jstr "not*base64"]] \
            [::t::jdel $t key k] \
            [::t::jput $t iv [::t::jstr [::t::b64 [string range [binary decode hex [dict get $f iv]] 0 11]]]] \
            [::t::jdel $t iv] \
            [::t::jput $t key [::t::jstr x]]] {
        ::t::code {::t::decrypt_file $bad $ct}
    }]
    list [lsort -unique $refused] [llength $refused] \
        [expr {[::t::decrypt_file [::t::jput $t key k [::t::jstr [binary encode base64 $key]]] $ct] eq $plain}] \
        [expr {[::t::decrypt_file [::t::jput $t iv [::t::jstr [binary encode base64 [binary decode hex [dict get $f iv]]]]] $ct] eq $plain}]
} -result {{{MATRIX FILE_KEY}} 10 1 1}

test matrix-protocol-media-url-and-parse-round-trip \
    {media_url gives the mxc alone or mxc#<160 lower-case hex digits>, media_parse the raw iv, key and hash back; a plain mxc parses with three empty fields} -body {
    set r [::t::encrypt_file hello]
    set t [::t::jput [dict get $r file] url [::t::jstr mxc://example.org/abc]]
    set u [::t::media_url mxc://example.org/abc $t]
    set p [::t::media_parse $u]
    list [::t::media_url mxc://matrix.example.org:8448/A_b-9] \
        [regexp {^mxc://example.org/abc#[0-9a-f]{160}$} $u] \
        [dict get $p mxc] [string length [dict get $p key]] \
        [expr {[dict get $p key] eq [::t::unb64 [string map {- + _ /} [::t::jval $t key k]]]}] \
        [expr {[dict get $p iv] eq [::t::unb64 [::t::jval $t iv]]}] \
        [expr {[dict get $p sha256] eq [::tacky::crypto::digest sha-256 [dict get $r ciphertext]]}] \
        [::t::media_parse {mxc://[2001:db8::1]:8448/abc}]
} -result {mxc://matrix.example.org:8448/A_b-9 1 mxc://example.org/abc 32 1 1 1 {mxc {mxc://[2001:db8::1]:8448/abc} key {} iv {} sha256 {}}}

test matrix-protocol-media-parse-refuses-what-is-no-media-url \
    {"" for another scheme, an aesgcm:// twin, a bad server or media id, an empty, short, long or non-hex fragment; media_url refuses no mxc and a bad EncryptedFile} -body {
    set hex [string repeat 0a 80]
    list [lmap u [list https://example.org/x aesgcm://example.org/x#$hex mxc://example.org mxc://example.org/ \
            mxc://example.org/a/b mxc://exa_mple.org/a mxc://example.org/a.b mxc://example.org/a?x=1 \
            {mxc://example.org/a#} mxc://example.org/a#[string range $hex 1 end] mxc://example.org/a#${hex}00 \
            mxc://example.org/a#[string replace $hex 0 0 g] {mxc://example.org/a#x#y} {}] {
        ::t::media_parse $u
    }] [::t::code {::t::media_url https://example.org/a}] \
        [::t::code {::t::media_url mxc://example.org/a [::t::jobj v [::t::jstr v2]]}] \
        [dict get [::t::media_parse mxc://example.org/a#[string toupper $hex]] mxc]
} -result [list [lrepeat 14 {}] {MATRIX MEDIA mxc} {MATRIX FILE_KEY} mxc://example.org/a]

test matrix-protocol-encrypted-file-rebuilds-what-media-parse-gives \
    {encrypted_file over media_parse's fields is a T decrypt_file takes and media_url turns back into the same URL; written as encrypt_file writes it (k base64url), url left out for an empty MXC} -body {
    set r [::t::encrypt_file "a file's bytes"]
    set t [::t::jput [dict get $r file] url [::t::jstr mxc://example.org/abc]]
    set u [::t::media_url mxc://example.org/abc $t]
    set p [::t::media_parse $u]
    set t2 [::t::encrypted_file [dict get $p mxc] [dict get $p key] [dict get $p iv] [dict get $p sha256]]
    set f [::t::mediaFixture]
    set t3 [::t::encrypted_file "" [binary decode hex [dict get $f key]] [binary decode hex [dict get $f iv]] \
        [::t::unb64 [dict get $f sha256]]]
    list [::t::decrypt_file $t2 [dict get $r ciphertext]] [expr {[::t::media_url mxc://example.org/abc $t2] eq $u}] \
        [expr {[::t::jtext $t2] eq [::t::jtext $t]}] \
        [expr {[::t::jtext $t3] eq [::t::jtext [::t::jdel [::t::jparse [dict get $f file]] url]]}]
} -result {{a file's bytes} 1 1 1}

proc ::t::encFile {mxc bytes} {
    set r [::t::encrypt_file $bytes]
    ::t::jput [dict get $r file] url [::t::jstr $mxc]
}

test matrix-protocol-media-content-image-with-a-thumbnail-both-ways \
    {an encrypted image with an encrypted thumbnail: m.image, file and info.thumbnail_file, thumbnail_info; media_of reads it back with both URLs in the fragment form} -body {
    set img [::t::encFile mxc://example.org/img hello]
    set th [::t::encFile mxc://example.org/th thumb]
    set c [::t::media_content image cat.jpg image/jpeg 12345 800 600 0 $img \
        [dict create src $th w 320 h 240 mime image/jpeg size 999]]
    set m [::t::media_of $c]
    list [lsort [::t::jkeys $c]] [::t::jval $c msgtype] [::t::jval $c body] [::t::jval $c filename] \
        [::t::jtext [::t::jdel [::t::jdel $c info thumbnail_file] file]] \
        [expr {[::t::jget $c file] eq $img}] [expr {[::t::jget $c info thumbnail_file] eq $th}] \
        [dict remove $m url thumb_url] \
        [expr {[dict get $m url] eq [::t::media_url mxc://example.org/img $img]}] \
        [expr {[dict get $m thumb_url] eq [::t::media_url mxc://example.org/th $th]}]
} -result [list {body file filename info msgtype} m.image cat.jpg cat.jpg \
    {{"body":"cat.jpg","filename":"cat.jpg","info":{"h":600,"mimetype":"image/jpeg","size":12345,"thumbnail_info":{"h":240,"mimetype":"image/jpeg","size":999,"w":320},"w":800},"msgtype":"m.image"}} \
    1 1 {kind image name cat.jpg mime image/jpeg size 12345 width 800 height 600 duration {} thumb_mime image/jpeg thumb_size 999 thumb_width 320 thumb_height 240 caption {}} 1 1]

test matrix-protocol-media-content-plain-file-audio-and-video \
    {a plain file (url), an audio with its duration and a video by MIME under KIND file, each read back by media_of; a plain thumbnail_url} -body {
    set f [::t::media_content file report.pdf application/pdf 4096 0 0 0 mxc://example.org/pdf]
    set a [::t::media_content file voice.ogg audio/ogg 2048 0 0 7300 [::t::encFile mxc://example.org/ogg x]]
    set v [::t::media_content file clip.mp4 video/mp4 99999 1280 720 15000 mxc://example.org/mp4 \
        [dict create src mxc://example.org/mp4t w 128 h 72 mime image/jpeg size 100]]
    list [::t::jtext $f] [::t::jval $a msgtype] [::t::jtext [::t::jget $a info]] [::t::jval $v msgtype] \
        [::t::jval $v info thumbnail_url] \
        [::t::media_of $f] [dict remove [::t::media_of $a] url] [::t::media_of $v] \
        [::t::jval [::t::media_content image a.png image/png "" 0 0 0 mxc://e.org/a] msgtype] \
        [::t::jval [::t::media_content file a.svg image/svg+xml 1 0 0 0 mxc://e.org/a] msgtype] \
        [::t::jtext [::t::jget [::t::media_content video v.webm "" "" -1 0 0 mxc://e.org/a] info]]
} -result [list \
    {{"body":"report.pdf","filename":"report.pdf","info":{"mimetype":"application/pdf","size":4096},"msgtype":"m.file","url":"mxc://example.org/pdf"}} \
    m.audio {{"duration":7300,"mimetype":"audio/ogg","size":2048}} m.video mxc://example.org/mp4t \
    {kind file name report.pdf mime application/pdf size 4096 width {} height {} duration {} url mxc://example.org/pdf thumb_url {} thumb_mime {} thumb_size {} thumb_width {} thumb_height {} caption {}} \
    {kind audio name voice.ogg mime audio/ogg size 2048 width {} height {} duration 7300 thumb_url {} thumb_mime {} thumb_size {} thumb_width {} thumb_height {} caption {}} \
    {kind video name clip.mp4 mime video/mp4 size 99999 width 1280 height 720 duration 15000 url mxc://example.org/mp4 thumb_url mxc://example.org/mp4t thumb_mime image/jpeg thumb_size 100 thumb_width 128 thumb_height 72 caption {}} \
    m.image m.image {{}}]

test matrix-protocol-media-numeric-caption-and-name \
    {a caption or a file name that reads as a number is the text, written and read back: 0x10 is not 16, 007 not 7, NaN no error} -body {
    set out {}
    foreach t {0x10 007 1e5 NaN} {
        set c [::t::media_content image a.png image/png 1 0 0 0 mxc://e.org/a "" $t]
        set n [::t::media_content file $t application/octet-stream 1 0 0 0 mxc://e.org/b]
        lappend out [::t::jval $c body] [dict get [::t::media_of $c] caption] [::t::jval $n body]
    }
    set out
} -result {0x10 0x10 0x10 007 007 007 1e5 1e5 1e5 NaN NaN NaN}

test matrix-protocol-media-content-refuses-a-bad-source \
    {SRC neither an mxc nor an EncryptedFile with an mxc url is {MATRIX MEDIA src}, a malformed EncryptedFile {MATRIX FILE_KEY}} -body {
    list [::t::code {::t::media_content file a b 1 0 0 0 https://example.org/a}] \
        [::t::code {::t::media_content file a b 1 0 0 0 [dict get [::t::encrypt_file x] file]}] \
        [::t::code {::t::media_content file a b 1 0 0 0 [::t::jput [::t::encFile mxc://e.org/a x] v [::t::jstr v1]]}] \
        [::t::code {::t::media_content file a b 1 0 0 0 mxc://e.org/a [dict create src nope]}]
} -result {{MATRIX MEDIA src} {MATRIX MEDIA src} {MATRIX FILE_KEY} {MATRIX MEDIA src}}

test matrix-protocol-media-of-reads-other-clients-and-refuses-no-media \
    {media_of: Element's content (no filename, float w/h), body as the name; "" for m.text, an image with neither url nor file, a malformed file, a bad mxc, no object; a bad thumbnail only loses thumb_url} -body {
    set el [::t::jparse {{"msgtype":"m.image","body":"IMG_1.png","url":"mxc://matrix.org/AbC","info":{"mimetype":"image/png","size":5,"w":10.0,"h":20.4,"thumbnail_url":"https://x/y"}}}]
    set t [::t::encFile mxc://example.org/x hi]
    list [::t::media_of $el] \
        [::t::media_of [::t::jparse {{"msgtype":"m.text","body":"hi","url":"mxc://a.org/b"}}]] \
        [::t::media_of [::t::jparse {{"msgtype":"m.image","body":"x.png"}}]] \
        [::t::media_of [::t::jobj msgtype [::t::jstr m.file] body [::t::jstr x] file [::t::jput $t key alg [::t::jstr A128CTR]]]] \
        [::t::media_of [::t::jobj msgtype [::t::jstr m.file] body [::t::jstr x] file [::t::jdel $t url]]] \
        [::t::media_of [::t::jparse {{"msgtype":"m.file","body":"x","url":"http://a.org/b"}}]] \
        [::t::media_of [::t::jparse {{"msgtype":"m.file","body":"x","url":5}}]] \
        [::t::media_of [::t::jparse {[1]}]] [::t::media_of garbage]
} -result [list {kind image name IMG_1.png mime image/png size 5 width 10 height 20 duration {} url mxc://matrix.org/AbC thumb_url {} thumb_mime {} thumb_size {} thumb_width {} thumb_height {} caption {}} {} {} {} {} {} {} {} {}]

test matrix-protocol-a-caption-is-the-body-beside-the-filename \
    {MSC2530 (spec v1.10): media_content with a CAPTION writes it as the body and the name as filename; media_of reads a body beside a filename that differs as the caption, none when they are the same, when there is no filename (Element before 1.10: the body is the name) or when the body is empty} -body {
    set c [::t::media_content file cat.jpg image/jpeg 5 0 0 0 mxc://e.org/a "" "my cat"]
    list [::t::jval $c body] [::t::jval $c filename] [dict get [::t::media_of $c] name] [dict get [::t::media_of $c] caption] \
        [dict get [::t::media_of [::t::media_content file cat.jpg image/jpeg 5 0 0 0 mxc://e.org/a]] caption] \
        [dict get [::t::media_of [::t::jparse {{"msgtype":"m.image","body":"IMG.png","url":"mxc://a.org/b"}}]] caption] \
        [dict get [::t::media_of [::t::jparse {{"msgtype":"m.image","body":" ","filename":"a.png","url":"mxc://a.org/b"}}]] caption]
} -result {{my cat} cat.jpg cat.jpg {my cat} {} {} {}}

test matrix-protocol-a-sticker-both-ways \
    {sticker_content: body, info and file (or url), no msgtype; sticker_of reads it back as an image with no caption, "" without a well-formed source} -body {
    set f [::t::encFile mxc://e.org/st png]
    set c [::t::sticker_content "Waving cat" image/png 1234 256 256 $f]
    set m [::t::sticker_of $c]
    list [lsort [::t::jkeys $c]] [::t::jtext [::t::jget $c info]] [expr {[::t::jget $c file] eq $f}] \
        [dict remove $m url] [expr {[dict get $m url] eq [::t::media_url mxc://e.org/st $f]}] \
        [::t::jtext [::t::sticker_content x "" "" 0 0 mxc://e.org/p]] \
        [::t::sticker_of [::t::jparse {{"body":"x","url":"https://a/b"}}]] [::t::sticker_of nope]
} -result [list {body file info} {{"h":256,"mimetype":"image/png","size":1234,"w":256}} 1 \
    {kind image name {Waving cat} mime image/png size 1234 width 256 height 256 duration {} thumb_url {} thumb_mime {} thumb_size {} thumb_width {} thumb_height {} caption {}} 1 \
    {{"body":"x","info":{},"url":"mxc://e.org/p"}} {} {}]

test matrix-protocol-a-location-both-ways \
    {location_content: m.location with body, geo_uri and MSC3488's location; location_of reads MSC3488's uri first, then geo_uri, with the u= accuracy; "" for a point off the globe, another CRS, no geo: URI} -body {
    set c [::t::location_content "geo:51.5008,0.1247;u=35" "Big Ben\ngeo:51.5008,0.1247;u=35" "Big Ben"]
    list [::t::jtext $c] [::t::location_of $c] \
        [::t::location_of [::t::jparse {{"msgtype":"m.location","body":"x","geo_uri":"geo:-33.86,151.21"}}]] \
        [::t::location_of [::t::jparse {{"msgtype":"m.location","body":"x","geo_uri":"geo:1,2","org.matrix.msc3488.location":{"uri":"geo:3,4;u=5"}}}]] \
        [::t::location_of [::t::jparse {{"msgtype":"m.location","body":"x","geo_uri":"geo:91,2"}}]] \
        [::t::location_of [::t::jparse {{"msgtype":"m.location","body":"x","geo_uri":"geo:1,2;crs=moon"}}]] \
        [::t::location_of [::t::jparse {{"msgtype":"m.location","body":"geo:1,2"}}]]
} -result [list {{"body":"Big Ben\ngeo:51.5008,0.1247;u=35","geo_uri":"geo:51.5008,0.1247;u=35","msgtype":"m.location","org.matrix.msc3488.location":{"description":"Big Ben","uri":"geo:51.5008,0.1247;u=35"}}} \
    {lat 51.5008 lon 0.1247 accuracy 35.0 description {Big Ben}} {lat -33.86 lon 151.21 accuracy {} description {}} \
    {lat 3.0 lon 4.0 accuracy 5.0 description {}} {} {} {}]

# ---- canonical JSON ------------------------------------------------------------

test matrix-protocol-canonical-json-matches-the-specs-examples \
    {the appendix's examples come out byte for byte} -body {
    list [::t::canon {{}}] \
        [::t::canon {{"one": 1, "two": "Two"}}] \
        [::t::canon {{"b": "2", "a": "1"}}] \
        [::t::canon {{"auth": {"success": true, "mxid": "@john.doe:example.com", "profile": {"display_name": "John Doe", "three_pids": [{"medium": "email", "address": "john.doe@example.org"}, {"medium": "msisdn", "address": "123456789"}]}}}}] \
        [::t::canon "{\"a\": \"日本語\"}"] \
        [::t::canon "{\"本\": 2, \"日\": 1}"] \
        [::t::canon [string map [list U \\u] {{"a": "U65E5"}}]] \
        [::t::canon {{"a": null}}] \
        [::t::canon {{"a": -0, "b": 1e10}}]
} -result [list {{}} {{"one":1,"two":"Two"}} {{"a":"1","b":"2"}} \
    {{"auth":{"mxid":"@john.doe:example.com","profile":{"display_name":"John Doe","three_pids":[{"address":"john.doe@example.org","medium":"email"},{"address":"123456789","medium":"msisdn"}]},"success":true}}} \
    "{\"a\":\"日本語\"}" "{\"日\":1,\"本\":2}" "{\"a\":\"日\"}" {{"a":null}} \
    {{"a":0,"b":10000000000}}]

test matrix-protocol-canonical-json-orders-keys-by-code-point \
    {keys sort by code point (UTF-8 bytes), a supplementary character after U+FFFF, upper case before lower} -body {
    ::t::canon "{\"\U1F600\": 1, \"￿\": 2, \"a\": 3, \"B\": 4, \"é\": 5, \"\": 6}"
} -result "{\"\":6,\"B\":4,\"a\":3,\"é\":5,\"￿\":2,\"\U1F600\":1}"

test matrix-protocol-canonical-json-escapes-only-what-it-must \
    {quote and backslash and the controls are escaped (short forms, else \u00XX lower case); a slash and DEL are not} -body {
    ::t::canon {{"a": "q\"b\\s/\u007f\u0001\n\t"}}
} -result "{\"a\":\"q\\\"b\\\\s/\x7f\\u0001\\n\\t\"}"

test matrix-protocol-canonical-json-refuses-fractions \
    {a number with a fraction has no canonical form, nor an integer past 2^53 - 1} -body {
    list [::t::code {::t::canon {{"a": 1.5}}}] [::t::code {::t::canon {{"a": 9007199254740992}}}] \
        [::t::canon {{"a": 9007199254740991}}]
} -result {{MATRIX JSON number} {MATRIX JSON number} {{"a":9007199254740991}}}

test matrix-protocol-json-reads-surrogate-pairs-and-a-lone-one \
    {an escaped surrogate pair is one character; a lone surrogate reads as U+FFFD} -body {
    list [::t::jval [::t::jparse [string map [list U \\u] {{"a": "Ud83dUde00"}}]] a] [::t::jval [::t::jparse [string map [list U \\u] {{"a": "xUd83dy"}}]] a]
} -result [list [format %c 0x1F600] x[format %c 0xFFFD]y]

test matrix-protocol-json-keeps-types \
    {a string "1" and a number 1, true and "true", [] and {} stay apart through a parse and a write} -body {
    set t [::t::jparse {{"s": "1", "n": 1, "b": true, "bs": "true", "a": [], "o": {}, "z": null}}]
    list [::t::jkind [::t::jget $t s]] [::t::jkind [::t::jget $t n]] [::t::jkind [::t::jget $t b]] \
        [::t::jkind [::t::jget $t a]] [::t::jkind [::t::jget $t o]] [::t::jkind [::t::jget $t z]] [::t::jtext $t]
} -result {string number bool array object null {{"a":[],"b":true,"bs":"true","n":1,"o":{},"s":"1","z":null}}}

test matrix-protocol-json-refuses-what-is-no-json \
    {trailing text, an unclosed string, a raw control character, a bad escape, nesting past 64} -body {
    list [::t::code {::t::jparse {{} x}}] [::t::code {::t::jparse {{"a": "b}}}] \
        [::t::code {::t::jparse "{\"a\": \"\x01\"}"}] [::t::code {::t::jparse {{"a": "\x"}}}] \
        [::t::code {::t::jparse [string repeat \[ 70][string repeat \] 70]}] \
        [::t::code {::t::jparse {{"a" 1}}}] [::t::code {::t::jparse {[1,]}}]
} -result {{MATRIX PARSE trailing} {MATRIX PARSE string} {MATRIX PARSE string} {MATRIX PARSE string} {MATRIX PARSE depth} {MATRIX PARSE object} {MATRIX PARSE value}}

test matrix-protocol-json-paths \
    {jput makes objects on the way, jdel takes a path away, jval reads scalars only} -body {
    set t [::t::jput [::t::jobj] a b c [::t::jint 5]]
    set t [::t::jput $t a x [::t::jstr y]]
    list [::t::jtext $t] [::t::jval $t a b c] [::t::jval $t a b] [::t::jhas $t a x] \
        [::t::jtext [::t::jdel $t a b]] [::t::jplain $t]
} -result {{{"a":{"b":{"c":5},"x":"y"}}} 5 {} 1 {{"a":{"x":"y"}}} {a {b {c 5} x y}}}

# ---- signing and device keys -----------------------------------------------------

proc ::t::account {} { ::tacky::olm account new }
proc ::t::Strings {t} { ::tacky::xmpp::matrix::Strings $t }

test matrix-protocol-device-keys-are-self-signed-and-check \
    {device_keys builds a DeviceKeys object that check_device_keys takes, giving both keys} -body {
    set acc [::t::account]
    set dk [::t::device_keys $acc @ann:example.org ANNDEVICE]
    set id [::tacky::olm account identity $acc]
    set r [::t::check_device_keys [::t::jparse [::t::jtext $dk]] @ann:example.org ANNDEVICE]
    list [expr {$r eq [dict create curve25519 [dict get $id curve25519] ed25519 [dict get $id ed25519]]}] \
        [::t::Strings [::t::jget $dk algorithms]] [lsort [::t::jkeys $dk]]
} -result {1 {m.olm.v1.curve25519-aes-sha2 m.megolm.v1.aes-sha2} {algorithms device_id keys signatures user_id}}

test matrix-protocol-device-keys-refusals \
    {another user, another device, a key swapped after signing, a missing key, no signature: each {MATRIX KEYS}} -body {
    set acc [::t::account]
    set dk [::t::device_keys $acc @ann:example.org ANNDEVICE]
    set other [::tacky::olm account identity [::t::account]]
    set swapped [::t::jput $dk keys curve25519:ANNDEVICE [::t::jstr [dict get $other curve25519]]]
    list [::t::code {::t::check_device_keys $dk @bob:example.org ANNDEVICE}] \
        [::t::code {::t::check_device_keys $dk @ann:example.org OTHER}] \
        [::t::code {::t::check_device_keys $swapped @ann:example.org ANNDEVICE}] \
        [::t::code {::t::check_device_keys [::t::jdel $dk keys ed25519:ANNDEVICE] @ann:example.org ANNDEVICE}] \
        [::t::code {::t::check_device_keys [::t::jdel $dk signatures] @ann:example.org ANNDEVICE}] \
        [::t::code {::t::check_device_keys [::t::jstr x] @ann:example.org ANNDEVICE}]
} -result {{MATRIX KEYS user} {MATRIX KEYS device} {MATRIX KEYS signature} {MATRIX KEYS keys} {MATRIX KEYS signature} {MATRIX KEYS shape}}

test matrix-protocol-signatures-ignore-unsigned-and-keep-others \
    {an `unsigned` member and other signatures do not change what is verified; sign_json keeps them} -body {
    set acc [::t::account]
    set dk [::t::device_keys $acc @ann:example.org D1]
    set ed [dict get [::tacky::olm account identity $acc] ed25519]
    set more [::t::jput [::t::jput $dk unsigned device_display_name [::t::jstr Phone]] \
        signatures @ann:example.org ed25519:XYZ [::t::jstr abc]]
    list [::t::verify_json $more @ann:example.org ed25519:D1 $ed] \
        [::t::verify_json [::t::jput $dk user_id [::t::jstr @eve:example.org]] @ann:example.org ed25519:D1 $ed] \
        [::t::verify_json $dk @ann:example.org ed25519:D2 $ed] \
        [lsort [::t::jkeys [::t::jget [::t::sign_json $acc @ann:example.org D1 $more] signatures @ann:example.org]]]
} -result {1 0 0 {ed25519:D1 ed25519:XYZ}}

test matrix-protocol-one-time-and-fallback-keys-are-signed-key-objects \
    {50 one-time keys as signed_curve25519 KeyObjects, the fallback key marked fallback, each checking under the device key; published ones are not listed again} -body {
    set acc [::t::account]
    ::tacky::olm account generate_one_time_keys $acc 50
    ::tacky::olm account generate_fallback_key $acc
    set ed [dict get [::tacky::olm account identity $acc] ed25519]
    set otks [::t::one_time_keys_json $acc @ann:example.org D1]
    set fb [::t::fallback_key_json $acc @ann:example.org D1]
    set ok 0
    foreach k [::t::jkeys $otks] {
        if {[string match signed_curve25519:* $k]
                && ![catch {::t::check_key_object [::t::jget $otks $k] @ann:example.org D1 $ed}]} { incr ok }
    }
    set fk [lindex [::t::jkeys $fb] 0]
    set fbObj [::t::jget $fb $fk]
    ::tacky::olm account mark_published $acc
    list $ok [::t::jval $fbObj fallback] \
        [expr {[::t::check_key_object $fbObj @ann:example.org D1 $ed] eq [::t::jval $fbObj key]}] \
        [::t::code {::t::check_key_object [::t::jput $fbObj key [::t::jstr [string repeat A 43]]] @ann:example.org D1 $ed}] \
        [llength [::t::jkeys [::t::one_time_keys_json $acc @ann:example.org D1]]] \
        [::t::jtext [::t::fallback_key_json $acc @ann:example.org D1]]
} -result {50 true 1 {MATRIX KEYS signature} 0 {{}}}

# ---- cross-signing ------------------------------------------------------------------

test matrix-protocol-cross-signing-chain-verifies \
    {master signs self-signing and user-signing; a device signed by self-signing chains to master} -body {
    set xs [::t::xsign_new]
    set pub [::t::xsign_public $xs @ann:example.org]
    set acc [::t::account]
    set dk [::t::sign_device_keys $xs @ann:example.org [::t::device_keys $acc @ann:example.org D1]]
    set keys [::t::xsign_keys $xs]
    set chain [::t::check_chain [dict get $pub master] [dict get $pub self] $dk @ann:example.org]
    list [dict get $chain verified_by] [expr {[dict get $chain master] eq [dict get $keys master]}] \
        [::t::check_csk [dict get $pub user] @ann:example.org user_signing] \
        [::t::verify_json [dict get $pub user] @ann:example.org ed25519:[dict get $keys master] [dict get $keys master]] \
        [::t::jkeys [::t::jget $dk signatures @ann:example.org]]
} -match glob -result [list ssk 1 * 1 *]

test matrix-protocol-cross-signing-chain-refuses-a-forged-link \
    {a self-signing key signed by another master, a device signed by another self-signing key, a device not cross-signed: no chain} -body {
    set xs [::t::xsign_new]
    set ev [::t::xsign_new]
    set pub [::t::xsign_public $xs @ann:example.org]
    set evPub [::t::xsign_public $ev @ann:example.org]
    set acc [::t::account]
    set plain [::t::device_keys $acc @ann:example.org D1]
    set dk [::t::sign_device_keys $xs @ann:example.org $plain]
    set forged [::t::sign_device_keys $ev @ann:example.org $plain]
    list [::t::check_chain [dict get $pub master] [dict get $evPub self] $forged @ann:example.org] \
        [::t::check_chain [dict get $pub master] [dict get $pub self] $forged @ann:example.org] \
        [::t::check_chain [dict get $pub master] [dict get $pub self] $plain @ann:example.org] \
        [::t::check_chain [dict get $pub master] [dict get $pub self] $dk @bob:example.org] \
        [::t::code {::t::check_csk [dict get $pub self] @ann:example.org master}]
} -result {{} {} {} {} {MATRIX KEYS usage}}

test matrix-protocol-sign-master-adds-our-user-signing-signature \
    {their master key signed by our user-signing key verifies under its public key} -body {
    set xs [::t::xsign_new]
    set theirs [dict get [::t::xsign_public [::t::xsign_new] @bob:example.org] master]
    set signed [::t::sign_master $xs @ann:example.org $theirs]
    set upub [dict get [::t::xsign_keys $xs] user]
    ::t::verify_json $signed @ann:example.org ed25519:$upub $upub
} -result 1

# ---- Olm ------------------------------------------------------------------------------

# Two accounts with an Olm session from a (claimed) one-time key of b.
proc ::t::olmPair {} {
    set a [::t::account]
    set b [::t::account]
    ::tacky::olm account generate_one_time_keys $b 1
    set otk [lindex [::tacky::olm account one_time_keys $b] 1]
    set bid [::tacky::olm account identity $b]
    set s [::tacky::olm session outbound $a [dict get $bid curve25519] $otk]
    list $a $b $s
}

test matrix-protocol-olm-round-trip-and-checks \
    {a wrapped plaintext opens through a pre-key message and passes the checks; the event names our key and theirs} -body {
    lassign [::t::olmPair] a b s
    set aid [::tacky::olm account identity $a]
    set bid [::tacky::olm account identity $b]
    set plain [::t::olm_wrap @ann:example.org [dict get $aid ed25519] @bob:example.org [dict get $bid ed25519] \
        m.room_key [::t::jobj k [::t::jstr v]]]
    set enc [::tacky::olm session encrypt $s [encoding convertto utf-8 $plain]]
    set ev [::t::olm_event [dict get $aid curve25519] [dict get $bid curve25519] [dict get $enc type] [dict get $enc body]]
    set body [::t::olm_body [::t::jparse [::t::jtext $ev]] [dict get $bid curve25519]]
    set in [::tacky::olm session inbound $b [dict get $body sender_key] [dict get $body body]]
    set p [::t::olm_check [encoding convertfrom utf-8 [dict get $in plaintext]] @ann:example.org \
        [dict get $aid ed25519] @bob:example.org [dict get $bid ed25519]]
    list [dict get $body type] [::t::jval $p type] [::t::jval $p content k] \
        [::t::code {::t::olm_body $ev [dict get $aid curve25519]}]
} -result {0 m.room_key v {MATRIX OLM not_for_us}}

test matrix-protocol-olm-check-refuses-each-binding \
    {the five checks each refuse: another sender, another sending key, another recipient, another recipient key, no type or content; and no JSON} -body {
    set p [::t::olm_wrap @a:x EDA @b:x EDB m.dummy [::t::jobj]]
    list [::t::code {::t::olm_check $p @c:x EDA @b:x EDB}] \
        [::t::code {::t::olm_check $p @a:x EDZ @b:x EDB}] \
        [::t::code {::t::olm_check $p @a:x EDA @c:x EDB}] \
        [::t::code {::t::olm_check $p @a:x EDA @b:x EDZ}] \
        [::t::code {::t::olm_check [::t::jtext [::t::jdel [::t::jparse $p] content]] @a:x EDA @b:x EDB}] \
        [::t::code {::t::olm_check {not json} @a:x EDA @b:x EDB}] \
        [::t::jval [::t::olm_check $p @a:x EDA @b:x EDB] type]
} -result {{MATRIX OLM_CHECK sender} {MATRIX OLM_CHECK keys} {MATRIX OLM_CHECK recipient} {MATRIX OLM_CHECK recipient_keys} {MATRIX OLM_CHECK type} {MATRIX OLM_CHECK parse} m.dummy}

test matrix-protocol-olm-body-refuses-malformed-content \
    {another algorithm, no sender key, a type that is not 0 or 1} -body {
    set ev [::t::olm_event [string repeat A 43] [string repeat B 43] 0 body]
    list [::t::code {::t::olm_body [::t::jput $ev algorithm [::t::jstr x]] [string repeat B 43]}] \
        [::t::code {::t::olm_body [::t::jdel $ev sender_key] [string repeat B 43]}] \
        [::t::code {::t::olm_body [::t::jput $ev ciphertext [string repeat B 43] type [::t::jint 7]] [string repeat B 43]}]
} -result {{MATRIX OLM algorithm} {MATRIX OLM sender_key} {MATRIX OLM shape}}

# ---- Megolm ----------------------------------------------------------------------------

test matrix-protocol-megolm-round-trip-and-room-check \
    {an m.room_key's session decrypts the group's events; the plaintext names the room; another room is refused} -body {
    set g [::tacky::olm group new]
    set rk [::t::room_key !r:x [::tacky::olm group id $g] [::tacky::olm group session_key $g]]
    set in [::tacky::olm inbound new [::t::jval $rk session_key]]
    set plain [::t::megolm_wrap !r:x m.room.message [::t::jobj msgtype [::t::jstr m.text] body [::t::jstr hi]]]
    set ct [::tacky::olm group encrypt $g [encoding convertto utf-8 $plain]]
    set ev [::t::megolm_event [string repeat C 43] D1 [::tacky::olm group id $g] $ct]
    set body [::t::megolm_body $ev]
    set r [::tacky::olm inbound decrypt $in [dict get $body ciphertext]]
    set p [::t::megolm_check [encoding convertfrom utf-8 [dict get $r plaintext]] !r:x]
    list [dict get $r index] [::t::jval $p content body] [::t::jval $rk algorithm] \
        [::t::code {::t::megolm_check [encoding convertfrom utf-8 [dict get $r plaintext]] !other:x}] \
        [::t::code {::t::megolm_body [::t::jdel $ev session_id]}] \
        [expr {[dict get $body session_id] eq [::tacky::olm inbound id $in]}]
} -result {0 hi m.megolm.v1.aes-sha2 {MATRIX MEGOLM_CHECK room} {MATRIX MEGOLM shape} 1}

test matrix-protocol-megolm-export-decrypts-from-its-index-only \
    {a session exported at index 3 opens message 3 and later, not 2 (errorcode STATE, the unknown index <DecryptFailed> tells as unknown_index); forwarded_room_key carries the export} -body {
    set g [::tacky::olm group new]
    set in [::tacky::olm inbound new [::tacky::olm group session_key $g]]
    set cts {}
    for {set i 0} {$i < 6} {incr i} { lappend cts [::tacky::olm group encrypt $g m$i] }
    set exp [::tacky::olm inbound export $in 3]
    set fwd [::t::forwarded_room_key !r:x [::tacky::olm group id $g] $exp SK ED]
    set late [::tacky::olm inbound import [::t::jval $fwd session_key]]
    list [::tacky::olm inbound first_index $late] \
        [dict get [::tacky::olm inbound decrypt $late [lindex $cts 3]] plaintext] \
        [dict get [::tacky::olm inbound decrypt $late [lindex $cts 5]] plaintext] \
        [catch {::tacky::olm inbound decrypt $late [lindex $cts 2]} e o] [lindex [dict get $o -errorcode] end] \
        [::t::jval $fwd sender_claimed_ed25519_key] [::t::jtext [::t::jget $fwd forwarding_curve25519_key_chain]]
} -result {3 m3 m5 1 STATE ED {[]}}

test matrix-protocol-key-requests-and-withheld \
    {a request names the session; a cancellation has no body; withheld carries its code and a reason} -body {
    set rq [::t::room_key_request request R1 D1 !r:x S1 SK]
    set cx [::t::room_key_request request_cancellation R1 D1]
    set wh [::t::withheld !r:x S1 SK m.blacklisted]
    list [::t::jval $rq body session_id] [::t::jval $rq requesting_device_id] [::t::jhas $cx body] \
        [::t::jval $wh code] [::t::jval $wh reason]
} -result {S1 D1 0 m.blacklisted {The sender has blocked this device}}

test matrix-protocol-rotation-triggers \
    {a member change, the message count reached, the period passed; nothing before} -body {
    set now $::t::NOW
    list [::t::needs_rotation [dict create created $now count 99] $now 604800000 100] \
        [::t::needs_rotation [dict create created $now count 100] $now 604800000 100] \
        [::t::needs_rotation [dict create created [expr {$now - 604800000}] count 1] $now 604800000 100] \
        [::t::needs_rotation [dict create created $now count 0 members_changed 1] $now 604800000 100]
} -result {{} count age members}

# ---- SAS --------------------------------------------------------------------------------

namespace eval ::t {
    variable U {user @ann:example.org device ANNDEV}
    variable V {user @bob:example.org device BOBDEV}
}

# Deliver every event in OUT from one engine to the other, until both rest.
proc ::t::relay {aVar bVar out {from a}} {
    upvar 1 $aVar A $bVar B
    set queue [lmap e $out { list $from $e }]
    set log {}
    while {[llength $queue]} {
        set queue [lassign $queue item]
        lassign $item who ev
        lassign $ev type content
        lappend log "$who:[string range $type 19 end]"
        # Through JSON text, as the wire carries it.
        set content [::t::jparse [::t::jtext $content]]
        if {$who eq "a"} {
            set r [::t::sas receive $B $type $content $::t::NOW]
            set B [dict get $r state]
            foreach e [dict get $r out] { lappend queue [list b $e] }
        } else {
            set r [::t::sas receive $A $type $content $::t::NOW]
            set A [dict get $r state]
            foreach e [dict get $r out] { lappend queue [list a $e] }
        }
    }
    return $log
}

# A verification between ann (a, requester) and bob (b) up to the emoji.
proc ::t::sasToEmoji {transport} {
    upvar 1 A A B B
    set txn [expr {$transport eq "room" ? {$req:example.org} : [::t::txn_id]}]
    set A [::t::sas new requester $transport $txn $::t::U \
        [expr {$transport eq "room" ? {user @bob:example.org device {}} : $::t::V}] $::t::NOW]
    set B [::t::sas new responder $transport $txn $::t::V \
        [expr {$transport eq "room" ? {user @ann:example.org device ANNDEV} : $::t::U}] $::t::NOW]
    set r [::t::sas request $A]
    set A [dict get $r state]
    # The responder learns of the request and is asked; it says yes.
    dict set B stage requested
    set r [::t::sas ready $B]
    set B [dict get $r state]
    ::t::relay A B [dict get $r out] b
}

test matrix-protocol-sas-to-device-both-roles-end-to-end \
    {request, ready, start, accept, keys: both see the same seven emoji and decimals; matching MACs verify each other's device key; done} -body {
    set log [::t::sasToEmoji to_device]
    set same [expr {[dict get $A emoji] eq [dict get $B emoji] && [dict get $A decimal] eq [dict get $B decimal]}]
    set aKeys [dict create ed25519:ANNDEV AAAAANNKEY]
    set bKeys [dict create ed25519:BOBDEV BBBBBOBKEY ed25519:MASTERB MASTERB]
    set r [::t::sas mac $A $aKeys [dict create ed25519:BOBDEV BBBBBOBKEY]]
    set A [dict get $r state]
    set log2 [::t::relay A B [dict get $r out] a]
    set r [::t::sas mac $B $bKeys [dict create ed25519:ANNDEV AAAAANNKEY]]
    set B [dict get $r state]
    lappend log2 {*}[::t::relay A B [dict get $r out] b]
    list $log $same [llength [dict get $A emoji]] [lsort -unique [lmap e [dict get $A emoji] { expr {$e < 64} }]] \
        [llength [dict get $A decimal]] $log2 [dict get $A stage] [dict get $B stage] \
        [dict get $A verified] [dict get $B verified]
} -result {{b:ready a:start b:accept a:key b:key} 1 7 1 3 {a:mac b:mac b:done a:done} done done ed25519:BOBDEV ed25519:ANNDEV}

test matrix-protocol-sas-in-room-binds-each-event-to-the-request \
    {the in-room request is an m.room.message; every later event relates to it by m.reference; the emoji agree} -body {
    set A [::t::sas new requester room {$req:x} $::t::U {user @bob:example.org device {}} $::t::NOW]
    set r [::t::sas request $A]
    lassign [lindex [dict get $r out] 0] type content
    set A [dict get $r state]
    set B [::t::sas new responder room {$req:x} $::t::V {user @ann:example.org device ANNDEV} $::t::NOW]
    dict set B stage requested
    set r [::t::sas ready $B]
    set B [dict get $r state]
    lassign [lindex [dict get $r out] 0] rtype rcontent
    ::t::relay A B [dict get $r out] b
    list $type [::t::jval $content msgtype] [::t::jval $content to] [::t::jval $content from_device] \
        [::t::jval $rcontent m.relates_to rel_type] [::t::jval $rcontent m.relates_to event_id] \
        [::t::jhas $rcontent transaction_id] [dict get $A them device] \
        [expr {[dict get $A emoji] eq [dict get $B emoji] && [llength [dict get $A emoji]] == 7}]
} -result {m.room.message m.key.verification.request @bob:example.org ANNDEV m.reference {$req:x} 0 BOBDEV 1}

test matrix-protocol-sas-mismatched-commitment-cancels \
    {a key that is not the one the accept committed to cancels m.mismatched_commitment} -body {
    set A [::t::sas new requester to_device T1 $::t::U $::t::V $::t::NOW]
    set B [::t::sas new responder to_device T1 $::t::V $::t::U $::t::NOW]
    set A [dict get [::t::sas request $A] state]
    dict set B stage requested
    set r [::t::sas ready $B]
    set B [dict get $r state]
    set r [::t::sas receive $A m.key.verification.ready [lindex [dict get $r out] 0 1] $::t::NOW]
    set A [dict get $r state]
    set r [::t::sas receive $B m.key.verification.start [lindex [dict get $r out] 0 1] $::t::NOW]
    set B [dict get $r state]
    set r [::t::sas receive $A m.key.verification.accept [lindex [dict get $r out] 0 1] $::t::NOW]
    set A [dict get $r state]
    # Another key than the accepter's.
    set other [::tacky::olm sas public_key [::tacky::olm sas new]]
    set r [::t::sas receive $A m.key.verification.key [::t::jobj key [::t::jstr $other] transaction_id [::t::jstr T1]] $::t::NOW]
    set A [dict get $r state]
    list [dict get $A stage] [dict get $A code] [lindex [dict get $r out] 0 0] \
        [::t::jval [lindex [dict get $r out] 0 1] code] [::t::jval [lindex [dict get $r out] 0 1] transaction_id]
} -result {cancelled m.mismatched_commitment m.key.verification.cancel m.mismatched_commitment T1}

test matrix-protocol-sas-a-mac-that-does-not-verify-cancels \
    {their MAC over a key other than the one we hold for them cancels m.key_mismatch; a MAC is held until our own match} -body {
    ::t::sasToEmoji to_device
    # bob confirms first: his MAC reaches ann before she compared.
    set r [::t::sas mac $B [dict create ed25519:BOBDEV BBBBBOBKEY] [dict create ed25519:ANNDEV AAAAANNKEY]]
    set B [dict get $r state]
    set m [lindex [dict get $r out] 0 1]
    set r [::t::sas receive $A m.key.verification.mac $m $::t::NOW]
    set A [dict get $r state]
    set held [list [dict get $A stage] [llength [dict get $r out]]]
    # She holds another key for bob's device than the one he MACed.
    set r [::t::sas mac $A [dict create ed25519:ANNDEV AAAAANNKEY] [dict create ed25519:BOBDEV EVILKEY]]
    set A [dict get $r state]
    list $held [lmap e [dict get $r out] { lindex $e 0 }] [dict get $A stage] [dict get $A code]
} -result {{keys 0} {m.key.verification.mac m.key.verification.cancel} cancelled m.key_mismatch}

test matrix-protocol-sas-the-list-of-keys-is-whole-and-names-one-we-know \
    {bob's MACs with one of his two keys left out no longer fit his MAC of the list: cancelled m.key_mismatch, though the one left verifies; as he sent them they do; and MACs of keys none of which we hold for him verify nothing: cancelled too} -body {
    set out {}
    foreach how {whole short unknown} {
        ::t::sasToEmoji to_device
        set his [dict create ed25519:BOBDEV BBBBBOBKEY ed25519:MASTERB MASTERB]
        set held [if {$how eq "unknown"} {dict create ed25519:OTHER OTHERKEY} else {set his}]
        set A [dict get [::t::sas mac $A [dict create ed25519:ANNDEV AAAAANNKEY] $held] state]
        set m [lindex [dict get [::t::sas mac $B $his [dict create ed25519:ANNDEV AAAAANNKEY]] out] 0 1]
        if {$how eq "short"} {
            set m [::t::jput $m mac [::t::jobj ed25519:BOBDEV [::t::jstr [::t::jval $m mac ed25519:BOBDEV]]]]
        }
        set A [dict get [::t::sas receive $A m.key.verification.mac $m $::t::NOW] state]
        lappend out [list [dict get $A stage] [dict get $A code] [dict get $A verified]]
    }
    set out
} -result {{mac {} {ed25519:BOBDEV ed25519:MASTERB}} {cancelled m.key_mismatch {}} {cancelled m.key_mismatch {}}}

test matrix-protocol-sas-out-of-order-unknown-method-and-timeout \
    {a key before any start is m.unexpected_message; a start without curve25519-hkdf-sha256 m.unknown_method; ten minutes m.timeout; a cancel from the peer ends it} -body {
    set A [::t::sas new responder to_device T2 $::t::U $::t::V $::t::NOW]
    dict set A stage ready
    set r1 [::t::sas receive $A m.key.verification.key [::t::jobj key [::t::jstr x]] $::t::NOW]
    set start [::t::jobj from_device [::t::jstr BOBDEV] method [::t::jstr m.sas.v1] \
        key_agreement_protocols [::tacky::xmpp::matrix::StrArr curve448] hashes [::tacky::xmpp::matrix::StrArr sha256] \
        message_authentication_codes [::tacky::xmpp::matrix::StrArr hkdf-hmac-sha256.v2] \
        short_authentication_string [::tacky::xmpp::matrix::StrArr emoji]]
    set r2 [::t::sas receive $A m.key.verification.start $start $::t::NOW]
    set r3 [::t::sas tick $A [expr {$::t::NOW + 600000}]]
    set r4 [::t::sas receive $A m.key.verification.cancel [::t::jobj code [::t::jstr m.user] reason [::t::jstr no]] $::t::NOW]
    list [dict get $r1 state code] [dict get $r2 state code] [dict get $r3 state code] \
        [dict get [::t::sas describe [dict get $r4 state]] by] [dict get $r4 state code] \
        [llength [dict get [::t::sas tick $A [expr {$::t::NOW + 1000}]] out]]
} -result {m.unexpected_message m.unknown_method m.timeout them m.user 0}

test matrix-protocol-sas-a-request-not-answered-here-hears-only-its-end \
    {a responder still at requested takes no start, accept, key or mac (they are the device's that answered): no step, nothing sent; a cancel ends it; elsewhere ends it m.accepted by elsewhere, nothing sent; a to-device request's timestamp ten minutes old or five ahead is stale} -body {
    set B [::t::sas new responder room {$req:x} $::t::V {user @ann:example.org device ANNDEV} $::t::NOW]
    set start [::t::jobj from_device [::t::jstr ANNDEV] method [::t::jstr m.sas.v1] \
        key_agreement_protocols [::tacky::xmpp::matrix::StrArr curve25519-hkdf-sha256] hashes [::tacky::xmpp::matrix::StrArr sha256] \
        message_authentication_codes [::tacky::xmpp::matrix::StrArr hkdf-hmac-sha256.v2] \
        short_authentication_string [::tacky::xmpp::matrix::StrArr emoji]]
    set out {}
    foreach {type c} [list m.key.verification.start $start m.key.verification.accept [::t::jobj] \
            m.key.verification.key [::t::jobj key [::t::jstr x]] m.key.verification.mac [::t::jobj]] {
        set r [::t::sas receive $B $type $c $::t::NOW]
        lappend out [dict get $r state stage] [llength [dict get $r out]]
    }
    set r [::t::sas elsewhere $B m.accepted "answered on another device"]
    set d [::t::sas describe [dict get $r state]]
    lappend out [dict get $d stage] [dict get $d code] [dict get $d by] [llength [dict get $r out]]
    set r [::t::sas receive $B m.key.verification.cancel [::t::jobj code [::t::jstr m.user]] $::t::NOW]
    lappend out [dict get $r state stage] [dict get $r state code]
    foreach ago {700000 -400000 60000} {
        lappend out [::t::sas stale [::t::jobj timestamp [::t::jint [expr {$::t::NOW - $ago}]]] $::t::NOW]
    }
    lappend out [::t::sas stale [::t::jobj] $::t::NOW]
} -result {requested 0 requested 0 requested 0 requested 0 cancelled m.accepted elsewhere 0 cancelled m.user 1 1 0 0}

test matrix-protocol-sas-crossing-starts-keep-the-smaller-user \
    {both sides start: the start of the smaller user id is kept, the other side accepts it, and the emoji agree} -body {
    set A [::t::sas new requester to_device T3 $::t::U $::t::V $::t::NOW]
    set B [::t::sas new responder to_device T3 $::t::V $::t::U $::t::NOW]
    dict set A stage ready
    dict set B stage ready
    set ra [::t::sas start $A]
    set rb [::t::sas start $B]
    set A [dict get $ra state]
    set B [dict get $rb state]
    # ann (@ann < @bob) keeps her start: bob's start is dropped by her...
    set r [::t::sas receive $A m.key.verification.start [lindex [dict get $rb out] 0 1] $::t::NOW]
    set A [dict get $r state]
    set dropped [llength [dict get $r out]]
    # ...and bob takes hers, accepting it.
    set log [::t::relay A B [dict get $ra out] a]
    list $dropped $log [dict get $A starter] [dict get $B starter] \
        [expr {[dict get $A emoji] eq [dict get $B emoji] && [llength [dict get $A emoji]] == 7}]
} -result {0 {a:start b:accept a:key b:key} us them 1}

# The independent vectors (fixtures/matrix/vectors.txt, made by gen.py with
# python-olm, libolm's own bindings): one line per item, `kind name k=v ...`.
proc ::t::vectors {} {
    set f [open [file join $::t::fixtures vectors.txt] rb]
    set text [encoding convertfrom utf-8 [read $f]]
    close $f
    set out {}
    foreach line [split $text \n] {
        if {[string trim $line] eq "" || [string index $line 0] eq "#"} continue
        set parts [split $line " "]
        set d [dict create kind [lindex $parts 0] name [lindex $parts 1]]
        foreach kv [lrange $parts 2 end] {
            set i [string first = $kv]
            dict set d [string range $kv 0 [expr {$i - 1}]] [string range $kv [expr {$i + 1}] end]
        }
        lappend out $d
    }
    return $out
}
proc ::t::vector {kind name} {
    foreach v [::t::vectors] {
        if {[dict get $v kind] eq $kind && [dict get $v name] eq $name} { return $v }
    }
    error "no vector $kind $name"
}

test matrix-protocol-libolm-signed-json-is-canonical-and-verifies \
    {libolm's signed device keys and key object: our canonical form of their JSON is their bytes, and the signature verifies over it} \
    -constraints olmFixtures -body {
    set out {}
    foreach name {device_keys key_object} {
        set v [::t::vector signed $name]
        set json [encoding convertfrom utf-8 [binary decode hex [dict get $v json]]]
        lappend out [expr {[::t::canonical [::t::jparse $json]] eq [binary decode hex [dict get $v json]]}] \
            [::tacky::olm verify [dict get $v key] [binary decode hex [dict get $v json]] [dict get $v signature]]
    }
    return $out
} -result {1 1 1 1}

test matrix-protocol-libolm-olm-plaintexts-read-and-write-back \
    {the Olm plaintexts of libolm's transcript parse and write back to their own bytes (canonical, non-ASCII text kept)} \
    -constraints olmFixtures -body {
    set n 0
    foreach v [::t::vectors] {
        if {[dict get $v kind] ne "olm"} continue
        set bytes [binary decode hex [dict get $v plain]]
        if {[::t::canonical [::t::jparse [encoding convertfrom utf-8 $bytes]]] eq $bytes} { incr n }
    }
    set n
} -result 10

test matrix-protocol-libolm-megolm-session-and-export \
    {libolm's session key opens its ten ciphertexts, each plaintext naming the room; the export at index 3 opens 3 and not 2} \
    -constraints olmFixtures -body {
    set in [::tacky::olm inbound new [dict get [::t::vector megolm key0] key]]
    set ok 0
    for {set i 0} {$i < 10} {incr i} {
        set v [::t::vector megolm m$i]
        set r [::tacky::olm inbound decrypt $in [dict get $v ciphertext]]
        set p [::t::megolm_check [encoding convertfrom utf-8 [dict get $r plaintext]] !room:example.test]
        if {[dict get $r index] == $i && [::t::jval $p content body] eq "Megolm message $i"} { incr ok }
    }
    set late [::tacky::olm inbound import [dict get [::t::vector megolm export3] key]]
    list $ok [::tacky::olm inbound first_index $late] \
        [dict get [::tacky::olm inbound decrypt $late [dict get [::t::vector megolm m3] ciphertext]] index] \
        [catch {::tacky::olm inbound decrypt $late [dict get [::t::vector megolm m2] ciphertext]}]
} -result {10 3 3 1}

test matrix-protocol-libolm-sas-info-numbers-and-mac-info \
    {the SAS of libolm's run: our HKDF info string is theirs byte for byte, their six bytes give their emoji and decimals, and our MAC info strings are theirs} \
    -constraints olmFixtures -body {
    set keys [::t::vector sas keys]
    set s [::t::sas new requester to_device [dict get $keys txn] {user @alice:example.test device ALICEDEVICE} \
        {user @bob:example.test device BOBDEVICE} $::t::NOW]
    dict set s starter us
    dict set s our_key [dict get $keys a]
    dict set s their_key [dict get $keys b]
    set bytes [::t::vector sas bytes]
    set info [::tacky::xmpp::matrix::sas::Info $s]
    lassign [::tacky::xmpp::matrix::sas::Numbers [binary decode hex [dict get $bytes bytes]]] emoji decimal
    set mk [::t::vector sas mac_key]
    set mi [::t::vector sas mac_key_ids]
    list [expr {[encoding convertto utf-8 $info] eq [binary decode hex [dict get $bytes info]]}] \
        [expr {[join $emoji ,] eq [dict get $bytes emoji]}] [expr {[join $decimal ,] eq [dict get $bytes decimals]}] \
        [expr {[::tacky::xmpp::matrix::sas::MacInfo @alice:example.test ALICEDEVICE @bob:example.test BOBDEVICE \
            [dict get $keys txn] ed25519:ALICEDEVICE] eq [encoding convertfrom utf-8 [binary decode hex [dict get $mk info]]]}] \
        [expr {[::tacky::xmpp::matrix::sas::MacInfo @alice:example.test ALICEDEVICE @bob:example.test BOBDEVICE \
            [dict get $keys txn] KEY_IDS] eq [encoding convertfrom utf-8 [binary decode hex [dict get $mi info]]]}]
} -result {1 1 1 1 1}

# ---- ids and base64 ------------------------------------------------------------------------

test matrix-protocol-ids \
    {a device id is ten upper-case letters; transaction ids differ; base64 is unpadded and reads either way} -body {
    list [regexp {^[A-Z]{10}$} [::t::device_id]] [expr {[::t::txn_id] ne [::t::txn_id]}] \
        [::t::b64 ab] [::t::unb64 YWI] [::t::unb64 YWI=] [::t::code {::t::unb64 Y}]
} -result {1 1 YWI ab ab {MATRIX PARSE base64}}

# ---- mutation ---------------------------------------------------------------------------------

test matrix-protocol-json-reader-under-mutation \
    {20,000 mutations of real Matrix objects parse to a typed value or raise {MATRIX PARSE}, nothing else; a parsed one writes or raises {MATRIX JSON}} -body {
    set acc [::t::account]
    set seeds [list [::t::jtext [::t::device_keys $acc @ann:example.org D1]] \
        [::t::jtext [dict get [::t::xsign_public [::t::xsign_new] @ann:example.org] self]] \
        {{"type":"m.room_key","content":{"a":[1,2,{"b":null}],"c":true,"d":"é\n"},"x":-12.5e3}}]
    set other 0
    set parsed 0
    expr {srand(42)}
    for {set i 0} {$i < 20000} {incr i} {
        set s [lindex $seeds [expr {$i % [llength $seeds]}]]
        set n [string length $s]
        set p [expr {int(rand() * $n)}]
        switch -- [expr {$i % 5}] {
            0 { set s [string replace $s $p $p [format %c [expr {int(rand() * 128)}]]] }
            1 { set s [string range $s 0 $p] }
            2 { set s [string replace $s $p $p] }
            3 { set s [string insert $s $p [lindex {\{ \} \[ \] \" \\ , : 0 - e .} [expr {int(rand() * 12)}]]] }
            4 { set s [string repeat \[ [expr {int(rand() * 80)}]]$s }
        }
        if {[catch {::t::jparse $s} t opts]} {
            if {[lrange [dict get $opts -errorcode] 0 1] ne {MATRIX PARSE}} { incr other }
            continue
        }
        incr parsed
        if {[catch {::t::jtext $t} w opts] && [lrange [dict get $opts -errorcode] 0 1] ne {MATRIX JSON}} {
            incr other
        }
    }
    list $other [expr {$parsed > 100}]
} -result {0 1}
