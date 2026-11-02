# tacky::xmpp::mtproto: the end-to-end protocol of Telegram's secret chats
# (MTProto 2.0, core.telegram.org/api/end-to-end), the protocol only, in Tcl,
# over tacky::crypto's mtproto commands (the Diffie-Hellman checks and
# agreement, the key fingerprint, seal and open). No XMPP, no I/O, no clock
# but the NOW a caller passes, no persistence of its own: one chat's state
# is a dict the caller stores and hands back to every call, since a chat
# outlives the process. The client's module (modules/mtproto.tcl) relays the
# sealed `data` to the entity that serves the contact. Section names in
# quotes are Telegram's documentation's ("Sequence numbers", "Perfect
# Forward Secrecy").
#
#   ::tacky::xmpp::mtproto::create -role creator|recipient -p P -g G
#           ?-random R? ?-peer_value GA?
#       -> a state dict, `state` requested (creator) or offered (recipient).
#          P the 256-byte prime and G the generator of the DH config
#          (checked: a safe prime, G's condition), R its 256 bytes of server
#          entropy (none: zeros). Our exponent is drawn now: `g_a` in the
#          state is OUR public value for either role (the creator's g_a, the
#          recipient's g_b), `a` our exponent until the key exists.
#          -peer_value, for a recipient, the offer's g_a, checked now.
#   ::tacky::xmpp::mtproto::accept STATE G_A ?NOW?
#       -> {state bodies}: the recipient's key from the creator's G_A; the
#          caller answers with the state's `g_a` and `fp`; bodies holds the
#          NotifyLayer service message. A refused G_A raises {MTPROTO DH}.
#   ::tacky::xmpp::mtproto::established STATE G_B FP ?NOW?
#       -> {state bodies}: the creator's key from the peer's G_B, its
#          fingerprint checked against FP ({MTPROTO FINGERPRINT} when it
#          differs, {MTPROTO DH} for a refused G_B); bodies the NotifyLayer.
#   ::tacky::xmpp::mtproto::send STATE MSG
#       -> {state data random_id seq_out}: MSG a decryptedMessage or
#          decryptedMessageService dict (tl::encode's form) sealed under the
#          current key. A missing random_id is drawn; a decryptedMessage
#          without ttl gets the chat's, raised to a media's duration + 1.
#          The constructors follow the layer written (below).
#   ::tacky::xmpp::mtproto::receive STATE DATA ?NOW?
#       -> {state items}, DATA what the peer sent (fingerprint, msg_key,
#          ciphertext). Each item is a dict:
#            kind      message | service | held | dropped | abort | send
#            random_id the message's (message, service, dropped duplicate)
#            seq_in    its out_seq_no
#            msg       the decryptedMessage or decryptedMessageService dict,
#                      older layers' shapes read as the current ones
#            internal  1 for a service message the engine consumed (Resend,
#                      NotifyLayer, the re-keying actions, Noop)
#            send      the bodies to transmit now, in order (Resend
#                      requests, AcceptKey, CommitKey, AbortKey, Noop,
#                      NotifyLayer, a re-key's RequestKey, a resend's copies)
#            reason    dropped: state key crypto parse unknown duplicate
#                      random_bytes (a message that did not parse, or an
#                      envelope with fewer than 15 random bytes, still
#                      uses its seq number: parse, random_bytes)
#                      ended; abort: seq gap resend dh fingerprint
#          An abort leaves the state `ended`; the caller discards the chat.
#   ::tacky::xmpp::mtproto::tick STATE NOW
#       -> {state items}: the gap timer (120 s, then abort), our layer's
#          rise (NotifyLayer), re-keying when due (items of kind send,
#          reason layer | rekey)
#   ::tacky::xmpp::mtproto::resend STATE START END
#       -> {state datas}: our stored messages START..END (out_seq_no
#          values) sealed again under the current key, as bodies;
#          {MTPROTO RESEND} when one is no longer held
#   ::tacky::xmpp::mtproto::set_ttl STATE SECONDS -> {state data random_id seq_out}
#   ::tacky::xmpp::mtproto::delete STATE RANDOM_IDS -> {state data random_id seq_out}
#   ::tacky::xmpp::mtproto::flush STATE -> {state data random_id seq_out}
#       service messages: SetMessageTTL (also the chat's ttl from now),
#       DeleteMessages, FlushHistory
#   ::tacky::xmpp::mtproto::rekey STATE -> {state data random_id seq_out}
#       a RequestKey now ({MTPROTO STATE} while an exchange is in flight)
#   ::tacky::xmpp::mtproto::restore STATE
#       -> the state as a stored blob gave it back, checked: one of this
#          version (`v`, 1) with every key `create` makes is answered as it
#          is (one with no `v` but every key is version 1's); anything else
#          (not a dict, a key missing, a later version) fails closed: every
#          key of a fresh state, the secrets empty, `state` ended and
#          `reason` state, so `receive` drops what comes (never raises)
#   ::tacky::xmpp::mtproto::describe STATE
#       -> dict: state role layer (the layer written) peer_layer key_hash fp
#          exchange use_in use_out seq_in seq_out ttl key_created reason
#   ::tacky::xmpp::mtproto::key_hash KEY -> 36 bytes: SHA-1(KEY)[0..16] ||
#          SHA-256(KEY)[0..20], the original key's, kept for the chat's life
#   ::tacky::xmpp::mtproto::emoji KEY_HASH -> the five emoji of the key
#   ::tacky::xmpp::mtproto::hex KEY_HASH -> the first 32 bytes as hex, four
#          lines of eight, two groups of four
#   ::tacky::xmpp::mtproto::tl::encode DICT -> TL bytes
#   ::tacky::xmpp::mtproto::tl::decode BYTES -> a dict {_ NAME field value
#          ...}; `flags` is kept as read; a `true` flag is 1 when set and
#          absent when not; long as a signed decimal, bytes raw, string
#          decoded from UTF-8, Vector a list. An unknown constructor where
#          nothing follows it decodes as {_ unknown id N raw BYTES} (at the
#          top, or a new media type ending a message); elsewhere, or past a
#          bound (nesting 8, vectors 1024, strings 1 MiB), {MTPROTO PARSE}.
#   ::tacky::xmpp::mtproto::tl::decodeLayer BYTES -> a decryptedMessageLayer
#          as decode reads it, except that a `message` that does not decode
#          (or leaves bytes over) is {_ unknown id N raw BYTES why parse}:
#          the envelope's seq numbers are read whatever its message says.
#          {MTPROTO PARSE} only for the envelope itself.
#
# A body (each element of bodies, datas and an item's send) is a dict
# {data DATA random_id ID seq_out N service 0|1}: `data` goes to the peer as
# Telegram's sendEncrypted* data, through sendEncryptedService when
# `service` is 1.
#
# The rules, from Telegram's documentation and Telegram for Android's
# SecretChatHelper where the documentation is silent:
#   - x is 0 for the creator's messages and 8 for the other party's.
#   - Layers: we announce 144 (NotifyLayer, at establishment and when ours
#     rises); the peer's is 46 until it says; the layer written is
#     min(ours, max(46, peer's)) and below 73 the layer-46 shapes are sent
#     (decryptedMessage46, a document's int size, the old video attribute).
#     A NotifyLayer only ever raises the peer's layer (as TDLib's and
#     Telegram for Android's do), never aborts: Telegram for iOS and macOS
#     (TelegramCore, ManagedSecretChatOutgoingOperations.swift) announce 46
#     as their first message after accepting and 144 only once they have
#     read ours, so refusing a low announcement killed every chat with them
#     at its first message (2026-10-27). Below 46 the floor holds.
#   - Sequence numbers: the creator sends out_seq_no 1, 3, 5 and in_seq_no
#     0, 2, 4; the other 0, 2, 4 and 1, 3, 5. A wrong parity, an in_seq_no
#     that falls or passes what we sent, aborts (`seq`). A message past the
#     one expected is held (64 at most) and each hole asked for with one
#     Resend; a 65th held message, or a hole open for 120 s, aborts (`gap`).
#     A message that decrypts but does not parse uses its seq number and is
#     dropped (`parse`), as is an envelope with under 15 random bytes. Below the expected:
#     a duplicate, dropped, as is a repeated random_id (1024 remembered).
#     The last 128 sent envelopes are kept for the peer's Resend; a range
#     no longer kept aborts (`resend`).
#   - Re-keying: when no exchange is in flight and 100 messages were sealed
#     or 120 opened under the key, or it is a week old and sealed at least
#     one; the larger exchange_id wins two crossing requests (equal: both
#     dropped); a refused g_a or g_b, or a fingerprint that is not the
#     key's, is answered with AbortKey, and the second failure in a row
#     aborts (`dh`, `fingerprint`); the requester switches after sending
#     CommitKey (Telegram for Android waits for the first message under the
#     new key; either way the accepter can open what follows);
#     the accepter on CommitKey (then Noop) or on the first message under
#     the new key. The old key opens late messages until one under the new
#     key arrived and no hole is open.
#
# Errors raise with -errorcode {MTPROTO STATE ...} (not allowed now),
# {MTPROTO ARG ...}, {MTPROTO DH}, {MTPROTO FINGERPRINT}, {MTPROTO RESEND},
# {MTPROTO PARSE} (tl::decode); `receive` never raises on what the peer sent.
#
# The emoji table is Telegram for Android's EmojiData.emojiSecret
# (DrKLO/Telegram, TMessagesProj/src/main/java/org/telegram/messenger/
# EmojiData.java, "licensed under GNU GPL v. 2 or later", Copyright Nikolai
# Kudashov, 2013-2018), copied verbatim: its order and length are part of the
# function, so the five emoji match what the peer's app shows.

