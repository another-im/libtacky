# tacky::xmpp::signal: the end-to-end layer of Signal chats relayed by a
# gateway (urn:tacky:signal-e2e:0, docs/protocol/signal-e2e-0.md), the
# protocol only: the Signal Protocol session (X3DH and the Double Ratchet,
# libsignal's message version 3) over tacky::omemo's ratchet, whose OMEMO
# 0.3 profile is that wire byte for byte (WhisperText, WhisperRatchet,
# WhisperMessageKeys, version byte 0x33); Signal's Content protobuf and its
# padding; the XML the device and the gateway exchange; and the safety
# number. No client, no I/O, no persistence: the stores and sessions are
# the caller's handles (tacky::omemo::ratchet), kept by the caller. Since
# 1.2.0; the device module (modules/signal.tcl) is a skeleton that does not
# call it yet.
#
# Keys on the wire are Signal's serialized public keys, 33 bytes beginning
# 0x05, base64 in XML; the ratchet takes the 32 raw bytes.
#
#   ::tacky::xmpp::signal::pad BYTES      -> BYTES, 0x80, zeros: Signal's
#          transport padding (PushTransportDetails), to one byte under a
#          multiple of 160.
#   ::tacky::xmpp::signal::unpad BYTES    -> BYTES without it: trailing zeros
#          and the 0x80 before them; bytes with no 0x80 after their last
#          non-zero byte come back as they are.
#   ::tacky::xmpp::signal::content_encode CONTENT -> the Content protobuf.
#          CONTENT is a dict by `kind`:
#            data    body TEXT timestamp MS ?expire_timer S? ?profile_key B?
#            receipt type delivery|read|viewed timestamps {MS ..}
#            typing  action started|stopped timestamp MS
#            null    ?padding B?
#   ::tacky::xmpp::signal::content_decode BYTES -> such a dict; a Content of
#          another kind is {kind other fields {N ..}} (the field numbers it
#          had), unknown fields of a known kind are skipped. Malformed
#          protobuf raises {SIGNAL ENCODING}.
#   ::tacky::xmpp::signal::keys_node STORE -registration_id N -device_id N
#          ?-identity aci|pni? ?-prekeys N?
#       -> <keys xmlns=NS identity registration_id device_id><identity/>
#          <signed-prekey id signature/><prekey id/>..</keys>: what the device
#          uploads to the gateway (at most -prekeys one-time pre-keys, all of
#          the store's by default).
#   ::tacky::xmpp::signal::parse_keys NODE -> {identity_kind registration_id
#          device_id identity KEY33 signed_prekey {id key signature}
#          prekeys {{id key} ..} kyber_prekeys {{id key signature last_resort}
#          ..}}, the gateway's view of an upload.
#   ::tacky::xmpp::signal::bundles_node IDENTITY DEVICES -> <bundles
#          xmlns=NS><identity/><device id registration_id>..</device>..
#          </bundles>, IDENTITY 33 bytes, DEVICES a list of {device_id
#          registration_id signed_prekey {..} prekey {id key}|{} kyber_prekey
#          {..}|{}}: the gateway's answer to <bundle/>, Signal's GET
#          /v2/keys/{service id}/{device}.
#   ::tacky::xmpp::signal::parse_bundles NODE -> a list of {device_id
#          registration_id identity KEY33 signed_prekey {id key signature}
#          prekey {id key}|{} kyber_prekey {id key signature}|{}}. Raises
#          {SIGNAL ENCODING} for a key that is not 33 bytes beginning 0x05.
#   ::tacky::xmpp::signal::session_start STORE BUNDLE -> SESSION, started
#          from one parsed bundle as the initiator (the signed pre-key's
#          XEdDSA signature checked under the identity: {SIGNAL CRYPTO}).
#   ::tacky::xmpp::signal::encrypt SESSION STORE CONTENT
#       -> {type prekey|ciphertext body BYTES}: CONTENT (content_encode's
#          bytes) padded and sealed, a PreKeySignalMessage until the peer
#          answered, a SignalMessage after. Persist the session.
#   ::tacky::xmpp::signal::decrypt STORE SESSION TYPE BODY
#       -> {session SESSION content BYTES used_prekey N}: SESSION "" for a
#          peer device we have no session with (a `prekey` BODY starts one),
#          else the session's handle; the content unpadded. Persist the store
#          and the session in one transaction when used_prekey is not 0, as
#          the ratchet's rule says. The ratchet's refusals keep their codes
#          ({TACKY tacky::omemo CODE NAME}: CRYPTO, STATE for a duplicate,
#          ...); a `ciphertext` with no session is {SIGNAL NO_SESSION}.
#   ::tacky::xmpp::signal::message_node DEVICE REGISTRATION TYPE BODY
#       -> <message device registration_id type>base64</message>, one
#          device's copy inside a <send/>.
#   ::tacky::xmpp::signal::send_node TIMESTAMP MESSAGES ?-urgent 0|1?
#       -> <send xmlns=NS timestamp urgent>MESSAGES</send>, MESSAGES
#          message_node's nodes: Signal's PUT /v1/messages/{destination}.
#   ::tacky::xmpp::signal::parse_send NODE -> {timestamp MS urgent 0|1
#          messages {{device N registration_id N type T body BYTES} ..}}.
#   ::tacky::xmpp::signal::envelope_node ENVELOPE -> <envelope xmlns=NS type
#          source source_device timestamp server_timestamp guid urgent>
#          base64</envelope>: what the gateway delivers to one device.
#          ENVELOPE a dict of those keys and `body`; `source` and
#          `source_device` are left out for type `unidentified` (sealed
#          sender), where only the seal names the sender.
#   ::tacky::xmpp::signal::parse_envelope NODE -> that dict, `body` bytes.
#   ::tacky::xmpp::signal::safety_number LOCAL_ID LOCAL_KEY REMOTE_ID REMOTE_KEY
#       -> 60 digits: libsignal's displayable numeric fingerprint (5200
#          rounds of SHA-512, the first over version 0, the 33-byte identity
#          key, the stable identifier and the key again, each next over the
#          last and the key; each side's first 30 bytes as six 5-digit
#          groups, the lower side first), the same string on both ends.
#          The ids are bytes: a service id's 16 UUID bytes, as Signal's apps
#          use today, or an E.164 number's text (version 1).
#   ::tacky::xmpp::signal::key33 RAW   -> 0x05 || RAW
#   ::tacky::xmpp::signal::key32 KEY33 -> RAW ({SIGNAL ENCODING} unless 33
#          bytes beginning 0x05)
#
# Not here (docs/protocol/signal-e2e-0.md, "What is missing"): PQXDH (the
# Kyber/ML-KEM pre-key, message version 4), sealed sender's seal, the
# provisioning envelope, Sender Keys for groups, SPQR.

