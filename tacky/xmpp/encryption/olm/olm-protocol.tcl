# tacky::xmpp::matrix: the device side of Matrix's end-to-end encryption
# (spec.matrix.org v1.19, the client-server API's "End-to-End Encryption"
# module), the protocol only, in Tcl, over the Olm, Megolm, SAS and Ed25519
# commands of the package tacky::olm (vodozemac, ext/olm) and tacky::crypto's
# digest. No XMPP, no I/O, no clock but the NOW a caller passes, no
# persistence of its own: what lasts is the caller's (the chat module,
# encryption/olm/matrix.tcl, keeps the Olm account, the sessions and the trust in the
# account's store) and a SAS verification is a dict handed back to every
# call. The twin of tacky::xmpp::mtproto.
#
# JSON. Matrix signs canonical JSON (the spec's appendix: keys sorted by code
# point, no insignificant whitespace, integers only, UTF-8 with only the
# required escapes), so a value must keep its JSON type through a parse and a
# write. This package reads and writes JSON itself, as typed values: a pair
# {TAG VALUE}, TAG one of o (an object: a dict of key -> typed value, in the
# order read), a (an array: a list of typed values), s (a string), n (a
# number, its text), b (true or false), z (null).
#
#   ::tacky::xmpp::matrix::jparse TEXT -> a typed value, or {MATRIX PARSE why}
#          for anything that is not one JSON value (nesting past 64 levels,
#          a text past 1 MiB, a raw control character in a string, a lone
#          surrogate escape read as U+FFFD as most parsers do)
#   ::tacky::xmpp::matrix::jtext T     -> canonical JSON text; a number with
#          a fraction or exponent, or past 2^53 - 1, is {MATRIX JSON number}
#   ::tacky::xmpp::matrix::jget T ?KEY ...?  -> the typed value at that path
#          of object keys, "" when absent
#   ::tacky::xmpp::matrix::jval T ?KEY ...?  -> the text of the scalar there
#          (a string's, a number's, true/false), "" when absent or no scalar
#   ::tacky::xmpp::matrix::jhas T KEY ...    -> 1 when the path exists
#   ::tacky::xmpp::matrix::jput T KEY ... V  -> T with V at the path, objects
#          made on the way
#   ::tacky::xmpp::matrix::jdel T KEY ...    -> T without the path
#   ::tacky::xmpp::matrix::jobj ?KEY T ...?  ::tacky::xmpp::matrix::jarr ?T ...?
#   ::tacky::xmpp::matrix::jstr S   ::tacky::xmpp::matrix::jint N
#   ::tacky::xmpp::matrix::jbool B  -> typed values made
#   ::tacky::xmpp::matrix::jkind T  -> object array string number bool null,
#          "" for no typed value
#   ::tacky::xmpp::matrix::jkeys T  -> an object's keys ({} for no object)
#   ::tacky::xmpp::matrix::jlist T  -> an array's typed elements ({} else)
#   ::tacky::xmpp::matrix::jplain T -> plain Tcl: an object a dict, an array
#          a list, a scalar its text, null ""
#
# Signing (signatures over the canonical text of the object without its
# `signatures` and `unsigned`):
#
#   ::tacky::xmpp::matrix::canonical T -> those bytes (UTF-8)
#   ::tacky::xmpp::matrix::sign_json ACC USER DEVICE T -> T with
#          signatures.USER.ed25519:DEVICE added, signed by the Olm account ACC
#   ::tacky::xmpp::matrix::verify_json T USER KEYID ED25519 -> 1 when
#          signatures.USER.KEYID verifies under the base64 key ED25519, else 0
#
# Device keys:
#
#   ::tacky::xmpp::matrix::device_keys ACC USER DEVICE -> the DeviceKeys
#          object (both algorithms, both keys), self-signed
#   ::tacky::xmpp::matrix::check_device_keys T USER DEVICE
#          -> {curve25519 B64 ed25519 B64}, or {MATRIX KEYS why}: user_id or
#          device_id not the ones expected, a key missing or malformed, the
#          self-signature not verifying
#   ::tacky::xmpp::matrix::one_time_keys_json ACC USER DEVICE -> the object
#          {"signed_curve25519:ID": KeyObject ...} of the account's
#          unpublished one-time keys, each signed
#   ::tacky::xmpp::matrix::fallback_key_json ACC USER DEVICE -> the same for
#          the unpublished fallback key (with `fallback: true`), {o {}} when
#          none
#   ::tacky::xmpp::matrix::check_key_object T USER DEVICE ED25519 -> the
#          one-time or fallback key a claim answered, its signature checked
#          under the device's key, or {MATRIX KEYS why}
#
# Cross-signing (three Ed25519 keys of the user, each kept as its 32-byte
# seed, base64 in the dict):
#
#   ::tacky::xmpp::matrix::xsign_new -> {master SEED self SEED user SEED}
#   ::tacky::xmpp::matrix::xsign_keys XS -> {master B64 self B64 user B64},
#          the public keys
#   ::tacky::xmpp::matrix::xsign_public XS USER -> {master T self T user T}:
#          the CrossSigningKey objects, self-signing and user-signing signed by
#          the master key
#   ::tacky::xmpp::matrix::sign_device_keys XS USER T -> the DeviceKeys T
#          signed by the self-signing key as well
#   ::tacky::xmpp::matrix::sign_master XS USER THEIR_MASTER -> their master
#          key signed by our user-signing key (kept locally, never federated)
#   ::tacky::xmpp::matrix::check_csk T USER USAGE -> the key's public key, or
#          {MATRIX KEYS why} (user_id, usage, the one key)
#   ::tacky::xmpp::matrix::check_chain MASTER SELF DEVICE_KEYS USER
#          -> {verified_by ssk master B64 self B64} when the device keys are
#          signed by the self-signing key and that by the master key, else {}
#
# Olm (to-device, m.olm.v1.curve25519-aes-sha2):
#
#   ::tacky::xmpp::matrix::olm_wrap SENDER OUR_ED TO THEIR_ED TYPE CONTENT
#          -> the plaintext's JSON text: {type, content, sender, recipient,
#          recipient_keys {ed25519}, keys {ed25519}}; CONTENT typed
#   ::tacky::xmpp::matrix::olm_check PLAIN EVENT_SENDER THEIR_ED OUR_MXID OUR_ED
#          -> the plaintext as a typed object once the spec's checks hold, or
#          {MATRIX OLM_CHECK which}, which one of parse sender keys recipient
#          recipient_keys type
#   ::tacky::xmpp::matrix::olm_event OUR_CURVE THEIR_CURVE TYPE BODY -> the
#          m.room.encrypted content of one Olm message
#   ::tacky::xmpp::matrix::olm_body CONTENT OUR_CURVE -> {sender_key K type 0|1
#          body B} of an m.room.encrypted to-device content, or {MATRIX OLM why}
#   ::tacky::xmpp::matrix::prekey_one_time_key BODY -> the public key (base64,
#          unpadded) of ours a pre-key message (type 0) says it used, a
#          one-time or a fallback key; "" for a body that is none
#
# Megolm (room events, m.megolm.v1.aes-sha2):
#
#   ::tacky::xmpp::matrix::megolm_wrap ROOM TYPE CONTENT -> plaintext JSON text
#   ::tacky::xmpp::matrix::megolm_check PLAIN ROOM -> the typed plaintext, or
#          {MATRIX MEGOLM_CHECK parse|room|type}
#   ::tacky::xmpp::matrix::megolm_event OUR_CURVE DEVICE SESSION CT -> content
#   ::tacky::xmpp::matrix::megolm_body CONTENT -> {session_id S ciphertext C
#          sender_key K device_id D}, or {MATRIX MEGOLM why}
#   ::tacky::xmpp::matrix::room_key ROOM SESSION KEY -> m.room_key content
#   ::tacky::xmpp::matrix::forwarded_room_key ROOM SESSION EXPORTED SENDER_KEY
#          SENDER_ED ?CHAIN? -> m.forwarded_room_key content
#   ::tacky::xmpp::matrix::room_key_request ACTION REQUEST_ID DEVICE ?ROOM
#          SESSION SENDER_KEY? -> m.room_key_request content
#   ::tacky::xmpp::matrix::withheld ROOM SESSION SENDER_KEY CODE ?REASON?
#          -> m.room_key.withheld content
#   ::tacky::xmpp::matrix::needs_rotation STATE NOW PERIOD_MS PERIOD_MSGS
#          -> why an outbound session is due for rotation (age, count,
#          members) or "": STATE a dict {created MS count N members_changed 0|1}
#
# Media (an EncryptedFile, the spec's "Sending encrypted attachments":
# AES-256-CTR under a 32-byte key and a 16-byte IV whose low 64 bits are
# zero, the SHA-256 of the ciphertext beside it; and the m.image, m.video,
# m.audio and m.file contents):
#
#   ::tacky::xmpp::matrix::encrypt_file BYTES -> {ciphertext BYTES file T}, T
#          the EncryptedFile without its url (a fresh key, k base64url
#          unpadded; iv 8 random bytes and 8 zero ones; hashes.sha256; v2):
#          the caller uploads the ciphertext and sets url on T
#   ::tacky::xmpp::matrix::encrypted_file MXC KEY IV SHA256 -> T, the
#          EncryptedFile of those raw bytes as encrypt_file writes it, with
#          url MXC unless MXC is "": what media_parse gives, made whole again
#   ::tacky::xmpp::matrix::decrypt_file T BYTES -> the plaintext; the hash is
#          checked first, in constant time: {MATRIX FILE_HASH} when it does
#          not match; {MATRIX FILE_KEY} for hashes.sha256 missing, v not
#          v2, alg not A256CTR, kty not oct, k not 32 bytes (base64 of
#          either alphabet, padded or not), iv not 16 bytes
#   ::tacky::xmpp::matrix::media_url MXC ?T? -> the attachment URL a row
#          carries: MXC for plain media, else
#          MXC#<hex iv (32)><hex key (64)><hex sha256 (64)>, lower case;
#          {MATRIX MEDIA mxc} for no mxc://<server-name>/<media-id>,
#          {MATRIX FILE_KEY} as decrypt_file has it
#   ::tacky::xmpp::matrix::media_parse URL -> {mxc MXC key BYTES iv BYTES
#          sha256 BYTES} (the three "" for plain media), or "" for what is no
#          such URL (no mxc, a fragment not 160 hex digits)
#   ::tacky::xmpp::matrix::media_content KIND NAME MIME SIZE W H DURATION SRC
#          ?THUMB? ?CAPTION? -> the content: msgtype m.image, m.video or
#          m.audio for that KIND, for KIND file by MIME's type (image/,
#          video/, audio/), else m.file; body and filename NAME, or with a
#          CAPTION (spec v1.10, MSC2530) body the caption and filename NAME;
#          url when SRC is an mxc, file when SRC is an EncryptedFile T with
#          its url; info {mimetype size, w h duration (ms) when above 0};
#          THUMB a dict {src MXC|T w h mime size} ("" for none) ->
#          info.thumbnail_url or thumbnail_file and thumbnail_info.
#          {MATRIX MEDIA src} for a SRC that is neither
#   ::tacky::xmpp::matrix::media_of CONTENT -> {kind name mime size width
#          height duration url thumb_url thumb_mime thumb_size thumb_width
#          thumb_height caption} of an m.image, m.video,
#          m.audio or m.file content with url or a well-formed file (url and
#          thumb_url as media_url gives them, thumb_url "" without one, the
#          thumb_* numbers and type thumbnail_info's, "" when absent; name
#          filename, else body; caption the body when a filename is there
#          and the body is another text, else ""; the numbers "" when
#          absent), "" for any other content
#   ::tacky::xmpp::matrix::sticker_content NAME MIME SIZE W H SRC -> an
#          m.sticker event's content: body NAME, info {mimetype size w h},
#          url (an mxc SRC) or file (an EncryptedFile T); {MATRIX MEDIA src}
#   ::tacky::xmpp::matrix::sticker_of CONTENT -> media_of's dict (kind
#          image, caption "") of an m.sticker content, "" when it has no
#          well-formed url or file
#   ::tacky::xmpp::matrix::location_content GEO BODY ?DESCRIPTION? -> an
#          m.location content: body BODY, geo_uri GEO (an RFC 5870 geo: URI)
#          and MSC3488's org.matrix.msc3488.location {uri, description}
#   ::tacky::xmpp::matrix::location_of CONTENT -> {lat lon accuracy
#          description} of an m.location content (MSC3488's uri first, else
#          geo_uri; WGS84 only, accuracy the u= metres or ""), "" for one
#          with no valid point
#
# SAS verification (m.sas.v1, both roles, to-device or in a room):
#
#   ::tacky::xmpp::matrix::sas new ROLE TRANSPORT TXN US THEM NOW -> a state:
#          ROLE requester|responder, TRANSPORT to_device|room, US and THEM
#          dicts {user U device D}, THEM's device "" while unknown (a room
#          request), TXN the transaction id (to-device) or the request's
#          event id (room; set as the state's `txn` once known), NOW ms
#   Every step answers {state S out OUT}: OUT the events to send, in order,
#   each {TYPE CONTENT}, CONTENT typed with the transaction_id (to-device) or
#   the m.relates_to m.reference (room) in it:
#   ::tacky::xmpp::matrix::sas request S     our request (requester)
#   ::tacky::xmpp::matrix::sas ready S       our ready (responder)
#   ::tacky::xmpp::matrix::sas start S       our start (either side, after ready)
#   ::tacky::xmpp::matrix::sas accept S THEIR_START   we accept their start
#   ::tacky::xmpp::matrix::sas key S THEIR_KEY        their ephemeral key in;
#          after it both keys are known: the state's `emoji` (seven indices
#          into the 64-emoji table) and `decimal` (three numbers)
#   ::tacky::xmpp::matrix::sas mac S OURKEYS THEIRKEYS   the user says the
#          emoji match: our .mac over OURKEYS {keyid b64 ...}; THEIRKEYS the
#          keys we hold for the peer, which their .mac is checked against
#   ::tacky::xmpp::matrix::sas check_mac S THEIRS     their .mac content
#          checked: the state's `verified` the key ids it proved, or a cancel
#          m.key_mismatch
#   ::tacky::xmpp::matrix::sas cancel S CODE ?REASON?
#   ::tacky::xmpp::matrix::sas receive S TYPE CONTENT NOW   one event of the
#          peer's, any of them, driving the steps above; a step out of order
#          cancels m.unexpected_message; a request not answered here hears
#          only a cancel (the flow is the device's that answered it)
#   ::tacky::xmpp::matrix::sas elsewhere S CODE ?REASON?   ended by another
#          device of ours (m.accepted: it answered): cancelled, `by`
#          elsewhere, nothing sent
#   ::tacky::xmpp::matrix::sas stale CONTENT NOW -> 1 when a to-device
#          request's timestamp is over ten minutes old or five minutes ahead
#   ::tacky::xmpp::matrix::sas tick S NOW    ten minutes after `new`, unless
#          done: a cancel m.timeout
#   ::tacky::xmpp::matrix::sas describe S -> {stage emoji decimal verified code
#          reason by}; stage new requested ready started keys mac done cancelled
#   ::tacky::xmpp::matrix::sas free S       the SAS handle let go
#
# Ids:
#
#   ::tacky::xmpp::matrix::device_id -> ten upper-case letters
#   ::tacky::xmpp::matrix::txn_id -> a random transaction id
#   ::tacky::xmpp::matrix::b64 BYTES -> unpadded base64
#   ::tacky::xmpp::matrix::unb64 TEXT -> bytes, padded or not, or {MATRIX PARSE base64}
#
# Errors raise with -errorcode {MATRIX <WHAT> ...}; nothing a peer sends is
# run through eval.