package require tacky::crypto
package provide tacky::xmpp::mtproto 0.1

namespace eval ::tacky::xmpp::mtproto {
    variable LAYER 144
    variable LAYER_START 46
    variable OUTBOX_MAX 128
    variable HELD_MAX 64
    variable SEEN_MAX 1024
    variable GAP_TIMEOUT 120
    variable REKEY_OUT 100
    variable REKEY_IN 120
    variable REKEY_AGE [expr {7 * 86400}]

    variable EMOJI {
        😉 😍 😛 😭 😱 😡 😎 😴 😵 😈 😬 😇 😏 👮 👷 💂 👶 👨 👩 👴 👵 😻 😽 🙀 👺 🙈 🙉 🙊 💀 👽 💩 🔥 💥
        💤 👂 👀 👃 👅 👄 👍 👎 👌 👊 ✌ ✋ 👐 👆 👇 👉 👈 🙏 👏 💪 🚶 🏃 💃 👫 👪 👬 👭 💅 🎩 👑 👒 👟 👞
        👠 👕 👗 👖 👙 👜 👓 🎀 💄 💛 💙 💜 💚 💍 💎 🐶 🐺 🐱 🐭 🐹 🐰 🐸 🐯 🐨 🐻 🐷 🐮 🐗 🐴 🐑 🐘 🐼 🐧
        🐥 🐔 🐍 🐢 🐛 🐝 🐜 🐞 🐌 🐙 🐚 🐟 🐬 🐋 🐐 🐊 🐫 🍀 🌹 🌻 🍁 🌾 🍄 🌵 🌴 🌳 🌞 🌚 🌙 🌎 🌋 ⚡ ☔ ❄
        ⛄ 🌀 🌈 🌊 🎓 🎆 🎃 👻 🎅 🎄 🎁 🎈 🔮 🎥 📷 💿 💻 ☎ 📡 📺 📻 🔉 🔔 ⏳ ⏰ ⌚ 🔒 🔑 🔎 💡 🔦 🔌 🔋 🚿
        🚽 🔧 🔨 🚪 🚬 💣 🔫 🔪 💊 💉 💰 💵 💳 ✉ 📫 📦 📅 📁 ✂ 📌 📎 ✒ ✏ 📐 📚 🔬 🔭 🎨 🎬 🎤 🎧 🎵 🎹 🎻 🎺
        🎸 👾 🎮 🃏 🎲 🎯 🏈 🏀 ⚽ ⚾ 🎾 🎱 🏉 🎳 🏁 🏇 🏆 🏊 🏄 ☕ 🍼 🍺 🍷 🍴 🍕 🍔 🍟 🍗 🍱 🍚 🍜 🍡 🍳 🍞 🍩
        🍦 🎂 🍰 🍪 🍫 🍭 🍯 🍎 🍏 🍊 🍋 🍒 🍇 🍉 🍓 🍑 🍌 🍐 🍍 🍆 🍅 🌽 🏡 🏥 🏦 ⛪ 🏰 ⛺ 🏭 🗻 🗽 🎠 🎡 ⛲ 🎢
        🚢 🚤 ⚓ 🚀 ✈ 🚁 🚂 🚋 🚎 🚌 🚙 🚗 🚕 🚛 🚨 🚔 🚒 🚑 🚲 🚠 🚜 🚦 ⚠ 🚧 ⛽ 🎰 🗿 🎪 🎭 🇯🇵 🇰🇷 🇩🇪 🇨🇳 🇺🇸 🇫🇷 🇪🇸
        🇮🇹 🇷🇺 🇬🇧 1⃣ 2⃣ 3⃣ 4⃣ 5⃣ 6⃣ 7⃣ 8⃣ 9⃣ 0⃣ 🔟 ❗ ❓ ♥ ♦ 💯 🔗 🔱 🔴 🔵 🔶 🔷
    }
}