package require tacky::xmpp
package require tacky::crypto
package require tacky::omemo
package provide tacky::xmpp::signal 0.1

namespace eval ::tacky::xmpp::signal {
    variable NS urn:tacky:signal-e2e:0
    # Envelope.Type of Signal's service protocol, by the names the XML uses.
    variable TYPES {ciphertext 1 prekey 3 unidentified 6 plaintext 8}
    variable RECEIPTS {delivery 0 read 1 viewed 2}
    variable TYPING {started 0 stopped 1}
    # A content above this is refused before it is parsed (Signal's own
    # limit for a message's content is 256 KiB).
    variable MAX_CONTENT 262144
}

proc ::tacky::xmpp::signal::Fail {code msg} {
    return -code error -level 2 -errorcode [list SIGNAL $code] $msg
}

# ---- keys -------------------------------------------------------------------

proc ::tacky::xmpp::signal::key33 {raw} {
    if {[string length $raw] != 32} { Fail ENCODING "a public key is 32 bytes" }
    return \x05$raw
}

proc ::tacky::xmpp::signal::key32 {key} {
    if {[string length $key] != 33 || [string index $key 0] ne "\x05"} {
        Fail ENCODING "a Signal public key is 33 bytes beginning 0x05"
    }
    string range $key 1 end
}