package require tacky::crypto
package provide tacky::xmpp::matrix 0.1

namespace eval ::tacky::xmpp::matrix {
    variable OLM m.olm.v1.curve25519-aes-sha2
    variable MEGOLM m.megolm.v1.aes-sha2
    variable JSON_MAX [expr {1024 * 1024}]
    variable JSON_DEPTH 64
    variable INT_MAX [expr {2**53 - 1}]
    # The JSON string escapes canonical JSON writes: the two that must be,
    # the five short ones, and \u00XX (lower-case hex) for the other controls.
    variable QUOTE [list \" \\\" \\ \\\\ \b \\b \f \\f \n \\n \r \\r \t \\t]
    for {set c 0} {$c < 32} {incr c} {
        if {$c in {8 9 10 12 13}} continue
        lappend QUOTE [format %c $c] [format \\u%04x $c]
    }
    variable SAS_TIMEOUT_MS 600000
    variable SAS_MACS {hkdf-hmac-sha256.v2 org.matrix.msc3783.hkdf-hmac-sha256}
    # The seeds of keypairs made here -> their tacky::olm keypair handle, so a
    # seed is not made into a handle twice (the binding frees them with the
    # interpreter).
    variable Keypairs
    array set Keypairs {}
}

proc ::tacky::xmpp::matrix::Fail {what args} {
    return -code error -level 2 -errorcode [list MATRIX $what {*}[lrange $args 0 end-1]] \
        [lindex $args end]
}

# =========================================================================
# Base64 and ids
# =========================================================================

proc ::tacky::xmpp::matrix::b64 {bytes} {
    string trimright [binary encode base64 $bytes] =
}

proc ::tacky::xmpp::matrix::unb64 {text} {
    set t [string trimright $text =]
    if {![regexp {^[A-Za-z0-9+/]*$} $t] || [string length $t] % 4 == 1} {
        Fail PARSE base64 "not base64"
    }
    set pad [expr {(4 - [string length $t] % 4) % 4}]
    binary decode base64 $t[string repeat = $pad]
}

proc ::tacky::xmpp::matrix::device_id {} {
    set out ""
    while {[string length $out] < 10} {
        foreach b [split [::tacky::crypto::random 16] ""] {
            scan $b %c v
            if {$v >= 234} continue
            append out [format %c [expr {65 + $v % 26}]]
            if {[string length $out] == 10} break
        }
    }
    return $out
}

proc ::tacky::xmpp::matrix::txn_id {} {
    return tk[binary encode hex [::tacky::crypto::random 12]]
}

# =========================================================================
# JSON, typed
# =========================================================================

proc ::tacky::xmpp::matrix::jparse {text} {
    variable JSON_MAX
    if {[string length $text] > $JSON_MAX} { Fail PARSE size "the JSON text is too long" }
    set i 0
    set v [JValue $text i 0]
    JWs $text i
    if {$i != [string length $text]} { Fail PARSE trailing "text after the JSON value" }
    return $v
}

proc ::tacky::xmpp::matrix::JWs {text iVar} {
    upvar 1 $iVar i
    if {[regexp -start $i -indices {\A[ \t\r\n]+} $text m]} {
        set i [expr {[lindex $m 1] + 1}]
    }
}

proc ::tacky::xmpp::matrix::JValue {text iVar depth} {
    variable JSON_DEPTH
    upvar 1 $iVar i
    if {$depth > $JSON_DEPTH} { Fail PARSE depth "nested too deep" }
    JWs $text i
    set c [string index $text $i]
    switch -- $c {
        "\{" {
            incr i
            set d [dict create]
            JWs $text i
            if {[string index $text $i] eq "\}"} {
                incr i
                return [list o $d]
            }
            while 1 {
                JWs $text i
                if {[string index $text $i] ne "\""} { Fail PARSE object "an object key is no string" }
                set k [JString $text i]
                JWs $text i
                if {[string index $text $i] ne ":"} { Fail PARSE object "no colon after a key" }
                incr i
                set v [JValue $text i [expr {$depth + 1}]]
                dict set d $k $v
                JWs $text i
                set c [string index $text $i]
                incr i
                if {$c eq ","} continue
                if {$c eq "\}"} { return [list o $d] }
                Fail PARSE object "an object is not closed"
            }
        }
        "\[" {
            incr i
            set l {}
            JWs $text i
            if {[string index $text $i] eq "\]"} {
                incr i
                return [list a $l]
            }
            while 1 {
                lappend l [JValue $text i [expr {$depth + 1}]]
                JWs $text i
                set c [string index $text $i]
                incr i
                if {$c eq ","} continue
                if {$c eq "\]"} { return [list a $l] }
                Fail PARSE array "an array is not closed"
            }
        }
        "\"" { return [list s [JString $text i]] }
        t {
            if {[string range $text $i [expr {$i + 3}]] eq "true"} { incr i 4; return {b true} }
        }
        f {
            if {[string range $text $i [expr {$i + 4}]] eq "false"} { incr i 5; return {b false} }
        }
        n {
            if {[string range $text $i [expr {$i + 3}]] eq "null"} { incr i 4; return {z null} }
        }
        default {
            if {[regexp -start $i -indices {\A-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?} $text m]} {
                # A number of a Matrix event is one of 53 bits or a
                # decimal: a longer text of digits is refused, not read
                # (tacky/xmpp/base/number.tcl).
                if {[lindex $m 1] - [lindex $m 0] >= 64} { Fail PARSE value "a number too long" }
                set num [string range $text {*}$m]
                set i [expr {[lindex $m 1] + 1}]
                return [list n $num]
            }
        }
    }
    Fail PARSE value "not a JSON value"
}

# A JSON string at index i (its opening quote), its text unescaped.
proc ::tacky::xmpp::matrix::JString {text iVar} {
    upvar 1 $iVar i
    set start [expr {$i + 1}]
    set j $start
    while 1 {
        set q [string first \" $text $j]
        if {$q < 0} { Fail PARSE string "a string is not closed" }
        # Count the backslashes right before the quote.
        set n 0
        set k [expr {$q - 1}]
        while {$k >= $start && [string index $text $k] eq "\\"} { incr n; incr k -1 }
        if {$n % 2 == 0} break
        set j [expr {$q + 1}]
    }
    set raw [string range $text $start [expr {$q - 1}]]
    set i [expr {$q + 1}]
    if {[regexp {[\x00-\x1f]} $raw]} { Fail PARSE string "a control character in a string" }
    if {[string first \\ $raw] < 0} { return $raw }
    return [JUnescape $raw]
}

proc ::tacky::xmpp::matrix::JUnescape {raw} {
    set out ""
    set n [string length $raw]
    set p 0
    while {$p < $n} {
        set b [string first \\ $raw $p]
        if {$b < 0} {
            append out [string range $raw $p end]
            break
        }
        append out [string range $raw $p [expr {$b - 1}]]
        set e [string index $raw [expr {$b + 1}]]
        set p [expr {$b + 2}]
        switch -- $e {
            \" { append out \" }
            \\ { append out \\ }
            / { append out / }
            b { append out \b }
            f { append out \f }
            n { append out \n }
            r { append out \r }
            t { append out \t }
            u {
                set h [string range $raw $p [expr {$p + 3}]]
                if {![regexp {^[0-9a-fA-F]{4}$} $h]} { Fail PARSE string "a bad \\u escape" }
                incr p 4
                set cp [expr {"0x$h"}]
                if {$cp >= 0xD800 && $cp <= 0xDBFF} {
                    set h2 ""
                    if {[string range $raw $p [expr {$p + 1}]] eq "\\u"} {
                        set h2 [string range $raw [expr {$p + 2}] [expr {$p + 5}]]
                    }
                    if {[regexp {^[0-9a-fA-F]{4}$} $h2] && "0x$h2" >= 0xDC00 && "0x$h2" <= 0xDFFF} {
                        set cp [expr {0x10000 + (($cp - 0xD800) << 10) + ("0x$h2" - 0xDC00)}]
                        incr p 6
                    } else {
                        set cp 0xFFFD
                    }
                } elseif {$cp >= 0xDC00 && $cp <= 0xDFFF} {
                    set cp 0xFFFD
                }
                append out [format %c $cp]
            }
            default { Fail PARSE string "a bad escape" }
        }
    }
    return $out
}

proc ::tacky::xmpp::matrix::jtext {t} {
    variable QUOTE
    variable INT_MAX
    lassign $t tag v
    switch -- $tag {
        o {
            set pairs {}
            dict for {k x} $v {
                lappend pairs [list [binary encode hex [encoding convertto utf-8 $k]] $k]
            }
            set parts {}
            foreach p [lsort -ascii -index 0 $pairs] {
                set k [lindex $p 1]
                lappend parts "\"[string map $QUOTE $k]\":[jtext [dict get $v $k]]"
            }
            return "\{[join $parts ,]\}"
        }
        a {
            return "\[[join [lmap x $v { jtext $x }] ,]\]"
        }
        s { return "\"[string map $QUOTE $v]\"" }
        n {
            # An integer as written; one written with a fraction or an
            # exponent whose value is whole (1e10, 2.0) as its digits, -0 as
            # 0 (the spec's examples); anything else has no canonical form.
            if {![regexp {^-?(0|[1-9][0-9]*)$} $v]} {
                if {[catch {expr {double($v)}} d] || $d != floor($d) || abs($d) > $INT_MAX} {
                    Fail JSON number "canonical JSON has integers only: $v"
                }
                set v [expr {entier($d)}]
            }
            if {abs($v) > $INT_MAX} { Fail JSON number "an integer past 2^53 - 1: $v" }
            return [expr {$v == 0 ? 0 : $v}]
        }
        b { return [expr {$v eq "true" ? "true" : "false"}] }
        z { return null }
    }
    Fail JSON value "no typed JSON value"
}

proc ::tacky::xmpp::matrix::jkind {t} {
    if {[catch {llength $t} n] || $n != 2} { return "" }
    dict getdef {o object a array s string n number b bool z null} [lindex $t 0] ""
}

proc ::tacky::xmpp::matrix::jget {t args} {
    foreach k $args {
        if {[lindex $t 0] ne "o" || [catch {llength $t} n] || $n != 2} { return "" }
        set d [lindex $t 1]
        if {![dict exists $d $k]} { return "" }
        set t [dict get $d $k]
    }
    return $t
}

proc ::tacky::xmpp::matrix::jval {t args} {
    set x [jget $t {*}$args]
    if {[lindex $x 0] in {s n b} && [llength $x] == 2} { return [lindex $x 1] }
    return ""
}

proc ::tacky::xmpp::matrix::jhas {t args} {
    foreach k $args {
        if {[lindex $t 0] ne "o"} { return 0 }
        set d [lindex $t 1]
        if {![dict exists $d $k]} { return 0 }
        set t [dict get $d $k]
    }
    return 1
}

proc ::tacky::xmpp::matrix::jput {t args} {
    set v [lindex $args end]
    set path [lrange $args 0 end-1]
    if {![llength $path]} { return $v }
    if {[lindex $t 0] ne "o"} { set t {o {}} }
    set d [lindex $t 1]
    set k [lindex $path 0]
    set inner [expr {[dict exists $d $k] ? [dict get $d $k] : {o {}}}]
    dict set d $k [jput $inner {*}[lrange $path 1 end] $v]
    list o $d
}

proc ::tacky::xmpp::matrix::jdel {t args} {
    if {![llength $args] || [lindex $t 0] ne "o"} { return $t }
    set d [lindex $t 1]
    set k [lindex $args 0]
    if {![dict exists $d $k]} { return $t }
    if {[llength $args] == 1} {
        dict unset d $k
    } else {
        dict set d $k [jdel [dict get $d $k] {*}[lrange $args 1 end]]
    }
    list o $d
}

proc ::tacky::xmpp::matrix::jobj {args} {
    if {[llength $args] % 2} { error "jobj: key without a value" }
    set d [dict create]
    foreach {k v} $args { dict set d $k $v }
    list o $d
}
proc ::tacky::xmpp::matrix::jarr {args} { list a $args }
proc ::tacky::xmpp::matrix::jstr {s} { list s $s }
proc ::tacky::xmpp::matrix::jint {n} { list n [expr {wide($n)}] }
proc ::tacky::xmpp::matrix::jbool {b} { list b [expr {$b ? "true" : "false"}] }

proc ::tacky::xmpp::matrix::jkeys {t} {
    if {[lindex $t 0] ne "o"} { return {} }
    dict keys [lindex $t 1]
}

proc ::tacky::xmpp::matrix::jlist {t} {
    if {[lindex $t 0] ne "a"} { return {} }
    lindex $t 1
}

proc ::tacky::xmpp::matrix::jplain {t} {
    lassign $t tag v
    switch -- $tag {
        o {
            set out [dict create]
            dict for {k x} $v { dict set out $k [jplain $x] }
            return $out
        }
        a { return [lmap x $v { jplain $x }] }
        z { return "" }
        default { return $v }
    }
}

# A string list from a typed array (non-strings skipped).
proc ::tacky::xmpp::matrix::Strings {t} {
    set out {}
    foreach x [jlist $t] {
        if {[lindex $x 0] eq "s"} { lappend out [lindex $x 1] }
    }
    return $out
}

proc ::tacky::xmpp::matrix::StrArr {items} {
    jarr {*}[lmap x $items { jstr $x }]
}

# =========================================================================
# Signing
# =========================================================================

proc ::tacky::xmpp::matrix::canonical {t} {
    encoding convertto utf-8 [jtext [jdel [jdel $t signatures] unsigned]]
}

# T signed by the command prefix SIGNER (bytes -> base64 signature) under
# signatures.USER.KEYID, the signatures already there kept.
proc ::tacky::xmpp::matrix::SignBy {signer user keyid t} {
    set sig [{*}$signer [canonical $t]]
    jput $t signatures $user $keyid [jstr $sig]
}

proc ::tacky::xmpp::matrix::AccountSigner {acc bytes} {
    ::tacky::olm account sign $acc $bytes
}

proc ::tacky::xmpp::matrix::sign_json {acc user device t} {
    SignBy [list ::tacky::xmpp::matrix::AccountSigner $acc] $user ed25519:$device $t
}

proc ::tacky::xmpp::matrix::verify_json {t user keyid ed25519} {
    set sig [jval $t signatures $user $keyid]
    if {$sig eq "" || $ed25519 eq ""} { return 0 }
    if {[catch {canonical $t} bytes]} { return 0 }
    expr {![catch {::tacky::olm verify $ed25519 $bytes $sig} ok] && $ok == 1}
}

proc ::tacky::xmpp::matrix::KeyOk {k} {
    regexp {^[A-Za-z0-9+/]{43}$} $k
}

# =========================================================================
# Device keys
# =========================================================================

proc ::tacky::xmpp::matrix::device_keys {acc user device} {
    variable OLM
    variable MEGOLM
    set id [::tacky::olm account identity $acc]
    set t [jobj user_id [jstr $user] device_id [jstr $device] \
        algorithms [StrArr [list $OLM $MEGOLM]] \
        keys [jobj curve25519:$device [jstr [dict get $id curve25519]] \
                   ed25519:$device [jstr [dict get $id ed25519]]]]
    sign_json $acc $user $device $t
}

proc ::tacky::xmpp::matrix::check_device_keys {t user device} {
    if {[jkind $t] ne "object"} { Fail KEYS shape "device keys are no object" }
    if {[jval $t user_id] ne $user} { Fail KEYS user "device keys of another user" }
    if {[jval $t device_id] ne $device} { Fail KEYS device "device keys of another device" }
    set curve [jval $t keys curve25519:$device]
    set ed [jval $t keys ed25519:$device]
    if {![KeyOk $curve] || ![KeyOk $ed]} { Fail KEYS keys "a device key is missing or malformed" }
    if {![verify_json $t $user ed25519:$device $ed]} {
        Fail KEYS signature "the device keys' own signature does not verify"
    }
    dict create curve25519 $curve ed25519 $ed
}

proc ::tacky::xmpp::matrix::KeyObject {acc user device pub fallback} {
    set k [jobj key [jstr $pub]]
    if {$fallback} { set k [jput $k fallback [jbool 1]] }
    sign_json $acc $user $device $k
}

proc ::tacky::xmpp::matrix::one_time_keys_json {acc user device} {
    set out [jobj]
    foreach {id pub} [::tacky::olm account one_time_keys $acc] {
        set out [jput $out signed_curve25519:$id [KeyObject $acc $user $device $pub 0]]
    }
    return $out
}

proc ::tacky::xmpp::matrix::fallback_key_json {acc user device} {
    set out [jobj]
    set fk [::tacky::olm account fallback_key $acc]
    if {[llength $fk] == 2} {
        lassign $fk id pub
        set out [jput $out signed_curve25519:$id [KeyObject $acc $user $device $pub 1]]
    }
    return $out
}

proc ::tacky::xmpp::matrix::check_key_object {t user device ed25519} {
    set key [jval $t key]
    if {![KeyOk $key]} { Fail KEYS key "a claimed key is missing or malformed" }
    if {![verify_json $t $user ed25519:$device $ed25519]} {
        Fail KEYS signature "a claimed key's signature does not verify"
    }
    return $key
}

# =========================================================================
# Cross-signing
# =========================================================================

proc ::tacky::xmpp::matrix::xsign_new {} {
    dict create master [binary encode base64 [::tacky::crypto::random 32]] \
        self [binary encode base64 [::tacky::crypto::random 32]] \
        user [binary encode base64 [::tacky::crypto::random 32]]
}

proc ::tacky::xmpp::matrix::Keypair {seedB64} {
    variable Keypairs
    if {![info exists Keypairs($seedB64)]} {
        set Keypairs($seedB64) [::tacky::olm keypair from_seed [binary decode base64 $seedB64]]
    }
    return $Keypairs($seedB64)
}

proc ::tacky::xmpp::matrix::KeypairSigner {seedB64 bytes} {
    ::tacky::olm keypair sign [Keypair $seedB64] $bytes
}

proc ::tacky::xmpp::matrix::xsign_keys {xs} {
    set out [dict create]
    foreach k {master self user} {
        dict set out $k [::tacky::olm keypair public [Keypair [dict get $xs $k]]]
    }
    return $out
}

proc ::tacky::xmpp::matrix::Csk {user usage pub} {
    jobj user_id [jstr $user] usage [StrArr [list $usage]] keys [jobj ed25519:$pub [jstr $pub]]
}

proc ::tacky::xmpp::matrix::xsign_public {xs user} {
    set pubs [xsign_keys $xs]
    set mpub [dict get $pubs master]
    set signer [list ::tacky::xmpp::matrix::KeypairSigner [dict get $xs master]]
    set master [Csk $user master $mpub]
    set self [SignBy $signer $user ed25519:$mpub [Csk $user self_signing [dict get $pubs self]]]
    set usr [SignBy $signer $user ed25519:$mpub [Csk $user user_signing [dict get $pubs user]]]
    dict create master $master self $self user $usr
}

proc ::tacky::xmpp::matrix::sign_device_keys {xs user t} {
    set spub [::tacky::olm keypair public [Keypair [dict get $xs self]]]
    SignBy [list ::tacky::xmpp::matrix::KeypairSigner [dict get $xs self]] $user ed25519:$spub $t
}

proc ::tacky::xmpp::matrix::sign_master {xs user theirs} {
    set upub [::tacky::olm keypair public [Keypair [dict get $xs user]]]
    SignBy [list ::tacky::xmpp::matrix::KeypairSigner [dict get $xs user]] $user ed25519:$upub $theirs
}

proc ::tacky::xmpp::matrix::check_csk {t user usage} {
    if {[jkind $t] ne "object"} { Fail KEYS shape "a cross-signing key is no object" }
    if {[jval $t user_id] ne $user} { Fail KEYS user "a cross-signing key of another user" }
    if {$usage ni [Strings [jget $t usage]]} { Fail KEYS usage "a cross-signing key for another use" }
    set ks [jkeys [jget $t keys]]
    if {[llength $ks] != 1 || ![regexp {^ed25519:(.+)$} [lindex $ks 0] -> pub]
            || ![KeyOk $pub] || [jval $t keys [lindex $ks 0]] ne $pub} {
        Fail KEYS keys "a cross-signing key does not hold one Ed25519 key"
    }
    return $pub
}

proc ::tacky::xmpp::matrix::check_chain {master self deviceKeys user} {
    if {[catch {check_csk $master $user master} mpub]} { return {} }
    if {[catch {check_csk $self $user self_signing} spub]} { return {} }
    if {![verify_json $self $user ed25519:$mpub $mpub]} { return {} }
    if {![verify_json $deviceKeys $user ed25519:$spub $spub]} { return {} }
    dict create verified_by ssk master $mpub self $spub
}

# =========================================================================
# Olm
# =========================================================================

proc ::tacky::xmpp::matrix::olm_wrap {sender ourEd to theirEd type content} {
    jtext [jobj type [jstr $type] content $content sender [jstr $sender] \
        recipient [jstr $to] recipient_keys [jobj ed25519 [jstr $theirEd]] \
        keys [jobj ed25519 [jstr $ourEd]]]
}

proc ::tacky::xmpp::matrix::olm_check {plain eventSender theirEd ourMxid ourEd} {
    if {[catch {jparse $plain} p] || [jkind $p] ne "object"} { Fail OLM_CHECK parse "the plaintext is no JSON object" }
    if {[jval $p sender] ne $eventSender} { Fail OLM_CHECK sender "the plaintext names another sender" }
    if {$theirEd eq "" || [jval $p keys ed25519] ne $theirEd} {
        Fail OLM_CHECK keys "the plaintext names another sending key"
    }
    if {[jval $p recipient] ne $ourMxid} { Fail OLM_CHECK recipient "the plaintext names another recipient" }
    if {[jval $p recipient_keys ed25519] ne $ourEd} {
        Fail OLM_CHECK recipient_keys "the plaintext names another recipient key"
    }
    if {[jval $p type] eq "" || [jkind [jget $p content]] ne "object"} {
        Fail OLM_CHECK type "the plaintext has no type or content"
    }
    return $p
}

proc ::tacky::xmpp::matrix::olm_event {ourCurve theirCurve type body} {
    variable OLM
    jobj algorithm [jstr $OLM] sender_key [jstr $ourCurve] \
        ciphertext [jobj $theirCurve [jobj type [jint $type] body [jstr $body]]]
}

proc ::tacky::xmpp::matrix::olm_body {content ourCurve} {
    variable OLM
    if {[jval $content algorithm] ne $OLM} { Fail OLM algorithm "not an Olm message" }
    set sk [jval $content sender_key]
    if {![KeyOk $sk]} { Fail OLM sender_key "no sender key" }
    set c [jget $content ciphertext $ourCurve]
    if {$c eq ""} { Fail OLM not_for_us "no ciphertext for this device" }
    set type [jval $c type]
    set body [jval $c body]
    if {$type ni {0 1} || $body eq ""} { Fail OLM shape "a malformed Olm ciphertext" }
    dict create sender_key $sk type $type body $body
}

# The message's bytes are a version, then protobuf fields; the key is field
# 1 (tag 0x0A), 32 bytes.
proc ::tacky::xmpp::matrix::prekey_one_time_key {body} {
    if {[catch {unb64 $body} raw]} { return "" }
    set at 1
    while {$at < [string length $raw]} {
        binary scan $raw @${at}cu tag
        incr at
        set n 0
        set shift 0
        while 1 {
            if {$shift > 28 || ![binary scan $raw @${at}cu b]} { return "" }
            incr at
            set n [expr {$n | (($b & 0x7f) << $shift)}]
            incr shift 7
            if {$b < 128} break
        }
        # (A varint field is its number alone; no other wire type is Olm's.)
        if {($tag & 7) == 0} continue
        if {($tag & 7) != 2 || $at + $n > [string length $raw]} { return "" }
        if {$tag == 0x0a} {
            if {$n != 32} { return "" }
            return [string trimright [binary encode base64 [string range $raw $at $at+31]] =]
        }
        incr at $n
    }
    return ""
}

# =========================================================================
# Megolm
# =========================================================================

proc ::tacky::xmpp::matrix::megolm_wrap {room type content} {
    jtext [jobj type [jstr $type] content $content room_id [jstr $room]]
}

proc ::tacky::xmpp::matrix::megolm_check {plain room} {
    if {[catch {jparse $plain} p] || [jkind $p] ne "object"} { Fail MEGOLM_CHECK parse "the plaintext is no JSON object" }
    if {[jval $p room_id] ne $room} { Fail MEGOLM_CHECK room "the plaintext names another room" }
    if {[jval $p type] eq "" || [jkind [jget $p content]] ne "object"} {
        Fail MEGOLM_CHECK type "the plaintext has no type or content"
    }
    return $p
}

proc ::tacky::xmpp::matrix::megolm_event {ourCurve device session ct} {
    variable MEGOLM
    jobj algorithm [jstr $MEGOLM] sender_key [jstr $ourCurve] device_id [jstr $device] \
        session_id [jstr $session] ciphertext [jstr $ct]
}

proc ::tacky::xmpp::matrix::megolm_body {content} {
    variable MEGOLM
    if {[jval $content algorithm] ne $MEGOLM} { Fail MEGOLM algorithm "not a Megolm event" }
    set s [jval $content session_id]
    set ct [jval $content ciphertext]
    if {$s eq "" || $ct eq ""} { Fail MEGOLM shape "a Megolm event without its session or ciphertext" }
    dict create session_id $s ciphertext $ct sender_key [jval $content sender_key] \
        device_id [jval $content device_id]
}

proc ::tacky::xmpp::matrix::room_key {room session key} {
    variable MEGOLM
    jobj algorithm [jstr $MEGOLM] room_id [jstr $room] session_id [jstr $session] \
        session_key [jstr $key]
}

proc ::tacky::xmpp::matrix::forwarded_room_key {room session exported senderKey senderEd {chain {}}} {
    variable MEGOLM
    jobj algorithm [jstr $MEGOLM] room_id [jstr $room] session_id [jstr $session] \
        session_key [jstr $exported] sender_key [jstr $senderKey] \
        sender_claimed_ed25519_key [jstr $senderEd] \
        forwarding_curve25519_key_chain [StrArr $chain]
}

proc ::tacky::xmpp::matrix::room_key_request {action requestId device {room ""} {session ""} {senderKey ""}} {
    variable MEGOLM
    set t [jobj action [jstr $action] request_id [jstr $requestId] \
        requesting_device_id [jstr $device]]
    if {$action eq "request"} {
        set t [jput $t body [jobj algorithm [jstr $MEGOLM] room_id [jstr $room] \
            session_id [jstr $session] sender_key [jstr $senderKey]]]
    }
    return $t
}

proc ::tacky::xmpp::matrix::withheld {room session senderKey code {reason ""}} {
    variable MEGOLM
    if {$reason eq ""} {
        set reason [dict getdef {
            m.blacklisted "The sender has blocked this device"
            m.unverified "The sender shares keys with verified devices only"
            m.unauthorised "This device may not have the key"
            m.unavailable "The key is not available"
            m.no_olm "No secure channel to this device"
        } $code ""]
    }
    jobj algorithm [jstr $MEGOLM] room_id [jstr $room] session_id [jstr $session] \
        sender_key [jstr $senderKey] code [jstr $code] reason [jstr $reason]
}

proc ::tacky::xmpp::matrix::needs_rotation {state now periodMs periodMsgs} {
    if {[dict getdef $state members_changed 0]} { return members }
    if {$periodMsgs ne "" && $periodMsgs > 0 && [dict getdef $state count 0] >= $periodMsgs} { return count }
    if {$periodMs ne "" && $periodMs > 0 && $now - [dict getdef $state created $now] >= $periodMs} { return age }
    return ""
}

# =========================================================================
# Media: EncryptedFile (AES-256-CTR, SHA-256) and the m.room.message media
# contents
# =========================================================================

# Base64 in either alphabet (standard or URL-safe), padded or not, the way
# a JWK's `k` reaches us from the clients that write it.
proc ::tacky::xmpp::matrix::Unb64Any {text} {
    unb64 [string map {- + _ /} $text]
}

proc ::tacky::xmpp::matrix::B64Url {bytes} {
    string map {+ - / _} [b64 $bytes]
}

# The text of the string at a path of T, "" when absent or no string.
proc ::tacky::xmpp::matrix::JStr {t args} {
    set x [jget $t {*}$args]
    if {[llength $x] == 2 && [lindex $x 0] eq "s"} { return [lindex $x 1] }
    return ""
}

# A non-negative integer at a path of T (a number with a fraction rounded,
# as some clients write w, h and duration), "" when absent or no number.
proc ::tacky::xmpp::matrix::JCount {t args} {
    set x [jget $t {*}$args]
    if {[llength $x] != 2 || [lindex $x 0] ne "n"} { return "" }
    set v [lindex $x 1]
    if {[string is entier -strict $v]} {
    } elseif {[string is double -strict $v] && abs($v) < 2**53} {
        set v [expr {round($v)}]
    } else {
        return ""
    }
    expr {$v >= 0 ? wide($v) : ""}
}

proc ::tacky::xmpp::matrix::MxcOk {mxc} {
    regexp {^mxc://(?:[A-Za-z0-9.-]{1,255}|\[[0-9A-Fa-f:.]{2,45}\])(?::[0-9]{1,5})?/[A-Za-z0-9_-]{1,255}$} $mxc
}

# The hash an EncryptedFile names: its 32 bytes, or {MATRIX FILE_KEY}.
proc ::tacky::xmpp::matrix::FileHash {t} {
    if {[catch {Unb64Any [JStr $t hashes sha256]} sha] || [string length $sha] != 32} {
        Fail FILE_KEY "the file's hashes.sha256 is missing or not 32 bytes"
    }
    return $sha
}

# {key BYTES iv BYTES sha256 BYTES} of an EncryptedFile (without its url),
# or {MATRIX FILE_KEY} for one this package will not decrypt.
proc ::tacky::xmpp::matrix::FileParts {t} {
    if {[jkind $t] ne "object" || [jkind [jget $t key]] ne "object"} {
        Fail FILE_KEY "no EncryptedFile object"
    }
    if {[JStr $t v] ne "v2"} { Fail FILE_KEY "the file's v is not v2" }
    if {[JStr $t key alg] ne "A256CTR"} { Fail FILE_KEY "the key's alg is not A256CTR" }
    if {[JStr $t key kty] ne "oct"} { Fail FILE_KEY "the key's kty is not oct" }
    if {[catch {Unb64Any [JStr $t key k]} key] || [string length $key] != 32} {
        Fail FILE_KEY "the key's k is not 32 bytes"
    }
    if {[catch {Unb64Any [JStr $t iv]} iv] || [string length $iv] != 16} {
        Fail FILE_KEY "the file's iv is not 16 bytes"
    }
    dict create key $key iv $iv sha256 [FileHash $t]
}

proc ::tacky::xmpp::matrix::encrypt_file {bytes} {
    set key [::tacky::crypto::random 32]
    # The low 64 bits zero, as every client draws it: the counter never
    # wraps into the random half within the 2^64 blocks of a file.
    set iv [::tacky::crypto::random 8][string repeat \x00 8]
    set ct [::tacky::crypto::aes_ctr $key $iv $bytes]
    dict create ciphertext $ct \
        file [encrypted_file "" $key $iv [::tacky::crypto::digest sha-256 $ct]]
}

proc ::tacky::xmpp::matrix::encrypted_file {mxc key iv sha256} {
    set t [jobj \
        key [jobj kty [jstr oct] key_ops [StrArr {encrypt decrypt}] alg [jstr A256CTR] \
                  k [jstr [B64Url $key]] ext [jbool 1]] \
        iv [jstr [b64 $iv]] \
        hashes [jobj sha256 [jstr [b64 $sha256]]] \
        v [jstr v2]]
    if {$mxc ne ""} { set t [jput $t url [jstr $mxc]] }
    return $t
}

proc ::tacky::xmpp::matrix::decrypt_file {t bytes} {
    # The hash first, before anything is decrypted.
    set want [FileHash $t]
    if {![::tacky::crypto::equal [::tacky::crypto::digest sha-256 $bytes] $want]} {
        Fail FILE_HASH "the file's SHA-256 does not match"
    }
    set p [FileParts $t]
    ::tacky::crypto::aes_ctr [dict get $p key] [dict get $p iv] $bytes
}

# An https url an EncryptedFile's ciphertext may be at when no gateway
# mints an mxc for it (megolm-0 §6: the sender's XEP-0363 service).
proc ::tacky::xmpp::matrix::HttpsOk {url} {
    expr {[string length $url] <= 2000 && [regexp {^https://[^\s#<>"\\]+$} $url]}
}

proc ::tacky::xmpp::matrix::media_url {mxc {t ""}} {
    set https [HttpsOk $mxc]
    if {![MxcOk $mxc] && !$https} { Fail MEDIA mxc "not an mxc URI" }
    if {$t eq ""} {
        # Only an encrypted file is told apart from any https share.
        if {$https} { Fail MEDIA mxc "an https url without its EncryptedFile" }
        return $mxc
    }
    set p [FileParts $t]
    return [expr {$https ? "megolm+" : ""}]$mxc#[binary encode hex [dict get $p iv]][binary encode hex [dict get $p key]][binary encode hex [dict get $p sha256]]
}

proc ::tacky::xmpp::matrix::media_parse {url} {
    if {![regexp {^([^#]*)(#(.*))?$} $url -> mxc hash frag]} { return "" }
    # megolm+https://...#KEY: the ciphertext at an https url (always keyed).
    set https [string match megolm+https://* $mxc]
    if {$https} { set mxc [string range $mxc 7 end] }
    if {$https ? (![HttpsOk $mxc] || $hash eq "") : ![MxcOk $mxc]} { return "" }
    if {$hash eq ""} { return [dict create mxc $mxc key "" iv "" sha256 ""] }
    if {![regexp {^[0-9a-fA-F]{160}$} $frag]} { return "" }
    set b [binary decode hex $frag]
    dict create mxc $mxc key [string range $b 16 47] iv [string range $b 0 15] \
        sha256 [string range $b 48 79]
}

# The source of a media content: {url MXC} for a string, {file T} for an
# EncryptedFile whose url the caller set; {MATRIX MEDIA src} otherwise.
proc ::tacky::xmpp::matrix::MediaSrc {src} {
    if {[jkind $src] eq "object"} {
        if {![MxcOk [JStr $src url]] && ![HttpsOk [JStr $src url]]} {
            Fail MEDIA src "the EncryptedFile has no mxc or https url"
        }
        FileParts $src
        return [list file $src]
    }
    if {![MxcOk $src]} { Fail MEDIA src "not an mxc URI" }
    list url [jstr $src]
}

proc ::tacky::xmpp::matrix::media_content {kind name mime size w h duration src {thumb ""} {caption ""}} {
    set msgtype m.file
    switch -- $kind {
        image { set msgtype m.image }
        video { set msgtype m.video }
        audio { set msgtype m.audio }
        default {
            switch -glob -- [string tolower $mime] {
                image/* { set msgtype m.image }
                video/* { set msgtype m.video }
                audio/* { set msgtype m.audio }
            }
        }
    }
    set info [jobj]
    if {$mime ne ""} { set info [jput $info mimetype [jstr $mime]] }
    if {[string is entier -strict $size] && $size >= 0} { set info [jput $info size [jint $size]] }
    foreach {k v} [list w $w h $h duration $duration] {
        if {[string is entier -strict $v] && $v > 0} { set info [jput $info $k [jint $v]] }
    }
    if {$thumb ne ""} {
        lassign [MediaSrc [dict get $thumb src]] how value
        set info [jput $info thumbnail_[expr {$how eq "file" ? "file" : "url"}] $value]
        set ti [jobj]
        if {[dict getdef $thumb mime ""] ne ""} { set ti [jput $ti mimetype [jstr [dict get $thumb mime]]] }
        foreach {k v} [list size [dict getdef $thumb size ""] w [dict getdef $thumb w ""] h [dict getdef $thumb h ""]] {
            if {[string is entier -strict $v] && $v > 0} { set ti [jput $ti $k [jint $v]] }
        }
        set info [jput $info thumbnail_info $ti]
    }
    lassign [MediaSrc $src] how value
    set body [if {$caption ne ""} {string cat $caption} else {string cat $name}]
    jobj msgtype [jstr $msgtype] body [jstr $body] filename [jstr $name] $how $value info $info
}

proc ::tacky::xmpp::matrix::sticker_content {name mime size w h src} {
    set info [jobj]
    if {$mime ne ""} { set info [jput $info mimetype [jstr $mime]] }
    if {[string is entier -strict $size] && $size >= 0} { set info [jput $info size [jint $size]] }
    foreach {k v} [list w $w h $h] {
        if {[string is entier -strict $v] && $v > 0} { set info [jput $info $k [jint $v]] }
    }
    lassign [MediaSrc $src] how value
    jobj body [jstr $name] info $info $how $value
}

proc ::tacky::xmpp::matrix::sticker_of {content} {
    if {[jkind $content] ne "object"} { return "" }
    set m [media_of [jput [jdel $content filename] msgtype [jstr m.image]]]
    if {$m ne ""} { dict set m caption "" }
    return $m
}

proc ::tacky::xmpp::matrix::location_content {geo body {description ""}} {
    set loc [jobj uri [jstr $geo]]
    if {$description ne ""} { set loc [jput $loc description [jstr $description]] }
    jobj msgtype [jstr m.location] body [jstr $body] geo_uri [jstr $geo] \
        org.matrix.msc3488.location $loc
}

proc ::tacky::xmpp::matrix::location_of {content} {
    if {[jkind $content] ne "object"} { return "" }
    set uri [JStr $content org.matrix.msc3488.location uri]
    if {$uri eq ""} { set uri [JStr $content geo_uri] }
    set num {[+-]?[0-9]+(?:\.[0-9]+)?}
    set re [string map [list N $num] {^geo:(N),(N)(?:,N)?((?:;[^;\s]*)*)$}]
    if {![regexp -nocase $re [string trim $uri] -> lat lon params]} { return "" }
    if {$lat < -90 || $lat > 90 || $lon < -180 || $lon > 180} { return "" }
    set acc ""
    foreach p [split [string range $params 1 end] ";"] {
        lassign [split $p =] k v
        if {[string tolower $k] eq "crs" && [string tolower $v] ne "wgs84"} { return "" }
        if {[string tolower $k] eq "u" && [string is double -strict $v] && $v >= 0} {
            set acc [expr {double($v)}]
        }
    }
    dict create lat [expr {double($lat)}] lon [expr {double($lon)}] accuracy $acc \
        description [JStr $content org.matrix.msc3488.location description]
}

# The attachment URL of a content's media at url/file (or thumbnail_url/
# thumbnail_file under info), "" when there is none or it is malformed.
proc ::tacky::xmpp::matrix::MediaUrlOf {t urlKey fileKey} {
    set f [jget $t {*}$fileKey]
    if {$f ne ""} {
        if {[catch {media_url [JStr $f url] $f} url]} { return "" }
        return $url
    }
    set u [JStr $t {*}$urlKey]
    if {[MxcOk $u]} {string cat $u}
}

proc ::tacky::xmpp::matrix::media_of {content} {
    if {[jkind $content] ne "object"} { return "" }
    set kind [dict getdef {m.image image m.video video m.audio audio m.file file} [JStr $content msgtype] ""]
    if {$kind eq ""} { return "" }
    set url [MediaUrlOf $content url file]
    if {$url eq ""} { return "" }
    set name [JStr $content filename]
    set body [JStr $content body]
    # MSC2530 (spec v1.10): a body beside a filename that is another text
    # is the caption.
    set caption [if {$name ne "" && [string trim $body] ne "" && $body ne $name} {string cat $body}]
    if {$name eq ""} { set name $body }
    dict create kind $kind name $name mime [JStr $content info mimetype] \
        size [JCount $content info size] width [JCount $content info w] \
        height [JCount $content info h] duration [JCount $content info duration] \
        url $url thumb_url [MediaUrlOf $content {info thumbnail_url} {info thumbnail_file}] \
        thumb_mime [JStr $content info thumbnail_info mimetype] \
        thumb_size [JCount $content info thumbnail_info size] \
        thumb_width [JCount $content info thumbnail_info w] \
        thumb_height [JCount $content info thumbnail_info h] \
        caption $caption
}

# =========================================================================
# SAS
# =========================================================================

namespace eval ::tacky::xmpp::matrix::sas {
    namespace export *
    namespace ensemble create
}

proc ::tacky::xmpp::matrix::sas::new {role transport txn us them now} {
    variable ::tacky::xmpp::matrix::SAS_TIMEOUT_MS
    if {$role ni {requester responder}} { ::tacky::xmpp::matrix::Fail SAS ARG "role is requester or responder" }
    if {$transport ni {to_device room}} { ::tacky::xmpp::matrix::Fail SAS ARG "transport is to_device or room" }
    dict create txn $txn transport $transport role $role us $us them $them \
        stage [expr {$role eq "responder" ? "requested" : "new"}] created $now deadline [expr {$now + $SAS_TIMEOUT_MS}] \
        starter "" start_text "" commitment "" handle "" our_key "" their_key "" \
        mac_method "" sas_methods {} emoji {} decimal {} our_keys {} their_keys {} \
        their_mac "" confirmed 0 verified {} our_done 0 their_done 0 \
        code "" reason "" by ""
}

# The content of an event of the flow, its transport's binding added.
proc ::tacky::xmpp::matrix::sas::Bound {s content} {
    if {[dict get $s transport] eq "to_device"} {
        return [::tacky::xmpp::matrix::jput $content transaction_id [::tacky::xmpp::matrix::jstr [dict get $s txn]]]
    }
    ::tacky::xmpp::matrix::jput $content m.relates_to [::tacky::xmpp::matrix::jobj \
        rel_type [::tacky::xmpp::matrix::jstr m.reference] \
        event_id [::tacky::xmpp::matrix::jstr [dict get $s txn]]]
}

proc ::tacky::xmpp::matrix::sas::Ended {s} { expr {[dict get $s stage] in {done cancelled}} }

proc ::tacky::xmpp::matrix::sas::request {s} {
    namespace upvar ::tacky::xmpp::matrix SAS_TIMEOUT_MS t
    if {[dict get $s role] ne "requester" || [dict get $s stage] ne "new"} {
        ::tacky::xmpp::matrix::Fail SAS STATE "no request to send now"
    }
    set dev [dict get $s us device]
    set methods [::tacky::xmpp::matrix::StrArr {m.sas.v1}]
    dict set s stage requested
    if {[dict get $s transport] eq "to_device"} {
        set c [::tacky::xmpp::matrix::jobj from_device [::tacky::xmpp::matrix::jstr $dev] \
            methods $methods timestamp [::tacky::xmpp::matrix::jint [dict get $s created]] \
            transaction_id [::tacky::xmpp::matrix::jstr [dict get $s txn]]]
        return [dict create state $s out [list [list m.key.verification.request $c]]]
    }
    set c [::tacky::xmpp::matrix::jobj msgtype [::tacky::xmpp::matrix::jstr m.key.verification.request] \
        body [::tacky::xmpp::matrix::jstr "[dict get $s us user] is requesting to verify your key, but your client does not support in-chat key verification."] \
        from_device [::tacky::xmpp::matrix::jstr $dev] methods $methods \
        to [::tacky::xmpp::matrix::jstr [dict get $s them user]]]
    dict create state $s out [list [list m.room.message $c]]
}

proc ::tacky::xmpp::matrix::sas::ready {s} {
    if {[dict get $s role] ne "responder" || [dict get $s stage] ne "requested"} {
        ::tacky::xmpp::matrix::Fail SAS STATE "no request to answer now"
    }
    dict set s stage ready
    set c [Bound $s [::tacky::xmpp::matrix::jobj \
        from_device [::tacky::xmpp::matrix::jstr [dict get $s us device]] \
        methods [::tacky::xmpp::matrix::StrArr {m.sas.v1}]]]
    dict create state $s out [list [list m.key.verification.ready $c]]
}

proc ::tacky::xmpp::matrix::sas::StartContent {s} {
    namespace upvar ::tacky::xmpp::matrix SAS_MACS macs
    ::tacky::xmpp::matrix::jobj \
        from_device [::tacky::xmpp::matrix::jstr [dict get $s us device]] \
        method [::tacky::xmpp::matrix::jstr m.sas.v1] \
        key_agreement_protocols [::tacky::xmpp::matrix::StrArr {curve25519-hkdf-sha256}] \
        hashes [::tacky::xmpp::matrix::StrArr {sha256}] \
        message_authentication_codes [::tacky::xmpp::matrix::StrArr $macs] \
        short_authentication_string [::tacky::xmpp::matrix::StrArr {decimal emoji}]
}

proc ::tacky::xmpp::matrix::sas::start {s} {
    if {[dict get $s stage] ne "ready"} { ::tacky::xmpp::matrix::Fail SAS STATE "not ready to start" }
    set h [::tacky::olm sas new]
    set c [Bound $s [StartContent $s]]
    dict set s handle $h
    dict set s our_key [::tacky::olm sas public_key $h]
    dict set s starter us
    dict set s start_text [::tacky::xmpp::matrix::jtext $c]
    dict set s stage started
    dict create state $s out [list [list m.key.verification.start $c]]
}

proc ::tacky::xmpp::matrix::sas::Pick {offered ours} {
    foreach o $ours { if {$o in $offered} { return $o } }
    return ""
}

proc ::tacky::xmpp::matrix::sas::accept {s theirs} {
    namespace upvar ::tacky::xmpp::matrix SAS_MACS macs
    set J ::tacky::xmpp::matrix
    if {[Ended $s]} { ::tacky::xmpp::matrix::Fail SAS STATE "the verification is over" }
    if {[${J}::jval $theirs method] ne "m.sas.v1"
            || "curve25519-hkdf-sha256" ni [${J}::Strings [${J}::jget $theirs key_agreement_protocols]]
            || "sha256" ni [${J}::Strings [${J}::jget $theirs hashes]]} {
        return [cancel $s m.unknown_method "only m.sas.v1 with curve25519-hkdf-sha256 and sha256"]
    }
    set mac [Pick [${J}::Strings [${J}::jget $theirs message_authentication_codes]] $macs]
    set sasm [lmap m {emoji decimal} {
        if {$m ni [${J}::Strings [${J}::jget $theirs short_authentication_string]]} continue
        set m
    }]
    if {$mac eq "" || ![llength $sasm]} {
        return [cancel $s m.unknown_method "no MAC or short authentication string in common"]
    }
    if {[dict get $s them device] eq ""} { dict set s them device [${J}::jval $theirs from_device] }
    if {[dict get $s handle] ne ""} { catch {::tacky::olm sas free [dict get $s handle]} }
    set h [::tacky::olm sas new]
    set pub [::tacky::olm sas public_key $h]
    set startText [${J}::jtext $theirs]
    set commitment [${J}::b64 [::tacky::crypto::digest sha-256 [encoding convertto utf-8 $pub$startText]]]
    dict set s handle $h
    dict set s our_key $pub
    dict set s starter them
    dict set s start_text $startText
    dict set s mac_method $mac
    dict set s sas_methods $sasm
    dict set s stage started
    set c [Bound $s [${J}::jobj method [${J}::jstr m.sas.v1] \
        key_agreement_protocol [${J}::jstr curve25519-hkdf-sha256] hash [${J}::jstr sha256] \
        message_authentication_code [${J}::jstr $mac] \
        short_authentication_string [${J}::StrArr $sasm] \
        commitment [${J}::jstr $commitment]]]
    dict create state $s out [list [list m.key.verification.accept $c]]
}

# Their accept of our start: the choices and the commitment kept, our key out.
proc ::tacky::xmpp::matrix::sas::Accepted {s c} {
    namespace upvar ::tacky::xmpp::matrix SAS_MACS macs
    set J ::tacky::xmpp::matrix
    set mac [${J}::jval $c message_authentication_code]
    set sasm [${J}::Strings [${J}::jget $c short_authentication_string]]
    if {[${J}::jval $c key_agreement_protocol] ne "curve25519-hkdf-sha256"
            || [${J}::jval $c hash] ne "sha256" || $mac ni $macs
            || ![llength $sasm] || [llength [lmap m $sasm { if {$m ni {emoji decimal}} { set m } else continue }]]} {
        return [cancel $s m.unknown_method "the accept chose what was not offered"]
    }
    set commitment [${J}::jval $c commitment]
    if {$commitment eq ""} { return [cancel $s m.unexpected_message "an accept without a commitment"] }
    dict set s commitment $commitment
    dict set s mac_method $mac
    dict set s sas_methods $sasm
    dict set s stage accepted
    set k [Bound $s [${J}::jobj key [${J}::jstr [dict get $s our_key]]]]
    dict create state $s out [list [list m.key.verification.key $k]]
}

proc ::tacky::xmpp::matrix::sas::Info {s} {
    if {[dict get $s starter] eq "us"} {
        set a [dict get $s us]; set ak [dict get $s our_key]
        set b [dict get $s them]; set bk [dict get $s their_key]
    } else {
        set a [dict get $s them]; set ak [dict get $s their_key]
        set b [dict get $s us]; set bk [dict get $s our_key]
    }
    join [list MATRIX_KEY_VERIFICATION_SAS [dict get $a user] [dict get $a device] $ak \
        [dict get $b user] [dict get $b device] $bk [dict get $s txn]] |
}

proc ::tacky::xmpp::matrix::sas::key {s theirKey} {
    set J ::tacky::xmpp::matrix
    if {[Ended $s]} { ::tacky::xmpp::matrix::Fail SAS STATE "the verification is over" }
    set out {}
    if {[dict get $s starter] eq "us"} {
        if {[dict get $s stage] ne "accepted"} { return [cancel $s m.unexpected_message "a key before the accept"] }
        set want [${J}::b64 [::tacky::crypto::digest sha-256 [encoding convertto utf-8 $theirKey[dict get $s start_text]]]]
        if {$want ne [dict get $s commitment]} {
            return [cancel $s m.mismatched_commitment "the key does not match the commitment"]
        }
    } elseif {[dict get $s stage] ne "started"} {
        return [cancel $s m.unexpected_message "a key out of turn"]
    }
    if {[catch {::tacky::olm sas establish [dict get $s handle] $theirKey}]} {
        return [cancel $s m.key_mismatch "the key is unusable"]
    }
    dict set s their_key $theirKey
    if {[dict get $s starter] eq "them"} {
        lappend out [list m.key.verification.key [Bound $s [${J}::jobj key [${J}::jstr [dict get $s our_key]]]]]
    }
    set bytes [::tacky::olm sas bytes [dict get $s handle] [encoding convertto utf-8 [Info $s]]]
    lassign [Numbers $bytes] emoji decimal
    dict set s emoji $emoji
    dict set s decimal $decimal
    dict set s stage keys
    dict create state $s out $out
}

# The SAS bytes as {emoji decimal}: the first 42 bits as seven 6-bit
# indices into the emoji table, the first 39 as three 13-bit numbers + 1000.
proc ::tacky::xmpp::matrix::sas::Numbers {bytes} {
    binary scan $bytes cu* b
    set bits 0
    foreach v [lrange $b 0 5] { set bits [expr {($bits << 8) | $v}] }
    set emoji {}
    for {set i 0} {$i < 7} {incr i} {
        lappend emoji [expr {($bits >> (48 - 6 * ($i + 1))) & 63}]
    }
    lassign $b b0 b1 b2 b3 b4
    list $emoji [list [expr {(($b0 << 5) | ($b1 >> 3)) + 1000}] \
        [expr {((($b1 & 7) << 10) | ($b2 << 2) | ($b3 >> 6)) + 1000}] \
        [expr {((($b3 & 63) << 7) | ($b4 >> 1)) + 1000}]]
}

proc ::tacky::xmpp::matrix::sas::MacInfo {from fromDev to toDev txn keyid} {
    return MATRIX_KEY_VERIFICATION_MAC$from$fromDev$to$toDev$txn$keyid
}

proc ::tacky::xmpp::matrix::sas::mac {s ourKeys theirKeys} {
    set J ::tacky::xmpp::matrix
    if {[dict get $s stage] ne "keys"} { ::tacky::xmpp::matrix::Fail SAS STATE "no emoji to confirm yet" }
    set h [dict get $s handle]
    set u [dict get $s us user]; set ud [dict get $s us device]
    set t [dict get $s them user]; set td [dict get $s them device]
    set txn [dict get $s txn]
    set macs [${J}::jobj]
    foreach kid [lsort [dict keys $ourKeys]] {
        set m [::tacky::olm sas mac $h [encoding convertto utf-8 [dict get $ourKeys $kid]] \
            [encoding convertto utf-8 [MacInfo $u $ud $t $td $txn $kid]]]
        set macs [${J}::jput $macs $kid [${J}::jstr $m]]
    }
    set keysMac [::tacky::olm sas mac $h [encoding convertto utf-8 [join [lsort [dict keys $ourKeys]] ,]] \
        [encoding convertto utf-8 [MacInfo $u $ud $t $td $txn KEY_IDS]]]
    dict set s confirmed 1
    dict set s our_keys $ourKeys
    dict set s their_keys $theirKeys
    dict set s stage mac
    set out [list [list m.key.verification.mac [Bound $s [${J}::jobj mac $macs keys [${J}::jstr $keysMac]]]]]
    if {[dict get $s their_mac] ne ""} {
        set r [check_mac $s [dict get $s their_mac]]
        set s [dict get $r state]
        lappend out {*}[dict get $r out]
    }
    dict create state $s out $out
}

proc ::tacky::xmpp::matrix::sas::check_mac {s theirs} {
    set J ::tacky::xmpp::matrix
    if {[Ended $s]} { ::tacky::xmpp::matrix::Fail SAS STATE "the verification is over" }
    if {![dict get $s confirmed]} {
        # Held until the user has compared the emoji.
        dict set s their_mac $theirs
        return [dict create state $s out {}]
    }
    set h [dict get $s handle]
    set u [dict get $s us user]; set ud [dict get $s us device]
    set t [dict get $s them user]; set td [dict get $s them device]
    set txn [dict get $s txn]
    set ids [lsort [${J}::jkeys [${J}::jget $theirs mac]]]
    set keysMac [${J}::jval $theirs keys]
    if {![llength $ids] || [catch {::tacky::olm sas verify_mac $h [encoding convertto utf-8 [join $ids ,]] \
            [encoding convertto utf-8 [MacInfo $t $td $u $ud $txn KEY_IDS]] $keysMac} ok] || !$ok} {
        return [cancel $s m.key_mismatch "the list of keys does not verify"]
    }
    set verified {}
    set known [dict get $s their_keys]
    foreach kid $ids {
        if {![dict exists $known $kid]} continue
        set m [${J}::jval $theirs mac $kid]
        if {[catch {::tacky::olm sas verify_mac $h [encoding convertto utf-8 [dict get $known $kid]] \
                [encoding convertto utf-8 [MacInfo $t $td $u $ud $txn $kid]] $m} ok] || !$ok} {
            return [cancel $s m.key_mismatch "the key $kid does not verify"]
        }
        lappend verified $kid
    }
    if {![llength $verified]} { return [cancel $s m.key_mismatch "no key we know was verified"] }
    dict set s verified $verified
    dict set s their_mac ""
    dict set s our_done 1
    set out [list [list m.key.verification.done [Bound $s [${J}::jobj]]]]
    if {[dict get $s their_done]} { dict set s stage done }
    dict create state $s out $out
}

proc ::tacky::xmpp::matrix::sas::cancel {s code {reason ""}} {
    set J ::tacky::xmpp::matrix
    if {[Ended $s]} { return [dict create state $s out {}] }
    if {$reason eq ""} { set reason $code }
    dict set s stage cancelled
    dict set s code $code
    dict set s reason $reason
    dict set s by us
    free $s
    dict set s handle ""
    dict create state $s out [list [list m.key.verification.cancel \
        [Bound $s [${J}::jobj code [${J}::jstr $code] reason [${J}::jstr $reason]]]]]
}

# The verification ended on another device of ours (it answered the
# request, or cancelled it): over here too, nothing sent.
proc ::tacky::xmpp::matrix::sas::elsewhere {s code {reason ""}} {
    if {[Ended $s]} { return [dict create state $s out {}] }
    if {$reason eq ""} { set reason $code }
    dict set s stage cancelled
    dict set s code $code
    dict set s reason $reason
    dict set s by elsewhere
    free $s
    dict set s handle ""
    dict create state $s out {}
}

proc ::tacky::xmpp::matrix::sas::tick {s now} {
    if {[Ended $s] || $now < [dict get $s deadline]} { return [dict create state $s out {}] }
    cancel $s m.timeout "the verification took too long"
}

# A to-device request too old or too far ahead to take (the spec's ten
# minutes back, five ahead): one read again from the archive at a
# catch-up, long over at the other end, is no verification under way. A
# request without a timestamp is taken.
proc ::tacky::xmpp::matrix::sas::stale {content now} {
    namespace upvar ::tacky::xmpp::matrix SAS_TIMEOUT_MS t
    set ts [::tacky::xmpp::matrix::jval $content timestamp]
    if {![string is entier -strict $ts]} { return 0 }
    expr {$ts < $now - $t || $ts > $now + 300000}
}

proc ::tacky::xmpp::matrix::sas::free {s} {
    if {[dict get $s handle] ne ""} { catch {::tacky::olm sas free [dict get $s handle]} }
    return
}

proc ::tacky::xmpp::matrix::sas::describe {s} {
    dict create stage [dict get $s stage] emoji [dict get $s emoji] decimal [dict get $s decimal] \
        verified [dict get $s verified] code [dict get $s code] reason [dict get $s reason] \
        by [dict get $s by]
}

# Whether their start beats ours (both sent one): the smaller user id, then
# device id, is the start kept.
proc ::tacky::xmpp::matrix::sas::TheirsWins {s} {
    set a [list [dict get $s us user] [dict get $s us device]]
    set b [list [dict get $s them user] [dict get $s them device]]
    if {[lindex $a 0] ne [lindex $b 0]} { return [expr {[string compare [lindex $b 0] [lindex $a 0]] < 0}] }
    expr {[string compare [lindex $b 1] [lindex $a 1]] < 0}
}

proc ::tacky::xmpp::matrix::sas::receive {s type content now} {
    set J ::tacky::xmpp::matrix
    if {[Ended $s]} { return [dict create state $s out {}] }
    if {$now >= [dict get $s deadline]} { return [cancel $s m.timeout "the verification took too long"] }
    set stage [dict get $s stage]
    # A request we have not answered: the rest of the flow is another
    # device's (one of ours that answered it, in a chat every device of
    # the account reads), and this one only hears its end. Taking part
    # here ran a second accept beside the one that answered (other emoji)
    # and sent cancels into the chat for events out of turn.
    if {[dict get $s role] eq "responder" && $stage eq "requested" && $type ne "m.key.verification.cancel"} {
        return [dict create state $s out {}]
    }
    switch -- $type {
        m.key.verification.ready {
            if {[dict get $s role] ne "requester" || $stage ne "requested"} {
                return [cancel $s m.unexpected_message "a ready out of turn"]
            }
            if {"m.sas.v1" ni [${J}::Strings [${J}::jget $content methods]]} {
                return [cancel $s m.unknown_method "no method in common"]
            }
            if {[dict get $s them device] eq ""} { dict set s them device [${J}::jval $content from_device] }
            dict set s stage ready
            # The requester starts: the user asked for this verification.
            return [start $s]
        }
        m.key.verification.start {
            if {$stage eq "started" && [dict get $s starter] eq "us"} {
                if {![TheirsWins $s]} { return [dict create state $s out {}] }
                free $s
                dict set s handle ""
            } elseif {$stage ni {ready requested}} {
                return [cancel $s m.unexpected_message "a start out of turn"]
            }
            return [accept $s $content]
        }
        m.key.verification.accept {
            if {$stage ne "started" || [dict get $s starter] ne "us"} {
                return [cancel $s m.unexpected_message "an accept out of turn"]
            }
            return [Accepted $s $content]
        }
        m.key.verification.key {
            set k [${J}::jval $content key]
            if {$k eq ""} { return [cancel $s m.unexpected_message "a key event without a key"] }
            return [key $s $k]
        }
        m.key.verification.mac {
            if {$stage ni {keys mac}} { return [cancel $s m.unexpected_message "a MAC out of turn"] }
            return [check_mac $s $content]
        }
        m.key.verification.done {
            dict set s their_done 1
            if {[dict get $s our_done]} { dict set s stage done; free $s; dict set s handle "" }
            return [dict create state $s out {}]
        }
        m.key.verification.cancel {
            dict set s stage cancelled
            dict set s code [${J}::jval $content code]
            dict set s reason [${J}::jval $content reason]
            dict set s by them
            free $s
            dict set s handle ""
            return [dict create state $s out {}]
        }
    }
    cancel $s m.unknown_method "an unknown verification event $type"
}