namespace eval ::tacky::xmpp::mtproto::tl {
    # The constructors of section 1.3, in the end-to-end schema's notation
    # (core.telegram.org/schema/end-to-end; gotd's _schema/encrypted.tl).
    # A layer suffix names an older shape that is read (and sent below its
    # layer): decryptedMessage46 is layer 45's decryptedMessage, and so on.
    variable SCHEMA {
        decryptedMessageLayer#1be31789 random_bytes:bytes layer:int in_seq_no:int out_seq_no:int message:DecryptedMessage = DecryptedMessageLayer
        decryptedMessage#91cc4674 flags:# no_webpage:flags.1?true silent:flags.5?true random_id:long ttl:int message:string media:flags.9?DecryptedMessageMedia entities:flags.7?Vector<MessageEntity> via_bot_name:flags.11?string reply_to_random_id:flags.3?long grouped_id:flags.17?long = DecryptedMessage
        decryptedMessage46#36b091de flags:# random_id:long ttl:int message:string media:flags.9?DecryptedMessageMedia entities:flags.7?Vector<MessageEntity> via_bot_name:flags.11?string reply_to_random_id:flags.3?long = DecryptedMessage
        decryptedMessageService#73164160 random_id:long action:DecryptedMessageAction = DecryptedMessage

        decryptedMessageMediaEmpty#89f5c4a = DecryptedMessageMedia
        decryptedMessageMediaPhoto#f1fa8d78 thumb:bytes thumb_w:int thumb_h:int w:int h:int size:int key:bytes iv:bytes caption:string = DecryptedMessageMedia
        decryptedMessageMediaVideo#970c8c0e thumb:bytes thumb_w:int thumb_h:int duration:int mime_type:string w:int h:int size:int key:bytes iv:bytes caption:string = DecryptedMessageMedia
        decryptedMessageMediaDocument#6abd9782 thumb:bytes thumb_w:int thumb_h:int mime_type:string size:long key:bytes iv:bytes attributes:Vector<DocumentAttribute> caption:string = DecryptedMessageMedia
        decryptedMessageMediaDocument46#7afe8ae2 thumb:bytes thumb_w:int thumb_h:int mime_type:string size:int key:bytes iv:bytes attributes:Vector<DocumentAttribute> caption:string = DecryptedMessageMedia
        decryptedMessageMediaAudio#57e0a9cb duration:int mime_type:string size:int key:bytes iv:bytes = DecryptedMessageMedia
        decryptedMessageMediaGeoPoint#35480a59 lat:double long:double = DecryptedMessageMedia
        decryptedMessageMediaContact#588a0a97 phone_number:string first_name:string last_name:string user_id:int = DecryptedMessageMedia
        decryptedMessageMediaVenue#8a0df56f lat:double long:double title:string address:string provider:string venue_id:string = DecryptedMessageMedia
        decryptedMessageMediaWebPage#e50511d8 url:string = DecryptedMessageMedia
        decryptedMessageMediaExternalDocument#fa95b0dd id:long access_hash:long date:int mime_type:string size:int thumb:PhotoSize dc_id:int attributes:Vector<DocumentAttribute> = DecryptedMessageMedia

        documentAttributeImageSize#6c37c15c w:int h:int = DocumentAttribute
        documentAttributeAnimated#11b58939 = DocumentAttribute
        documentAttributeSticker#3a556302 alt:string stickerset:InputStickerSet = DocumentAttribute
        documentAttributeVideo#ef02ce6 flags:# round_message:flags.0?true duration:int w:int h:int = DocumentAttribute
        documentAttributeVideo23#5910cccb duration:int w:int h:int = DocumentAttribute
        documentAttributeAudio#9852f9c6 flags:# voice:flags.10?true duration:int title:flags.0?string performer:flags.1?string waveform:flags.2?bytes = DocumentAttribute
        documentAttributeAudio45#ded218e0 duration:int title:string performer:string = DocumentAttribute
        documentAttributeFilename#15590068 file_name:string = DocumentAttribute

        inputStickerSetShortName#861cc8a0 short_name:string = InputStickerSet
        inputStickerSetEmpty#ffb62b95 = InputStickerSet
        photoSizeEmpty#e17e23c type:string = PhotoSize
        photoSize#77bfb61b type:string location:FileLocation w:int h:int size:int = PhotoSize
        photoCachedSize#e9a734fa type:string location:FileLocation w:int h:int bytes:bytes = PhotoSize
        fileLocationUnavailable#7c596b46 volume_id:long local_id:int secret:long = FileLocation
        fileLocation#53d69076 dc_id:int volume_id:long local_id:int secret:long = FileLocation

        messageEntityUnknown#bb92ba95 offset:int length:int = MessageEntity
        messageEntityMention#fa04579d offset:int length:int = MessageEntity
        messageEntityHashtag#6f635b0d offset:int length:int = MessageEntity
        messageEntityBotCommand#6cef8ac7 offset:int length:int = MessageEntity
        messageEntityUrl#6ed02538 offset:int length:int = MessageEntity
        messageEntityEmail#64e475c2 offset:int length:int = MessageEntity
        messageEntityBold#bd610bc9 offset:int length:int = MessageEntity
        messageEntityItalic#826f8b60 offset:int length:int = MessageEntity
        messageEntityCode#28a20571 offset:int length:int = MessageEntity
        messageEntityPre#73924be0 offset:int length:int language:string = MessageEntity
        messageEntityTextUrl#76a6d327 offset:int length:int url:string = MessageEntity
        messageEntityMentionName#352dca58 offset:int length:int user_id:int = MessageEntity
        messageEntityPhone#9b69e34b offset:int length:int = MessageEntity
        messageEntityCashtag#4c4e743f offset:int length:int = MessageEntity
        messageEntityBankCard#761e6af4 offset:int length:int = MessageEntity
        messageEntityUnderline#9c4e7e8b offset:int length:int = MessageEntity
        messageEntityStrike#bf0693d4 offset:int length:int = MessageEntity
        messageEntityBlockquote#20df5d0 offset:int length:int = MessageEntity
        messageEntitySpoiler#32ca960f offset:int length:int = MessageEntity
        messageEntityCustomEmoji#c8cf05f8 offset:int length:int document_id:long = MessageEntity

        decryptedMessageActionSetMessageTTL#a1733aec ttl_seconds:int = DecryptedMessageAction
        decryptedMessageActionReadMessages#c4f40be random_ids:Vector<long> = DecryptedMessageAction
        decryptedMessageActionDeleteMessages#65614304 random_ids:Vector<long> = DecryptedMessageAction
        decryptedMessageActionScreenshotMessages#8ac1f475 random_ids:Vector<long> = DecryptedMessageAction
        decryptedMessageActionFlushHistory#6719e45c = DecryptedMessageAction
        decryptedMessageActionResend#511110b0 start_seq_no:int end_seq_no:int = DecryptedMessageAction
        decryptedMessageActionNotifyLayer#f3048883 layer:int = DecryptedMessageAction
        decryptedMessageActionTyping#ccb27641 action:SendMessageAction = DecryptedMessageAction
        decryptedMessageActionRequestKey#f3c9611b exchange_id:long g_a:bytes = DecryptedMessageAction
        decryptedMessageActionAcceptKey#6fe1735b exchange_id:long g_b:bytes key_fingerprint:long = DecryptedMessageAction
        decryptedMessageActionAbortKey#dd05ec6b exchange_id:long = DecryptedMessageAction
        decryptedMessageActionCommitKey#ec2e0b9b exchange_id:long key_fingerprint:long = DecryptedMessageAction
        decryptedMessageActionNoop#a82fdd63 = DecryptedMessageAction

        sendMessageTypingAction#16bf744e = SendMessageAction
        sendMessageCancelAction#fd5ec8f5 = SendMessageAction
        sendMessageRecordVideoAction#a187d66f = SendMessageAction
        sendMessageUploadVideoAction#92042ff7 = SendMessageAction
        sendMessageRecordAudioAction#d52f73f7 = SendMessageAction
        sendMessageUploadAudioAction#e6ac8a6f = SendMessageAction
        sendMessageUploadPhotoAction#990a3c1a = SendMessageAction
        sendMessageUploadDocumentAction#8faee98e = SendMessageAction
        sendMessageGeoLocationAction#176f8ba1 = SendMessageAction
        sendMessageChooseContactAction#628cbc6f = SendMessageAction
        sendMessageRecordRoundAction#88f27fbc = SendMessageAction
        sendMessageUploadRoundAction#bb718624 = SendMessageAction
    }
    variable VECTOR 0x1cb5c415
    variable MAX_DEPTH 8
    variable MAX_VECTOR 1024
    variable MAX_BYTES 1048576
    # name -> dict {id N type T fields {{name type bit} ...}}; id -> name
    variable C
    variable ID
    array set C {}
    array set ID {}
    # The reader's bytes and position (decode is not re-entered).
    variable B ""
    variable AT 0
}