proc ::tacky::xmpp::signal::B64 {text} {
    if {[catch {binary decode base64 -strict [string trim $text]} bytes]} {
        Fail ENCODING "not base64"
    }
    return $bytes
}

proc ::tacky::xmpp::signal::Int {v what {min 0} {max 4294967295}} {
    if {![string is entier -strict $v] || $v < $min || $v > $max} {
        Fail ENCODING "$what is not an integer from $min to $max"
    }
    return [expr {$v + 0}]
}

# ---- padding ----------------------------------------------------------------

proc ::tacky::xmpp::signal::pad {bytes} {
    set n [string length $bytes]
    # PushTransportDetails: getPaddedMessageLength(n + 1) - 1, where
    # getPaddedMessageLength(L) rounds L + 1 up to a multiple of 160.
    set total [expr {(($n + 2 + 159) / 160) * 160 - 1}]
    return $bytes\x80[string repeat \x00 [expr {$total - $n - 1}]]
}

proc ::tacky::xmpp::signal::unpad {bytes} {
    for {set i [expr {[string length $bytes] - 1}]} {$i >= 0} {incr i -1} {
        set c [string index $bytes $i]
        if {$c eq "\x80"} { return [string range $bytes 0 [expr {$i - 1}]] }
        if {$c ne "\x00"} { return $bytes }
    }
    return $bytes
}

# ---- protobuf (the few shapes Content needs) -------------------------------

proc ::tacky::xmpp::signal::Varint {n} {
    if {$n < 0} { set n [expr {$n & 0xFFFFFFFFFFFFFFFF}] }
    set out ""
    while 1 {
        set b [expr {$n & 0x7F}]
        set n [expr {$n >> 7}]
        if {$n} {
            append out [binary format c [expr {$b | 0x80}]]
        } else {
            append out [binary format c $b]
            return $out
        }
    }
}

proc ::tacky::xmpp::signal::FieldVarint {field n} {
    string cat [Varint [expr {$field << 3}]] [Varint $n]
}

proc ::tacky::xmpp::signal::FieldBytes {field bytes} {
    string cat [Varint [expr {($field << 3) | 2}]] [Varint [string length $bytes]] $bytes
}

# BYTES as {field wiretype value ..}, a varint's value an integer, a
# length-delimited one bytes, a fixed one its bytes.
proc ::tacky::xmpp::signal::Fields {bytes} {
    set out {}
    set i 0
    set n [string length $bytes]
    while {$i < $n} {
        set key [ReadVarint $bytes i]
        set field [expr {$key >> 3}]
        set wt [expr {$key & 7}]
        if {$field == 0} { Fail ENCODING "protobuf field 0" }
        switch -- $wt {
            0 { set v [ReadVarint $bytes i] }
            1 - 5 {
                set len [expr {$wt == 1 ? 8 : 4}]
                if {$i + $len > $n} { Fail ENCODING "protobuf runs short" }
                set v [string range $bytes $i [expr {$i + $len - 1}]]
                incr i $len
            }
            2 {
                set len [ReadVarint $bytes i]
                if {$len > $n - $i} { Fail ENCODING "protobuf runs short" }
                set v [string range $bytes $i [expr {$i + $len - 1}]]
                incr i $len
            }
            default { Fail ENCODING "protobuf wire type $wt" }
        }
        lappend out $field $wt $v
    }
    return $out
}

proc ::tacky::xmpp::signal::ReadVarint {bytes iVar} {
    upvar 1 $iVar i
    set v 0
    set shift 0
    set n [string length $bytes]
    while 1 {
        if {$i >= $n || $shift > 63} { Fail ENCODING "a bad protobuf varint" }
        binary scan [string index $bytes $i] cu b
        incr i
        set v [expr {$v | (($b & 0x7F) << $shift)}]
        if {!($b & 0x80)} { return $v }
        incr shift 7
    }
}

# ---- Content ----------------------------------------------------------------

# Signal's SignalService.proto: Content { dataMessage 1, nullMessage 4,
# receiptMessage 5, typingMessage 6 }; DataMessage { body 1, expireTimer 5,
# profileKey 6, timestamp 7 }; ReceiptMessage { type 1, timestamp 2
# (repeated) }; TypingMessage { timestamp 1, action 2 }; NullMessage
# { padding 1 }.
proc ::tacky::xmpp::signal::content_encode {content} {
    variable RECEIPTS
    variable TYPING
    switch -- [dict get $content kind] {
        data {
            set m [FieldBytes 1 [encoding convertto utf-8 [dict getdef $content body ""]]]
            if {[dict getdef $content expire_timer 0] > 0} {
                append m [FieldVarint 5 [dict get $content expire_timer]]
            }
            if {[dict getdef $content profile_key ""] ne ""} {
                append m [FieldBytes 6 [dict get $content profile_key]]
            }
            append m [FieldVarint 7 [dict get $content timestamp]]
            return [FieldBytes 1 $m]
        }
        receipt {
            set m [FieldVarint 1 [dict get $RECEIPTS [dict get $content type]]]
            foreach ts [dict get $content timestamps] { append m [FieldVarint 2 $ts] }
            return [FieldBytes 5 $m]
        }
        typing {
            set m [FieldVarint 1 [dict get $content timestamp]]
            append m [FieldVarint 2 [dict get $TYPING [dict get $content action]]]
            return [FieldBytes 6 $m]
        }
        null {
            return [FieldBytes 4 [FieldBytes 1 [dict getdef $content padding ""]]]
        }
        default { error "content_encode: no kind [dict get $content kind]" }
    }
}

proc ::tacky::xmpp::signal::content_decode {bytes} {
    variable MAX_CONTENT
    variable RECEIPTS
    variable TYPING
    if {[string length $bytes] > $MAX_CONTENT} { Fail ENCODING "a content above $MAX_CONTENT bytes" }
    set seen {}
    set out ""
    foreach {f wt v} [Fields $bytes] {
        lappend seen $f
        if {$out ne "" || $wt != 2} continue
        switch -- $f {
            1 {
                set out [dict create kind data body "" timestamp 0 expire_timer 0 profile_key ""]
                foreach {g gw gv} [Fields $v] {
                    switch -- "$g/$gw" {
                        1/2 {
                            if {[catch {encoding convertfrom -profile strict utf-8 $gv} body]} {
                                Fail ENCODING "a body that is not UTF-8"
                            }
                            dict set out body $body
                        }
                        5/0 { dict set out expire_timer $gv }
                        6/2 { dict set out profile_key $gv }
                        7/0 { dict set out timestamp $gv }
                    }
                }
            }
            4 {
                set out [dict create kind null padding ""]
                foreach {g gw gv} [Fields $v] {
                    if {$g == 1 && $gw == 2} { dict set out padding $gv }
                }
            }
            5 {
                set out [dict create kind receipt type delivery timestamps {}]
                foreach {g gw gv} [Fields $v] {
                    switch -- "$g/$gw" {
                        1/0 {
                            foreach {name n} $RECEIPTS { if {$n == $gv} { dict set out type $name } }
                        }
                        2/0 { dict lappend out timestamps $gv }
                    }
                }
            }
            6 {
                set out [dict create kind typing action started timestamp 0]
                foreach {g gw gv} [Fields $v] {
                    switch -- "$g/$gw" {
                        1/0 { dict set out timestamp $gv }
                        2/0 {
                            foreach {name n} $TYPING { if {$n == $gv} { dict set out action $name } }
                        }
                    }
                }
            }
        }
    }
    if {$out eq ""} { return [dict create kind other fields $seen] }
    return $out
}

# ---- keys and bundles in XML -----------------------------------------------