# ---------------------------------------------------------------------------
# The TL codec
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::mtproto::tl::Load {} {
    variable SCHEMA
    variable C
    variable ID
    foreach line [split $SCHEMA \n] {
        set line [string trim $line]
        if {$line eq ""} continue
        set words [regexp -all -inline {\S+} $line]
        regexp {^([A-Za-z0-9_]+)#([0-9a-f]+)$} [lindex $words 0] -> name hexid
        set id [expr {"0x$hexid" + 0}]
        set fields {}
        foreach w [lrange $words 1 end-2] {
            regexp {^([a-z_0-9]+):(.+)$} $w -> fname ftype
            set bit ""
            regexp {^flags\.([0-9]+)\?(.+)$} $ftype -> bit ftype
            lappend fields [list $fname $ftype $bit]
        }
        set C($name) [dict create id $id type [lindex $words end] fields $fields]
        set ID($id) $name
    }
}
::tacky::xmpp::mtproto::tl::Load

proc ::tacky::xmpp::mtproto::tl::Parse {msg} {
    return -code error -errorcode {MTPROTO PARSE} $msg
}
proc ::tacky::xmpp::mtproto::tl::Arg {msg} {
    return -code error -errorcode {MTPROTO ARG} $msg
}

proc ::tacky::xmpp::mtproto::tl::Take {n} {
    variable B
    variable AT
    if {$n < 0 || $AT + $n > [string length $B]} { Parse "short TL object" }
    set s [string range $B $AT [expr {$AT + $n - 1}]]
    incr AT $n
    return $s
}
proc ::tacky::xmpp::mtproto::tl::ReadU32 {} {
    binary scan [Take 4] iu v
    return $v
}
proc ::tacky::xmpp::mtproto::tl::ReadBytes {} {
    variable MAX_BYTES
    binary scan [Take 1] cu n
    if {$n == 255} { Parse "bad length byte" }
    set head 1
    if {$n == 254} {
        binary scan [Take 3]\x00 iu n
        set head 4
    }
    if {$n > $MAX_BYTES} { Parse "string too long" }
    set s [Take $n]
    Take [expr {(4 - ($head + $n) % 4) % 4}]
    return $s
}

# Whether no field after index i of `fields` has bytes under `flags`.
proc ::tacky::xmpp::mtproto::tl::NothingAfter {fields i flags} {
    foreach f [lrange $fields [expr {$i + 1}] end] {
        lassign $f fname ftype bit
        if {$ftype eq "true"} continue
        if {$bit ne "" && !($flags & (1 << $bit))} continue
        return 0
    }
    return 1
}

proc ::tacky::xmpp::mtproto::tl::ReadValue {type depth tail} {
    variable MAX_VECTOR
    variable VECTOR
    switch -- $type {
        int { binary scan [Take 4] i v; return $v }
        long { binary scan [Take 8] w v; return $v }
        double { binary scan [Take 8] q v; return $v }
        bytes { return [ReadBytes] }
        string { return [encoding convertfrom -profile replace utf-8 [ReadBytes]] }
    }
    if {[regexp {^Vector<(.+)>$} $type -> inner]} {
        if {[ReadU32] != $VECTOR} { Parse "not a vector" }
        set n [ReadU32]
        if {$n > $MAX_VECTOR} { Parse "vector too long" }
        set out {}
        for {set i 0} {$i < $n} {incr i} {
            lappend out [ReadValue $inner [expr {$depth + 1}] 0]
        }
        return $out
    }
    return [ReadObject $type $depth $tail]
}

proc ::tacky::xmpp::mtproto::tl::ReadObject {type depth tail} {
    variable MAX_DEPTH
    variable C
    variable ID
    variable B
    variable AT
    if {$depth > $MAX_DEPTH} { Parse "nested too deep" }
    set id [ReadU32]
    if {![info exists ID($id)]} {
        if {$tail} {
            set raw [string range $B $AT end]
            set AT [string length $B]
            return [dict create _ unknown id $id raw $raw]
        }
        Parse [format "unknown constructor %08x" $id]
    }
    set name $ID($id)
    set c $C($name)
    if {$type ne "" && [dict get $c type] ne $type} {
        Parse "$name where $type belongs"
    }
    set out [dict create _ $name]
    set flags 0
    set fields [dict get $c fields]
    set i -1
    foreach f $fields {
        incr i
        lassign $f fname ftype bit
        if {$ftype eq "#"} {
            set flags [ReadU32]
            dict set out $fname $flags
            continue
        }
        if {$bit ne ""} {
            if {!($flags & (1 << $bit))} continue
            if {$ftype eq "true"} {
                dict set out $fname 1
                continue
            }
        }
        set ftail [expr {$tail && [NothingAfter $fields $i $flags]}]
        dict set out $fname [ReadValue $ftype [expr {$depth + 1}] $ftail]
    }
    return $out
}

proc ::tacky::xmpp::mtproto::tl::decode {bytes} {
    variable B
    variable AT
    set B $bytes
    set AT 0
    try {
        set obj [ReadObject "" 0 1]
        if {$AT != [string length $B]} { Parse "trailing bytes" }
    } finally {
        set B ""
        set AT 0
    }
    return $obj
}

# The envelope's header fields read as decode reads them; its last field,
# the message, on its own: one that does not decode is {_ unknown ...},
# so a peer's message of a constructor we cannot read (a newer layer's
# entity, a media before a field we would read) costs that message, not
# the chat (AUDIT 2026-10-25 #9).
proc ::tacky::xmpp::mtproto::tl::decodeLayer {bytes} {
    variable B
    variable AT
    variable C
    variable ID
    set B $bytes
    set AT 0
    try {
        set id [ReadU32]
        if {![info exists ID($id)] || $ID($id) ne "decryptedMessageLayer"} {
            Parse [format "not a decryptedMessageLayer: %08x" $id]
        }
        set fields [dict get $C(decryptedMessageLayer) fields]
        set out [dict create _ decryptedMessageLayer]
        foreach f [lrange $fields 0 end-1] {
            lassign $f fname ftype
            dict set out $fname [ReadValue $ftype 1 0]
        }
        lassign [lindex $fields end] fname ftype
        set at $AT
        if {[catch {
            set msg [ReadValue $ftype 1 1]
            if {$AT != [string length $B]} { Parse "trailing bytes" }
        } err opts]} {
            if {[lrange [dict get $opts -errorcode] 0 1] ne {MTPROTO PARSE}} {
                return -options $opts $err
            }
            set raw [string range $B $at end]
            set mid 0
            if {[string length $raw] >= 4} { binary scan $raw iu mid }
            set msg [dict create _ unknown id $mid raw $raw why parse]
        }
        dict set out $fname $msg
    } finally {
        set B ""
        set AT 0
    }
    return $out
}

proc ::tacky::xmpp::mtproto::tl::Int {v bits what} {
    if {![string is entier -strict $v]} { Arg "$what is no integer: $v" }
    set lim [expr {1 << $bits}]
    if {$v < -($lim >> 1) || $v >= $lim} { Arg "$what out of range: $v" }
    return $v
}
proc ::tacky::xmpp::mtproto::tl::Bytes {s what} {
    variable MAX_BYTES
    if {[regexp {[^\x00-\xff]} $s]} { Arg "$what is not a byte string" }
    set n [string length $s]
    if {$n > $MAX_BYTES} { Arg "$what too long" }
    if {$n <= 253} {
        set out [binary format cu $n]$s
        set head 1
    } else {
        set out [string range [binary format i [expr {($n << 8) | 254}]] 0 3]$s
        set head 4
    }
    append out [string repeat \x00 [expr {(4 - ($head + $n) % 4) % 4}]]
    return $out
}

proc ::tacky::xmpp::mtproto::tl::WriteValue {type v depth what} {
    variable MAX_VECTOR
    variable VECTOR
    switch -- $type {
        int { return [binary format i [Int $v 32 $what]] }
        long { return [binary format w [Int $v 64 $what]] }
        double {
            if {![string is double -strict $v]} { Arg "$what is no number: $v" }
            return [binary format q $v]
        }
        bytes { return [Bytes $v $what] }
        string { return [Bytes [encoding convertto -profile replace utf-8 $v] $what] }
    }
    if {[regexp {^Vector<(.+)>$} $type -> inner]} {
        if {[catch {llength $v} n]} { Arg "$what is no list" }
        if {$n > $MAX_VECTOR} { Arg "$what has more than $MAX_VECTOR items" }
        set out [binary format ii $VECTOR $n]
        foreach item $v { append out [WriteValue $inner $item [expr {$depth + 1}] $what] }
        return $out
    }
    return [WriteObject $type $v $depth]
}

proc ::tacky::xmpp::mtproto::tl::WriteObject {type obj depth} {
    variable MAX_DEPTH
    variable C
    if {$depth > $MAX_DEPTH} { Arg "nested too deep" }
    if {[catch {dict exists $obj _} ok] || !$ok} { Arg "not a TL dict: [string range $obj 0 60]" }
    set name [dict get $obj _]
    if {$name eq "unknown"} {
        return [binary format i [Int [dict get $obj id] 32 id]][dict get $obj raw]
    }
    if {![info exists C($name)]} { Arg "unknown constructor $name" }
    set c $C($name)
    if {$type ne "" && [dict get $c type] ne $type} { Arg "$name where $type belongs" }
    set fields [dict get $c fields]
    # flags: the bits the dict's fields say, any others kept as given
    set known 0
    set flags 0
    foreach f $fields {
        lassign $f fname ftype bit
        if {$bit eq ""} continue
        set known [expr {$known | (1 << $bit)}]
        if {![dict exists $obj $fname]} continue
        if {$ftype eq "true" && ![string is true -strict [dict get $obj $fname]]} continue
        set flags [expr {$flags | (1 << $bit)}]
    }
    if {[dict exists $obj flags]} {
        set given [Int [dict get $obj flags] 32 flags]
        set flags [expr {(($given & 0xffffffff) & ~$known) | $flags}]
    }
    set out [binary format i [dict get $c id]]
    foreach f $fields {
        lassign $f fname ftype bit
        if {$ftype eq "#"} {
            append out [binary format i $flags]
            continue
        }
        if {$bit ne ""} {
            if {!($flags & (1 << $bit)) || $ftype eq "true"} continue
        } elseif {![dict exists $obj $fname]} {
            Arg "$name needs $fname"
        }
        append out [WriteValue $ftype [dict get $obj $fname] [expr {$depth + 1}] $name.$fname]
    }
    return $out
}

proc ::tacky::xmpp::mtproto::tl::encode {obj} {
    return [WriteObject "" $obj 0]
}

# Every constructor's name, for the suites.
proc ::tacky::xmpp::mtproto::tl::Names {} {
    variable C
    lsort [array names C]
}

# ---------------------------------------------------------------------------
# Small helpers
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::mtproto::Fail {code msg} {
    return -code error -errorcode [list MTPROTO $code] $msg
}

proc ::tacky::xmpp::mtproto::RandomLong {} {
    while 1 {
        binary scan [::tacky::crypto::random 8] w v
        if {$v != 0} { return $v }
    }
}

# A signed int64 from a decimal that may be written unsigned.
proc ::tacky::xmpp::mtproto::Signed64 {v} {
    if {![string is entier -strict $v]} { Fail ARG "not an integer: $v" }
    binary scan [binary format w $v] w s
    return $s
}

proc ::tacky::xmpp::mtproto::MyX {st} {
    expr {[dict get $st role] eq "creator" ? 0 : 8}
}
proc ::tacky::xmpp::mtproto::PeerX {st} {
    expr {[dict get $st role] eq "creator" ? 8 : 0}
}
# Our out_seq_no parity: 1 for the creator.
proc ::tacky::xmpp::mtproto::OutParity {st} {
    expr {[dict get $st role] eq "creator" ? 1 : 0}
}

proc ::tacky::xmpp::mtproto::Layer {st} {
    set peer [dict get $st layer_peer]
    set start $::tacky::xmpp::mtproto::LAYER_START
    expr {min([dict get $st layer_mine], max($start, $peer))}
}

proc ::tacky::xmpp::mtproto::RequireReady {st} {
    if {[dict get $st state] ne "ready"} {
        Fail STATE "the chat is [dict get $st state], not ready"
    }
}

# ---------------------------------------------------------------------------
# The key
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::mtproto::key_hash {key} {
    set s1 [::tacky::crypto::digest sha-1 $key]
    set s2 [::tacky::crypto::digest sha-256 $key]
    return [string range $s1 0 15][string range $s2 0 19]
}

proc ::tacky::xmpp::mtproto::emoji {keyHash} {
    variable EMOJI
    if {[string length $keyHash] < 36} { Fail ARG "the key hash is 36 bytes" }
    binary scan $keyHash cu* b
    set n [llength $EMOJI]
    set out {}
    for {set a 0} {$a < 5} {incr a} {
        set o [expr {16 + 4 * $a}]
        set num [expr {(([lindex $b $o] & 0x7f) << 24) | ([lindex $b $o+1] << 16)
                       | ([lindex $b $o+2] << 8) | [lindex $b $o+3]}]
        lappend out [lindex $EMOJI [expr {$num % $n}]]
    }
    return $out
}

proc ::tacky::xmpp::mtproto::hex {keyHash} {
    set h [string toupper [binary encode hex [string range $keyHash 0 31]]]
    set lines {}
    for {set l 0} {$l < [string length $h] / 16} {incr l} {
        set line {}
        for {set i 0} {$i < 8} {incr i} {
            set at [expr {$l * 16 + $i * 2}]
            if {$at >= [string length $h]} break
            if {$i == 4} { append line " " }
            if {$i > 0} { append line " " }
            append line [string range $h $at $at+1]
        }
        lappend lines $line
    }
    return [join $lines \n]
}

# ---------------------------------------------------------------------------
# The chat's lifecycle
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::mtproto::create {args} {
    variable LAYER
    variable LAYER_START
    set o [dict create -role "" -p "" -g "" -random "" -peer_value ""]
    if {[llength $args] % 2} { Fail ARG "create takes -option value pairs" }
    foreach {k v} $args {
        if {![dict exists $o $k]} { Fail ARG "unknown option $k" }
        dict set o $k $v
    }
    set role [dict get $o -role]
    if {$role ni {creator recipient}} { Fail ARG "-role is creator or recipient" }
    set p [dict get $o -p]
    set g [dict get $o -g]
    set random [dict get $o -random]
    if {$random eq ""} { set random [string repeat \x00 256] }
    set peer [dict get $o -peer_value]
    if {[catch {
        if {$role eq "recipient" && $peer ne ""} {
            ::tacky::crypto::mtproto::dh_check $p $g $peer
        } else {
            ::tacky::crypto::mtproto::dh_check $p $g
        }
    } err]} {
        Fail DH "the DH config or the peer's value is refused: $err"
    }
    lassign [::tacky::crypto::mtproto::dh_keypair $p $g $random] a ga
    set xout [expr {$role eq "creator" ? 1 : 0}]
    return [dict create v $::tacky::xmpp::mtproto::STATE_VERSION \
        role $role state [expr {$role eq "creator" ? "requested" : "offered"}] \
        reason "" p $p g $g a $a g_a $ga peer_value $peer \
        key "" fp 0 key_hash "" key_created 0 use_in 0 use_out 0 \
        prev_key "" prev_fp 0 new_seen 0 \
        future_key "" future_fp 0 exchange_id 0 exchange_a "" exchange_g "" \
        exchange_role "" rekey_fail 0 \
        layer_mine $LAYER layer_peer $LAYER_START layer_told 0 \
        seq_out_next $xout seq_in_expected [expr {1 - $xout}] in_last -1 \
        outbox {} held {} gap_since 0 gap_end -1 seen {} ttl 0]
}

# The state's format: `v` and every key below, with what a fresh state
# holds (AUDIT 2026-10-25 #11). A new key is a new version.
set ::tacky::xmpp::mtproto::STATE_VERSION 1
set ::tacky::xmpp::mtproto::STATE_DEFAULTS {
    role "" state ended reason "" p "" g 0 a "" g_a "" peer_value ""
    key "" fp 0 key_hash "" key_created 0 use_in 0 use_out 0
    prev_key "" prev_fp 0 new_seen 0
    future_key "" future_fp 0 exchange_id 0 exchange_a "" exchange_g ""
    exchange_role "" rekey_fail 0
    layer_mine 0 layer_peer 0 layer_told 0
    seq_out_next 0 seq_in_expected 0 in_last -1
    outbox {} held {} gap_since 0 gap_end -1 seen {} ttl 0
}

proc ::tacky::xmpp::mtproto::restore {st} {
    variable STATE_VERSION
    variable STATE_DEFAULTS
    variable LAYER
    variable LAYER_START
    if {![catch {dict size $st}]} {
        set ok [expr {[dict getdef $st v 1] eq $STATE_VERSION}]
        foreach k [dict keys $STATE_DEFAULTS] {
            if {![dict exists $st $k]} { set ok 0; break }
        }
        if {$ok} {
            dict set st v $STATE_VERSION
            return $st
        }
        set role [dict getdef $st role ""]
        set keyHash [dict getdef $st key_hash ""]
    } else {
        set role ""
        set keyHash ""
    }
    # Fails closed: no secret kept, nothing sent or opened again.
    dict merge $STATE_DEFAULTS [dict create v $STATE_VERSION role $role \
        key_hash $keyHash layer_mine $LAYER layer_peer $LAYER_START reason state]
}

proc ::tacky::xmpp::mtproto::Establish {st key now} {
    variable LAYER
    dict set st key $key
    dict set st fp [::tacky::crypto::mtproto::key_fingerprint $key]
    dict set st key_hash [key_hash $key]
    dict set st key_created $now
    dict set st state ready
    dict set st a ""
    lassign [NotifyLayer $st] st body
    return [list $st [list $body]]
}

proc ::tacky::xmpp::mtproto::accept {st ga {now ""}} {
    if {$now eq ""} { set now [clock seconds] }
    if {[dict get $st role] ne "recipient" || [dict get $st state] ne "offered"} {
        Fail STATE "accept needs an offered chat"
    }
    if {[catch {::tacky::crypto::mtproto::dh_agree [dict get $st p] [dict get $st a] $ga} key]} {
        Fail DH "the peer's g_a is refused: $key"
    }
    dict set st peer_value $ga
    return [Establish $st $key $now]
}

proc ::tacky::xmpp::mtproto::established {st gb fp {now ""}} {
    if {$now eq ""} { set now [clock seconds] }
    if {[dict get $st role] ne "creator" || [dict get $st state] ne "requested"} {
        Fail STATE "established needs a requested chat"
    }
    if {[catch {::tacky::crypto::mtproto::dh_agree [dict get $st p] [dict get $st a] $gb} key]} {
        Fail DH "the peer's g_b is refused: $key"
    }
    if {[::tacky::crypto::mtproto::key_fingerprint $key] != [Signed64 $fp]} {
        Fail FINGERPRINT "the key's fingerprint is not the one announced"
    }
    dict set st peer_value $gb
    return [Establish $st $key $now]
}

# ---------------------------------------------------------------------------
# Sending
# ---------------------------------------------------------------------------

# A message's dict rewritten in the shapes of the layer written.
proc ::tacky::xmpp::mtproto::Downgrade {msg layer} {
    if {[dict get $msg _] eq "decryptedMessage" && $layer < 73} {
        dict set msg _ decryptedMessage46
        foreach k {flags silent no_webpage grouped_id} { dict unset msg $k }
    }
    if {[dict exists $msg media]} {
        set m [dict get $msg media]
        if {[dict get $m _] eq "decryptedMessageMediaDocument" && $layer < 143} {
            dict set m _ decryptedMessageMediaDocument46
        }
        if {[dict exists $m attributes] && $layer < 66} {
            set attrs {}
            foreach at [dict get $m attributes] {
                if {[dict get $at _] eq "documentAttributeVideo"} {
                    set at [dict create _ documentAttributeVideo23 duration [dict get $at duration] \
                        w [dict get $at w] h [dict get $at h]]
                }
                lappend attrs $at
            }
            dict set m attributes $attrs
        }
        dict set msg media $m
    }
    return $msg
}

# What a peer sent, read as the current shapes.
proc ::tacky::xmpp::mtproto::Upgrade {msg} {
    if {[dict get $msg _] eq "decryptedMessage46"} { dict set msg _ decryptedMessage }
    if {[dict exists $msg media]} {
        set m [dict get $msg media]
        if {[dict get $m _] eq "decryptedMessageMediaDocument46"} {
            dict set m _ decryptedMessageMediaDocument
        }
        if {[dict exists $m attributes]} {
            set attrs {}
            foreach at [dict get $m attributes] {
                switch -- [dict get $at _] {
                    documentAttributeVideo23 { dict set at _ documentAttributeVideo }
                    documentAttributeAudio45 {
                        set at [dict create _ documentAttributeAudio duration [dict get $at duration] \
                            title [dict get $at title] performer [dict get $at performer]]
                    }
                }
                lappend attrs $at
            }
            dict set m attributes $attrs
        }
        dict set msg media $m
    }
    return $msg
}

# The longest playing time a message's media declares, or 0.
proc ::tacky::xmpp::mtproto::Duration {msg} {
    if {![dict exists $msg media]} { return 0 }
    set m [dict get $msg media]
    set d 0
    if {[dict exists $m duration]} { set d [dict get $m duration] }
    if {[dict exists $m attributes]} {
        foreach at [dict get $m attributes] {
            if {[dict get $at _] in {documentAttributeVideo documentAttributeAudio} && [dict exists $at duration]} {
                set d [expr {max($d, [dict get $at duration])}]
            }
        }
    }
    return $d
}

# Seals MSG (its random_id set) as our next envelope and keeps it in the
# outbox. -> {state body}
proc ::tacky::xmpp::mtproto::Seal {st msg} {
    variable OUTBOX_MAX
    set layer [Layer $st]
    set msg [Downgrade $msg $layer]
    set out [dict get $st seq_out_next]
    set in [dict get $st seq_in_expected]
    set tl [tl::encode [dict create _ decryptedMessageLayer \
        random_bytes [::tacky::crypto::random 15] layer $layer \
        in_seq_no $in out_seq_no $out message $msg]]
    set rid [dict get $msg random_id]
    set service [expr {[dict get $msg _] eq "decryptedMessageService"}]
    set ob [dict get $st outbox]
    lappend ob [dict create seq_out $out random_id $rid tl $tl service $service]
    if {[llength $ob] > $OUTBOX_MAX} { set ob [lrange $ob end-[expr {$OUTBOX_MAX - 1}] end] }
    dict set st outbox $ob
    dict set st seq_out_next [expr {$out + 2}]
    dict incr st use_out
    set data [SealTl $st $tl]
    return [list $st [dict create data $data random_id $rid seq_out $out service $service]]
}

proc ::tacky::xmpp::mtproto::SealTl {st tl} {
    set sealed [::tacky::crypto::mtproto::seal [dict get $st key] [MyX $st] $tl]
    return [binary format w [dict get $st fp]]$sealed
}

proc ::tacky::xmpp::mtproto::Service {st action} {
    Seal $st [dict create _ decryptedMessageService random_id [RandomLong] action $action]
}

proc ::tacky::xmpp::mtproto::NotifyLayer {st} {
    dict set st layer_told [dict get $st layer_mine]
    Service $st [dict create _ decryptedMessageActionNotifyLayer layer [dict get $st layer_mine]]
}

proc ::tacky::xmpp::mtproto::Flat {st body} {
    list $st [dict get $body data] [dict get $body random_id] [dict get $body seq_out]
}

proc ::tacky::xmpp::mtproto::send {st msg} {
    RequireReady $st
    if {[catch {dict get $msg _} name]} { Fail ARG "not a message dict" }
    switch -- $name {
        decryptedMessage - decryptedMessage46 {
            if {![dict exists $msg ttl]} { dict set msg ttl [dict get $st ttl] }
            set ttl [dict get $msg ttl]
            set d [Duration $msg]
            if {$ttl > 0 && $d > 0} { dict set msg ttl [expr {max($ttl, $d + 1)}] }
            if {![dict exists $msg message]} { dict set msg message "" }
        }
        decryptedMessageService {}
        default { Fail ARG "send takes a decryptedMessage or a decryptedMessageService, not $name" }
    }
    if {![dict exists $msg random_id] || [dict get $msg random_id] eq ""} {
        dict set msg random_id [RandomLong]
    }
    if {[catch {Seal $st $msg} r opts]} {
        if {[lindex [dict get $opts -errorcode] 0] eq "MTPROTO"} { return -options $opts $r }
        Fail ARG $r
    }
    lassign $r st body
    return [Flat $st $body]
}

proc ::tacky::xmpp::mtproto::set_ttl {st seconds} {
    RequireReady $st
    if {![string is integer -strict $seconds] || $seconds < 0} { Fail ARG "seconds is 0 or more" }
    dict set st ttl $seconds
    lassign [Service $st [dict create _ decryptedMessageActionSetMessageTTL ttl_seconds $seconds]] st body
    return [Flat $st $body]
}

proc ::tacky::xmpp::mtproto::delete {st randomIds} {
    RequireReady $st
    set ids {}
    foreach r $randomIds { lappend ids [Signed64 $r] }
    lassign [Service $st [dict create _ decryptedMessageActionDeleteMessages random_ids $ids]] st body
    return [Flat $st $body]
}

proc ::tacky::xmpp::mtproto::flush {st} {
    RequireReady $st
    lassign [Service $st [dict create _ decryptedMessageActionFlushHistory]] st body
    return [Flat $st $body]
}

proc ::tacky::xmpp::mtproto::rekey {st} {
    RequireReady $st
    if {[dict get $st exchange_id] != 0 || [dict get $st future_fp] != 0} {
        Fail STATE "a key exchange is in flight"
    }
    lassign [StartRekey $st] st body
    return [Flat $st $body]
}

# Our stored envelopes START..END sealed again. -> {state bodies}, or an
# error {MTPROTO RESEND} when one is not kept.
proc ::tacky::xmpp::mtproto::ResendRange {st start end} {
    variable OUTBOX_MAX
    set par [OutParity $st]
    if {![string is integer -strict $start] || ![string is integer -strict $end]
        || ($start & 1) != $par || ($end & 1) != $par || $start > $end
        || ($end - $start) / 2 >= $OUTBOX_MAX} {
        Fail RESEND "resend range $start..$end is not ours"
    }
    set byseq {}
    foreach e [dict get $st outbox] { dict set byseq [dict get $e seq_out] $e }
    set bodies {}
    for {set n $start} {$n <= $end} {incr n 2} {
        if {![dict exists $byseq $n]} { Fail RESEND "message $n is no longer kept" }
        set e [dict get $byseq $n]
        lappend bodies [dict create data [SealTl $st [dict get $e tl]] \
            random_id [dict get $e random_id] seq_out $n service [dict get $e service]]
    }
    return [list $st $bodies]
}

proc ::tacky::xmpp::mtproto::resend {st start end} {
    RequireReady $st
    ResendRange $st $start $end
}

# ---------------------------------------------------------------------------
# Re-keying ("Perfect Forward Secrecy")
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::mtproto::ForgetExchange {st} {
    foreach k {exchange_id future_fp} { dict set st $k 0 }
    foreach k {exchange_a exchange_g exchange_role future_key} { dict set st $k "" }
    return $st
}

proc ::tacky::xmpp::mtproto::StartRekey {st} {
    lassign [::tacky::crypto::mtproto::dh_keypair [dict get $st p] [dict get $st g] \
        [::tacky::crypto::random 256]] a ga
    set id [RandomLong]
    dict set st exchange_id $id
    dict set st exchange_a $a
    dict set st exchange_g $ga
    dict set st exchange_role requester
    Service $st [dict create _ decryptedMessageActionRequestKey exchange_id $id g_a $ga]
}

proc ::tacky::xmpp::mtproto::RekeyDue {st now} {
    variable REKEY_OUT
    variable REKEY_IN
    variable REKEY_AGE
    if {[dict get $st state] ne "ready"} { return 0 }
    if {[dict get $st exchange_id] != 0 || [dict get $st future_fp] != 0} { return 0 }
    set out [dict get $st use_out]
    set created [dict get $st key_created]
    expr {$out >= $REKEY_OUT || [dict get $st use_in] >= $REKEY_IN
          || ($out > 0 && $created > 0 && $now - $created > $REKEY_AGE)}
}

# The new key in place: the old one kept for late messages.
proc ::tacky::xmpp::mtproto::Switch {st key fp now} {
    dict set st prev_key [dict get $st key]
    dict set st prev_fp [dict get $st fp]
    dict set st new_seen 0
    dict set st key $key
    dict set st fp $fp
    dict set st use_in 0
    dict set st use_out 0
    dict set st key_created $now
    dict set st rekey_fail 0
    return [ForgetExchange $st]
}

# A failed exchange: AbortKey for it and the exchange forgotten, as Telegram
# for Android does; the second failure in a row aborts the chat with `why`.
# -> {state bodies abort}
proc ::tacky::xmpp::mtproto::Refuse {st id why} {
    dict incr st rekey_fail
    set fails [dict get $st rekey_fail]
    lassign [Service $st [dict create _ decryptedMessageActionAbortKey exchange_id $id]] st body
    set st [ForgetExchange $st]
    return [list $st [list $body] [expr {$fails >= 2 ? $why : ""}]]
}

# Handles a re-keying action. -> {state bodies abort}
proc ::tacky::xmpp::mtproto::OnKeyAction {st a now} {
    set bodies {}
    set id [dict get $a exchange_id]
    set ours [dict get $st exchange_id]
    switch -- [dict get $a _] {
        decryptedMessageActionRequestKey {
            set reuse ""
            if {$ours != 0} {
                if {[dict get $st exchange_role] ne "requester"} {
                    return [list $st {} ""]
                }
                if {$id == $ours} {
                    return [list [ForgetExchange $st] {} ""]
                }
                if {$ours > $id} {
                    return [list $st {} ""]
                }
                set reuse [list [dict get $st exchange_a] [dict get $st exchange_g]]
                set st [ForgetExchange $st]
            } elseif {[dict get $st future_fp] != 0} {
                return [list $st {} ""]
            }
            if {$reuse ne ""} {
                lassign $reuse b gb
            } else {
                lassign [::tacky::crypto::mtproto::dh_keypair [dict get $st p] [dict get $st g] \
                    [::tacky::crypto::random 256]] b gb
            }
            if {[catch {::tacky::crypto::mtproto::dh_agree [dict get $st p] $b [dict get $a g_a]} key]} {
                return [Refuse $st $id dh]
            }
            set fp [::tacky::crypto::mtproto::key_fingerprint $key]
            dict set st exchange_id $id
            dict set st exchange_role accepter
            dict set st future_key $key
            dict set st future_fp $fp
            lassign [Service $st [dict create _ decryptedMessageActionAcceptKey \
                exchange_id $id g_b $gb key_fingerprint $fp]] st body
            return [list $st [list $body] ""]
        }
        decryptedMessageActionAcceptKey {
            if {$ours == 0 || $id != $ours || [dict get $st exchange_role] ne "requester"} {
                return [list $st {} ""]
            }
            if {[catch {::tacky::crypto::mtproto::dh_agree [dict get $st p] \
                    [dict get $st exchange_a] [dict get $a g_b]} key]} {
                return [Refuse $st $id dh]
            }
            set fp [::tacky::crypto::mtproto::key_fingerprint $key]
            if {$fp != [dict get $a key_fingerprint]} {
                return [Refuse $st $id fingerprint]
            }
            lassign [Service $st [dict create _ decryptedMessageActionCommitKey \
                exchange_id $id key_fingerprint $fp]] st body
            set st [Switch $st $key $fp $now]
            return [list $st [list $body] ""]
        }
        decryptedMessageActionCommitKey {
            if {$ours == 0 || $id != $ours || [dict get $st exchange_role] ne "accepter"} {
                return [list $st {} ""]
            }
            if {[dict get $a key_fingerprint] != [dict get $st future_fp]} {
                return [list $st {} fingerprint]
            }
            set st [Switch $st [dict get $st future_key] [dict get $st future_fp] $now]
            lassign [Service $st [dict create _ decryptedMessageActionNoop]] st body
            return [list $st [list $body] ""]
        }
        decryptedMessageActionAbortKey {
            if {$ours != 0 && $id == $ours} { set st [ForgetExchange $st] }
            return [list $st {} ""]
        }
    }
    return [list $st {} ""]
}

# ---------------------------------------------------------------------------
# Receiving
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::mtproto::Abort {stVar itemsVar reason} {
    upvar 1 $stVar st $itemsVar items
    dict set st state ended
    dict set st reason $reason
    dict set st held {}
    dict set st gap_since 0
    lappend items [dict create kind abort reason $reason send {}]
}

proc ::tacky::xmpp::mtproto::receive {st data {now ""}} {
    variable HELD_MAX
    if {$now eq ""} { set now [clock seconds] }
    set items {}
    if {[dict get $st state] ne "ready"} {
        set why [expr {[dict get $st state] eq "ended" ? "ended" : "state"}]
        return [list $st [list [dict create kind dropped reason $why send {}]]]
    }
    set n [string length $data]
    if {$n < 40 || ($n - 24) % 16} {
        return [list $st [list [dict create kind dropped reason crypto send {}]]]
    }
    binary scan $data w fp
    set which ""
    if {$fp == [dict get $st fp]} {
        set which current
        set key [dict get $st key]
    } elseif {[dict get $st future_fp] != 0 && $fp == [dict get $st future_fp]
              && [dict get $st exchange_role] eq "accepter"} {
        set which future
        set key [dict get $st future_key]
    } elseif {[dict get $st prev_fp] != 0 && $fp == [dict get $st prev_fp]} {
        set which prev
        set key [dict get $st prev_key]
    } else {
        return [list $st [list [dict create kind dropped reason key send {}]]]
    }
    if {[catch {::tacky::crypto::mtproto::open $key [PeerX $st] \
            [string range $data 8 23] [string range $data 24 end]} tl]} {
        return [list $st [list [dict create kind dropped reason crypto send {}]]]
    }
    if {[catch {tl::decodeLayer $tl} env]} {
        return [list $st [list [dict create kind dropped reason parse send {}]]]
    }
    # Fewer than 15 random bytes: dropped as Telegram's apps drop it, its
    # seq number still used (AUDIT 2026-10-25 #12).
    if {[string length [dict get $env random_bytes]] < 15} {
        dict set env message [dict create _ unknown id 0 raw "" why random_bytes]
    }
    # The accepter switches at the first message under the new key.
    if {$which eq "future"} {
        set st [Switch $st [dict get $st future_key] [dict get $st future_fp] $now]
        set which current
    }
    if {$which eq "current"} {
        dict incr st use_in
        if {[dict get $st prev_fp] != 0} { dict set st new_seen 1 }
    }

    set out [dict get $env out_seq_no]
    set in [dict get $env in_seq_no]
    set peerPar [expr {1 - [OutParity $st]}]
    if {$out < 0 || $in < 0 || ($out & 1) != $peerPar || ($in & 1) != [OutParity $st]
        || $in > [dict get $st seq_out_next]} {
        Abort st items seq
        return [list $st $items]
    }
    # The envelope's layer is the peer's too: "immediately after receiving
    # any packet containing information of an upper layer" (/api/end-to-end),
    # not only its NotifyLayer; never above ours (AUDIT 2026-10-25 #12).
    set envLayer [dict get $env layer]
    if {[string is entier -strict $envLayer] && $envLayer > [dict get $st layer_peer]} {
        dict set st layer_peer [expr {min($envLayer, [dict get $st layer_mine])}]
    }
    set expected [dict get $st seq_in_expected]
    if {$out < $expected} {
        return [list $st [list [dict create kind dropped reason duplicate seq_in $out \
            random_id [RandomIdOf $env] send {}]]]
    }
    if {$out > $expected} {
        set held [dict get $st held]
        foreach h $held {
            if {[dict get $h seq_out] == $out} {
                return [list $st [list [dict create kind dropped reason duplicate seq_in $out \
                    random_id [RandomIdOf $env] send {}]]]
            }
        }
        if {[llength $held] >= $HELD_MAX} {
            Abort st items gap
            return [list $st $items]
        }
        set send {}
        if {[dict get $st gap_since] == 0} {
            dict set st gap_since $now
            dict set st gap_end [expr {$out - 2}]
            lassign [Service $st [dict create _ decryptedMessageActionResend \
                start_seq_no $expected end_seq_no [expr {$out - 2}]]] st body
            lappend send $body
        } elseif {$out - 2 > [dict get $st gap_end]} {
            # Another hole past the ones asked for: each run of missing
            # numbers is asked for with a Resend of its own, as
            # /api/end-to-end/seq_no's waiting queue and Telegram's apps
            # do, under HELD_MAX and the gap timer's bound (AUDIT
            # 2026-10-25 #10). A hole already asked for is not asked again.
            set have {}
            foreach h $held { dict set have [dict get $h seq_out] 1 }
            set from ""
            for {set k [expr {[dict get $st gap_end] + 2}]} {$k <= $out} {incr k 2} {
                if {$k < $out && ![dict exists $have $k]} {
                    if {$from eq ""} { set from $k }
                    continue
                }
                if {$from ne ""} {
                    lassign [Service $st [dict create _ decryptedMessageActionResend \
                        start_seq_no $from end_seq_no [expr {$k - 2}]]] st body
                    lappend send $body
                    set from ""
                }
            }
            dict set st gap_end [expr {$out - 2}]
        }
        # "interpreted immediately regardless of seq_no ordering"
        set done 0
        set msg [dict get $env message]
        if {[dict get $msg _] eq "decryptedMessageService"
            && [dict get $msg action _] eq "decryptedMessageActionResend"} {
            set a [dict get $msg action]
            if {[catch {ResendRange $st [dict get $a start_seq_no] [dict get $a end_seq_no]} r]} {
                Abort st items resend
                return [list $st $items]
            }
            lassign $r st copies
            lappend send {*}$copies
            set done 1
        }
        lappend held [dict create seq_out $out env $env done $done]
        dict set st held [lsort -command [list ::tacky::xmpp::mtproto::HeldOrder] $held]
        lappend items [dict create kind held seq_in $out send $send]
        return [list $st $items]
    }

    set st [Process $st $env 0 $now items]
    while {[dict get $st state] eq "ready"} {
        set held [dict get $st held]
        if {![llength $held]} break
        set h [lindex $held 0]
        if {[dict get $h seq_out] != [dict get $st seq_in_expected]} break
        dict set st held [lrange $held 1 end]
        set st [Process $st [dict get $h env] [dict get $h done] $now items]
    }
    if {[dict get $st state] ne "ready"} { return [list $st $items] }
    if {[dict get $st gap_since] != 0 && ![llength [dict get $st held]]
        && [dict get $st seq_in_expected] > [dict get $st gap_end]} {
        dict set st gap_since 0
        dict set st gap_end -1
    }
    # The old key goes once the new one is in use and no hole is open.
    if {[dict get $st prev_fp] != 0 && [dict get $st new_seen] && [dict get $st gap_since] == 0} {
        dict set st prev_key ""
        dict set st prev_fp 0
        dict set st new_seen 0
    }
    if {[RekeyDue $st $now] && [llength $items]} {
        lassign [StartRekey $st] st body
        set last [lindex $items end]
        dict lappend last send $body
        lset items end $last
    }
    return [list $st $items]
}

proc ::tacky::xmpp::mtproto::HeldOrder {a b} {
    expr {[dict get $a seq_out] - [dict get $b seq_out]}
}

proc ::tacky::xmpp::mtproto::RandomIdOf {env} {
    set m [dict get $env message]
    if {[dict exists $m random_id]} { return [dict get $m random_id] }
    return ""
}

# One envelope in its turn: the counters, then what it says. Appends items.
proc ::tacky::xmpp::mtproto::Process {st env done now itemsVar} {
    variable SEEN_MAX
    upvar 1 $itemsVar items
    set out [dict get $env out_seq_no]
    set in [dict get $env in_seq_no]
    if {$in < [dict get $st in_last]} {
        Abort st items seq
        return $st
    }
    dict set st in_last $in
    dict set st seq_in_expected [expr {$out + 2}]
    set msg [dict get $env message]
    if {[dict get $msg _] eq "unknown"} {
        lappend items [dict create kind dropped reason [dict getdef $msg why unknown] \
            seq_in $out send {}]
        return $st
    }
    set rid [dict get $msg random_id]
    set seen [dict get $st seen]
    if {$rid in $seen} {
        lappend items [dict create kind dropped reason duplicate seq_in $out random_id $rid send {}]
        return $st
    }
    lappend seen $rid
    if {[llength $seen] > $SEEN_MAX} { set seen [lrange $seen end-[expr {$SEEN_MAX - 1}] end] }
    dict set st seen $seen
    if {[dict get $msg _] ne "decryptedMessageService"} {
        lappend items [dict create kind message random_id $rid seq_in $out msg [Upgrade $msg] send {}]
        return $st
    }
    set a [dict get $msg action]
    set item [dict create kind service random_id $rid seq_in $out msg $msg internal 0 send {}]
    switch -- [dict get $a _] {
        decryptedMessageActionNotifyLayer {
            dict set item internal 1
            set layer [dict get $a layer]
            if {[string is entier -strict $layer] && $layer > [dict get $st layer_peer]} {
                dict set st layer_peer $layer
            }
            # Ours answers the peer's once, when it was never told (the
            # envelope may have raised layer_peer already).
            if {[dict get $st layer_told] < [dict get $st layer_mine]} {
                lassign [NotifyLayer $st] st body
                dict lappend item send $body
            }
        }
        decryptedMessageActionResend {
            dict set item internal 1
            if {!$done} {
                if {[catch {ResendRange $st [dict get $a start_seq_no] [dict get $a end_seq_no]} r]} {
                    lappend items $item
                    Abort st items resend
                    return $st
                }
                lassign $r st copies
                dict set item send $copies
            }
        }
        decryptedMessageActionRequestKey - decryptedMessageActionAcceptKey -
        decryptedMessageActionCommitKey - decryptedMessageActionAbortKey {
            dict set item internal 1
            lassign [OnKeyAction $st $a $now] st bodies abort
            dict set item send $bodies
            if {$abort ne ""} {
                lappend items $item
                Abort st items $abort
                return $st
            }
        }
        decryptedMessageActionNoop {
            dict set item internal 1
        }
        decryptedMessageActionSetMessageTTL {
            # The peer's int32: a negative one is passed on, never the
            # chat's ttl (every later send carries it).
            set v [dict get $a ttl_seconds]
            if {[string is entier -strict $v] && $v >= 0} { dict set st ttl $v }
        }
    }
    lappend items $item
    return $st
}

# ---------------------------------------------------------------------------
# Timers and the summary
# ---------------------------------------------------------------------------

proc ::tacky::xmpp::mtproto::tick {st now} {
    variable GAP_TIMEOUT
    variable LAYER
    set items {}
    if {[dict get $st state] ne "ready"} { return [list $st $items] }
    if {[dict get $st key_created] == 0} { dict set st key_created $now }
    set since [dict get $st gap_since]
    if {$since != 0 && $now - $since >= $GAP_TIMEOUT} {
        Abort st items gap
        return [list $st $items]
    }
    if {[dict get $st layer_mine] < $LAYER} {
        dict set st layer_mine $LAYER
        lassign [NotifyLayer $st] st body
        lappend items [dict create kind send reason layer send [list $body]]
    }
    if {[RekeyDue $st $now]} {
        lassign [StartRekey $st] st body
        lappend items [dict create kind send reason rekey send [list $body]]
    }
    return [list $st $items]
}

proc ::tacky::xmpp::mtproto::describe {st} {
    dict create state [dict get $st state] role [dict get $st role] \
        layer [Layer $st] peer_layer [dict get $st layer_peer] \
        key_hash [dict get $st key_hash] fp [dict get $st fp] \
        exchange [dict get $st exchange_id] \
        use_in [dict get $st use_in] use_out [dict get $st use_out] \
        seq_in [dict get $st seq_in_expected] seq_out [dict get $st seq_out_next] \
        ttl [dict get $st ttl] key_created [dict get $st key_created] \
        reason [dict get $st reason]
}