proc ::tacky::xmpp::signal::keys_node {store args} {
    variable NS
    array set o {-identity aci -prekeys -1}
    array set o $args
    foreach k {-registration_id -device_id} {
        if {![info exists o($k)]} { error "keys_node: $k is required" }
    }
    set b [::tacky::omemo::ratchet store bundle $store]
    set spk [dict get $b signed_prekey]
    set pks [dict get $b prekeys]
    if {$o(-prekeys) >= 0} { set pks [lrange $pks 0 [expr {$o(-prekeys) - 1}]] }
    j keys -ns $NS -identity $o(-identity) -registration_id $o(-registration_id) \
        -device_id $o(-device_id) {
        j identity -body [binary encode base64 [key33 [dict get $b identity]]]
        j signed-prekey -id [dict get $spk id] \
            -signature [binary encode base64 [dict get $spk signature]] \
            -body [binary encode base64 [key33 [dict get $spk key]]]
        foreach pk $pks {
            j prekey -id [dict get $pk id] -body [binary encode base64 [key33 [dict get $pk key]]]
        }
    }
}

proc ::tacky::xmpp::signal::ParsePrekey {node {signed 0}} {
    set pk [dict create id [Int [xsearch $node -get @id] "a pre-key id" 0 16777215] \
        key [B64 [xsearch $node -get body]]]
    key32 [dict get $pk key]
    if {$signed} {
        set sig [B64 [xsearch $node -get @signature]]
        if {[string length $sig] != 64} { Fail ENCODING "a signature is 64 bytes" }
        dict set pk signature $sig
    }
    return $pk
}

proc ::tacky::xmpp::signal::parse_keys {node} {
    variable NS
    if {[dict get $node tag] ne "keys" || [dict get $node ns] ne $NS} {
        Fail ENCODING "not a <keys/> of $NS"
    }
    set kind [xsearch $node -get @identity]
    if {$kind ni {aci pni}} { Fail ENCODING "identity is aci or pni" }
    set identity [B64 [xsearch $node identity -get body]]
    key32 $identity
    set spk [lindex [xsearch $node signed-prekey] 0]
    if {$spk eq ""} { Fail ENCODING "no signed pre-key" }
    set out [dict create identity_kind $kind \
        registration_id [Int [xsearch $node -get @registration_id] "registration_id" 1 16383] \
        device_id [Int [xsearch $node -get @device_id] "device_id" 1 2147483647] \
        identity $identity signed_prekey [ParsePrekey $spk 1] prekeys {} kyber_prekeys {}]
    foreach pk [xsearch $node prekey] { dict lappend out prekeys [ParsePrekey $pk] }
    foreach kp [xsearch $node kyber-prekey] {
        dict lappend out kyber_prekeys [dict create id [Int [xsearch $kp -get @id] "a pre-key id" 0 16777215] \
            key [B64 [xsearch $kp -get body]] signature [B64 [xsearch $kp -get @signature]] \
            last_resort [expr {[xsearch $kp -get @last_resort] in {true 1}}]]
    }
    return $out
}

proc ::tacky::xmpp::signal::bundles_node {identity devices} {
    variable NS
    j bundles -ns $NS {
        j identity -body [binary encode base64 $identity]
        foreach d $devices {
            j device -id [dict get $d device_id] -registration_id [dict get $d registration_id] {
                set spk [dict get $d signed_prekey]
                j signed-prekey -id [dict get $spk id] \
                    -signature [binary encode base64 [dict get $spk signature]] \
                    -body [binary encode base64 [dict get $spk key]]
                set pk [dict getdef $d prekey {}]
                if {[llength $pk]} {
                    j prekey -id [dict get $pk id] -body [binary encode base64 [dict get $pk key]]
                }
                set kp [dict getdef $d kyber_prekey {}]
                if {[llength $kp]} {
                    j kyber-prekey -id [dict get $kp id] \
                        -signature [binary encode base64 [dict get $kp signature]] \
                        -body [binary encode base64 [dict get $kp key]]
                }
            }
        }
    }
}

proc ::tacky::xmpp::signal::parse_bundles {node} {
    variable NS
    if {[dict get $node tag] ne "bundles" || [dict get $node ns] ne $NS} {
        Fail ENCODING "not a <bundles/> of $NS"
    }
    set identity [B64 [xsearch $node identity -get body]]
    key32 $identity
    set out {}
    foreach d [xsearch $node device] {
        set spk [lindex [xsearch $d signed-prekey] 0]
        if {$spk eq ""} { Fail ENCODING "a device with no signed pre-key" }
        set pk [lindex [xsearch $d prekey] 0]
        set kp [lindex [xsearch $d kyber-prekey] 0]
        lappend out [dict create \
            device_id [Int [xsearch $d -get @id] "a device id" 1 2147483647] \
            registration_id [Int [xsearch $d -get @registration_id] "registration_id" 1 16383] \
            identity $identity signed_prekey [ParsePrekey $spk 1] \
            prekey [expr {$pk eq "" ? {} : [ParsePrekey $pk]}] \
            kyber_prekey [expr {$kp eq "" ? {} : [dict create \
                id [Int [xsearch $kp -get @id] "a pre-key id" 0 16777215] \
                key [B64 [xsearch $kp -get body]] signature [B64 [xsearch $kp -get @signature]]]}]]
    }
    return $out
}

# ---- the session ------------------------------------------------------------

proc ::tacky::xmpp::signal::session_start {store bundle} {
    set spk [dict get $bundle signed_prekey]
    set args [list -identity [key32 [dict get $bundle identity]] \
        -signed_prekey [dict create id [dict get $spk id] key [key32 [dict get $spk key]] \
            signature [dict get $spk signature]]]
    set pk [dict getdef $bundle prekey {}]
    if {[llength $pk]} {
        lappend args -prekey [dict create id [dict get $pk id] key [key32 [dict get $pk key]]]
    }
    try {
        ::tacky::omemo::ratchet session initiate $store {*}$args
    } trap {TACKY tacky::omemo} {msg opts} {
        Fail [lindex [dict get $opts -errorcode] 3] "the bundle does not start a session: $msg"
    }
}

proc ::tacky::xmpp::signal::encrypt {session store content} {
    set r [::tacky::omemo::ratchet session encrypt_key $session $store [pad $content]]
    dict create type [expr {[dict get $r prekey] ? "prekey" : "ciphertext"}] body [dict get $r bytes]
}

proc ::tacky::xmpp::signal::decrypt {store session type body} {
    switch -- $type {
        prekey - ciphertext {}
        default { Fail UNSUPPORTED "an envelope of type $type is not opened here" }
    }
    if {$session eq ""} {
        if {$type ne "prekey"} { Fail NO_SESSION "a message from a device we have no session with" }
        set r [::tacky::omemo::ratchet session accept $store $body]
        set session [dict get $r session]
    } else {
        set r [::tacky::omemo::ratchet session decrypt_key $session $store $body \
            [expr {$type eq "prekey"}]]
    }
    dict create session $session content [unpad [dict get $r key_material]] \
        used_prekey [dict get $r used_prekey]
}

# ---- sends and envelopes ----------------------------------------------------

proc ::tacky::xmpp::signal::message_node {device registration type body} {
    variable TYPES
    if {![dict exists $TYPES $type]} { error "message_node: no type $type" }
    j message -device $device -registration_id $registration -type $type \
        -body [binary encode base64 $body]
}

proc ::tacky::xmpp::signal::send_node {timestamp messages args} {
    variable NS
    array set o {-urgent 1}
    array set o $args
    j send -ns $NS -timestamp $timestamp -urgent [expr {$o(-urgent) ? "true" : "false"}] {
        foreach m $messages { j #as-is $m }
    }
}

proc ::tacky::xmpp::signal::parse_send {node} {
    variable NS
    variable TYPES
    if {[dict get $node tag] ne "send" || [dict get $node ns] ne $NS} {
        Fail ENCODING "not a <send/> of $NS"
    }
    set out [dict create timestamp [Int [xsearch $node -get @timestamp] timestamp 0 [expr {2**63 - 1}]] \
        urgent [expr {[xsearch $node -get @urgent] ne "false"}] messages {}]
    foreach m [xsearch $node message] {
        set type [xsearch $m -get @type]
        if {![dict exists $TYPES $type]} { Fail ENCODING "a message of type $type" }
        dict lappend out messages [dict create \
            device [Int [xsearch $m -get @device] "a device id" 1 2147483647] \
            registration_id [Int [xsearch $m -get @registration_id] "registration_id" 0 16383] \
            type $type body [B64 [xsearch $m -get body]]]
    }
    return $out
}

proc ::tacky::xmpp::signal::envelope_node {env} {
    variable NS
    variable TYPES
    set type [dict get $env type]
    if {![dict exists $TYPES $type]} { error "envelope_node: no type $type" }
    set attrs [list -type $type]
    if {$type ne "unidentified"} {
        lappend attrs -source [dict get $env source] -source_device [dict get $env source_device]
    }
    lappend attrs -timestamp [dict get $env timestamp] \
        -server_timestamp [dict getdef $env server_timestamp [dict get $env timestamp]] \
        -guid [dict get $env guid] -urgent [expr {[dict getdef $env urgent 1] ? "true" : "false"}]
    j envelope -ns $NS {*}$attrs -body [binary encode base64 [dict get $env body]]
}

proc ::tacky::xmpp::signal::parse_envelope {node} {
    variable NS
    variable TYPES
    if {[dict get $node tag] ne "envelope" || [dict get $node ns] ne $NS} {
        Fail ENCODING "not an <envelope/> of $NS"
    }
    set type [xsearch $node -get @type]
    if {![dict exists $TYPES $type]} { Fail ENCODING "an envelope of type $type" }
    set out [dict create type $type source "" source_device 0 \
        timestamp [Int [xsearch $node -get @timestamp] timestamp 0 [expr {2**63 - 1}]] \
        server_timestamp [Int [xsearch $node -get @server_timestamp] server_timestamp 0 [expr {2**63 - 1}]] \
        guid [xsearch $node -get @guid] urgent [expr {[xsearch $node -get @urgent] ne "false"}] \
        body [B64 [xsearch $node -get body]]]
    if {$type ne "unidentified"} {
        set src [xsearch $node -get @source]
        if {$src eq ""} { Fail ENCODING "an envelope of type $type names no source" }
        dict set out source $src
        dict set out source_device [Int [xsearch $node -get @source_device] "a device id" 1 2147483647]
    }
    return $out
}

# ---- safety numbers ---------------------------------------------------------

proc ::tacky::xmpp::signal::Half {id key} {
    if {[string length $key] == 32} { set key [key33 $key] }
    key32 $key
    # The first round hashes version || key || id || key, as libsignal's.
    set h [::tacky::crypto::digest sha-512 [string cat \x00\x00 $key $id $key]]
    for {set i 1} {$i < 5200} {incr i} {
        set h [::tacky::crypto::digest sha-512 $h$key]
    }
    set out ""
    for {set c 0} {$c < 6} {incr c} {
        binary scan [string range $h [expr {$c * 5}] [expr {$c * 5 + 4}]] cu5 b
        set v 0
        foreach x $b { set v [expr {($v << 8) | $x}] }
        append out [format %05d [expr {$v % 100000}]]
    }
    return $out
}

proc ::tacky::xmpp::signal::safety_number {localId localKey remoteId remoteKey} {
    set l [Half $localId $localKey]
    set r [Half $remoteId $remoteKey]
    # Not through expr: its result is a number when it reads as one, and the
    # sixty digits would lose a leading zero.
    if {[string compare $l $r] <= 0} { return $l$r }
    return $r$l
}
