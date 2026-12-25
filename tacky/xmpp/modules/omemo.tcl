# tacky_omemo - OMEMO (XEP-0384) for one account.
#
# The ratchet is tacky-omemo, reached through `tacky::omemo` (ext/omemo):
# X3DH, the Double Ratchet, XEdDSA/Ed25519 and both profiles' payload ciphers,
# with nothing of XMPP. OMEMO 2's payload is a XEP-0420 envelope
# (tacky::xmpp::sce). The rest is here: device lists and bundles, trust, which
# device a message goes to under which profile, what is kept on disk, and the
# stanzas.
#
# Both deployed profiles are spoken, under one identity: OMEMO 0.3 (`legacy`,
# eu.siacs.conversations.axolotl) and OMEMO 2 (`v2`, urn:xmpp:omemo:2). Both
# device lists and both bundles are published and read. A message goes to each
# device once, under the best profile it is listed under that the chat's mode
# allows (Plan; modes auto, legacy, modern); a chat with devices of both kinds
# gets the double envelope, the 0.3 element first (encrypt_message). What
# differs between the two in form is the table PROFILE.
#
# Downgrade protection: a device proven to speak :2 (a :2 bundle verified or a
# :2 message decrypted: its row's `proven`) whose :2 list no longer names it,
# or names it with no bundle and no session, is not written in 0.3 under a
# mode that allows :2; the send fails closed for it (Downgraded). A listing
# alone proves nothing, since the server writes the lists. Its 0.3 messages
# are still read.
#
# Group chats (XEP-0384 §5.7). Only a members-only, non-anonymous room is
# eligible: only there does the room give every reader's real JID. A message
# is encrypted to every device of every member (owner, admin and member
# affiliations: `muc members` at the join, kept current by presences and
# affiliation changes) and to ours. A member none of whose devices can be
# encrypted to is left out and told (<MembersUnreachable> -sent 1, the row's
# omemo_left_out); only a send that reaches no member but us fails (issue
# 12; Conversations holds the whole send instead). A
# room message is read with the key of its sender's real JID as the room gives
# it (the occupant's presence, or for the archive the occupant-id the room
# vouches for), never from the nick or anything the occupant wrote.
# Eligibility and membership rest on the room's word.
#
# The archive read ahead of its turn. The catch-up peeks at the archive's
# newest page before it walks forward from where it left off
# (message.tcl), so a message is read before the ones its sender wrote
# before it. The Double Ratchet allows that within limits: the keys of the
# messages skipped are derived and kept (MAX_SKIP ahead at most, MAX_SKIPPED
# KEYS kept, the oldest dropped first -- which are the walk's next messages),
# a ratchet step the peer took is one step at most (another needs our reply),
# a key exchange with a new base key accepts the session anew and keeps one
# previous state. decryptForwarded's mode `peek` asks the ratchet's lookahead
# first (PeekRefuses) and unwraps only what costs nothing the walk needs;
# everything else the ratchet refuses is no verdict then -- no heal, no run of
# unreadable messages -- but a `sealed` result, which message.tcl keeps as a
# placeholder until the walk's copy opens it in order. The side effects of an
# archive's messages (heartbeats, key exchange answers, heals, republishes)
# are held to the walk's end either way (AccountWalk).
#
# The wire methods and events are the schema's. Other modules call:
#   encrypt_message CHAT TEXT ?EXTRA?   a message's <encrypted/> nodes, legacy
#                     first, or raises TACKY_OMEMO_NOT_READY (keys being
#                     fetched: retry on omemo:<SessionReady>,
#                     <DevicelistResolved> or <SelfReady>) or
#                     TACKY_OMEMO_TERMINAL
#   encrypt, decryptElement             a call's sealed DTLS fingerprint (0.3;
#                     decryptElement opens an OMEMO 2 one too)
#   keyTransport, openKeyTransport      JET key transports (0.3, XEP-0396)
#   encrypt_content, decrypt_content    a XEP-0420 envelope's <content/> for a
#                     1:1 peer under OMEMO 2 (JET-OMEMO 2's key transport, a
#                     file session's sealed DTLS fingerprint)
#   encrypt_envelope, envelope_check    a bodiless OMEMO 2 envelope for a
#                     chat, its :2 devices alone (groupcall's call invites)
#   encrypt_item, decrypt_item          XEP-0477 items (OMEMO 2)
#   OnMessage, decryptForwarded, decryptRoomMessage, FindEncrypted,
#   ForeignEncryption, SynthesisePlain, IsEnabled, DefaultPlaintext, usable,
#   usableAnnounced, trustOf, senderUntrusted, retireDevice, listed_device_id
#   handle            this module once the identity exists, "" before: what
#                     pte_seal signs and checks with
#   mayBeOwn          whether a device id may be one of ours (pte_seal)
#
# Internal bus events:
#   omemo:<SessionReady>        -jid J    a peer became sendable-to
#   omemo:<DeviceKeyed>         -jid J -device D  a device a message waits for
#                                         (KeyWait) is known, or J's list was read
#   omemo:<DevicelistResolved>  -jid J    a peer's list is known (maybe empty)
#   omemo:<SelfReady>                     our own lists and bundles settled
#   omemo:<SwitchedOff>         -jid J    the user turned OMEMO off for a
#                     chat (a room by its bare JID): set_enabled 0
#   omemo:<Devicelist>          -jid J -devices L   a peer's list changed
#   omemo:<LegacySession>       -chat C -jid J -device D -direction in
#                     device D of J wrote its first message to chat C in an
#                     OMEMO 0.3 session started since the client did, under
#                     mode auto, the first of J's devices to in C this
#                     connection
#                     (LegacyStarted); -direction is always `in` since
#                     1.1.1, kept for the notice's wire shape
#
# Storage: rows of module `omemo`, written as each change happens, since a
# ratchet that moved in memory and not on disk is what a crash must not find;
# a message's session is stored before its plaintext goes on.
#   ratchet                  the ratchet store: our identity, the signed
#                            pre-key and the one before it, one-time pre-keys
#   own                      {device N rotated SECS}
#   session/<p>/<jid>/<dev>  a session under profile p (ours with ourselves
#                            at our own JID and device)
#   device/<jid>/<dev>       {key K trust T new_key K2 proven P first_seen S
#                            last_active S}: K the identity key pinned at
#                            first sight, the hex of its 0.3 (X25519)
#                            encoding whichever profile brought it (pinOf),
#                            so a device has one pin, fingerprint and trust
#                            under both; T undecided, trusted, untrusted or
#                            compromised; K2 the key it claims since its key
#                            changed, until accept_identity; P the profiles
#                            it proved to speak; key_v2 its key as OMEMO 2
#                            gave it (labels are checked under it); blind 1
#                            when trusted blind; kept 1 when that was this
#                            device keeping it in use (KeepBlindTrusted),
#                            not the user's word
#   refused/<p>/<jid>/<dev>  {reason R at SECS}: the device's bundle under
#                            p was refused (it does not verify, a :2 bundle
#                            with a 0.3 key, an empty one), so a connect
#                            does not fetch it again (WarmBundles); dropped
#                            when a bundle of it is taken, when it leaves
#                            its list, and REFUSED_RECHECK_S after
#   resource/<dev>           {resource R at SECS}: the resource our own
#                            device <dev> was last seen sending from, and
#                            when (NoteResource); display only
#   resource/<jid>/<dev>     the same for a peer's device <dev> (since
#                            1.3.10): its resource in a 1:1 message that
#                            opened under it
#   pending/<jid>/<dev>      untrusted: the user's refusal of a device whose
#                            key is not in yet, made the device row's trust
#                            when its key first arrives, by whatever path
#                            (NewRowTrust; trust says why a trust is refused)
# The module omemo_atm (XEP-0450; the ATM section below):
#   enabled                  0 with automatic trust management turned off
#                            by the user, 1 on; no row is on (since 1.4.0-rc2)
#   postponed                {{jid dev xml} ..}: trust messages from devices
#                            not authenticated yet
#   bykey                    {jid pin} -> trusted|untrusted: what a trust
#                            message said of a key no device holds yet
#   seen                     key -> when: the trust messages read, by their
#                            stanza's keys (AtmOnce)
# A backup carries the device/ and pending/ rows alone (backup.tcl): a
# restored install is a new device that keeps what the user decided about
# others. Blind trust, the
# per-chat switches and modes and the device label are settings
# (omemo.blind_trust, omemo.enabled.<jid>, omemo.mode.<jid>,
# omemo.device_label); the switches and modes sync to our other devices
# through the sync store's verified tier, as do trust decisions
# (omemo-chat/<jid> and omemo-trust/<jid>/<device> since 1.4.0; before,
# https://ns.another.im/omemo-chats/0 and https://ns.another.im/omemo-trust/0,
# now each read once to move; below). Device
# lists and bundles are not kept: they are what the server said this
# connection.
#
# Security invariants:
#   1. A pinned key is replaced only by the user (accept_identity, with the
#      fingerprint they were shown, here or on another device of ours:
#      TryDecision; for a device of our own, verify start: AcceptOwnKey),
#      or by blind trust while it still decides for the peer
#      (on, no device of the peer verified, this one never looked at:
#      AutoAcceptKey), as in Conversations, since blind trust would take the
#      same key under a new device id anyway. Otherwise a changed key is
#      recorded beside the pin (new_key, <FingerprintChanged>) and its
#      messages are not read: an undecided device becomes compromised, a
#      trusted or untrusted one keeps the user's choice (KeyChanged).
#   2. encrypt never falls back to cleartext: it returns <encrypted/> or
#      raises.
#   3. A key is pinned only once a signature (a bundle) or the ratchet (a
#      message) vouched for it, so a forged first sighting chooses nothing.
#   4. A device id is the sender's to choose: a key exchange makes a device
#      known only when the sender's list names it (or, read before the list,
#      provisionally, until it comes), and only a listed device is healed.
#   5. Trust decides what is sent, not what is read, as in Conversations: a
#      message from an untrusted, compromised or undecided device opens under
#      its pinned key and its row is flagged (senderUntrusted); one under
#      another key is not read (1). A call or a JET file sealed by an
#      untrusted or compromised device is still refused.
#   6. A room names the real JID of a room message's or a room private
#      message's sender, and nothing else vouches for it (Unwrap's
#      $relayed): such a message changes nothing we believe about a
#      device's identity. Another key than the pin is never taken (blind
#      trust or not) and makes no device compromised, it is only recorded
#      as new_key where none is (ClaimedKey); a device with no row is never
#      pinned from it (no_key: its bundle is fetched instead, when its
#      owner's own list names it, and the message read again under it: KeyWait), and no heal goes out for it to a device
#      we hold no session with. Keys come from the JID's own device list
#      and bundles (its PEP) and from 1:1 traffic its server delivered.
#   7. A device of our own account becomes trusted only through a
#      comparison (since 1.4.0): the host's trust and accept_identity
#      refuse one ({OMEMO OWN_VERIFY}); SetTrust, which the wire cannot
#      reach, serves verify/0, a scanned trust URI, the device link and the
#      Matrix SAS; a synced verification or a trust message from a device
#      of ours that counts writes it too, a synced blind trust of one never.
#
# Blind trust follows the server's device list: every undecided device the
# peer's server lists with a bundle is encrypted to until the user verifies a
# device of that peer. That is the bargain of Blind Trust Before Verification,
# and verifying one device ends it.

# Loaded without the ratchet too: the module's methods sit on the message path
# whether or not anything is encrypted (extension_present).
catch {package require tacky::omemo 0.2}
package require tacky::crypto
catch {package require tacky::xmpp::sce}

# The crypto the rest of tacky/ calls beside OMEMO: random bytes, SHA-256
# (XEP-0300) and XEP-0454's AES-GCM, the tag after the ciphertext; a key of 32
# bytes is AES-256, of 16 (JET's aes-128-gcm-nopadding) AES-128, an IV 12
# bytes or the 16 older senders used. A key and IV used twice give GCM's
# authentication away, so media_encrypt_with's caller draws a fresh pair per
# file.
namespace eval ::tacky::omemo {
    proc random {n} { tacky::crypto::random $n }
    proc sha256 {bytes} { tacky::crypto::digest sha-256 $bytes }
    proc media_encrypt {plaintext} {
        set key [tacky::crypto::random 32]
        set iv [tacky::crypto::random 12]
        dict create key $key iv $iv ct [tacky::crypto::aead_seal $key $iv "" $plaintext]
    }
    proc media_encrypt_with {key iv plaintext} { tacky::crypto::aead_seal $key $iv "" $plaintext }
    proc media_decrypt {key iv ciphertext} { tacky::crypto::aead_open $key $iv "" $ciphertext }
    # The same over files, a piece at a time where the extension can
    # (aead_seal_file, aead_open_file), so an attachment of hundreds of
    # megabytes is never held whole; a build without them reads the file
    # whole. Written to
    # a scratch .part (PartFor) and renamed, so a reader never sees half a file and an
    # open whose tag fails leaves nothing. media_decrypt_file with no $out
    # checks the tag only.
    proc media_encrypt_file {key iv in out} {
        if {[llength [info commands ::tacky::crypto::aead_seal_file]]} {
            StreamTo $out [list tacky::crypto::aead_seal_file $key $iv $in]
            return
        }
        StreamTo $out [list WholeTo [list media_encrypt_with $key $iv]] $in
    }
    proc media_decrypt_file {key iv in {out ""}} {
        if {[llength [info commands ::tacky::crypto::aead_open_file]]} {
            if {$out eq ""} { tacky::crypto::aead_open_file $key $iv $in; return }
            StreamTo $out [list tacky::crypto::aead_open_file $key $iv $in]
            return
        }
        if {$out eq ""} {
            set fh [open $in rb]
            try { media_decrypt $key $iv [read $fh] } finally { close $fh }
            return
        }
        StreamTo $out [list WholeTo [list media_decrypt $key $iv]] $in
    }
    # media_decrypt_file with the plaintext's digest under each of $algos
    # (file.tcl hash_algos), {ALGO digestBytes ...}, taken in the same pass;
    # $out "" writes the plaintext nowhere.
    proc media_digest_file {key iv in out algos} {
        if {$out eq ""} { return [tacky::crypto::aead_open_file $key $iv $in "" $algos] }
        file mkdir [file dirname $out]
        set part [PartFor $out]
        if {[catch {tacky::crypto::aead_open_file $key $iv $in $part $algos} digests opts]} {
            catch {file delete -force -- $part}
            return -options $opts $digests
        }
        file rename -force -- $part $out
        return $digests
    }
    # A scratch file beside $out for its bytes until they are whole:
    # created here, empty and new (O_EXCL), readable by this user alone
    # (0600: an opened file's plaintext sits in it before its tag is
    # checked), under a name of its own, "$out.PID-N.part", so a user's own
    # "<name>.part" in a Save-as folder is never written over.
    variable PartSeq 0
    proc PartFor {out} {
        variable PartSeq
        for {set i 0} {1} {incr i} {
            set part $out.[pid]-[incr PartSeq].part
            if {![catch {open $part {WRONLY CREAT EXCL} 0600} fh opts]} {
                close $fh
                return $part
            }
            if {$i >= 99 || [lindex [dict getdef $opts -errorcode {}] 1] ne "EEXIST"} {
                return -options $opts $fh
            }
        }
    }
    # {*}$cmd PART (then any $args): written to a PartFor scratch file,
    # renamed onto $out.
    proc StreamTo {out cmd args} {
        file mkdir [file dirname $out]
        set part [PartFor $out]
        if {[catch {{*}$cmd {*}$args $part} err opts]} {
            catch {file delete -force -- $part}
            return -options $opts $err
        }
        file rename -force -- $part $out
    }
    # The whole-file fallback: {*}$fn over IN's bytes, into PART.
    proc WholeTo {fn in part} {
        set fh [open $in rb]
        try { set bytes [{*}$fn [read $fh]] } finally { close $fh }
        set fh [open $part wb]
        try { puts -nonewline $fh $bytes } finally { close $fh }
    }
}

namespace eval ::xmpp::client::omemo {
    variable NS_PUBSUB       http://jabber.org/protocol/pubsub
    variable NS_PUBSUB_OWNER http://jabber.org/protocol/pubsub#owner
    variable NS_EME          urn:xmpp:eme:0
    variable NS_HINTS        urn:xmpp:hints
    variable NS_DISCO_ITEMS  http://jabber.org/protocol/disco#items
    variable NS_CLIENT       jabber:client
    # The cleartext <body/> a client that cannot read OMEMO shows (XEP-0384
    # §7, message.tcl BuildMessageStanza); SynthesisePlain replaces it.
    variable FALLBACK_BODY "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
    # The same for an album's announcement sealed in an OMEMO 2 envelope
    # (message.tcl AlbumAnnouncement), %d its files.
    variable FALLBACK_ALBUM "I sent you an OMEMO encrypted album of %d files but your client doesn't support OMEMO."

    # The profiles spoken, best first.
    variable PROFILES {v2 legacy}
    # The per-chat modes and the profiles each lets a message go out under,
    # best first.
    variable MODES {
        auto   {v2 legacy}
        legacy {legacy}
        modern {v2}
    }

    # The private nodes the chats' choices and the trust decisions are synced
    # through (pte_seal.tcl).
    variable NS_CHATS https://ns.another.im/omemo-chats/0
    variable NS_TRUST https://ns.another.im/omemo-trust/0
    # blind (after 1.3.10): the user trusted the key without checking it. A
    # reader of 1.3.10 or older leaves such an entry out (its own copy of
    # this list), so it never takes one for a verification.
    variable TRUST_STATES {trusted untrusted undecided accepted blind}

    # The modules of our rows in the account's store (see the header and where
    # each is used).
    variable MODULE omemo
    variable MUC_MODULE omemo_muc
    variable OWN_MODULE omemo_own
    # "jid device" -> the fingerprint the user trusted themselves (Verified):
    # blind trust writes none, so it is told apart from a person's word.
    variable VERIFIED_MODULE omemo_verified
    # XEP-0450 (the module's ATM section): its rows (enabled, postponed,
    # bykey), the most key owners one message names, how often and how far
    # apart a send waiting for keys is tried, the most messages kept from
    # devices not yet authenticated and keys kept before their device came.
    variable ATM_MODULE omemo_atm
    variable ATM_MAX_OWNERS 64
    variable ATM_TRIES 5
    variable ATM_RETRY_MS 3000
    variable ATM_MAX_POSTPONED 32
    variable ATM_MAX_BYKEY 256
    # The trust messages read, by stanza (AtmOnce).
    variable ATM_MAX_SEEN 1024
    # Seconds a trust message's <time/> may be ahead of our clock (AtmWhen).
    variable ATM_AHEAD 300
    # The OMEMO 2 messages with no body (sealed receipts, markers, reactions,
    # a trust message) opened live: "s ID" (the stanza-id our server gave
    # it), "r ROOM ID DEV" (a room's, the sender's device beside it) or,
    # for one that came with none (a carbon), "o JID OID DEV" (its
    # sender's bare JID, origin-id and device) -> when, in microseconds; at
    # most SIGNAL_MAX, the oldest going first (NoteSignal, SignalSeen); since
    # 1.5.0-rc1 every opened message with no row of its own (OpenedKeys),
    # and one with no stanza-id by its ciphertext, "c JID DEV DIGEST". A
    # room's go by themselves, at most SIGNAL_ROOM_MAX of one room and
    # SIGNAL_ROOMS_MAX of all, so a busy room (its reactions, its members'
    # corrections) pushes out neither a 1:1 chat's nor another room's.
    variable SIGNAL_MODULE omemo_signal
    variable SIGNAL_MAX 4096
    variable SIGNAL_ROOM_MAX 2048
    variable SIGNAL_ROOMS_MAX 8192
    # The devices remembered as having no session (NoSession), the oldest
    # forgotten first: a sender picks the id an Unwrap asks about.
    variable NO_SESSION_MAX 4096
    # "jid device" -> {fp F state S ts T done D}: decisions synced with our
    # other devices (https://ns.another.im/omemo-trust/0).
    variable DECISION_MODULE omemo_decision
    # <DecryptFailed>'s `reason` per way a message fails to open, and the
    # placeholder shown in its place (the event's `text`, the row's body); the
    # schema lists the same words.
    variable DECRYPT_FAILED {
        not_for_us {[OMEMO] Message not encrypted for this device}
        crypto     {[OMEMO] Could not decrypt message}
        payload    {[OMEMO] Could not decrypt message}
        malformed  {[OMEMO] Could not read message payload}
        untrusted  {[OMEMO] Sender's identity key changed - possible MITM}
        unlisted   {[OMEMO] Message from a device the sender does not list}
        unknown_sender {[OMEMO] Could not decrypt message: the room did not say who sent it}
        no_key     {[OMEMO] Could not decrypt message: no key for this device yet}
        sce        {[OMEMO] Message refused: written for another conversation}
    }

    # ---- times and limits ----

    # The signed pre-key's age at which a connect rotates it. The store keeps
    # the one before, so a peer whose copy of our bundle is one rotation old
    # can still start a session; rotating faster than peers refetch would
    # strand them.
    variable SPK_ROTATE_SECONDS [expr {7 * 86400}]
    # How long the signed pre-key before is kept after a rotation, for pre-key
    # messages made against the old bundle (written offline, retried by a
    # server, or raced against the rotation); XEP-0384 names no figure. It is
    # forgotten (ForgetPreviousSpk) only once a connection has been up
    # SPK_FORGET_DELAY_MS, so the catch-up is read with it first.
    variable SPK_FORGET_SECONDS [expr {3 * 86400}]
    variable SPK_FORGET_DELAY_MS 300000
    # A send waits while a device's bundle is being fetched, and `iq request`
    # waits a minute on its own: a server that swallows the IQ would wedge the
    # chat without this deadline.
    variable BUNDLE_FETCH_TIMEOUT_MS 10000
    # A bundle fetched longer ago than this is fetched again before a
    # session is started from it (Plan, Rekey): its one-time pre-keys may
    # have been spent since, by another sender's key exchange, and the
    # device holds a spent one for SPENT_GRACE_MS only (XEP-0384 §6), so a
    # key exchange drawn from a bundle older than that can name one it no
    # longer has (PREKEY: the first message unreadable, then a heal). A
    # bundle younger than the grace cannot: whatever the device spent
    # since we fetched it, it spent after we fetched it, and still holds.
    # Less than the grace by a minute, for the message's own way there.
    variable BUNDLE_MAX_AGE_MS 240000
    # While the lists and bundles of a room's members, or a JID's many
    # bundles, come in, its trust list is told at most this often; when the
    # last is in, at once (TellHeld).
    variable TRUST_TELL_MS 250
    # Bundle fetches on the wire at once; the rest queue (FetchBundle). Asked
    # all together, an account's hundreds of devices answered past the
    # deadline and were left out of the send. The deadline runs from when a
    # fetch is sent.
    variable MAX_BUNDLE_FETCHES 8
    # Our own :2 bundles still to fetch are asked for together, the node's
    # newest OWN_NODE_MAX in one answer, from OWN_NODE_MIN of them on
    # (FetchOwnNode). A bundle is some 7 kB, a stanza of over 1 MiB is not
    # read (tacky-core MAX_STANZA_BYTES).
    variable OWN_NODE_MIN 3
    variable OWN_NODE_MAX 64
    # The warm-up fetches wait for the account's catch-up (WarmBundles), at
    # most this long from its start; 0 for not at all.
    variable WARM_HOLD_MS 10000
    # Another device of ours whose bundle is gone is asked for again after
    # this long before it leaves our list (OwnBundleGone): it may have only
    # just listed itself.
    variable STALE_OWN_RECHECK_MS 60000
    # A peer's device whose bundle the server says is not there is asked for
    # again after this long, doubling, PEER_BUNDLE_RECHECKS times: a client
    # that lists itself first may not have published its bundle yet.
    variable PEER_BUNDLE_RECHECK_MS 2000
    variable PEER_BUNDLE_RECHECKS 3
    # A device whose bundle was refused (RefusedKept) is not warmed again
    # for this long (seconds): a bundle published wrong is published wrong
    # at the next connect too, and a device that fixes itself is fetched by
    # the first send to it, or after this.
    variable REFUSED_RECHECK_S [expr {7 * 86400}]
    # How often our other known devices are checked to still have a bundle
    # (CheckOwnBundles).
    variable OWN_BUNDLES_CHECK_S 86400
    # How often a retire reads a list again that another device changes
    # meanwhile, and how often a connection takes a retired device off a list
    # that names it again.
    variable RETIRE_ROUNDS 5
    # Another device of ours neither heard from nor newly seen for this many
    # days leaves our lists (PruneIdleOwn): a reinstalled app's old device
    # keeps its bundle on the server, and nothing else catches it.
    variable OWN_IDLE_DAYS 30
    # Another device of ours that has left our key exchange unanswered this
    # many days, and was not heard from since it began, gets no more keys
    # until it is heard from (OwnKexSilent): XEP-0384 repeats the exchange
    # "until a response by the recipient confirms" it, and a dead install
    # never confirms, so every message we write would carry its X3DH header
    # for good. It stays on our lists, and a
    # session already answered is never affected: only an exchange that was
    # never completed.
    variable OWN_KEX_SILENT_DAYS 7
    # Any device, ours or a peer's, that has been keyed UNHEARD_MESSAGES of
    # our messages over UNHEARD_DAYS or more without a word from it (no
    # message, no answer to a key exchange, no heartbeat: a device that reads
    # sends one every 53 messages, XEP-0384 §6) gets no more keys until it is
    # heard from (UnheardStale): a dead install would otherwise be written to
    # for good, and every key to it is a message whose forward secrecy hangs
    # on a device nobody holds. Gajim stops at 300 unacknowledged messages,
    # Smack at 400; the days keep a phone that is off for weeks reading what
    # it comes back to. A peer none of whose usable devices is left keeps
    # them all: the rule never makes a send fail.
    variable UNHEARD_MESSAGES 300
    variable UNHEARD_DAYS 30
    # The counts of keys written are stored at most this often while they
    # only grow, and at the stream's and the client's end: one lost in a
    # crash keeps a device a little longer.
    variable UNHEARD_STORE_MS 30000
    # Seconds a message from a device its sender's list does not name may be
    # dated before that list was read and still have the list asked for again
    # (AskIfUnlisted): an archived message from a device that has left its
    # list since does not.
    variable UNLISTED_SLACK_S 300
    # last_active moves only by this much: it is a "last used" time, and a
    # chat must not rewrite the device's row with every message.
    variable ACTIVE_STEP 3600
    # How long an empty device list of a room member stands before a send
    # to the room asks it again (PlanRoom).
    variable EMPTY_LIST_RECHECK_MS 30000
    # How long a MUX channel's sends wait for its disco#info and member
    # lists before they fail (PlanRoom ChannelWait).
    variable CHANNEL_WAIT_MS 30000
    # The same for a room we mean to be in and are not (muc OutForNow).
    variable CHANNEL_OUT_WAIT_MS 1800000
    # XEP-0384 §6 outside the account's catch-up walk: a one-time pre-key a
    # key exchange used is held this long after that exchange (SpentGrace),
    # so a second sender that drew the same one from the same bundle (1 in
    # 100 a pair; two members writing their first words into a room at
    # once) still opens; then it is wiped. Each spent pre-key has its own
    # deadline: a later exchange, a forged one included, holds no earlier
    # one longer (until FR13 C5 every exchange read restarted one timer
    # for them all, so the hold had no bound).
    variable SPENT_GRACE_MS 300000
    # Minimum interval between heals of one peer device, kept across
    # reconnects (HealAt), so two confused clients cannot re-key in a loop;
    # and how many devices may be inside their window at once.
    variable HEAL_WINDOW_MS 60000
    variable HEAL_MAX 512
    # How many heals in a row may only send an unanswered re-key's key
    # exchange again (Heal) before the next one fetches a bundle and starts
    # over: a peer that can never take that exchange (its pre-key spent on
    # both sides, the peer's answers lost past MAX_SKIP) is not left
    # unreadable for good, and a forger keeps a working session's state
    # waiting at most this many heal windows.
    variable HEAL_RESENDS 3
    # How many devices of one bare JID may be healed inside HEAL_WINDOW_MS:
    # a JID lists as many devices as it likes (MAX_LIST_DEVICES), and each
    # heal is a bundle fetch and a key exchange on our stream.
    variable HEAL_JID_MAX 8
    # Our bundle is put up again after a key exchange spent one of its
    # one-time pre-keys (SchedulePublishBundle) at most once in
    # REPUBLISH_MIN_MS, or once in REPUBLISH_URGENT_MS while
    # REPUBLISH_URGENT_SPENT or more were spent since the last one. Each
    # republish is both profiles' bundles, kilobytes each: one per key
    # exchange let a contact that kept sending fresh ones fill the stream
    # past the server's shaper (ejabberd's default c2s one, 3 KB/s), and
    # every message we wrote waited behind it (tester's report,
    # 2026-12-08). A pre-key spent and still on the server is held until
    # the republish that drops it has been answered, and SPENT_GRACE_MS
    # after (SpentPublished), so a key exchange drawn from it meanwhile
    # still opens.
    variable REPUBLISH_MIN_MS 300000
    variable REPUBLISH_URGENT_MS 30000
    variable REPUBLISH_URGENT_SPENT 50
    # The spent pre-keys a store holds at most (tacky-omemo's
    # MAX_SPENT_PREKEYS, a bundle's worth), past which the store wipes its
    # oldest held one to hold the next. Since 1.3.8 (SpentRoom) none a
    # published bundle of ours may still offer (Unpub) is lost that way: at
    # the cap a live key exchange first makes room by wiping the oldest
    # held one no bundle offers any longer, and with none such it is
    # undone (nothing spent; unreadable and healed, as one past its budget)
    # rather than push out a key another sender may have drawn; and once
    # SPENT_FULL_UNPUB of the held ones are on a published bundle, the
    # bundles go up again at once (at most once in SPENT_FULL_REPUBLISH_MS),
    # which takes them off it.
    variable SPENT_MAX 100
    variable SPENT_FULL_UNPUB 75
    variable SPENT_FULL_REPUBLISH_MS 5000
    # How many one-time pre-keys the live key exchanges of one bare JID may
    # spend in KEX_BUDGET_MS (KexBudget): a contact's, a room member's, or
    # KEX_BUDGET_STRANGER for anyone else; our own account's are not
    # counted. A key exchange past it is undone (no pre-key spent, no
    # session replaced) and read as unreadable, healed like one (Heal); an
    # archived one is not counted (the catch-up holds what it spends and
    # republishes once). A repeat of a key exchange spends nothing.
    variable KEX_BUDGET 10
    variable KEX_BUDGET_STRANGER 3
    variable KEX_BUDGET_MS 600000
    # A device list read again because a message came from a device it
    # does not name (DoDecrypt: unlisted, a room's no_key) is read at most
    # once in this long per JID and profile: each message would otherwise
    # ask once the last read was answered.
    variable LIST_REFETCH_MS 30000
    # A message that could not be read for the want of its sender's device
    # (KEY_WAIT_REASONS) is read again once it is known (KeyWait), and says
    # so until then.
    variable KEY_WAIT_REASONS {no_key unlisted}
    variable KEY_WAIT_TEXT {[OMEMO] Waiting for the key of the sender's device}
    # How many devices of one JID a key exchange may make known before that
    # JID's list is (Unwrap's provisional devices).
    variable PROVISIONAL_MAX 8
    # How long a live message from a device its sender's list does not name
    # waits for that list read again (DispatchDecrypt HoldUnlisted) before
    # it is read against the list as held: a read nobody answers does not
    # keep it from the chat.
    variable UNLISTED_HOLD_MS 10000
    # The device ids one list may name; the rest are ignored. A real list
    # holds a handful (XEP-0384 names no limit); each id is a bundle fetch
    # and a stored row.
    variable MAX_LIST_DEVICES 128
    # A device of ours just listed is asked for its bundle again this soon,
    # this many times, doubling: a new device publishes its list before its
    # bundle.
    variable NEW_OWN_RECHECK_MS 2000
    variable NEW_OWN_RECHECKS 3
    # Draws before a fresh identity gives up on an id our lists do not hold: a
    # bound only, so a list naming every id cannot spin the loop.
    variable NEW_DEVICE_DRAWS 32
    # A fresh identity waits for both of our lists; one whose fetch failed for
    # a passing reason is asked for again after this long, doubling,
    # NEW_DEVICE_RETRIES times. Then, or at once on a settled answer
    # (listErrorIsFinal), the identity is made against the lists that
    # answered, or a server that never lets us read our list would leave the
    # account without OMEMO for good. A list refused for good is published
    # with this device alone; one that only kept failing is not published
    # until a fetch reads it, since it may name our other devices.
    variable NEW_DEVICE_RETRY_MS 5000
    variable NEW_DEVICE_RETRIES 4
    # A pull of <NewDevice> while the session's read of our trust list is
    # still out waits for it this long at most (PullNewDevice).
    variable PULL_HOLD_MS 20000
    # A peer's list whose fetch failed for a passing reason (a timeout, an
    # unreachable server, a wait-type error) stays unknown, so the send waits
    # rather than fail, and is asked for again after this long, doubling,
    # LIST_RETRIES times; each send asks again too.
    variable LIST_RETRY_MS 5000
    variable LIST_RETRIES 5
    # A peer's list recorded empty from a refusal other than item-not-found
    # (Prosody answers a JID the peer blocked service-unavailable) is asked
    # for again by a send that reaches no one once the refusal is this old: a
    # block lifted since (XEP-0191 §3.4) gives no event to the blocked
    # side. A refusal newer than this fails the send.
    variable LIST_REFUSED_RECHECK_MS 30000
    # A peer's list read empty (no device on it, or no node) is asked for
    # again by a send that reaches no one once the read is this old: a peer
    # we have no presence subscription with gets us no +notify, so a device
    # it lists after our read would stay unknown for the whole connection.
    # A newer read fails the send.
    variable LIST_EMPTY_RECHECK_MS 30000
    # Peers' list fetches answered with one of these (the domain does not
    # resolve, or does not answer: ejabberd's wait-type remote-server-timeout
    # "host-unknown" for a gateway domain that is gone) vote the domain
    # unreachable (DownVote); two votes, from at least two of its JIDs, mark
    # it for DOMAIN_DOWN_MS: no list of a JID there is asked for, and no
    # retry runs, until then (DomainDown), so a dead gateway domain is not
    # asked again and again. What one passing s2s or DNS failure must not
    # do: the failures within DOMAIN_VOTE_BURST_MS of a vote's
    # first are that vote (a connect asks for every list there at once, and
    # they fail together), remote-server-not-found votes like a timeout
    # rather than marking alone, votes go after DOMAIN_DOWN_MS, any other
    # answer from the domain clears its votes and its mark, and our own
    # account's domain is never voted on.
    variable DOMAIN_DOWN_ERRORS {remote-server-not-found remote-server-timeout}
    variable DOMAIN_DOWN_MS 600000
    variable DOMAIN_VOTE_BURST_MS 3000
    # Our own list is asked for again the same way for as long as the
    # connection lasts, the delay doubling up to this: until it is read this
    # device is on no list under that profile.
    variable OWN_LIST_RETRY_MAX_MS 300000
    # The conditions on a device list fetch that are the server's settled
    # answer (no list to be had, or not ours to see), not a passing failure. A
    # wait-type error is passing whatever its condition.
    variable LIST_FINAL_ERRORS {
        item-not-found feature-not-implemented service-unavailable forbidden
        not-allowed not-authorized registration-required subscription-required
        not-acceptable bad-request
    }

    # Whether there is a real ratchet behind `tacky::omemo`. Advertising the
    # OMEMO feature and trying to encrypt both turn on it, and must agree. A
    # proc so a test can build a client without one.
    proc extension_present {} {
        return [expr {[package provide tacky::omemo] ni {"" 0.0}}]
    }

    # A device id for a fresh identity (XEP-0384: 1 to 2^31-1). A proc so a
    # test can choose the draws.
    proc drawDeviceId {} {
        while 1 {
            binary scan [tacky::crypto::random 4] Iu n
            set n [expr {$n & 0x7fffffff}]
            if {$n} { return $n }
        }
    }

    # Whether a failed device list fetch is the server's settled answer.
    proc listErrorIsFinal {stanza} {
        variable LIST_FINAL_ERRORS
        if {[xsearch $stanza error -get @type] eq "wait"} { return 0 }
        return [expr {[errorCondition $stanza] in $LIST_FINAL_ERRORS}]
    }

    # A room chat's room JID (room@service?join or the bare JID), normalised;
    # "" for no JID.
    proc roomOf {jid} {
        regsub {\?join$} $jid {} jid
        if {$jid eq "" || ![jid valid $jid]} { return "" }
        return [jid norm [jid bare $jid]]
    }

    # What the two profiles do differently in form (choosing between them is
    # Plan's):
    #   ns          their elements' namespace
    #   devices     the device list's PEP node; list its element
    #   bundles     the bundles' PEP node: under 0.3 one per device, the
    #               id appended (perDevice), its item `current`; under :2
    #               one node, an item per device
    #   bundle      the bundle's element and attribute names, by role
    #   kex         the <key/> attribute that marks a key exchange
    #   byJid       whether <key/>s are grouped by the JID they are for
    #   labels      whether the device list carries labels (XEP-0384 0.9)
    #   envelope    whether the payload is a XEP-0420 envelope; 0.3's is the
    #               body text, its IV in the header's <iv/>
    #   ratchet     the ratchet commands' option (omemo2-spec.md's Contract A)
    #   keyPrefix   what precedes a Curve25519 key on the wire (see raw)
    #   empty       the key material an empty message encrypts (XEP-0384:
    #               "encrypt 32 zero-bytes")
    variable PROFILE {
        legacy {
            ns        eu.siacs.conversations.axolotl
            devices   eu.siacs.conversations.axolotl.devicelist
            list      list
            bundles   eu.siacs.conversations.axolotl.bundles:
            perDevice 1
            bundle    {ik identityKey spk signedPreKeyPublic spkid signedPreKeyId
                       sig signedPreKeySignature pk preKeyPublic pkid preKeyId}
            kex       prekey
            byJid     0
            labels    0
            envelope  0
            ratchet   {}
        }
        v2 {
            ns        urn:xmpp:omemo:2
            devices   urn:xmpp:omemo:2:devices
            list      devices
            bundles   urn:xmpp:omemo:2:bundles
            perDevice 0
            bundle    {ik ik spk spk spkid id sig spks pk pk pkid id}
            kex       kex
            byJid     1
            labels    1
            envelope  1
            ratchet   {-profile v2}
        }
    }
    dict set PROFILE legacy keyPrefix \x05
    dict set PROFILE v2     keyPrefix ""
    dict set PROFILE legacy empty ""
    dict set PROFILE v2     empty [binary format x32]

    proc prof {p what} {
        variable PROFILE
        dict get $PROFILE $p $what
    }
    proc ns {p} { prof $p ns }
    proc devicesNode {p} { prof $p devices }
    # Legacy's node for device $dev; :2's one node whatever $dev.
    proc bundlesNode {p {dev ""}} {
        expr {[prof $p perDevice] ? "[prof $p bundles]$dev" : [prof $p bundles]}
    }
    proc popt {p} { prof $p ratchet }

    # The profile of an element's namespace, "" for a foreign one.
    proc profileOf {node} {
        variable PROFILE
        dict for {p facts} $PROFILE {
            if {[dict get $node ns] eq [dict get $facts ns]} { return $p }
        }
        return ""
    }

    # OMEMO 0.3 sends Curve25519 keys as 33 bytes, a 0x05 type byte then the
    # point; the ratchet takes the 32. Some clients publish :2 keys that way
    # too.
    proc raw {key} {
        if {[string length $key] == 33 && [string index $key 0] eq "\x05"} {
            return [string range $key 1 end]
        }
        return $key
    }

    # A device's pin: the hex of its identity key in the 0.3 (X25519)
    # encoding, whichever profile brought it ($key in $p's encoding), so a
    # device speaking both has one pin, fingerprint and trust.
    proc pinOf {p key} {
        set key [raw $key]
        if {$p eq "v2"} {
            set key [tacky::omemo::ratchet identity_convert $key -from v2 -to legacy]
        }
        return [binary encode hex $key]
    }

    # =====================================================================
    # The OMEMO elements
    # =====================================================================
    #
    # The only place that knows an OMEMO element by name. Values are base64 in
    # the XML and bytes everywhere else; keys as the wire has them (raw).
    #
    #   <list/> | <devices/>   <-> a list of device ids
    #   <bundle/>              <-> {profile identity_key signed_pre_key
    #                               signed_pre_key_id signature prekeys}
    #   <encrypted/>           <-> {profile sender_device keys iv payload},
    #                               keys {device kex jid data}

    # The error condition of an IQ reply, "" for a result.
    proc errorCondition {stanza} {
        if {[xsearch $stanza -get @type] ne "error"} { return "" }
        foreach tag [xsearch $stanza error * -gather tag] {
            if {$tag ne "text"} { return $tag }
        }
        return undefined-condition
    }

    # An asynchronous method's answer, to its -command; and its refusal, to
    # its -onerror, or the log when it has none.
    proc answer {cb result} {
        if {$cb ne ""} { {*}$cb $result }
    }
    proc answerError {onerr code message} {
        if {$onerr ne ""} { {*}$onerr $message; return }
        jlog warn "OMEMO: $message ($code)"
    }
    # The callbacks waiting on a fetch, each with $args; "" is no callback.
    proc notify {callbacks args} {
        foreach cb $callbacks {
            if {$cb ne ""} { {*}$cb {*}$args }
        }
    }

    # Every device id an inventory (TakeInventory) names, and $own unless 0.
    proc inventoryDevices {inv own} {
        set out [list]
        foreach p {legacy v2} {
            lappend out {*}[dict get $inv lists $p] {*}[dict get $inv bundles $p]
        }
        if {$own} { lappend out $own }
        lsort -unique -integer $out
    }

    # Whether $id is an integer as an id is read here: in any of Tcl's forms
    # (deviceId), by its length first, so that no long text of digits is
    # taken for a number (tacky/xmpp/number.tcl).
    proc isWireId {id} {
        expr {[string length $id] <= 20 && [string is wide -strict $id]}
    }

    # Whether $id is a device id (XEP-0384: 1 to 2^31-1), and $fp a key's
    # fingerprint as trust_list shows it (lowercase hex).
    proc isDeviceId {id} {
        expr {[isWireId $id] && $id > 0 && $id <= 0x7fffffff}
    }
    proc isFingerprint {fp} { regexp {^[0-9a-f]{64,}$} $fp }

    # Some publishers wrap long values: whitespace goes before a strict
    # decode, and anything else in there is malformed.
    proc b64out {bytes} { binary encode base64 $bytes }
    proc b64in {text} {
        binary decode base64 -strict [regsub -all {[ \t\r\n]} $text ""]
    }

    # A PEP query for a node's items (the one item $item when given), and
    # the request that deletes a node of ours.
    proc itemsQuery {node {item ""}} {
        variable NS_PUBSUB
        j pubsub -ns $NS_PUBSUB {
            j items -node $node { if {$item ne ""} { j item -id $item } }
        }
    }
    proc nodeDelete {node} {
        variable NS_PUBSUB_OWNER
        j pubsub -ns $NS_PUBSUB_OWNER { j delete -node $node }
    }
    # The query for one device's bundle: :2 keeps every device's on one node.
    proc bundleQuery {p dev} {
        itemsQuery [bundlesNode $p $dev] [expr {[prof $p perDevice] ? "" : $dev}]
    }

    # ---- device list ----

    # Ids out of a located <list/> or <devices/>. An unusable id is skipped,
    # not fatal to the list, which would make the peer's other devices
    # unreachable; an id listed twice is kept once.
    proc deviceListFromNode {node {skippedVar ""} {labelsVar ""}} {
        if {$skippedVar ne ""} { upvar 1 $skippedVar skipped }
        if {$labelsVar ne ""} { upvar 1 $labelsVar labels }
        set skipped [list]
        set labels [dict create]
        set ids [list]
        set seen [dict create]
        foreach d [xsearch $node device] {
            set id [xsearch $d -get @id]
            if {[isDeviceId $id]} {
                set id [expr {$id + 0}]
                if {[dict exists $seen $id]} continue
                dict set seen $id 1
                lappend ids $id
                # XEP-0384 0.9: a label counts only with its labelsig, checked
                # against the device's key once that is known (DeviceLabel).
                # Kept as it came, with its labelsig or without one (a
                # client before 0.9 writes none), so a rewrite of the list
                # carries it unchanged.
                set label [xsearch $d -get @label]
                set sig [xsearch $d -get @labelsig]
                if {$label ne ""} {
                    dict set labels $id [dict create label $label labelsig $sig]
                }
            } else {
                lappend skipped $id
            }
        }
        return $ids
    }

    # The <list/> or <devices/> of a fetched or pushed list under $p, "" for
    # none: the item `current`, else the first item holding a list, since a
    # node may hold more than one item and the first need not be the current
    # one.
    proc listElementOf {stanza p} {
        set tag [prof $p list]
        set ns [ns $p]
        set items [xsearch $stanza pubsub items item]
        if {![llength $items]} { set items [xsearch $stanza event items item] }
        set node ""
        foreach item $items {
            set list [lindex [xsearch $item $tag -ns $ns] 0]
            if {$list eq ""} continue
            if {[xsearch $item -get @id] eq "current"} { return $list }
            if {$node eq ""} { set node $list }
        }
        return $node
    }

    # $labels: device -> {label L labelsig S} for the devices that have one,
    # written only where the list has labels.
    proc deviceListToNode {p devices {labels {}}} {
        set withLabels [prof $p labels]
        j [prof $p list] -ns [ns $p] {
            foreach dev $devices {
                if {$withLabels && [dict exists $labels $dev]
                        && [dict get $labels $dev labelsig] ne ""} {
                    j device -id $dev -label [dict get $labels $dev label] \
                        -labelsig [dict get $labels $dev labelsig]
                } elseif {$withLabels && [dict exists $labels $dev]} {
                    j device -id $dev -label [dict get $labels $dev label]
                } else {
                    j device -id $dev
                }
            }
        }
    }

    # ---- bundle ----

    # A <bundle/> node as a dict; raises when a required element is missing.
    # An empty <prekeys/> is taken: a session starts without a one-time
    # pre-key. A pre-key with an unusable id is skipped (into $skippedVar),
    # not fatal, as a list's device is. A required element present but empty
    # is a bundle its device never filled in, raised as {TACKY_OMEMO
    # EMPTY_BUNDLE} so the caller can skip the device quietly.
    proc bundleFromNode {node p {skippedVar ""}} {
        if {$skippedVar ne ""} { upvar 1 $skippedVar skipped }
        set skipped [list]
        set n [prof $p bundle]
        set ik  [lindex [xsearch $node [dict get $n ik]] 0]
        set spk [lindex [xsearch $node [dict get $n spk]] 0]
        set sig [lindex [xsearch $node [dict get $n sig]] 0]
        foreach {what nd} [list identity $ik signed-pre-key $spk signature $sig] {
            if {$nd eq ""} { error "bundle has no $what" }
        }
        set pks [list]
        set pkTag [dict get $n pk]
        set pkId  [dict get $n pkid]
        xsearch $node prekeys $pkTag -script pk {
            set keyid [xsearch $pk -get @$pkId]
            if {[usableKeyId $keyid]} {
                lappend pks [dict create id $keyid key [b64in [dict get $pk body]]]
            } else {
                lappend skipped $keyid
            }
        }
        set spkid [xsearch $spk -get @[dict get $n spkid]]
        if {![usableKeyId $spkid 0]} {
            return -code error -errorcode {TACKY_OMEMO EMPTY_BUNDLE} \
                "bundle's signed pre-key id is unusable ('$spkid')"
        }
        set out [dict create \
            profile           $p \
            identity_key      [b64in [dict get $ik body]] \
            signed_pre_key    [b64in [dict get $spk body]] \
            signed_pre_key_id $spkid \
            signature         [b64in [dict get $sig body]] \
            prekeys           $pks]
        foreach {what key} {
            identity       identity_key
            signed-pre-key signed_pre_key
            signature      signature
        } {
            if {[dict get $out $key] eq ""} {
                return -code error -errorcode {TACKY_OMEMO EMPTY_BUNDLE} \
                    "bundle's $what is empty"
            }
        }
        return $out
    }

    # Pre-key ids are uint32: XEP-0384's 2^31 bound is for device ids, and
    # applying it here refused bundles peers published correctly. The signed
    # pre-key's may be 0, from a client that never rotated its first one.
    proc usableKeyId {id {min 1}} {
        expr {[isWireId $id] && $id >= $min && $id <= 0xffffffff}
    }

    proc bundleToNode {bundle} {
        set p [dict get $bundle profile]
        set n [prof $p bundle]
        j bundle -ns [ns $p] {
            j [dict get $n spk] -[dict get $n spkid] [dict get $bundle signed_pre_key_id] \
                -body [b64out [dict get $bundle signed_pre_key]]
            j [dict get $n sig] -body [b64out [dict get $bundle signature]]
            j [dict get $n ik]  -body [b64out [dict get $bundle identity_key]]
            j prekeys {
                foreach k [dict get $bundle prekeys] {
                    j [dict get $n pk] -[dict get $n pkid] [dict get $k id] \
                        -body [b64out [dict get $k key]]
                }
            }
        }
    }

    # Whether two bundles are the same publication: the bytes, whatever the
    # pre-keys' order or the base64's line breaks.
    proc sameBundle {a b} {
        expr {[canonBundle $a] eq [canonBundle $b]}
    }

    proc canonBundle {b} {
        set pks [list]
        foreach k [dict get $b prekeys] {
            lappend pks [list [dict get $k id] [dict get $k key]]
        }
        return [list [dict get $b identity_key] \
                     [dict get $b signed_pre_key_id] \
                     [dict get $b signed_pre_key] \
                     [dict get $b signature] \
                     [lsort -integer -index 0 $pks]]
    }

    # ---- encrypted ----

    # A device id as the one number it names: `string is entier` takes 016,
    # +16, 0x10 and 1_6 as 16 too, and each kept as written would be a device
    # of its own. Anything else is left for the caller to refuse.
    proc deviceId {id} {
        if {[isWireId $id]} { return [expr {$id + 0}] }
        return $id
    }

    proc keyFromNode {k jid} {
        set flag [xsearch $k -get @prekey]
        if {$flag eq ""} { set flag [xsearch $k -get @kex] }
        return [dict create \
            device [deviceId [xsearch $k -get @rid]] \
            kex    [expr {$flag in {true 1}}] \
            jid    $jid \
            data   [b64in [dict get $k body]]]
    }

    proc keyToNode {k p} {
        set opts [list -rid [dict get $k device] -body [b64out [dict get $k data]]]
        if {[dict get $k kex]} {
            lappend opts -[prof $p kex] true
        }
        return [j key {*}$opts]
    }

    # An <encrypted/> node as a dict; Unwrap checks what it says. With
    # $only, a device id, its `keys` are only the <key/>s addressed to that
    # device: what a reader of its own keys needs (OurKey), without decoding
    # the rest -- a message of our other device carries one for every
    # device of ours and of the peer's, key exchanges to devices that never
    # answer among them), and
    # what is not ours is never read.
    proc encFromNode {node {only ""}} {
        set p [profileOf $node]
        if {$p eq ""} { error "not an OMEMO element" }
        set header [lindex [xsearch $node header] 0]
        if {$header eq ""} { error "<encrypted/> has no <header/>" }
        set keys [list]
        if {[prof $p byJid]} {
            foreach group [xsearch $header keys] {
                set to [xsearch $group -get @jid]
                foreach k [xsearch $group key] {
                    if {$only ne "" && [deviceId [dict getdef [dict getdef $k attrs {}] rid ""]] ne $only} continue
                    lappend keys [keyFromNode $k $to]
                }
            }
        } else {
            foreach k [xsearch $header key] {
                if {$only ne "" && [deviceId [dict getdef [dict getdef $k attrs {}] rid ""]] ne $only} continue
                lappend keys [keyFromNode $k ""]
            }
        }
        set iv ""
        set ivNode [lindex [xsearch $header iv] 0]
        if {$ivNode ne ""} { set iv [b64in [dict get $ivNode body]] }
        # has_payload tells an empty <payload/> (a message whose text is "")
        # from none (a key transport); both read as payload "".
        set payload ""
        set pNode [lindex [xsearch $node payload] 0]
        if {$pNode ne ""} { set payload [b64in [dict get $pNode body]] }
        return [dict create \
            profile       $p \
            sender_device [deviceId [xsearch $header -get @sid]] \
            keys          $keys \
            iv            $iv \
            payload       $payload \
            has_payload   [expr {$pNode ne ""}]]
    }

    proc encToNode {enc} {
        set p [dict get $enc profile]
        j encrypted -ns [ns $p] {
            j header -sid [dict get $enc sender_device] {
                if {[prof $p byJid]} {
                    set byJid [dict create]
                    foreach k [dict get $enc keys] { dict lappend byJid [dict get $k jid] $k }
                    dict for {to group} $byJid {
                        j keys -jid $to {
                            foreach k $group { j #as-is [keyToNode $k $p] }
                        }
                    }
                } else {
                    foreach k [dict get $enc keys] { j #as-is [keyToNode $k $p] }
                    if {[dict get $enc iv] ne ""} {
                        j iv -body [b64out [dict get $enc iv]]
                    }
                }
            }
            if {[dict get $enc payload] ne ""} {
                j payload -body [b64out [dict get $enc payload]]
            }
        }
    }

    # What may stand beside the ciphertext and still be read off the decrypted
    # message (SynthesisePlain). SERVER_SIDE is the server's side of a stanza,
    # which no envelope can carry and which inside one would be the sender's
    # claim about the server. PEER_SIGNALS have no content of their own
    # (receipts, markers, chat states). Everything else is content, and comes
    # from the envelope or not at all.
    # https://ns.another.im/hints/0's <silent/> and XEP-0334's proposed
    # <no-notify/> are the servers' too (docs/protocol/hints-0.md): a push
    # service decides by them, so they stand beside the ciphertext, and one
    # inside an envelope is not read. https://ns.another.im/silent/0 is the
    # old name, read until the release after 1.4.0; remove then.
    variable SERVER_SIDE {
        urn:xmpp:hints                        {store no-store no-permanent-store no-copy no-notify}
        https://ns.another.im/hints/0         silent
        https://ns.another.im/silent/0        silent
        urn:xmpp:sid:0                        {stanza-id origin-id}
        urn:xmpp:delay                        delay
        urn:xmpp:occupant-id:0                occupant-id
        http://jabber.org/protocol/muc#user   x
        http://jabber.org/protocol/address    addresses
        urn:xmpp:carbons:2                    private
    }
    # XEP-0466's <ephemeral/> (the message's timer) is read from either
    # side. Section 5: "When using with encryption mechanisms that include
    # an encrypted wrapper such as OpenPGP for XMPP (XEP-0373) or Stanza
    # Content Encryption (XEP-0420), this element SHOULD be placed in the
    # wrapper", so one inside a :2 envelope is the sender's word and wins.
    # 0.3 has no wrapper, so a 0.3 message carries it beside the ciphertext
    # (and so does a double envelope, for its 0.3 reader; ephemeral.tcl), and
    # the outer one is read when the envelope has none.
    # Outside, the server could add or strip it: it can delete the message
    # sooner or keep it, which it could do by withholding or keeping the
    # stanza anyway; it never reaches the words.
    variable EITHER_SIDE {
        urn:xmpp:ephemeral:0                  ephemeral
    }
    variable PEER_SIGNALS {
        urn:xmpp:receipts                     {request received}
        urn:xmpp:chat-markers:0               {markable received displayed acknowledged}
        http://jabber.org/protocol/chatstates {active composing paused inactive gone}
    }
    # 0.3 has no envelope: it encrypts the body text alone, so a correction, a
    # reply or a thread can only be signalled beside the ciphertext, where
    # every 0.3 client puts them (message.tcl BuildMessageStanza). They are
    # kept for that profile alone: pointers, not content, the body still the
    # ratchet's and ParseCorrection holding the pointer to the peer's own
    # messages. Anything else that adds to what the ratchet covered (a
    # fallback span over the text but a reply's quote) is dropped even here.
    #
    # A reaction and a retraction too (issue 75): 0.3 has nowhere else for
    # them, and Conversations and its forks (Monocles) send a 0.3 envelope
    # with the fallback text sealed and the <reactions/>, or the <retract/>
    # and its <fallback/>, beside it, as our own retraction in a 0.3 chat
    # does (message.tcl SendRetraction). Pointers as <replace/> is, taken
    # (LEGACY_PATCHES) only beside an envelope that opened, from the device
    # it authenticates: message.tcl's ParseReaction and RetractionAllowed
    # hold them to the sender's own reaction and own message as they do a
    # clear one, which a 1:1 chat takes anyway, and the sealed fallback
    # body is never a row (a retraction's or a reaction's verdict is no
    # message).
    # <thread/> is jabber:client, which arrives as the stream's namespace or,
    # built in-process, as none.
    #
    # A share is the other exception: a 0.3 sender puts the file in the body
    # as an aesgcm:// URL, which the ratchet covers, and its metadata (name,
    # size, a voice note's <length/>) beside the ciphertext as XEP-0385
    # SIMS, which foreign readers ignore for the body. They describe the
    # body's file and never bring one, and whoever carries the message can
    # write them: legacyShare leaves SHARE_FACTS and marks them `outside`
    # (issue #160), and there is one share, beside an aesgcm:// body alone.
    # A direct file's announcement has only XEP-0358's bare <jinglepub/>
    # beside it, naming the session whose initiate made the receiver's row
    # (message.tcl MergeP2pAnnouncement, which takes it only from the
    # device that session was with). The <fallback/> kept is an older
    # direct file's (for='urn:xmpp:sfs:0', the whole body) and a reply's
    # quote marker. And a caption's XEP-0367 <attach-to/>, which
    # anotherim-desktop (Dino) puts beside a 0.3 ciphertext with the sfs
    # fallback: a pointer, the words the ratchet's; message.tcl folds it
    # only into an encrypted media row of the same sender's device, and a
    # 0.3 pointer, like a 0.3 <replace/>, never into a row read under
    # OMEMO 2 (message.tcl SealedPatchOk, issue #98). Since
    # 1.2.3 a shared pin's <pin/> (https://ns.another.im/pin/0, chats.tcl): the id of
    # the message pinned, which is all it shows the server. Since 1.3.10 a
    # XEP-0382 <spoiler/> (message.tcl ParseSpoiler): 0.3 has nowhere else for
    # it, and it veils the words; its hint is not read (since 1.5.0), as it
    # would add some.
    #
    # So a server can still, beside a 0.3 ciphertext, point the sealed words
    # at another message, thread or pin (replace, reply, attach-to, thread,
    # pin), veil them (spoiler), and make a reaction
    # or a retraction in the sender's name (LEGACY_PATCHES). Everything else
    # that ends in a row (mentions, link previews, buttons, contact cards,
    # places, polls, stickers, forwards, markup, OOB) is not in the table.
    variable LEGACY_OUTSIDE {
        urn:xmpp:message-correct:0            replace
        urn:xmpp:reply:0                      reply
        urn:xmpp:message-attaching:1          attach-to
        jabber:client                         thread
        {}                                    thread
        urn:xmpp:sfs:0                        file-sharing
        urn:xmpp:reference:0                  reference
        urn:xmpp:jinglepub:1                  jinglepub
        urn:xmpp:fallback:0                   fallback
        https://ns.another.im/pin/0                       pin
        urn:xmpp:reactions:0                  reactions
        urn:xmpp:message-retract:1            retract
        urn:xmpp:spoiler:0                    spoiler
    }
    # What of LEGACY_OUTSIDE patches another message, kept only beside a
    # ciphertext that opened (outsideOk's $opened): an unreadable envelope,
    # a duplicate or our own send coming back brings none.
    variable LEGACY_PATCHES {
        urn:xmpp:reactions:0                  reactions
        urn:xmpp:message-retract:1            retract
    }

    # What a share beside a 0.3 ciphertext may say of the body's file: what
    # our own senders put there (message.tcl LegacySimsNode), <animation/>
    # being the kind of a clip as <length/> is a note's.
    variable SHARE_FACTS {name size media-type length animation}

    # XEP-0380's names for the methods a message may say it is encrypted with.
    variable EME_NAMES {
        urn:xmpp:otr:0                  OTR
        jabber:x:encrypted              {Legacy OpenPGP}
        urn:xmpp:openpgp:0              {OpenPGP for XMPP}
        eu.siacs.conversations.axolotl  OMEMO
        urn:xmpp:omemo:1                {OMEMO 1}
        urn:xmpp:omemo:2                {OMEMO 2}
    }
    # The longest name (characters) an unreadable notice shows of a method
    # the peer names (SynthesiseUnreadable); a longer one is cut.
    variable EME_NAME_MAX 64
    # Encrypted payloads by their element, for a sender that sends no hint.
    variable ENCRYPTED_PAYLOADS {
        urn:xmpp:openpgp:0              openpgp
        jabber:x:encrypted              x
        urn:xmpp:omemo:1                encrypted
    }

    # Whether a message has anything decryptForwarded would act on: an
    # <encrypted/> of any profile, an XEP-0380 hint, a payload of
    # ENCRYPTED_PAYLOADS, or an OTR body (ForeignEncryption). One pass over
    # its children; a message with none of them is its own plaintext, which
    # nearly every one a catch-up reads in the clear is, and it is spared
    # the half dozen searches of the two.
    proc hasSealParts {stanza} {
        variable ENCRYPTED_PAYLOADS
        foreach c [dict get $stanza children] {
            switch -- [dict get $c tag] {
                encrypted - encryption { return 1 }
                body {
                    set b [dict get $c body]
                    if {[string match {\?OTR:*} $b] || [string match {\?OTR,*} $b]} { return 1 }
                }
                default {
                    set tag [dict get $c tag]
                    dict for {pns ptag} $ENCRYPTED_PAYLOADS {
                        if {$tag eq $ptag && [dict exists $c ns] && [dict get $c ns] eq $pns} { return 1 }
                    }
                }
            }
        }
        return 0
    }

    proc inTable {table node} {
        return [expr {[dict get $node tag] in [dict getdef $table [dict get $node ns] {}]}]
    }
    # Whether an outer child of a message decrypted under $p is kept;
    # $opened 0 for a message whose ciphertext did not open to a sender's
    # device (LEGACY_PATCHES).
    proc outsideOk {node p {opened 1}} {
        variable SERVER_SIDE; variable PEER_SIGNALS; variable LEGACY_OUTSIDE; variable EITHER_SIDE
        variable LEGACY_PATCHES
        # A room's invitation or a decline of one is a message of its own,
        # never beside sealed words, which it would be shown in place of.
        if {[dict get $node tag] eq "x"} {
            foreach ch [dict get $node children] {
                if {[dict get $ch tag] in {invite decline}} { return 0 }
            }
        }
        if {[inTable $SERVER_SIDE $node] || [inTable $PEER_SIGNALS $node]
                || [inTable $EITHER_SIDE $node]} { return 1 }
        if {$p ne "legacy" || ![inTable $LEGACY_OUTSIDE $node]} { return 0 }
        if {!$opened && [inTable $LEGACY_PATCHES $node]} { return 0 }
        # A reply's fallback is taken only as a quote: without it 0.3 has
        # nowhere to mark one, and the quote stayed in the text under the
        # reply. Marked `outside` (SynthesisePlain), reply::fallback_ranges
        # cuts nothing but `>` lines at the body's start, so a forged one
        # hides no word. A retraction's marks its body as the fallback it
        # is (XEP-0424 6.1: never shown beside a <retract/> anyway).
        if {[dict get $node tag] eq "fallback"} {
            return [expr {[dict getdef [dict get $node attrs] for ""] in {
                urn:xmpp:sfs:0 urn:xmpp:reply:0 urn:xmpp:message-retract:1}}]
        }
        # A <reference/> only as a SIMS share.
        if {[dict get $node tag] eq "reference"} {
            foreach ch [dict get $node children] {
                if {[dict get $ch tag] eq "media-sharing"
                        && [dict get $ch ns] eq "urn:xmpp:sims:1"} { return 1 }
            }
            return 0
        }
        return 1
    }
    # A <file-sharing/>, or a SIMS <reference/> with its <media-sharing/>,
    # with nothing but its file's SHARE_FACTS, marked `outside`; "" when it
    # has none. No attribute either: a <reference/> could be a mention too.
    proc legacyShare {node} {
        variable SHARE_FACTS
        set attrs {}
        if {[dict get $node tag] eq "reference"} {
            set attrs {type data}
            set ms [childOf $node media-sharing]
            set in [if {$ms ne ""} { legacyShare $ms }]
        } else {
            set in [childOf $node file]
            if {$in ne ""} {
                dict set in attrs {}
                dict set in children [lmap ch [dict get $in children] {
                    if {[dict get $ch tag] ni $SHARE_FACTS} continue
                    set ch
                }]
                if {![llength [dict get $in children]]} { set in "" }
            }
            dict set node outside 1
        }
        if {$in eq ""} { return "" }
        dict set node attrs $attrs
        dict set node children [list $in]
        return $node
    }
    # NODE's first child of that tag, or "".
    proc childOf {node tag} {
        foreach ch [dict get $node children] {
            if {[dict get $ch tag] eq $tag} { return $ch }
        }
        return ""
    }
}

# The type's methods call the procs above by their bare names: the namespace
# path is set after the type (at the end of the file), since tacky::type
# sets its namespace's; each instance takes the type namespace's path as it
# is when the instance is made.
tacky::type tacky_omemo {
    option -client -readonly yes

    variable client
    # The account's tacky_store and its storage account id.
    variable store ""
    variable accountId ""
    variable accountJid ""
    # The ratchet store (our identity and pre-keys) and our device id; "" and
    # 0 until the identity is loaded (at construction) or, for a new account,
    # made after <Ready> once our lists answered, so its id is free on them
    # (AwaitOwnListsForNewDevice).
    variable Keys ""
    variable Device 0
    # When the signed pre-key was last rotated (the `own` row).
    variable Rotated 0
    # {jid device profile} -> the session, as read from the store or made this
    # run: the store's row is the session, this its cache.
    variable Sessions {}
    # {jid device profile} -> 1: no row in the store either, as last read
    # (Session): a list's warm-up asks for every listed device. A session
    # row is only made from Sessions (SetSession takes the key out), or
    # moved by LoadDevices, or put back by a rollback, which empty it. At
    # most NO_SESSION_MAX, the oldest going first: an incoming message
    # names its sender's device, so any sender could grow it.
    variable NoSession {}
    # jid -> device -> its row (the device/ rows), read with the identity and
    # written through.
    variable Devs {}
    # Counted up at each change of what a room's status and a chat's
    # versions are made of here: a device's row, a list, a bundle that
    # could or could not be had, a session made or gone (RoomFacts).
    variable Facts 0
    # {jid device profile} -> {bundle B failed F used U at T}: the bundle
    # fetched this connection ("" while none), whether it could not be had
    # (sends leave the device out rather than wait), whether a session was
    # built from it (a heal wants a bundle fetched after the session broke),
    # and when it was fetched, clock-ms (a session is started from one no
    # older than BUNDLE_MAX_AGE_MS: BundleStale).
    variable Bundles {}
    # {jid device profile} -> why its bundle was last refused, and the pre-key
    # ids it was last read without: warned about once a run (WarnOnce), not at
    # every fetch.
    variable RefusedBundles {}
    # {jid device profile} -> {reason R at SECS}: the refusals kept in the
    # store (refused/ rows), read with the device rows.
    variable RefusedKept {}
    # jid -> RefusedKept's keys of that JID -> 1 (DropUnlistedRefusals),
    # written wherever RefusedKept is.
    variable RefusedOf {}
    # device -> {resource R at SECS}: our own other devices' last resource
    # (NoteResource, the resource/ rows), read with the device rows.
    variable OwnResources {}
    # {jid device} -> {resource R at SECS}: the same for a peer's devices
    # (the resource/<jid>/<dev> rows).
    variable PeerResources {}
    variable SkippedPrekeys {}
    # {jid device profile} -> 1 once a key went to the device since the last
    # key exchange read from it, which that exchange waits for (Unwrap's
    # ack_due). In memory: at worst a restart answers one exchange twice.
    variable Answered {}

    # This module once there is an identity, "" before: what chatsync signs
    # and checks with as this device.
    method handle {} { expr {$Keys eq "" ? "" : $self} }
    # Whether this device's identity is still being made (its own lists
    # awaited, AwaitOwnListsForNewDevice): no handle yet, one soon.
    method identity_pending {} { expr {$Keys eq "" && $HaveExtension && $AwaitingNewDevice} }

    # {jid profile} -> devices, as last applied. A key present is a list
    # known, an empty one included (no node, or a settled refusal).
    variable Lists
    # {jid profile} -> the clock-ms a peer's list was recorded empty from a
    # refusal other than item-not-found (RequirePeerDevices asks for it again
    # after LIST_REFUSED_RECHECK_MS); any list applied since takes it off.
    variable ListRefused {}
    # {jid profile} -> clock-ms a peer's list was recorded empty from a read
    # that found no list at all (no node, or a settled refusal): an account
    # that never signed in yet reads so, and its first device lists itself
    # minutes later. Not taken for long: the contact's first presence with
    # OMEMO caps, or a subscription become mutual, has it read again
    # (RereadAbsent); any list applied takes it off.
    variable ListAbsent {}
    # {jid profile} -> the live 1:1 messages held while the list is read
    # again because a key exchange came from a device it did not name
    # (DispatchDecrypt): {stanza encNode relayed key} each, in arrival order,
    # read again once the list is in (ReplayUnlisted). Each is kept in the
    # store (module HELD_UNLISTED, under its key) from the burst that acks it
    # until it is read, so one held as the app dies is read by the next
    # process (LoadHeldUnlisted). One process has the account's store open for
    # a stream, as the sessions in it demand: the call tier has no key to it.
    # Should a second one all the same, a message whose row is gone was read
    # by the other (ReadHeldUnlisted). In no backup (backup.tcl keeps the
    # modules it names): it is sealed for this device's sessions.
    variable HeldUnlisted {}
    typevariable HELD_UNLISTED omemo_held
    variable HeldUnlistedSeq 0
    # {jid profile} -> the timer that bounds the wait (UNLISTED_HOLD_MS).
    variable HeldUnlistedTimer {}
    # {jid profile} -> ListReads as the last of them came.
    variable HeldUnlistedReads {}
    # 1 while a held message is read again: it is not held twice.
    variable ReplayingUnlisted 0
    # {jid device} -> 1: the devices a message waits for (KeyWait), and
    # {jid profile} -> how often its list was read this process: a list
    # read since a message came decides whether it names the device.
    variable KeyWaits {}
    variable ListReads {}
    # jid -> device -> {label L labelsig S} of its :2 list as last read or
    # published, unverified (DeviceLabel checks them).
    variable Labels {}
    # Whether our :2 list was republished this connection to put our label
    # right (ApplyDevicelist): once, so a server that drops the attribute does
    # not have us republish at every +notify.
    variable LabelFixed 0
    # chat -> the OmemoChatState the host was last told, so a change it did
    # not ask about is told once (RefreshChatState).
    variable ChatShown {}
    # Fetches in flight: {jid profile} and {jid device profile} -> callbacks,
    # and the bundle fetches' deadlines. A bundle fetch waits in BundleQueue
    # until it goes on the wire, and has a deadline from then. BundlesOf:
    # jid -> how many keys of BundleWaiters are that JID's, so a finished
    # fetch asks whether its JID has another in flight without walking them
    # all (ResolvedBundleFetch).
    variable ListWaiters
    variable BundleWaiters
    variable BundleTimers
    variable BundlesOf {}
    # The queue, front first: the urgent ones, the latest first, then the
    # others in the order asked. BundleUrgent is a stack of {key seq}, its
    # end the front; BundleUrgentAt key -> the seq of its live entry there
    # (an entry whose seq is not is stale, skipped at the pop); BundleQueue
    # key -> 1 the others, in order. A dict and a stack rather than one
    # list, which was searched at every duplicate fetch and every
    # completion, and copied at every urgent one.
    variable BundleQueue {}
    variable BundleUrgent {}
    variable BundleUrgentAt {}
    variable BundleSeq 0
    # The lists whose warm-up fetches wait for the account's catch-up
    # ({jid profile} -> 1), 1 once this catch-up has let them go, and the
    # timer that does when it is long (WarmBundles, ReleaseWarm).
    variable WarmHeld {}
    # WarmKeys: {jid device} -> what runs once its key is in (WarmKey), and
    # KeyThens those due at idle.
    variable WarmKeys {}
    variable KeyThens {}
    variable KeyThenToken ""
    variable WarmDue 0
    variable WarmToken ""
    # The deadline of each FetchOwnNode out: serial -> its timer.
    variable NodeFetches {}
    variable NodeSerial 0
    # serial -> {left N cmd CMD}: who waits for own devices' keys (OwnKeys).
    variable KeyAsks {}
    variable KeyAskSerial 0
    # 1 while FetchOwnNode's answer is taken, 2 once it changed our trust list.
    variable OwnListHold 0
    # {jid device profile} -> the earliest clock-ms a heal may run again, kept
    # across reconnects (HEAL_WINDOW_MS).
    variable HealAt
    # {jid device profile} -> heals in a row that only sent an unanswered
    # re-key's key exchange again (HEAL_RESENDS); forgotten once a message
    # from the device reads (Unwrap). Kept across reconnects with HealAt.
    variable HealResends
    # During an archive query the side effects of decrypts are held until
    # mam:<QueryEnd>, so a page of old pre-key messages makes one republish,
    # and one heal or heartbeat per device and profile, not one per message.
    # During the account's catch-up walk (message <CatchupStarted> to
    # <CatchupDone> for the account archive, -jid "") they are held until the
    # walk settles, not each page's end: XEP-0384 postpones what a key
    # exchange read during a catch-up does "until after the catch-up is
    # completed", and a heartbeat per 250-result page would go to the
    # archive and back to every device's next catch-up. AccountWalk is 1
    # while that walk runs.
    variable mamHadOmemo 0
    variable AccountWalk 0
    # The timer that wipes the pre-keys held after a key exchange read
    # outside the account walk (SpentGrace), "" when none is armed; each
    # held pre-key's deadline (id -> ms), and the `after idle` that notes
    # the deadline of the one an exchange just spent (NoteSpent).
    variable SpentGraceToken ""
    variable SpentDue {}
    variable SpentNoteToken ""
    variable PostponedRepublish 0
    variable PostponedHeals
    variable PostponedBeats
    # The timer of the next bundle republish, and the forgetting of the
    # previous signed pre-key (armed at a connect).
    variable RepublishToken ""
    variable SpkForgetToken ""
    # When the armed republish runs (clock-ms), when the last one ran, and
    # how many pre-keys key exchanges spent since it (SchedulePublishBundle).
    variable RepublishAt 0
    variable LastRefill 0
    variable SpentSince 0
    # Spent pre-keys a published bundle of ours may still offer: id -> the
    # profiles whose bundle has not been put up without it yet. They are
    # held whatever their deadline until it has (SpentPublished).
    variable Unpub {}
    # bare JID -> the clock-ms of each pre-key its live key exchanges spent
    # in KEX_BUDGET_MS, and JID -> the end of the window it was told past
    # it in (logged once a window); {jid p} -> when a message last had its
    # list read again (LIST_REFETCH_MS). Kept across reconnects.
    variable KexSpent {}
    variable KexTold {}
    variable InboundListAt {}
    # Whether there is a ratchet behind us at all; see the constructor.
    variable HaveExtension 1
    # Counted up at each connection's end (<Disconnect>, or a fresh <Ready>
    # without one) and passed to every request's -command, so that a reply
    # that arrives after the next connection is up (the IQ layer keeps a
    # request across a drop) is dropped (Stale) rather than taken as the new
    # connection's.
    variable Generation 0
    # Whether a <Ready> has had no <Disconnect> since. Under -autoreconnect a
    # refused resume ends in a fresh <Ready> with no <Disconnect>, and that
    # <Ready> drops the old connection's state first. <Interrupted> drops
    # nothing: a resume replays what was asked.
    variable Connected 0
    # A fresh identity waiting for our lists (OnReady): whether it is, profile
    # -> the devices of each list that answered, the timer and count of the
    # lists asked for again.
    variable AwaitingNewDevice 0
    variable NewDeviceLists {}
    variable NewDeviceRetry ""
    variable NewDeviceTries 0
    # The profiles whose list kept failing through every try: the identity
    # goes ahead without them, and is put on them once a fetch reads them.
    variable NewDeviceUnread {}
    # {jid profile} -> a list asked for again after a passing failure (Retry).
    variable ListRetries {}
    # domain -> the clock-ms until which its JIDs' lists are not asked for
    # (DOMAIN_DOWN_ERRORS), and domain -> the JIDs there whose fetch was
    # answered remote-server-timeout; this connection's.
    variable DownDomains {}
    variable DownVotes {}
    # Our other devices whose bundle was found gone (OwnBundleGone): {device
    # profile} -> the recheck's timer, "" once sent; and profile -> the
    # devices taken off that list this connection, with the `after idle` of
    # the publish.
    variable OwnGone {}
    # profile -> when CheckOwnBundles asked this connection, and the devices
    # whose bundle it is fetching because the answer did not name it.
    variable OwnChecked {}
    variable OwnCheckLeft {}
    # {device profile} -> the quick rechecks of a just-listed device of ours
    # (Retry).
    variable OwnNew {}
    # {jid device} -> the trust the user chose for a device whose key was not
    # in yet (trust: untrusted alone), the pending/ rows as loaded
    # (LoadDevices); the device row's trust once its key comes (NewRowTrust).
    variable PendingTrust {}
    # jid -> device -> 1: a device whose key came before any list named it,
    # told as <NewDevice> once one does (PromptListed): SettleProvisional may
    # forget it first. By JID, as a list is.
    variable Unannounced {}
    # The pulls of <NewDevice> held for the trust list's read (PullNewDevice):
    # the JIDs asked for, "" for everyone; the bound's timer.
    variable PullsHeld {}
    variable PullHoldToken ""
    # jid -> device -> profile: the devices a key exchange under that profile
    # made known before the JID's list under it was (Unwrap), until the list
    # comes (SettleProvisional). Kept across reconnects, as rows are.
    variable Provisional {}
    variable OwnPruned {}
    variable OwnPruneToken ""
    # Whether this device took itself off our lists, until the next <Ready>:
    # 1 its lists alone (retireDevice), 2 its bundles too (retire).
    variable Retired 0
    # The `retire` in flight, {} for none (see the method), and its serial;
    # how often this connection took this device off a list that came to name
    # it again, by profile, and the profiles whose list is being read for it.
    variable Retire {}
    variable RetireSerial 0
    variable RetireAgain {}
    variable RetireLooking {}
    # Profile -> whether a list publish waits for our bundle under it (1, or
    # `label` for a list to republish under our label alone), which
    # is checked and published first at a connect (PublishBundle holdList):
    # peers told of the device by the list fetch the bundle at once. Every
    # held list waits for every held profile's bundle (BundlesUp, the
    # profiles whose bundle is up): a peer speaking both, told of the device
    # by one list, fetches the other profile's bundle too, and one fetched
    # before ours is up left it holding a key that was not this device's
    # (MongooseIM, where our :2 bundle's publish takes a configure and two
    # publishes).
    variable ListHeld {}
    variable BundlesUp {}
    # {jid device profile} -> whether a peer device's bundle that could not be
    # had this connection failed a send's own fetch, after which sends give up
    # on it (RefetchForSend); the ones a send is fetching again; and the
    # rechecks of a bundle the server said is not there (Retry).
    variable BundleUnavailable {}
    variable SendRefetch {}
    variable PeerGone {}
    # device -> the lists PruneIdleOwn took it off this connection.
    variable OwnIdle {}
    # {device profile} -> when our key exchange to that device of ours was
    # first seen unanswered (Wrap; OwnKexSilent), stored as OWN_MODULE
    # kex_open; "-" until read.
    variable OwnKexOpen -
    # Profile -> counted up at each list of ours applied that is not one of
    # our publishes in flight, and profile -> the sorted lists we published
    # and the server has not acknowledged yet (OwnInFlight): a publish's ack
    # records what it sent as our list only when no other list came since
    # it went out (OnDevicelistPublished).
    variable OwnListSeq {}
    variable OwnInFlight {}
    # {jid profile} -> when the list was last applied (clock seconds), and
    # {jid device profile} -> 1: a message from a device that list does not
    # name had the list asked for again this connection (AskIfUnlisted).
    variable ListAt {}
    variable UnlistedAsked {}
    # "jid device" -> {n N since S}: the messages keyed for that device since
    # it was last heard from, and when the first of them was (NoteWritten,
    # UnheardStale), stored as MODULE unheard, and whether it was read. The
    # timer of its store and when it was last stored (clock-ms), and the
    # devices told left out this connection.
    variable Unheard {}
    variable UnheardLoaded 0
    variable UnheardToken ""
    variable UnheardStored 0
    variable UnheardTold {}
    # How long this device was away before this connection (NoteWatching), -1
    # when unknown.
    variable AwayFor -1
    # Wipes of our own identities (WipeOwn): whether one runs, profile -> the
    # ids it takes off that list (PublishDevicelist leaves them out
    # meanwhile), and the readings of our publications in flight
    # (TakeInventory).
    variable Wiping 0
    variable Wiped {}
    variable Inventories {}
    variable InventorySerial 0
    # The OMEMO 0.3 sessions started whose device has not written a message
    # to us since, by our send's plan or its key exchange: {jid device} -> 1
    # (LegacyStarted), kept across reconnects (a reply may come on the next
    # connection) while the client lives, until the device is told or
    # forgotten (ForgetDevice). And who was told of one: {chat jid} -> the
    # device the notice named, one notice per chat and sender per
    # connection, emptied on <Disconnect> (and so on a <Ready> that is no
    # resume).
    variable LegacyPending {}
    variable LegacyTold {}
    # Rooms we are in or joining, by room JID, as this connection knows them
    # (who reads them is muc's: MemberList):
    #   profile      the profile the last message went out under
    #   unreachable  {jid reason ...}: whom the last send left out, or who
    #                stopped it when it reached no one else
    #   sent         1 when that send went to the others, 0 when it was not
    #                sent (or left out no one)
    #   shown        the OmemoRoomStatus last emitted
    variable Rooms {}
    # Rooms whose <TrustList> and <RoomStatus> wait for the idle flush
    # (RoomChanged): room -> 1 when its members' lists are warmed first; and
    # the flush's `after idle`.
    variable RoomsDirty {}
    variable RoomsFlushToken ""
    # The JIDs whose <TrustList> waits likewise, for bundles that came
    # (TakeBundle), when each of either kind was last told (clock-ms), and
    # whether RoomsFlushToken is the later look at what is held (HeldLook).
    variable JidsDirty {}
    variable TrustToldAt {}
    variable HeldLook 0
    # room -> whether a gateway serves it, as its omemo_muc row says
    # (IsGatewayRoom); written through by SetRoomMemory, dropped on a
    # rollback.
    variable GatewayOf {}
    # The bare JIDs the last encrypt_message left out (last_left_out).
    variable LastLeftOut {}
    # Whether the last encrypt_bodiless left a device on 0.3 out
    # (last_bodiless_legacy).
    variable LastBodilessLegacy 0
    # MUX channel -> {since MS timer TOKEN}: the first of its sends that
    # waited for what it is or who reads it (ChannelWait).
    variable ChannelWaits {}
    # member JID -> when PlanRoom last asked again the device lists of a
    # room member who listed none (EMPTY_LIST_RECHECK_MS).
    variable EmptyListAsked {}
    # {jid device} -> when a call key's binding last had that device's
    # bundles asked (VoiceVouch), at most once a minute.
    variable VoiceAsked {}
    # While message.tcl files an archive page (its PageMemo): room JID ->
    # IsRoom's answer for PmRoom, once a page rather than once a result
    # (PmRoom asks for every 1:1 message from a full JID, a bookmark read
    # and a module_state read each); "" outside a page.
    variable RoomMemoOf ""
    # room -> occupantId -> real bare JID, as the room's presences paired them:
    # how an archived message is attributed (RoomSender). A cache of the
    # store's occ/ rows.
    variable OccupantJids {}
    # room -> how many occupant-ids the store keeps for it, at most
    # MAX_ROOM_OCCUPANT_IDS.
    variable OccupantCount {}
    typevariable MAX_ROOM_OCCUPANT_IDS 2000
    # How far an OMEMO 2 envelope's <time/> may be after the stanza's time,
    # and before a stamp we vouch for (OpenEnvelope; XEP-0420), in seconds.
    typevariable SCE_AHEAD 86400
    typevariable SCE_BEHIND 2592000

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        foreach v {Lists ListWaiters BundleWaiters BundleTimers HealAt HealResends PostponedHeals PostponedBeats} {
            set $v [dict create]
        }
        # Known before the stream binds, so an offline account answers the
        # introspection methods; only a test client has no jid.
        catch {set accountJid [$client bare]}

        # Without the ratchet nothing is registered: the +notify feature would
        # tell every contact this client reads OMEMO. The module stays, since
        # the message path calls it for every message; what needs the ratchet
        # refuses when it is reached.
        if {![extension_present]} {
            jlog warn "OMEMO is unavailable: no tacky::omemo in this build"
            set HaveExtension 0
            return
        }
        $self LoadAccount
        foreach p $::xmpp::client::omemo::PROFILES {
            set node [devicesNode $p]
            $client pubsub handler $node -allowed [mymethod DevicelistFrom] \
                [mymethod OnDevicelistEvent $p]
            $client pubsub old $node ask
            $client caps addFeature ${node}+notify
        }
        # XEP-0434 and XEP-0450 advertised while auto trust is on.
        $self AtmAdvertise 1
        $client bus subscribe $self <Ready>        [mymethod OnReady]
        $client bus subscribe $self <Presence>     [mymethod OnPresenceForAbsent]
        $client bus subscribe $self <CapsResolved> [mymethod OnCapsForAbsent]
        $client bus subscribe $self roster:<Changed> [mymethod OnRosterForAbsent]
        $client bus subscribe $self <Disconnect>   [mymethod OnDisconnect]
        $client bus subscribe $self <Resumed>      [mymethod OnResumed]
        $client bus subscribe $self <RolledBack>   [mymethod OnRolledBack]
        $client bus subscribe $self mam:<QueryEnd> [mymethod OnMamQueryEnd]
        $client bus subscribe $self message:<CatchupStarted> [mymethod OnCatchupStarted]
        $client bus subscribe $self message:<CatchupDone> [mymethod OnCatchupDone]
        $client bus subscribe $self muc:<Joining>   [mymethod OnMucJoining]
        $client bus subscribe $self muc:<Joined>    [mymethod OnMucJoined]
        $client bus subscribe $self muc:<Left>      [mymethod OnMucLeft]
        # A destroyed room is left too, for good.
        $client bus subscribe $self muc:<Destroyed> [mymethod OnMucLeft]
        $client bus subscribe $self muc:<Presence>  [mymethod OnMucPresence]
        $client bus subscribe $self muc:<RoomInfo>  [mymethod OnMucRoomInfo]
        $client bus subscribe $self muc:<PrivacyChanged> [mymethod OnMucPrivacy]
        $client bus subscribe $self muc:<MembersChanged> [mymethod OnMucMembers]
        $client bus subscribe $self mux:<Channel> [mymethod OnMuxChannel]
        $client bus subscribe $self mux:<ModeSettled> [mymethod OnModeSettled]
        # Each of a room's people (muc people) with their keys.
        catch {
            $client muc AddPersonField keys [mymethod PersonKeys]
        }
        # The chats' choices and the trust decisions, synced with our other
        # devices through the sync store's verified tier (MoveStart): read
        # only when signed by a device of ours the user verified,
        # since one OMEMO encrypts to under blind trust may be the server's.
        # Its own changes are heard at the tier's read (SyncTier, OnReady);
        # the old node of a type not moved yet is kept to be read once. A
        # stub client of a test may have no pte_seal or sync.
        $client bus subscribe $self sync:<Settled> [mymethod OnSyncSettled]
        foreach type {omemo-chats omemo-trust} {
            if {[MovedHere $client $type]} continue
            dict set HeldBefore $type [$self HeldHere $type]
            catch {$self DeclareOld $type}
        }
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach p $::xmpp::client::omemo::PROFILES {
            catch {$client pubsub unhandler [devicesNode $p]}
        }
        tacky::clock after cancel $RepublishToken
        tacky::clock after cancel $WarmToken
        tacky::clock after cancel $KeyThenToken
        tacky::clock after cancel $SpkForgetToken
        if {$SpentGraceToken ne ""} { tacky::clock after cancel $SpentGraceToken }
        if {$SpentNoteToken ne ""} { tacky::clock after cancel $SpentNoteToken }
        tacky::clock after cancel $NewDeviceRetry
        tacky::clock after cancel $DecisionRetryToken
        tacky::clock after cancel $PullHoldToken
        tacky::clock after cancel $RoomsFlushToken
        dict for {- w} $ChannelWaits { catch {tacky::clock after cancel [dict get $w timer]} }
        dict for {- ts} $ReAsks { foreach t $ts { catch {tacky::clock after cancel $t} } }
        if {$UnheardToken ne ""} {
            tacky::clock after cancel $UnheardToken
            $self StoreUnheard
        }
        foreach t $AtmTimers { tacky::clock after cancel $t }
        $self DropRetries ListRetries
        $self CancelOwnGone
        $self CancelBundleTimers
        $self CloseKeys
    }

    # Let go of the ratchet store and the sessions read from it.
    method CloseKeys {} {
        dict for {key sess} $Sessions { catch {tacky::omemo::ratchet session free $sess} }
        set Sessions {}
        set NoSession {}
        # What waits for idle was of these keys (FlushRooms).
        set RoomsDirty {}
        set JidsDirty {}
        if {$Keys ne ""} { catch {tacky::omemo::ratchet store free $Keys} }
        set Keys ""
        set Device 0
        # The spent pre-keys were these keys'.
        set Unpub {}
        set SpentDue {}
        set SpentSince 0
    }

    method CancelBundleTimers {} {
        dict for {key tok} $BundleTimers { tacky::clock after cancel $tok }
        set BundleTimers [dict create]
        dict for {- tok} $NodeFetches { tacky::clock after cancel $tok }
        set NodeFetches {}
        $self DropRetries PeerGone
        $self DropRetries OwnNew
    }

    # Retries that back off: $var names a dict of key -> {token T tries N}, T
    # the timer while one waits, "" once it fired. Retry arms $command after
    # $base ms, doubling, at most $cap when given, unless one waits or $limit
    # tries were made, and says whether it armed one.
    method Retry {var key base limit cap command} {
        upvar 0 $var retries
        set tries [dict getdef $retries $key tries 0]
        if {[dict getdef $retries $key token ""] ne "" || ($limit ne "" && $tries >= $limit)} {
            return 0
        }
        set delay [expr {$base << min($tries, 16)}]
        if {$cap ne ""} { set delay [expr {min($delay, $cap)}] }
        dict set retries $key [dict create token [tacky::clock after $delay $command] tries [incr tries]]
        return 1
    }
    # A retry's timer fired: whether it is still wanted.
    method RetryFired {var key} {
        upvar 0 $var retries
        if {![dict exists $retries $key]} { return 0 }
        dict set retries $key token ""
        return 1
    }
    # A retry no longer wanted, with its timer.
    method RetryDone {var key} {
        upvar 0 $var retries
        if {![dict exists $retries $key]} return
        tacky::clock after cancel [dict get $retries $key token]
        dict unset retries $key
    }
    method DropRetries {var} {
        upvar 0 $var retries
        dict for {key retry} $retries { tacky::clock after cancel [dict get $retry token] }
        set retries [dict create]
    }

    # =====================================================================
    # Records
    # =====================================================================

    # Write what a call changed, in one commit, each item one of
    #   ratchet             the ratchet store
    #   own                 our device id and the rotation time
    #   session JID DEV P   a session, or its row deleted when it is gone
    #   device JID DEV      a device's row, likewise
    #   pending JID DEV     the choice made before the device's key was in
    # A device row written takes the place of the choice made before its key,
    # whose row goes in the same commit (NewRowTrust read it).
    # `commit`, not `submit`: no message ack gates these rows.
    method Save {args} {
        set m $::xmpp::client::omemo::MODULE
        set ops {}
        set settled {}
        foreach what $args {
            lassign $what kind jid dev p
            # The row's key and its value, "" for a row deleted.
            switch -- $kind {
                ratchet {
                    set key ratchet
                    set value [tacky::omemo::ratchet store to_bytes $Keys]
                }
                own {
                    set key own
                    set value [dict create device $Device rotated $Rotated]
                }
                session {
                    set key session/$p/$jid/$dev
                    set value [dict getdef $Sessions [list $jid $dev $p] ""]
                    if {$value ne ""} { set value [tacky::omemo::ratchet session to_bytes $value] }
                }
                device {
                    incr Facts
                    set key device/$jid/$dev
                    set value [dict getdef $Devs $jid $dev ""]
                    if {$value ne "" && [dict exists $PendingTrust [list $jid $dev]]} {
                        lappend settled [list $jid $dev]
                        lappend ops [::tacky::core::storage::op_module_delete $accountId $m \
                            pending/$jid/$dev]
                    }
                }
                pending {
                    set key pending/$jid/$dev
                    set value [dict getdef $PendingTrust [list $jid $dev] ""]
                }
            }
            if {$value eq ""} {
                lappend ops [::tacky::core::storage::op_module_delete $accountId $m $key]
            } elseif {$kind in {own device pending}} {
                lappend ops [::tacky::core::storage::op_module_put_text $accountId $m $key $value]
            } else {
                lappend ops [::tacky::core::storage::op_module_put $accountId $m $key $value]
            }
        }
        $store commit $ops
        foreach k $settled { dict unset PendingTrust $k }
    }

    # An account setting, "" when unset (or for a test's client, which has no
    # settings).
    method Setting {key} {
        set v ""
        catch {set v [$client setting get -key $key]}
        return $v
    }

    # One text row of $module, read or written on its own, and rows deleted.
    method Text {module key} { $store module_get_text $accountId $module $key }
    method PutText {module key value} {
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId $module $key $value]]
    }
    method DeleteRows {module keys} {
        if {![llength $keys]} return
        $store commit [lmap key $keys { ::tacky::core::storage::op_module_delete $accountId $module $key }]
    }

    # The identity from the store, and the rows of others' devices with it. No
    # `ratchet` row is no identity (a new account, a backup import, a store of
    # the old C OMEMO, whose rows EnsureAccount drops). A row that does not
    # load raises: a new identity made over a corrupt one would show every
    # peer a changed key.
    method LoadAccount {} {
        if {$Keys ne "" || $accountJid eq ""} { return [expr {$Keys ne ""}] }
        set bytes [$store module_get $accountId $::xmpp::client::omemo::MODULE ratchet]
        if {$bytes eq ""} { return 0 }
        set own [$store module_get_text $accountId $::xmpp::client::omemo::MODULE own]
        set Keys [tacky::omemo::ratchet store from_bytes $bytes]
        set Device [dict get $own device]
        set Rotated [dict get $own rotated]
        $self LoadDevices
        return 1
    }

    # The identity read from the store again, after a Conversations backup's
    # import (cebimport.tcl) wrote the module's rows with the account
    # offline: the ratchet and the sessions cached go, and LoadAccount reads
    # the ratchet, our device id and the device rows the import wrote, so
    # the next connect publishes that device as an identity of ours.
    method reloadIdentity {} {
        $self CloseKeys
        if {[$self LoadAccount]} {
            $client emit omemo <IdentityReady> -device $Device -fingerprint [$self own_fingerprint]
        }
    }

    # A burst's commit failed and rolled back what it wrote (client.tcl
    # RolledBack): the sessions in memory are past the rows the store
    # holds, and a message the server delivers again would meet a chain
    # that already spent its key, fail, heal and be lost. The cache goes,
    # the sessions load again from their
    # rows as they are used, and the identity (a pre-key a message used
    # up) and the device rows are read again; an identity the store does
    # not hold yet (made in the burst) is kept as it is.
    method OnRolledBack {} {
        dict for {key sess} $Sessions { catch {tacky::omemo::ratchet session free $sess} }
        set Sessions {}
        set NoSession {}
        # The room rows the burst wrote are gone with it.
        set GatewayOf {}
        set EncryptedRooms {}
        # And what it noted as opened: it comes again, unapplied.
        set SignalsLoaded 0
        # A held message of the burst goes, one read in it is held again.
        $self LoadHeldUnlisted
        if {$Keys eq "" || $accountJid eq ""} return
        if {[catch {
            set bytes [$store module_get $accountId $::xmpp::client::omemo::MODULE ratchet]
            if {$bytes ne ""} {
                set own [$store module_get_text $accountId $::xmpp::client::omemo::MODULE own]
                set keys [tacky::omemo::ratchet store from_bytes $bytes]
                catch {tacky::omemo::ratchet store free $Keys}
                set Keys $keys
                set Device [dict get $own device]
                set Rotated [dict get $own rotated]
            }
            $self LoadDevices
        } err]} {
            jlog error "OMEMO: the identity could not be read again after a rollback: $err"
        }
    }

    method LoadDevices {} {
        set Devs {}
        incr Facts
        set NoSession {}
        # Rows an older build keyed by a wire spelling (with its case) are
        # merged under the prepared JID once: the row
        # there, or the older of the two when both exist, keeps the pin,
        # and the other's key is recorded as the device's new_key when it
        # differs, so the user sees the change rather than a second
        # identity. The session rows under the old spelling go with them.
        set moved {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE device/] {
            if {![regexp {^device/(.+)/([0-9]+)$} $key -> jid dev]} continue
            set row [encoding convertfrom utf-8 $value]
            if {[catch {dict get $row trust}]} continue
            if {[catch {jid norm $jid} norm] || $norm eq $jid} {
                if {[dict exists $Devs $jid $dev]} {
                    set row [$self MergedRow [dict get $Devs $jid $dev] $row]
                }
                dict set Devs $jid $dev $row
                continue
            }
            lappend moved [list $jid $norm $dev]
            if {[dict exists $Devs $norm $dev]} {
                set row [$self MergedRow [dict get $Devs $norm $dev] $row]
            }
            dict set Devs $norm $dev $row
        }
        if {[llength $moved]} { $self MigrateSpellings $moved }
        set RefusedKept {}
        set RefusedOf {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE refused/] {
            if {![regexp {^refused/(v2|legacy)/(.+)/([0-9]+)$} $key -> p jid dev]} continue
            set v [encoding convertfrom utf-8 $value]
            if {[catch {dict get $v at}]} continue
            dict set RefusedKept [list $jid $dev $p] $v
            dict set RefusedOf $jid [list $jid $dev $p] 1
        }
        set OwnResources {}
        set PeerResources {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE resource/] {
            if {[regexp {^resource/([0-9]+)$} $key -> dev]} {
                set jid ""
            } elseif {![regexp {^resource/(.+)/([0-9]+)$} $key -> jid dev]} {
                continue
            }
            set v [encoding convertfrom utf-8 $value]
            if {[catch {dict get $v resource}] || [catch {dict get $v at}]} continue
            if {$jid eq ""} {
                dict set OwnResources $dev $v
            } else {
                dict set PeerResources [list $jid $dev] $v
            }
        }
        set PendingTrust {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE pending/] {
            if {![regexp {^pending/(.+)/([0-9]+)$} $key -> jid dev]} continue
            set state [encoding convertfrom utf-8 $value]
            if {$state ne "untrusted" || [dict exists $Devs $jid $dev]} continue
            dict set PendingTrust [list $jid $dev] $state
        }
    }

    # Of two rows for one device under two spellings of its JID, the one to
    # keep: the older pin (first_seen, the one that was there first), the
    # other's key as new_key when it is another; a decided trust (anything
    # but undecided) wins over an undecided one of the same age.
    method MergedRow {a b} {
        set fa [dict getdef $a first_seen 0]
        set fb [dict getdef $b first_seen 0]
        if {$fb != 0 && ($fa == 0 || $fb < $fa)} { lassign [list $b $a] a b }
        if {[dict getdef $a trust ""] eq "undecided" && [dict getdef $b trust ""] ni {"" undecided}
                && [dict getdef $a key ""] eq [dict getdef $b key ""]} {
            dict set a trust [dict get $b trust]
        }
        if {[dict getdef $b key ""] ne "" && [dict getdef $b key ""] ne [dict getdef $a key ""]
                && [dict getdef $a new_key ""] eq ""} {
            dict set a new_key [dict get $b key]
        }
        return $a
    }

    # The device/, session/ and pending/ rows of the devices in $moved
    # ({old norm dev} each) written under the prepared JID and the old
    # spelling's deleted, in one commit; a session already under the
    # prepared key stays and the old one goes.
    method MigrateSpellings {moved} {
        set m $::xmpp::client::omemo::MODULE
        set ops {}
        set sessions [$store module_prefix $accountId $m session/]
        set pendings [$store module_prefix $accountId $m pending/]
        foreach entry $moved {
            lassign $entry old norm dev
            lappend ops [::tacky::core::storage::op_module_delete $accountId $m device/$old/$dev]
            lappend ops [::tacky::core::storage::op_module_put_text $accountId $m device/$norm/$dev \
                [dict get $Devs $norm $dev]]
            foreach p $::xmpp::client::omemo::PROFILES {
                set from session/$p/$old/$dev
                set to session/$p/$norm/$dev
                if {![dict exists $sessions $from]} continue
                lappend ops [::tacky::core::storage::op_module_delete $accountId $m $from]
                if {![dict exists $sessions $to]} {
                    lappend ops [::tacky::core::storage::op_module_put $accountId $m $to [dict get $sessions $from]]
                }
            }
            if {[dict exists $pendings pending/$old/$dev]} {
                lappend ops [::tacky::core::storage::op_module_delete $accountId $m pending/$old/$dev]
                if {![dict exists $pendings pending/$norm/$dev]} {
                    lappend ops [::tacky::core::storage::op_module_put_text $accountId $m pending/$norm/$dev \
                        [encoding convertfrom utf-8 [dict get $pendings pending/$old/$dev]]]
                }
            }
        }
        if {[catch {$store commit $ops} err]} {
            jlog warn "OMEMO: rows under an unprepared JID spelling could not be re-keyed: $err"
            return
        }
        jlog inform "OMEMO: [llength $moved] device row(s) re-keyed under the prepared JID"
    }

    # A new identity for an account that has none. The device/ and pending/
    # rows (which a backup import carries) stay, so what the user decided
    # about others binds the new identity too; every other row of the module
    # belonged to an identity that is gone. The new id is none of $taken, the ids our lists
    # hold: a device publishing under another's id overwrites its bundle.
    method EnsureAccount {{taken {}}} {
        if {[$self LoadAccount]} return
        for {set draw 1} {1} {incr draw} {
            set dev [drawDeviceId]
            if {$dev ni $taken} break
            jlog inform "OMEMO new device id $dev is already on our device list; drawing again"
            if {$draw >= $::xmpp::client::omemo::NEW_DEVICE_DRAWS} {
                error "OMEMO: no free device id in $draw draws"
            }
        }
        set gone {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE] {
            if {![string match device/* $key] && ![string match pending/* $key]} { lappend gone $key }
        }
        $self DeleteRows $::xmpp::client::omemo::MODULE $gone
        set Unheard {}
        set UnheardLoaded 1
        set Keys [tacky::omemo::ratchet store new]
        set Device $dev
        set Rotated [tacky::clock seconds]
        $self Save ratchet own
        # A new identity is made once our lists answered, after the account
        # walk began (a first connection; a renewal inside a walk): the
        # walk's hold (OnCatchupStarted) found no store, and each key
        # exchange leaves the holding to the walk (SpentGrace). The new
        # store holds now, once its rows are written, or a second sender on
        # a pre-key the first spent reads as crypto until the walk settles
        # (issue #97).
        if {$AccountWalk} { $self HoldSpentPrekeys 1 }
        $self LoadDevices
        # device_id answered 0 until now, and a new account's lists can answer
        # after <CatchupDone>.
        $client emit omemo <IdentityReady> -device $Device -fingerprint [$self own_fingerprint]
    }

    # At each connect, before our bundle is compared with the server's: rotate
    # the signed pre-key once it is SPK_ROTATE_SECONDS old, and refill the
    # one-time pre-keys. A stamp ahead of the clock counts from now, or a
    # clock set back would hold rotation for as long as the step.
    method Maintain {} {
        set now [tacky::clock seconds]
        set changed 0
        if {$Rotated > $now} {
            jlog inform "OMEMO signed pre-key stamp is ahead of the clock; its age counts from now"
            set Rotated $now
            set changed 1
        }
        if {$now - $Rotated >= $::xmpp::client::omemo::SPK_ROTATE_SECONDS} {
            tacky::omemo::ratchet store rotate_signed_prekey $Keys
            set Rotated $now
            set changed 1
        } elseif {$now - $Rotated >= $::xmpp::client::omemo::SPK_FORGET_SECONDS} {
            tacky::clock after cancel $SpkForgetToken
            set SpkForgetToken [tacky::clock after $::xmpp::client::omemo::SPK_FORGET_DELAY_MS \
                [mymethod ForgetPreviousSpk $Generation]]
        }
        if {[tacky::omemo::ratchet store refill_prekeys $Keys]} { set changed 1 }
        if {$changed} { $self Save ratchet own }
    }

    # Forget the signed pre-key before the current one (armed by Maintain);
    # nothing to forget is nothing to save.
    method ForgetPreviousSpk {gen} {
        set SpkForgetToken ""
        if {$gen != $Generation || $Keys eq ""} return
        if {[tacky::omemo::ratchet store forget_previous_signed_prekey $Keys]} {
            jlog inform "OMEMO: the signed pre-key before the current one is forgotten"
            $self Save ratchet
        }
    }

    # =====================================================================
    # Lifecycle
    # =====================================================================

    method OnReady {args} {
        if {$Connected} { $self OnDisconnect }
        set Connected 1
        set Retired 0
        set RetireAgain {}
        # A new session: the store's read comes, and a move's old-node read
        # of the last session, if any, was dropped with it.
        set Moving {}
        catch {$self SyncTier}
        set accountJid [$client bare]
        # An anonymous account (account add -anonymous) is a guest's
        # session. Since the OM round (2026-11-28) it has OMEMO for the
        # session: an identity in its throwaway store, its device list and
        # bundle on its PEP (pubsub lets these alone out), so it reads and
        # writes a MUX channel, which is always encrypted; every other chat
        # of a guest stays in the clear (IsEnabled).
        $self NoteWatching
        $self HandOverRoomMemory
        if {![$self LoadAccount]} {
            # A fresh identity: its id is drawn against both of our lists, so
            # they are read first.
            $self AwaitOwnListsForNewDevice
            return
        }
        $self LoadHeld
        $self Maintain
        $self CompactDecisionsOnce
        # The bundle before the list: a list that must be republished with
        # this device on it waits for the bundle (ListHeld).
        foreach p $::xmpp::client::omemo::PROFILES {
            $self PublishBundle $p 1
            $self FetchDevicelist $accountJid $p
        }
        $self LoadHeldUnlisted
    }

    # What rooms said they are was this module's to keep before it was
    # muc's (omemo_muc eligible/<room>: "ok", or the reasons it could not use
    # OMEMO): handed to muc once, for a room muc has not seen itself, and
    # dropped, so a private room is still known before its next join.
    method HandOverRoomMemory {} {
        if {[catch {$store module_prefix $accountId \
                $::xmpp::client::omemo::MUC_MODULE eligible/} rows]} return
        set gone {}
        foreach {key raw} $rows {
            lappend gone $key
            set room [string range $key [string length eligible/] end]
            if {[catch {jid norm $room} room]} continue
            # A client with no muc (a test's) keeps them.
            if {[catch {$client muc PrivacyOf $room 1} kept]} return
            if {[dict get $kept known]} continue
            set value [encoding convertfrom utf-8 $raw]
            set features {}
            if {$value eq "ok" || "not_members_only" ni $value} {
                lappend features muc_membersonly
            }
            if {$value eq "ok" || "anonymous" ni $value} {
                lappend features muc_nonanonymous
            }
            catch {$client muc KeepFeatures $room $features}
        }
        $self DeleteRows $::xmpp::client::omemo::MUC_MODULE $gone
    }

    # Read our lists for a device that does not exist yet. Until both answer,
    # encrypt says NOT_READY, as before <Ready>; <SelfReady> wakes what it
    # held.
    method AwaitOwnListsForNewDevice {} {
        set AwaitingNewDevice 1
        set NewDeviceTries 0
        set NewDeviceLists [dict create]
        set NewDeviceUnread {}
        foreach p $::xmpp::client::omemo::PROFILES {
            $self FetchDevicelist $accountJid $p [mymethod OnOwnListForNewDevice]
        }
    }

    method OnOwnListForNewDevice {jid p devices known {final 0}} {
        if {!$AwaitingNewDevice || $Keys ne ""} return
        if {!$known} {
            if {!$final && $NewDeviceTries < $::xmpp::client::omemo::NEW_DEVICE_RETRIES} {
                # A passing failure: the list may be there, and an id cannot
                # be checked against it. Asked again, a while longer each
                # time.
                jlog warn "OMEMO own $p device list unavailable; the new device waits for it"
                if {$NewDeviceRetry eq ""} {
                    set NewDeviceRetry [tacky::clock after [expr {$::xmpp::client::omemo::NEW_DEVICE_RETRY_MS
                        << $NewDeviceTries}] [mymethod RetryOwnListsForNewDevice]]
                    incr NewDeviceTries
                }
                return
            }
            if {$final} {
                # A settled refusal: no list to merge with.
                jlog warn "OMEMO own $p device list cannot be read; the new device goes\
                    ahead without it"
                set devices {}
            } else {
                # Still nothing after every try: the identity is made, but
                # nothing is published under $p until a fetch reads the list,
                # which may name our other devices and would lose them.
                jlog warn "OMEMO own $p device list still unavailable after\
                    $NewDeviceTries more tries; the new device goes ahead, and is put\
                    on that list once it can be read"
                lappend NewDeviceUnread $p
            }
        }
        if {$p ni $NewDeviceUnread} { dict set NewDeviceLists $p $devices }
        foreach q $::xmpp::client::omemo::PROFILES {
            if {![dict exists $NewDeviceLists $q] && $q ni $NewDeviceUnread} return
        }
        set lists $NewDeviceLists
        set unread $NewDeviceUnread
        $self StopAwaitingNewDevice
        set taken [list]
        dict for {q devs} $lists { lappend taken {*}$devs }
        $self EnsureAccount [lsort -unique -integer $taken]
        # Now that there is a device: our bundles first and the lists after
        # (ListHeld), as XEP-0384 has a new device do, since a peer told by
        # the list's +notify fetches the bundle at once. A list not read yet
        # is applied by the fetch that reads it.
        foreach q $::xmpp::client::omemo::PROFILES {
            $self PublishBundle $q 1
            if {$q in $unread} {
                $self RetryDevicelist $accountJid $q
            } else {
                $self ApplyDevicelist $accountJid $q [dict get $lists $q]
            }
        }
    }

    method StopAwaitingNewDevice {} {
        set AwaitingNewDevice 0
        set NewDeviceLists {}
        set NewDeviceUnread {}
        set NewDeviceTries 0
        tacky::clock after cancel $NewDeviceRetry
        set NewDeviceRetry ""
    }

    method RetryOwnListsForNewDevice {} {
        set NewDeviceRetry ""
        if {!$AwaitingNewDevice || $Keys ne ""} return
        foreach p $::xmpp::client::omemo::PROFILES {
            if {[dict exists $NewDeviceLists $p]} continue
            $self FetchDevicelist $accountJid $p [mymethod OnOwnListForNewDevice]
        }
    }

    method OnDisconnect {args} {
        # Drop what the server said this connection, except HealAt. What was
        # asked and not answered is abandoned: its reply is ignored
        # (Generation), and a send parked on it is driven again at the next
        # <Ready>.
        incr Generation
        set Connected 0
        # No channel's wait runs without a stream (ChannelWait).
        foreach room [dict keys $ChannelWaits] { $self ChannelWaitDone $room }
        $self RetireCut
        set RetireLooking {}
        set OwnChecked {}
        set OwnCheckLeft {}
        foreach peerJid [dict keys $PrepareState] { $self AnswerPrepared $peerJid }
        $self StoreWatched
        # What bundles brought is told of the lists they came for.
        foreach jid [dict keys $JidsDirty] { $self FlushJid $jid }
        set TrustToldAt {}
        if {$UnheardToken ne ""} {
            tacky::clock after cancel $UnheardToken
            $self StoreUnheard
        }
        $self CancelBundleTimers
        # A republish waiting goes with the connection: the next <Ready>
        # puts our bundle up as it stands.
        tacky::clock after cancel $RepublishToken
        set RepublishToken ""
        set RepublishAt 0
        tacky::clock after cancel $SpkForgetToken
        set SpkForgetToken ""
        $self StopAwaitingNewDevice
        $self DropRetries ListRetries
        $self CancelOwnGone
        set BundlesUp {}
        # Held messages whose list read the disconnect abandons are read
        # now, against the list as held: refused as unlisted, or opened.
        $self ReplayAllUnlisted
        foreach v {Lists ListRefused ListAbsent Labels ListWaiters BundleWaiters ListHeld BundleUnavailable SendRefetch
                Rooms Bundles LegacyTold DownDomains DownVotes OwnInFlight ListAt UnlistedAsked UnheardTold} {
            set $v [dict create]
        }
        incr Facts
        set RoomsDirty {}
        set BundlesOf {}
        set WarmHeld {}
        set WarmKeys {}
        set KeyAsks {}
        set BundleQueue {}
        set BundleUrgent {}
        set BundleUrgentAt {}
        set LabelFixed 0
        set mamHadOmemo 0
        set PostponedRepublish 0
    }

    # A stream resumed (XEP-0198): nothing of this connection is dropped, but
    # our own lists are read again. A +notify of them lost while the link was
    # down (a resume the server answered after its queue overflowed, a
    # notification it never queued) may be the only word of a device we
    # added meanwhile, and a desktop resumed across days of sleeps would
    # keep a list that names none of our new installs. Monal reads its own
    # list after every
    # catch-up, a resumed one's included.
    method OnResumed {args} {
        if {!$Connected || $Keys eq "" || $AwaitingNewDevice} return
        foreach p $::xmpp::client::omemo::PROFILES {
            $self FetchDevicelist $accountJid $p
        }
        if {!$AccountWalk && ([dict size $WarmHeld] || [dict size $WarmKeys])} { $self ReleaseWarm }
    }

    # Whether a reply stamped $gen is from a connection before this one, which
    # it answers nothing of; it is logged and dropped.
    method Stale {gen what} {
        if {$gen == $Generation} { return 0 }
        jlog debug "OMEMO $what: answered after the connection it was asked on\
            dropped; ignored"
        return 1
    }

    method OnCatchupStarted {args} {
        if {[dict getdef $args -jid ""] ne ""} return
        set AccountWalk 1
        set WarmDue 0
        tacky::clock after cancel $WarmToken
        set WarmToken [tacky::clock after $::xmpp::client::omemo::WARM_HOLD_MS [mymethod ReleaseWarm]]
        $self HoldSpentPrekeys 1
    }

    # XEP-0384 §6: a one-time pre-key a key exchange read in the account's
    # catch-up uses leaves the bundle, but its secret is held until the
    # walk settles, so another sender's key exchange made against the same
    # bundle with the same pre-key (each picks one at random: BundleOpts)
    # still opens when the walk comes to it; else the second sender's whole
    # backlog would read as crypto. Released, the held ones are wiped; a
    # record kept while held keeps them until then (ratchet).
    method HoldSpentPrekeys {on} {
        if {$Keys eq ""} return
        if {[catch {tacky::omemo::ratchet store hold_spent_prekeys $Keys $on} r]} {
            jlog warn "OMEMO: spent pre-keys not [expr {$on ? "held" : "released"}]: $r"
            return
        }
        if {[dict get $r changed]} { $self Save ratchet }
    }

    # The account walk settled (its <CatchupDone> for -jid ""): what its pages
    # held goes now, once. A walk settled by a drop (offline, or at the next
    # <Ready> before this module's) keeps them for the next walk's settle
    # (FlushPostponed, Postpone). AccountWalk follows the two events only (the
    # message module settles every walk it starts, a drop's included), not
    # the connection: a fresh <Ready>'s order of subscribers must not end
    # the new walk's hold.
    method OnCatchupDone {args} {
        if {[dict getdef $args -jid ""] ne "" || !$AccountWalk} return
        set AccountWalk 0
        $self ReleaseWarm
        # The walk's held pre-keys go; one a live key exchange spent before
        # keeps its own deadline (SpentGrace).
        $self ExpireSpent
        $self FlushPostponed
    }

    # A key exchange is about to be read outside the account walk (live, or
    # a room's archive): the pre-key it spends is held (XEP-0384 §6, as in
    # the walk) for SPENT_GRACE_MS from then, its own deadline, and then
    # wiped (ExpireSpent). Two members' first messages into a room drew
    # one of a third member's pre-keys from the same bundle: the second
    # read PREKEY, unreadable, until 1.3.0-rc9. A held pre-key opens only
    # for a new base key (the store notes each one: a replay is STATE), and
    # the store holds MAX_SPENT_PREKEYS (100) at most, the oldest wiped first.
    method SpentGrace {} {
        if {$Keys eq "" || $AccountWalk} return
        $self HoldSpentPrekeys 1
        if {$SpentNoteToken eq ""} {
            set SpentNoteToken [tacky::clock after idle [mymethod NoteSpent]]
        }
    }

    # The pre-keys held that have no deadline yet (the one an exchange just
    # spent; one held from before a restart) get theirs; none moves. Each
    # is on our published bundles until they are put up again (Unpub), and
    # held until then whatever its deadline (SpentPublished).
    method NoteSpent {} {
        set SpentNoteToken ""
        if {$Keys eq "" || [catch {tacky::omemo::ratchet store spent_prekeys $Keys} ids]} return
        set due [expr {[tacky::clock milliseconds] + $::xmpp::client::omemo::SPENT_GRACE_MS}]
        set keep [dict create]
        foreach id $ids {
            if {![dict exists $SpentDue $id]} { dict set Unpub $id $::xmpp::client::omemo::PROFILES }
            dict set keep $id [dict getdef $SpentDue $id $due]
        }
        set SpentDue $keep
        set Unpub [dict filter $Unpub script {id left} { dict exists $keep $id }]
        $self ArmSpentExpiry
        if {[dict size $Unpub] >= $::xmpp::client::omemo::SPENT_FULL_UNPUB} {
            $self RepublishNow
        }
    }

    # The held pre-keys near the store's cap are mostly on our published
    # bundles (SPENT_FULL_UNPUB): put them up again now, so that those
    # leave Unpub and the room SpentRoom makes is theirs, not a key another
    # sender may have drawn. At most once in SPENT_FULL_REPUBLISH_MS.
    method RepublishNow {} {
        set now [tacky::clock milliseconds]
        if {$LastRefill != 0 && $now - $LastRefill < $::xmpp::client::omemo::SPENT_FULL_REPUBLISH_MS} return
        if {$RepublishToken ne "" && $RepublishAt <= $now} return
        if {$RepublishToken ne ""} { tacky::clock after cancel $RepublishToken }
        jlog debug "OMEMO [dict size $Unpub] spent pre-keys still on our bundles, near the store's cap: up again now"
        set RepublishAt $now
        set RepublishToken [tacky::clock after idle [mymethod FlushPublishBundle]]
    }

    # Before a live key exchange is read: the store holds SPENT_MAX spent
    # pre-keys at most and wipes its oldest to hold another, which may be
    # one a published bundle still offers (Unpub) and another sender drew.
    # At the cap the oldest held one that no bundle offers any longer (its
    # deadline set, not in Unpub) is wiped first. Answers the held ids
    # that must stay (Unpub, or spent so lately NoteSpent has not seen
    # them), for Unwrap to check the read against (SpentLost).
    method SpentRoom {} {
        if {[catch {tacky::omemo::ratchet store spent_prekeys $Keys} ids]} { return {} }
        set kept [lmap id $ids {
            if {[dict exists $SpentDue $id] && ![dict exists $Unpub $id]} continue
            set id
        }]
        if {[llength $ids] < $::xmpp::client::omemo::SPENT_MAX} { return $kept }
        foreach id $ids {
            if {$id in $kept} continue
            if {![catch {tacky::omemo::ratchet store wipe_spent_prekey $Keys $id} w] && $w} {
                dict unset SpentDue $id
                $self Save ratchet
            }
            break
        }
        return $kept
    }

    # Whether the read just made pushed out of the store a held pre-key
    # SpentRoom said must stay ($kept).
    method SpentLost {kept} {
        if {![llength $kept] || [catch {tacky::omemo::ratchet store spent_prekeys $Keys} ids]} { return 0 }
        foreach id $kept {
            if {$id ni $ids} { return 1 }
        }
        return 0
    }

    # Our $p bundle is on the server without the pre-keys $ids, spent
    # before it was built (AfterFetchOwnBundle): one no published bundle
    # offers any longer is held SPENT_GRACE_MS from now, if its own
    # deadline is sooner, for a key exchange drawn from the bundle before
    # (BUNDLE_MAX_AGE_MS, the message's way here), and then wiped.
    method SpentPublished {p ids} {
        set due [expr {[tacky::clock milliseconds] + $::xmpp::client::omemo::SPENT_GRACE_MS}]
        foreach id $ids {
            if {![dict exists $Unpub $id]} continue
            set left [lsearch -all -inline -not -exact [dict get $Unpub $id] $p]
            if {[llength $left]} {
                dict set Unpub $id $left
                continue
            }
            dict unset Unpub $id
            if {[dict exists $SpentDue $id]} {
                dict set SpentDue $id [expr {max([dict get $SpentDue $id], $due)}]
            }
        }
        $self ArmSpentExpiry
    }

    # The next deadline of a held pre-key no published bundle offers.
    method ArmSpentExpiry {} {
        if {$SpentGraceToken ne ""} { tacky::clock after cancel $SpentGraceToken }
        set SpentGraceToken ""
        set dues [dict values [dict filter $SpentDue script {id due} { expr {![dict exists $Unpub $id]} }]]
        if {![llength $dues]} return
        set next [tcl::mathfunc::min {*}$dues]
        set SpentGraceToken [tacky::clock after [expr {max(0, $next - [tacky::clock milliseconds])}] \
            [mymethod SpentGraceOver]]
    }

    method SpentGraceOver {} {
        set SpentGraceToken ""
        # The walk's settle wipes them (OnCatchupDone).
        if {$AccountWalk} return
        $self ExpireSpent
    }

    # Every held pre-key whose deadline passed, or that has none (held for
    # a walk now settled), wiped, unless a published bundle of ours may
    # still offer it (Unpub); the hold ends with the last of them.
    method ExpireSpent {} {
        if {$Keys eq ""} return
        if {[catch {tacky::omemo::ratchet store spent_prekeys $Keys} ids]} {
            set SpentDue {}
            set Unpub {}
            $self HoldSpentPrekeys 0
            return
        }
        set now [tacky::clock milliseconds]
        set keep [dict create]
        set changed 0
        foreach id $ids {
            set due [dict getdef $SpentDue $id ""]
            if {$due ne "" && ($due > $now || [dict exists $Unpub $id])} {
                dict set keep $id $due
                continue
            }
            if {![catch {tacky::omemo::ratchet store wipe_spent_prekey $Keys $id} w] && $w} { set changed 1 }
        }
        set SpentDue $keep
        set Unpub [dict filter $Unpub script {id left} { dict exists $keep $id }]
        if {![dict size $keep]} {
            $self HoldSpentPrekeys 0
        }
        if {$changed} { $self Save ratchet }
        $self ArmSpentExpiry
    }

    method OnMamQueryEnd {args} {
        if {$AccountWalk} return
        $self FlushPostponed
    }

    # A heal or heartbeat held for the walk's end, kept in the store too
    # (OWN_MODULE held): a drop or the app's end before the walk settles
    # must not lose it, since the ratchet says a
    # heartbeat is due once per ratchet key and would not say it again for
    # that key. OnDisconnect keeps the held ones; the next connection's
    # settle sends them, and a fresh start reads them back (LoadHeld).
    # A held beat's value is 1 for a heartbeat, 2 for the answer to a key
    # exchange (stored for the sender's archive, Heartbeat); the higher
    # stays.
    method Postpone {var key {val 1}} {
        if {[dict getdef [set $var] $key 0] >= $val} return
        dict set $var $key $val
        $self StoreHeld
    }

    method StoreHeld {} {
        if {![dict size $PostponedHeals] && ![dict size $PostponedBeats]} {
            catch {$self DeleteRows $::xmpp::client::omemo::OWN_MODULE held}
            return
        }
        set beats [dict keys [dict filter $PostponedBeats value 1]]
        set answers [dict keys [dict filter $PostponedBeats value 2]]
        catch {$self PutText $::xmpp::client::omemo::OWN_MODULE held \
            [dict create heals [dict keys $PostponedHeals] beats $beats answers $answers]}
    }

    method LoadHeld {} {
        if {[catch {$self Text $::xmpp::client::omemo::OWN_MODULE held} v]
                || $v eq "" || [catch {dict size $v}]} return
        foreach {k var val} {heals PostponedHeals 1 beats PostponedBeats 1 answers PostponedBeats 2} {
            foreach key [dict getdef $v $k {}] {
                if {[llength $key] == 3} { dict set $var $key $val }
            }
        }
    }

    method FlushPostponed {} {
        # Offline (a walk settled by its drop): kept for the next settle.
        if {!$Connected} return
        if {!$mamHadOmemo && ![dict size $PostponedHeals] && ![dict size $PostponedBeats]} return
        set mamHadOmemo 0
        if {$PostponedRepublish} {
            set PostponedRepublish 0
            foreach p $::xmpp::client::omemo::PROFILES { $self PublishBundle $p }
        }
        set heals $PostponedHeals
        set PostponedHeals [dict create]
        foreach key [dict keys $heals] {
            lassign $key jid dev p
            $self Heal $jid $dev $p
        }
        set beats $PostponedBeats
        set PostponedBeats [dict create]
        if {[dict size $heals] || [dict size $beats]} { $self StoreHeld }
        dict for {key val} $beats {
            lassign $key jid dev p
            $self Heartbeat $jid $dev $p [expr {$val == 2}]
        }
    }

    # =====================================================================
    # Device lists
    # =====================================================================

    # Fetch a device list, one request for concurrent askers; each $cb runs as
    #   {*}$cb $jid $profile $devices $known $final
    # $known 0 when nothing was recorded (a missing node is recorded, as
    # empty), $final 1 for the server's settled answer (listErrorIsFinal).
    method FetchDevicelist {jid p {cb ""}} {
        set key [list $jid $p]
        if {[dict exists $ListWaiters $key]} {
            dict lappend ListWaiters $key $cb
            return
        }
        # A retry waiting for this list is this fetch.
        if {[dict exists $ListRetries $key]} {
            tacky::clock after cancel [dict get $ListRetries $key token]
            dict set ListRetries $key token ""
        }
        if {[$self DomainDown $jid]} {
            jlog debug "OMEMO $p device list of $jid: its domain did not answer lately; not asked"
            dict unset ListRetries $key
            notify [list $cb] $jid $p {} 0 0
            return
        }
        dict set ListWaiters $key [list $cb]
        $self PepGet $jid [itemsQuery [devicesNode $p]] \
            [mymethod OnFetchedDevicelist $Generation $jid $p]
    }

    # Whether $jid's domain answered a list fetch with DOMAIN_DOWN_ERRORS
    # within DOMAIN_DOWN_MS; never for our own account.
    method DomainDown {jid} {
        if {$jid eq $accountJid || [catch {jid domain $jid} domain]} { return 0 }
        if {[$self OwnDomain $domain]} { return 0 }
        if {![dict exists $DownDomains $domain]} { return 0 }
        if {[dict get $DownDomains $domain] > [tacky::clock milliseconds]} { return 1 }
        dict unset DownDomains $domain
        return 0
    }

    # Whether $domain is our own account's (never voted down: what fails
    # there is our server or our connection, not a peer's domain).
    method OwnDomain {domain} {
        expr {![catch {jid domain $accountJid} own] && [jid norm $domain] eq [jid norm $own]}
    }

    # A list fetch of $jid at $domain failed with a DOMAIN_DOWN_ERRORS
    # condition: a vote, or part of the latest one when within
    # DOMAIN_VOTE_BURST_MS of its first failure; two live votes naming two
    # JIDs or more mark the domain. DownVotes: domain -> {{firstMs jids} ...}.
    method DownVote {domain jid cond} {
        set now [tacky::clock milliseconds]
        set votes [lmap v [dict getdef $DownVotes $domain {}] {
            if {$now - [lindex $v 0] > $::xmpp::client::omemo::DOMAIN_DOWN_MS} continue
            set v
        }]
        if {[llength $votes]
                && $now - [lindex $votes end 0] < $::xmpp::client::omemo::DOMAIN_VOTE_BURST_MS} {
            set last [lindex $votes end]
            if {$jid ni [lindex $last 1]} { lset votes end 1 [linsert [lindex $last 1] end $jid] }
        } else {
            lappend votes [list $now [list $jid]]
        }
        set jids [lsort -unique [concat {*}[lmap v $votes { lindex $v 1 }]]]
        if {[llength $votes] < 2 || [llength $jids] < 2} {
            dict set DownVotes $domain $votes
            return
        }
        dict set DownDomains $domain [expr {$now + $::xmpp::client::omemo::DOMAIN_DOWN_MS}]
        dict unset DownVotes $domain
        jlog inform "OMEMO $domain did not answer ($cond); its JIDs' device\
            lists are not asked for in the next\
            [expr {$::xmpp::client::omemo::DOMAIN_DOWN_MS / 60000}] minutes"
    }

    # Something of $domain answered: its votes and its mark go.
    method DomainAnswered {domain} {
        dict unset DownVotes $domain
        dict unset DownDomains $domain
    }

    # The bare JID a stanza is from, prepared (jid norm): our account's when
    # it has no `from`. Devs, Lists, Provisional, Sessions and the device/
    # rows are keyed by that form, so a sender spelled otherwise on the wire
    # (JULIET@example.org from a server that keeps the case written) finds
    # the rows pinned for juliet; keyed by the wire spelling, a key
    # exchange under a fresh identity from a case-changed JID would be a
    # new TOFU row beside the verified contact's, read and shown in the
    # contact's chat with no KeyChanged and no untrusted_sender.
    method SenderOf {from} { if {$from eq ""} {string cat $accountJid} else {jid norm [jid bare $from]} }

    # A query to $jid's PEP service, ours when $jid is our account.
    method PepGet {jid payload command} {
        set to [expr {$jid eq $accountJid ? {} : [list -to $jid]}]
        $client iq request -type get {*}$to -payload $payload -command $command
    }

    method OnFetchedDevicelist {gen jid p stanza} {
        if {[$self Stale $gen "$p device list of $jid"]} return
        set key [list $jid $p]
        set waiters [dict getdef $ListWaiters $key {}]
        dict unset ListWaiters $key
        if {[xsearch $stanza -get @type] eq "error"} {
            # item-not-found means no OMEMO under this profile, and for a peer
            # so does any settled answer: recorded empty, so the send is
            # decided rather than held. A passing failure is no answer: the
            # list stays unknown, the send waits, and it is asked for again.
            # Our own list is recorded only on item-not-found, since empty it
            # would be republished with this device alone; while a fresh
            # identity waits for it, its own retries run
            # (OnOwnListForNewDevice).
            set noNode [expr {[llength [xsearch $stanza error item-not-found]] > 0}]
            set final [listErrorIsFinal $stanza]
            set cond [errorCondition $stanza]
            if {$jid ne $accountJid && ![catch {jid domain $jid} domain]
                    && ![$self OwnDomain $domain]} {
                if {$cond in $::xmpp::client::omemo::DOMAIN_DOWN_ERRORS} {
                    $self DownVote $domain $jid $cond
                } else {
                    # The domain answered, if only to refuse.
                    $self DomainAnswered $domain
                }
            }
            set known [expr {$noNode || ($jid ne $accountJid && $final)}]
            jlog debug "OMEMO $p device list of $jid: error\
                ([xsearch $stanza error * -gather tag])[expr {$noNode ? ", no node" : ""}]"
            if {$known} {
                dict unset ListRetries $key
                $self ApplyDevicelist $jid $p {}
                if {!$noNode && $jid ne $accountJid} {
                    dict set ListRefused $key [tacky::clock milliseconds]
                }
                if {$jid ne $accountJid} {
                    dict set ListAbsent $key [tacky::clock milliseconds]
                }
            } elseif {[$self DomainDown $jid]} {
                dict unset ListRetries $key
            } elseif {$jid ne $accountJid || !$AwaitingNewDevice} {
                $self RetryDevicelist $jid $p
            }
            # A send to it waits: the host may say for what (unknown_lists).
            if {!$known && $jid ne $accountJid} { $self RefreshChatState $jid }
            notify $waiters $jid $p {} $known $final
            return
        }
        dict unset ListRetries $key
        if {$jid ne $accountJid && ![catch {jid domain $jid} domain]} {
            $self DomainAnswered $domain
        }
        set devices [$self ParseDevicelist $stanza $p]
        jlog debug "OMEMO $p device list of $jid: [llength $devices] device(s) = $devices"
        $self ApplyDevicelist $jid $p $devices
        notify $waiters $jid $p $devices 1 1
    }

    # A list whose fetch failed for a passing reason, asked for again: a
    # peer's LIST_RETRIES times, ours for as long as the connection lasts.
    method RetryDevicelist {jid p} {
        set key [list $jid $p]
        set own [expr {$jid eq $accountJid}]
        if {![$self Retry ListRetries $key $::xmpp::client::omemo::LIST_RETRY_MS \
                [expr {$own ? "" : $::xmpp::client::omemo::LIST_RETRIES}] \
                [expr {$own ? $::xmpp::client::omemo::OWN_LIST_RETRY_MAX_MS : ""}] \
                [mymethod FetchDevicelist $jid $p]]} {
            jlog warn "OMEMO $p device list of $jid unavailable after\
                [dict get $ListRetries $key tries] tries; asked for again at the next send"
        }
    }

    # A device list's +notify. One that carries no list (a retraction, a
    # purge, an item without its payload) is not an empty list, which would
    # mark a peer's devices inactive or republish ours with this device alone:
    # the node is read instead.
    method OnDevicelistEvent {p stanza} {
        set from [xsearch $stanza -get @from]
        set jid [$self SenderOf $from]
        # A device list is an account's: one from a service (no localpart,
        # such as a pubsub component) would have us fetch a bundle per device
        # from something that has none.
        if {$jid ne $accountJid && ([catch {jid username $jid} local] || $local eq "")} {
            jlog debug "OMEMO $p device list +notify from $jid ignored: not an account"
            return
        }
        set devices [$self ParseDevicelist $stanza $p found]
        if {!$found} {
            # A configuration change says nothing of the items.
            if {[llength [xsearch $stanza event configuration]]} return
            jlog debug "OMEMO $p device list +notify from $jid carries no list; fetching it"
            $self FetchDevicelist $jid $p
            return
        }
        jlog debug "OMEMO $p device list +notify from $jid: [llength $devices] device(s) = $devices"
        $self ApplyDevicelist $jid $p $devices
    }

    # Whether a device list +notify from $jid (a bare JID, not our own:
    # pubsub takes those) is taken: from a
    # roster contact with a subscription or a transport's user (the stranger
    # rule's own, message.tcl StrangerBlocked), a member of a room of ours,
    # or a JID whose list we asked for this connection. From anyone else
    # it is dropped before anything is fetched: a stranger's list would have
    # us ask its server for a bundle per id from our full JID, and keep a
    # row per bundle for a JID the user never talked to.
    method DevicelistFrom {jid} {
        if {![catch {$client roster subscription -jid $jid} sub] && $sub in {to from both}} { return 1 }
        if {![catch {$client roster transportUser $jid} tu] && $tu eq "1"} { return 1 }
        if {[$self RoomPeer $jid]} { return 1 }
        foreach p $::xmpp::client::omemo::PROFILES {
            if {[dict exists $Lists [list $jid $p]]} { return 1 }
        }
        # Someone this account wrote to, whom the stranger rule admits
        # (message.tcl IsStranger: messagestore hasOwn).
        if {![catch {$client message messagestore hasOwn [jid norm [jid bare $jid]]} wrote]
                && $wrote} { return 1 }
        return 0
    }

    # The device ids of a fetched or pushed list stanza, empty when there is
    # none or it does not parse; $foundVar says whether it held a list at all.
    # A :2 list's labels are kept for the JID, unverified (DeviceLabel checks
    # them).
    method ParseDevicelist {stanza p {foundVar ""}} {
        if {$foundVar ne ""} { upvar 1 $foundVar found }
        set found 0
        set node [listElementOf $stanza $p]
        if {$node eq ""} { return [list] }
        set found 1
        set skipped [list]
        set labels [dict create]
        if {[catch {deviceListFromNode $node skipped labels} devices]} {
            jlog warn "OMEMO $p device list unreadable: $devices" -stanza $stanza
            return [list]
        }
        if {[llength $skipped]} {
            jlog warn "OMEMO $p device list from [xsearch $stanza -get @from]:\
                ignoring unusable device id(s) ([join $skipped {, }])"
        }
        set max $::xmpp::client::omemo::MAX_LIST_DEVICES
        if {[llength $devices] > $max} {
            jlog warn "OMEMO $p device list from [xsearch $stanza -get @from]:\
                [llength $devices] device ids, the first $max taken"
            set devices [lrange $devices 0 $max-1]
            set labels [dict filter $labels script {id _} { expr {$id in $devices} }]
        }
        if {[prof $p labels]} {
            dict set Labels [$self SenderOf [xsearch $stanza -get @from]] $labels
        }
        return $devices
    }

    # Record a list and react: republish ours when this device is missing from
    # it, tell the senders a peer's list is known, and fetch the bundles of
    # devices without a session that we have not seen yet (WarmBundles). A device off the list keeps its row and
    # trust, and comes back as it was.
    method ApplyDevicelist {jid p devices} {
        if {$Keys eq ""} return
        # The chat's state before, to tell the host when the list changed it.
        set before [expr {$jid eq $accountJid ? "" : [$self ChatState $jid]}]
        set key [list $jid $p]
        set changed [expr {![dict exists $Lists $key]
            || [lsort -integer [dict get $Lists $key]] ne [lsort -integer $devices]}]
        dict set Lists $key $devices
        incr Facts
        dict incr ListReads $key
        dict for {slot -} $KeyWaits {
            if {[lindex $slot 0] eq $jid} { $self KeyWaitOver {*}$slot }
        }
        dict set ListAt $key [tacky::clock seconds]
        dict unset ListRefused $key
        dict unset ListAbsent $key
        if {$jid eq $accountJid} {
            # The +notify of a publish of ours still in flight is that
            # publish, not a list that came after it.
            set sorted [lsort -integer $devices]
            set flying [dict getdef $OwnInFlight $p {}]
            if {$sorted ni $flying} {
                dict incr OwnListSeq $p
                # Another device's list while a retire's is out: ours may be
                # written over it (RetireListed).
                if {[dict getdef $Retire phase ""] eq "write"} { dict set Retire came $p $devices }
            }
        }
        $self SettleProvisional $jid $p $devices
        $self PromptListed $jid $devices
        if {$changed} {
            $self DropUnlistedRefusals $jid $p $devices
            $self CompactDecisions $jid
        }

        if {$jid eq $accountJid} {
            if {$Retired == 2 && $Device in $devices} { $self RetireLook $p }
            if {$Device ni $devices && !$Retired} {
                if {[dict exists $ListHeld $p]} {
                    # ReleaseOwnList publishes it once our bundle is up.
                    dict set ListHeld $p 1
                } else {
                    $self PublishDevicelist $p [linsert $devices end $Device]
                }
            } elseif {$p eq "v2" && !$Retired && !$LabelFixed
                    && [dict getdef [dict getdef [dict getdef $Labels $accountJid {}] $Device {}] label ""]
                        ne [$self OwnLabel]} {
                # Listed, but not under our label (renamed while offline, or a
                # list another client rewrote); a list held goes out with it
                # once released.
                set LabelFixed 1
                if {![dict exists $ListHeld $p]} {
                    $self PublishDevicelist $p $devices
                } elseif {[dict get $ListHeld $p] eq "0"} {
                    dict set ListHeld $p label
                }
            }
            $self WarmBundles $jid $p $devices
            $self PruneIdleOwn $p $devices
            # The host's list of our devices follows ours: a device another
            # of ours added or removed, or one our prune took off, is every
            # send's recipient or no longer one.
            if {$changed} { $self EmitTrustList $jid 1 }
            # Our own devices are recipients of every send: wake parked sends.
            $client bus publish omemo:<SelfReady>
            return
        }
        if {$changed} {
            $client bus publish omemo:<Devicelist> -jid $jid -devices $devices
            $self EmitTrustList $jid 1
        }
        set after [$self ChatState $jid]
        if {$after ne $before} {
            if {[dict get $after enabled] != [dict get $before enabled]} {
                $client emit omemo <Enabled> -jid $jid -value [dict get $after enabled]
            }
            # Told already when EmitTrustList's RefreshChatState saw it.
            if {[dict getdef $ChatShown $jid ""] ne $after} {
                dict set ChatShown $jid $after
                $client emit omemo <ChatState> -jid $jid -state $after
            }
        }
        # Unconditional: a never-seen peer resolving to an empty list is a
        # no-change, and exactly the case where a parked send must be told.
        $client bus publish omemo:<DevicelistResolved> -jid $jid
        $self WarmBundles $jid $p $devices
        $self WakeRoomsOf $jid
    }

    # The list of $jid is in: the devices a key exchange made known before it
    # (Unwrap's provisional ones) that it does not name are forgotten, as
    # long as the user has not decided about them; those it names are
    # devices like any other now.
    method SettleProvisional {jid p devices} {
        if {![dict exists $Provisional $jid]} return
        set gone 0
        dict for {dev q} [dict get $Provisional $jid] {
            if {$q ne $p} continue
            dict unset Provisional $jid $dev
            if {$dev in $devices || [$self trustOf $jid $dev] ni {"" undecided}} continue
            jlog inform "OMEMO $jid/$dev: its $p key exchange came before a $p device list\
                that does not name it; forgotten"
            $self ForgetDevice $jid $dev
            set gone 1
        }
        if {![dict size [dict get $Provisional $jid]]} { dict unset Provisional $jid }
        if {$gone} { $self EmitTrustList $jid 1 }
    }

    # Fetch the bundles of the listed devices we have no session with and
    # have never seen, so the trust list has a fingerprint for a new device
    # before any message; not those the user refused. A peer's device whose
    # key we hold (Known) is not fetched: bundles are not kept across
    # connections, and refetching every contact's known devices at every
    # connect was most of a reconnect's traffic; a send fetches what it needs
    # (Plan's missing_bundles), so its first send to such a device waits a
    # round trip as for a new one. A peer's device on its :2 list is not
    # fetched under 0.3, since :2 is what it gets (a chat set to 0.3 fetches
    # it when it sends); our own are, under both. Our own known devices are
    # only checked to have a bundle still, once a day (CheckOwnBundles),
    # since a profile whose bundle is gone leaves that list (OwnBundleGone).
    #
    # Nothing waits for a warm-up, and the account's catch-up shares the
    # stream with it: on a server that answers one request at a time the
    # some 120 bundles of an account's sixty devices stood between the
    # archive's pages (Prosody, 14 s to the end of a catch-up that takes
    # two). So while the catch-up runs they wait for its end, WARM_HOLD_MS at most
    # (ReleaseWarm). What does need a key meanwhile asks for it by itself:
    # a send (Plan's missing_bundles), a message held for its sender's key
    # (KeyWait), an item one of our devices signed (OwnKeys).
    method WarmBundles {jid p devices} {
        if {[$self WarmHolds]} {
            dict set WarmHeld [list $jid $p] 1
            return
        }
        set own [expr {$jid eq $accountJid}]
        set fetch {}
        set known {}
        foreach dev $devices {
            if {$jid eq $accountJid && $dev == $Device} continue
            if {[$self Session $jid $dev $p] ne ""} continue
            if {$p eq "legacy" && $jid ne $accountJid
                    && $dev in [dict getdef $Lists [list $jid v2] {}]} continue
            if {[$self trustOf $jid $dev] in {untrusted compromised}} continue
            if {!$own && [$self Known $jid $dev $p]} continue
            if {[$self RefusedRecently $jid $dev $p]} continue
            if {$own && [$self Known $jid $dev $p]} {
                lappend known $dev
                continue
            }
            lappend fetch $dev
        }
        if {$own && ![prof $p perDevice]} { set fetch [$self FetchOwnNode $p $fetch] }
        foreach dev $fetch { $self FetchBundle $jid $dev $p }
        if {[llength $known]} { $self CheckOwnBundles $p $known }
    }

    # The account's catch-up is over, or has run WARM_HOLD_MS: the warm-ups
    # it held go, our own devices' first. Our own keys are complete once
    # they are answered (WarmingOwn), which <SelfReady> tells. With the
    # stream down (a drop settles a catch-up too) they wait on for its
    # resume: asked now, they would pass their deadline and count as failed.
    method ReleaseWarm {} {
        tacky::clock after cancel $WarmToken
        set WarmToken ""
        if {!$Connected || (![catch {$client conn state} state] && $state ne "connected")} return
        set WarmDue 1
        set held [dict keys $WarmHeld]
        set WarmHeld {}
        set own [lsearch -all -inline -exact -index 0 $held $accountJid]
        foreach key [concat $own [lsearch -all -inline -not -exact -index 0 $held $accountJid]] {
            lassign $key jid p
            $self WarmBundles $jid $p [dict getdef $Lists $key {}]
        }
        set keys $WarmKeys
        set WarmKeys {}
        dict for {k then} $keys {
            lassign $k jid dev
            if {[dict getdef [$self Row $jid $dev] key ""] ne ""} {
                # Come by itself meanwhile.
                $self OnFetchedKey {} $then $jid $dev "" 1
            } else {
                $self WarmKey $jid $dev $then
            }
        }
        if {[llength $own] && ![$self WarmingOwn]} { $client bus publish omemo:<SelfReady> }
    }

    # The key of $jid's device $dev, which nothing waits for (a Megolm device's
    # OMEMO binding, matrix BindingOf): a warm-up as WarmBundles' are, under
    # one profile, the other only when the first brings none. $then runs
    # once at idle after keys came, however many did. A device the user
    # refused before its key was in is asked for at once: the refusal is its
    # row's, and its Megolm device's, when the key is here.
    method WarmKey {jid dev then} {
        if {[$self WarmHolds] && ![dict exists $PendingTrust [list $jid $dev]]} {
            dict set WarmKeys [list $jid $dev] $then
            return
        }
        set ps [$self ListedProfiles $jid $dev]
        if {![llength $ps]} { set ps $::xmpp::client::omemo::PROFILES }
        $self FetchKey $jid $dev $ps $then
    }

    method FetchKey {jid dev ps then} {
        set rest [lassign $ps p]
        $self FetchBundle $jid $dev $p [mymethod OnFetchedKey $rest $then]
    }

    method OnFetchedKey {rest then jid dev p ok} {
        if {!$ok} {
            if {[llength $rest]} { $self FetchKey $jid $dev $rest $then }
            return
        }
        if {$then eq ""} return
        if {$KeyThenToken eq ""} { set KeyThenToken [tacky::clock after idle [mymethod RunKeyThens]] }
        dict set KeyThens $then 1
    }

    method RunKeyThens {} {
        set KeyThenToken ""
        set thens [dict keys $KeyThens]
        set KeyThens {}
        foreach then $thens { catch {{*}$then} }
    }

    # Whether the warm-ups wait for the account's catch-up now.
    method WarmHolds {} {
        expr {$AccountWalk && !$WarmDue && $::xmpp::client::omemo::WARM_HOLD_MS > 0}
    }

    # Whether keys of our own devices are still to come this connection:
    # their fetches wait for the catch-up, or are out. <SelfReady> says when
    # they are in.
    method WarmingOwn {} {
        expr {[dict exists $BundlesOf $accountJid]
            || [lsearch -exact -index 0 [dict keys $WarmHeld] $accountJid] >= 0}
    }

    # Whether our other $devices, their keys known, still have a bundle under
    # $p, asked with one disco#items instead of a bundle each: our account's
    # nodes name every 0.3 bundle, the :2 bundles node's items every :2 one
    # (XEP-0060 §5.5). Once OWN_BUNDLES_CHECK_S, the time kept as OWN_MODULE
    # bundles_checked {profile -> SECS}. The answer never says a device's
    # bundle is gone: what it does not name has its bundle fetched, and that
    # fetch says (OnFetchedBundle, OwnBundleGone), so a server that lists no
    # nodes or items, or cuts the list, costs what it did before, once a day.
    # The time is kept only once every bundle was seen, so one found gone is
    # looked at again at the next start until it is off the list.
    method CheckOwnBundles {p devices} {
        set now [tacky::clock seconds]
        foreach at [list [dict getdef $OwnChecked $p 0] [dict getdef [$self OwnCheckedAt] $p 0]] {
            if {$at <= $now && $now - $at < $::xmpp::client::omemo::OWN_BUNDLES_CHECK_S} return
        }
        dict set OwnChecked $p $now
        set node [expr {[prof $p perDevice] ? {} : [list -node [bundlesNode $p]]}]
        $client iq request -type get -to $accountJid \
            -payload [j query -ns $::xmpp::client::omemo::NS_DISCO_ITEMS {*}$node] \
            -command [mymethod OnOwnBundlesNamed $Generation $p $devices]
    }

    method OwnCheckedAt {} {
        if {[catch {$self Text $::xmpp::client::omemo::OWN_MODULE bundles_checked} v]
                || [catch {dict size $v}]} { return {} }
        dict filter $v script {p at} { string is wide -strict $at }
    }

    method OnOwnBundlesNamed {gen p devices stanza} {
        if {[$self Stale $gen "our $p bundles' names"]} return
        if {$Keys eq ""} return
        set cond [errorCondition $stanza]
        if {$cond ne "" && ![listErrorIsFinal $stanza]} {
            # No answer to go by: asked again at the next connect.
            jlog debug "OMEMO our $p bundles were not checked: $cond"
            return
        }
        set named {}
        if {$cond eq ""} {
            set prefix [prof $p bundles]
            foreach item [xsearch $stanza query item] {
                if {[prof $p perDevice]} {
                    set node [xsearch $item -get @node]
                    if {![string match $prefix* $node]} continue
                    dict set named [string range $node [string length $prefix] end] 1
                } else {
                    dict set named [xsearch $item -get @name] 1
                }
            }
        }
        set left [lmap d $devices {
            if {[dict exists $named $d] || $d ni [dict getdef $Lists [list $accountJid $p] {}]} continue
            set d
        }]
        if {![llength $left]} {
            $self OwnBundlesSeen $p
            return
        }
        dict set OwnCheckLeft $p $left
        foreach dev $left { $self FetchBundle $accountJid $dev $p [mymethod OwnBundleSeen] }
    }

    # A bundle CheckOwnBundles had to fetch: $ok when it is there.
    method OwnBundleSeen {jid dev p ok} {
        if {!$ok || ![dict exists $OwnCheckLeft $p]} return
        set left [lsearch -all -inline -not -exact [dict get $OwnCheckLeft $p] $dev]
        dict set OwnCheckLeft $p $left
        if {[llength $left]} return
        dict unset OwnCheckLeft $p
        $self OwnBundlesSeen $p
    }

    method OwnBundlesSeen {p} {
        set at [$self OwnCheckedAt]
        dict set at $p [tacky::clock seconds]
        catch {$self PutText $::xmpp::client::omemo::OWN_MODULE bundles_checked $at}
    }

    # A bundle refused (TakeBundle), kept so the next connects do not fetch
    # it again. A send to the device still fetches it (Plan, RefetchForSend).
    method KeepRefusal {jid dev p reason} {
        set k [list $jid $dev $p]
        if {[dict exists $RefusedKept $k]
                && [dict get $RefusedKept $k reason] eq $reason} return
        set v [dict create reason $reason at [tacky::clock seconds]]
        dict set RefusedKept $k $v
        dict set RefusedOf $jid $k 1
        $self PutText $::xmpp::client::omemo::MODULE refused/$p/$jid/$dev $v
    }

    method DropRefusal {jid dev p} {
        set k [list $jid $dev $p]
        if {![dict exists $RefusedKept $k]} return
        dict unset RefusedKept $k
        if {[dict exists $RefusedOf $jid $k]} {
            dict unset RefusedOf $jid $k
            if {![dict size [dict get $RefusedOf $jid]]} { dict unset RefusedOf $jid }
        }
        $self DeleteRows $::xmpp::client::omemo::MODULE [list refused/$p/$jid/$dev]
    }

    method RefusedRecently {jid dev p} {
        set k [list $jid $dev $p]
        if {![dict exists $RefusedKept $k]} { return 0 }
        expr {[tacky::clock seconds] - [dict get $RefusedKept $k at]
            < $::xmpp::client::omemo::REFUSED_RECHECK_S}
    }

    # The refusals kept for devices no longer on $jid's $p list go: a device
    # that comes back is fetched as a new one.
    method DropUnlistedRefusals {jid p devices} {
        foreach k [dict keys [dict getdef $RefusedOf $jid {}]] {
            lassign $k kj kd kp
            if {$kp eq $p && $kd ni $devices} { $self DropRefusal $kj $kd $kp }
        }
    }

    # Whether $jid's device $dev needs no warm-up under $p: its key pinned,
    # and shown to speak $p (a bundle verified or a message decrypted under
    # it: its row's proven), under :2 with the key OMEMO 2 gave (key_v2,
    # which its label is checked under). A device known under 0.3 alone that
    # lists itself under :2 is fetched once under :2.
    method Known {jid dev p} {
        set row [$self Row $jid $dev]
        if {$row eq "" || [dict get $row key] eq ""} { return 0 }
        if {$p ni [dict get $row proven]} { return 0 }
        expr {$p ne "v2" || [dict getdef $row key_v2 ""] ne ""}
    }

    # Take this device off our published lists, for a session whose identity
    # dies with it (a transient front end, a test rig): left behind, every
    # peer would fetch a bundle for it and encrypt to it for good. The bundles
    # stay: an unlisted bundle costs a peer nothing. Retired, the device stays
    # off until the next <Ready>: a held list goes out without it
    # (ReleaseOwnList) and our list's +notify does not put it back
    # (ApplyDevicelist).
    method retireDevice {} {
        if {$Keys eq "" || $accountJid eq "" || $Retired} return
        set Retired 1
        set own $Device
        foreach p $::xmpp::client::omemo::PROFILES {
            set key [list $accountJid $p]
            if {![dict exists $Lists $key]} continue
            set devices [lsearch -all -inline -not -exact [dict get $Lists $key] $own]
            if {$devices eq [dict get $Lists $key]} continue
            $self PublishDevicelist $p $devices
        }
    }

    method PublishDevicelist {p devices} {
        # What a wipe in flight takes off stays off, whatever list this was
        # built from, and so does this device once retired.
        set devices [lmap d $devices {
            if {$d in [dict getdef $Wiped $p {}] || ($Retired && $d == $Device)} continue
            set d
        }]
        set labels [expr {[prof $p labels] ? [$self ListLabels $devices] : {}}]
        set item [deviceListToNode $p $devices $labels]
        dict lappend OwnInFlight $p [lsort -integer $devices]
        $self Publish [devicesNode $p] current $item 0 \
            [mymethod OnDevicelistPublished $p $devices $labels [dict getdef $OwnListSeq $p 0]]
    }

    # The labels our :2 list goes out with: every other device's as published,
    # and ours, signed with our identity key (XEP-0384: Sig(IK, label)) when
    # we have one and are on the list.
    method ListLabels {devices} {
        set labels [dict filter [dict getdef $Labels $accountJid {}] script {dev entry} {
            expr {$dev in $devices}
        }]
        dict unset labels $Device
        set mine [$self OwnLabel]
        # The ratchet refuses to sign 32 bytes, or 33 beginning 0x05 (what
        # looks like a key): such a label goes out unnamed.
        if {$Keys ne "" && $mine ne "" && $Device in $devices
                && ![catch {tacky::omemo::ratchet store sign $Keys \
                    [encoding convertto utf-8 $mine] -profile v2} sig]} {
            dict set labels $Device [dict create label $mine labelsig [binary encode base64 $sig]]
        }
        return $labels
    }

    # This device's label: the user's (omemo.device_label), else the client's
    # name; at most 53 code points, as XEP-0384 recommends.
    method OwnLabel {} {
        set label [$self Setting omemo.device_label]
        if {$label eq ""} { catch {set label [$client cget -client-name]} }
        return [string range $label 0 52]
    }

    # set_device_label -label L: "" goes back to the client's name. Our :2
    # list is republished with it once read this connection.
    tackymethod set_device_label {args} {
        set label [string range [dict getdef $args -label ""] 0 52]
        $client setting set -key omemo.device_label -value $label
        if {$Keys eq "" || $accountJid eq "" || $Retired} return
        set key [list $accountJid v2]
        if {![dict exists $Lists $key]} return
        set devices [dict get $Lists $key]
        if {$Device ni $devices} { lappend devices $Device }
        $self PublishDevicelist v2 $devices
        return
    }

    # device_label -jid J -device D: ours is OwnLabel; another's is its :2
    # list's, verified (DeviceLabel).
    tackymethod device_label {args} {
        set jid [dict get $args -jid]
        set device [dict get $args -device]
        if {$Keys ne "" && $jid eq $accountJid && $device == $Device} {
            return [$self OwnLabel]
        }
        return [$self DeviceLabel $jid $device]
    }

    # The label $jid's :2 list gives $dev when its labelsig verifies under the
    # key OMEMO 2 gave for the device (key_v2), "" otherwise.
    method DeviceLabel {jid dev} {
        if {$Keys eq ""} { return "" }
        set entry [dict getdef [dict getdef $Labels $jid {}] $dev {}]
        set ik [dict getdef [$self Row $jid $dev] key_v2 ""]
        if {$entry eq "" || $ik eq "" || [dict get $entry labelsig] eq ""} { return "" }
        set label [dict get $entry label]
        if {[catch {
            set sig [binary decode base64 -strict [dict get $entry labelsig]]
            tacky::omemo::ratchet verify [binary decode hex $ik] \
                [encoding convertto utf-8 $label] $sig -profile v2
        } ok] || !$ok} {
            return ""
        }
        return $label
    }

    # A publish of our $p list answered. Recorded only on the ack, so a
    # publish that failed is made again at the next +notify or connect; and
    # only when no other list of ours came since it went out ($seq,
    # OwnListSeq): one another device of ours published meanwhile (a new
    # install adding itself) may be newer than ours on the server, or older
    # and overwritten by ours, and which it is the ack does not say, so the
    # list is read again. Writing what we sent over it would leave a
    # device whose publish crossed a new install's with a list without
    # that install until its next fresh connect, with no key for it in
    # anything it sent.
    method OnDevicelistPublished {p devices labels seq stanza} {
        set sorted [lsort -integer $devices]
        set flying [dict getdef $OwnInFlight $p {}]
        set at [lsearch -exact $flying $sorted]
        if {$at >= 0} { dict set OwnInFlight $p [lreplace $flying $at $at] }
        # From before a retire, with this device on: the retire waits for it.
        if {$Device in $devices && [dict getdef $Retire phase ""] eq "write"} {
            if {![dict exists $Retire look $p]} { dict set Retire look $p {} }
            $self RetireCheck
        }
        if {[xsearch $stanza -get @type] ne "error"} {
            if {[dict getdef $OwnListSeq $p 0] != $seq} {
                jlog debug "OMEMO own $p device list changed while our publish was out;\
                    reading it again"
                $self FetchDevicelist $accountJid $p
                return
            }
            dict set Lists [list $accountJid $p] $devices
            if {[prof $p labels]} { dict set Labels $accountJid $labels }
            return
        }
        jlog warn "OMEMO $p device list publish rejected\
            ([xsearch $stanza error -get @type]: [xsearch $stanza error * -gather tag])"
    }

    # =====================================================================
    # Publishing, and opening a node
    # =====================================================================

    # Publish $item under $node with an open access model, so peers not
    # subscribed to our presence can read our keys, through pubsub
    # publishItem: a node that refuses the options (one made otherwise, or
    # MongooseIM's, which refuses them on every node that exists) is
    # configured to them and published again, and goes out without options
    # when the server will not have them. $maxItems asks for max_items=max,
    # which :2's one bundles node needs.
    method Publish {node itemId item maxItems onDone} {
        set fields {pubsub#access_model open}
        if {$maxItems} { lappend fields pubsub#max_items max }
        $client pubsub publishItem $node [j item -id $itemId { j #as-is $item }] $fields \
            [mymethod OnPublished $Generation $onDone $node]
    }

    # A publish's ack, to $onDone unless the connection it belongs to is gone.
    method OnPublished {gen onDone node stanza} {
        if {[$self Stale $gen "publish of $node"]} return
        {*}$onDone $stanza
    }

    # =====================================================================
    # Bundles
    # =====================================================================

    # Our bundle: fetched first and published only when the server's differs,
    # so a reconnect is not a write. With $holdList our list under $p waits
    # for it (ListHeld).
    method PublishBundle {p {holdList 0}} {
        if {$Keys eq "" || $Retired == 2} return
        if {$holdList} { dict set ListHeld $p [dict getdef $ListHeld $p 0] }
        $self PepGet $accountJid [bundleQuery $p $Device] \
            [mymethod AfterFetchOwnBundle $Generation $p $holdList]
    }

    method AfterFetchOwnBundle {gen p holdList stanza} {
        if {[$self Stale $gen "own $p bundle"]} return
        if {$Keys eq ""} return
        # Retired since: nothing goes up again.
        if {$Retired == 2} {
            if {$holdList} { $self ReleaseOwnList $p }
            return
        }
        # The spent pre-keys the bundle built now leaves out (SpentPublished
        # once it is up); one spent after this is still on it.
        if {$SpentNoteToken ne ""} {
            tacky::clock after cancel $SpentNoteToken
            $self NoteSpent
        }
        set gone [dict keys [dict filter $Unpub script {id left} { expr {$p in $left} }]]
        set local [$self OwnBundle $p]
        if {[xsearch $stanza -get @type] eq "error"} {
            # No node yet: publish to create it. Anything else: leave it to
            # the next connect or pre-key use.
            if {![llength [xsearch $stanza error item-not-found]]} {
                jlog debug "OMEMO $p own bundle fetch failed\
                    ([xsearch $stanza error * -gather tag]); not publishing"
                if {$holdList} { $self ReleaseOwnList $p }
                return
            }
            $self DoPublishBundle $p $local $holdList $gone
            return
        }
        set server [$self FindBundle $stanza $p $Device]
        if {$server ne "" && ![catch {bundleFromNode $server $p} published]
            && [sameBundle $published $local]} {
            $self SpentPublished $p $gone
            if {$holdList} { $self ReleaseOwnList $p }
            return
        }
        $self DoPublishBundle $p $local $holdList $gone
    }

    # Our bundle as bundleFromNode reads one: the ratchet's keys, each in
    # its wire form (keyPrefix), the identity in the profile's own (Ed25519
    # under :2) and the signature the profile's.
    method OwnBundle {p} {
        set popt [popt $p]
        set b [tacky::omemo::ratchet store bundle $Keys {*}$popt]
        set spk [dict get $b signed_prekey]
        set t [prof $p keyPrefix]
        dict create profile $p \
            identity_key      $t[tacky::omemo::ratchet store identity $Keys {*}$popt] \
            signed_pre_key    $t[dict get $spk key] \
            signed_pre_key_id [dict get $spk id] \
            signature         [dict get $spk signature] \
            prekeys           [lmap k [dict get $b prekeys] {
                dict create id [dict get $k id] key $t[dict get $k key]
            }]
    }

    # $gone: the spent pre-keys $bundle leaves out (AfterFetchOwnBundle).
    method DoPublishBundle {p bundle {holdList 0} {gone {}}} {
        set perDevice [prof $p perDevice]
        $self Publish [bundlesNode $p $Device] [expr {$perDevice ? "current" : $Device}] \
            [bundleToNode $bundle] [expr {!$perDevice}] \
            [mymethod OnBundlePublished $p $holdList $gone]
    }

    method OnBundlePublished {p holdList gone stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            # The server keeps the bundle before, and what it offers stays
            # held until a later one is up.
            jlog warn "OMEMO $p bundle publish rejected\
                ([xsearch $stanza error -get @type]: [xsearch $stanza error * -gather tag])"
        } elseif {$Keys eq ""} {
            return
        } else {
            $self SpentPublished $p $gone
            # Retired while it was going out: it may have landed after the
            # bundle was removed.
            if {$Retired == 2 && $Device ni [dict getdef $Lists [list $accountJid $p] {}]} {
                $client iq request -type set -payload [$self OwnBundleRemoval $p]
            }
        }
        # Refused: the list goes out all the same rather than leave this
        # device off it.
        if {$holdList} { $self ReleaseOwnList $p }
    }

    # Our bundle under $p is up (or will not be). Once every held profile's
    # is, each list held goes out if one waits, built from the list as it
    # stands now, less this connection's prunes, with this device on it
    # unless retired.
    method ReleaseOwnList {p} {
        if {![dict exists $ListHeld $p]} return
        if {$p ni $BundlesUp} { lappend BundlesUp $p }
        foreach q [dict keys $ListHeld] {
            if {$q ni $BundlesUp} return
        }
        set held $ListHeld
        set ListHeld {}
        set BundlesUp {}
        set woken 0
        dict for {q waiting} $held {
            if {$waiting eq "0" || $Keys eq ""} continue
            set devices [dict getdef $Lists [list $accountJid $q] {}]
            set pruned [dict getdef $OwnPruned $q {}]
            set out [lmap d $devices { if {$d in $pruned} continue; set d }]
            if {!$Retired && $Device ni $out} { lappend out $Device }
            if {$out ne $devices || $waiting eq "label"} { $self PublishDevicelist $q $out }
            if {$waiting eq "1"} { set woken 1 }
        }
        # The sends RequireOwnListed held go out behind the lists' publishes
        # on the stream, so the server has us listed before a peer reads them.
        if {$woken} { $client bus publish omemo:<SelfReady> }
    }

    # A key exchange spent one of our pre-keys: our bundles go up again,
    # at once after a quiet REPUBLISH_MIN_MS, else once that long after the
    # last time (REPUBLISH_URGENT_MS while REPUBLISH_URGENT_SPENT or more
    # were spent since), one republish for all spent meanwhile. What a
    # bundle still offers is held until then (SpentPublished).
    method SchedulePublishBundle {} {
        incr SpentSince
        set now [tacky::clock milliseconds]
        set gap [expr {$SpentSince >= $::xmpp::client::omemo::REPUBLISH_URGENT_SPENT
            ? $::xmpp::client::omemo::REPUBLISH_URGENT_MS : $::xmpp::client::omemo::REPUBLISH_MIN_MS}]
        set at [expr {$LastRefill == 0 ? $now : max($now, $LastRefill + $gap)}]
        if {$RepublishToken ne ""} {
            if {$at >= $RepublishAt} return
            tacky::clock after cancel $RepublishToken
        }
        set RepublishAt $at
        if {$at <= $now} {
            set RepublishToken [tacky::clock after idle [mymethod FlushPublishBundle]]
        } else {
            jlog debug "OMEMO $SpentSince pre-key(s) spent since our bundles went up; again in [expr {($at - $now) / 1000}] s"
            set RepublishToken [tacky::clock after [expr {$at - $now}] [mymethod FlushPublishBundle]]
        }
    }

    method FlushPublishBundle {} {
        set RepublishToken ""
        set RepublishAt 0
        set LastRefill [tacky::clock milliseconds]
        set SpentSince 0
        foreach p $::xmpp::client::omemo::PROFILES { $self PublishBundle $p }
    }

    # Fetch a device's bundle and take it (SetBundle), one request for
    # concurrent askers; each $cb runs as
    #   {*}$cb $jid $device $profile $ok
    # $ok 0 when the device cannot be used this connection. At most
    # MAX_BUNDLE_FETCHES are on the wire. A queued fetch holds a send as one
    # on the wire does (ResolvedBundleFetch); $urgent puts it at the head,
    # since a send waits on it.
    method FetchBundle {jid dev p {cb ""} {urgent 0}} {
        set key [list $jid $dev $p]
        if {[dict exists $BundleWaiters $key]} {
            dict lappend BundleWaiters $key $cb
            # Queued (not on the wire yet): an urgent ask moves it to the front.
            if {$urgent && ([dict exists $BundleQueue $key] || [dict exists $BundleUrgentAt $key])} {
                $self QueueBundle $key 1
            }
            return
        }
        dict set BundleWaiters $key [list $cb]
        dict incr BundlesOf $jid
        $self QueueBundle $key $urgent
        $self PumpBundleFetches
    }

    # The :2 bundles of our own $devices, asked for with one request: they
    # are the items of one node, of which the newest are taken, twice as many
    # as our list names (a device retired leaves its bundle there). A device
    # the answer leaves out, or all when there is no answer to go by, is
    # fetched by itself (FetchBundle's queue), whose answer alone says a
    # bundle is gone. Returns the devices left to fetch one by one from the
    # start: all of them, when too few to be worth it.
    method FetchOwnNode {p devices} {
        set asked {}
        foreach dev $devices {
            if {![dict exists $BundleWaiters [list $accountJid $dev $p]]} { lappend asked $dev }
        }
        if {[llength $asked] < $::xmpp::client::omemo::OWN_NODE_MIN} { return $devices }
        # Askers from here on wait for this answer.
        foreach dev $asked {
            dict set BundleWaiters [list $accountJid $dev $p] [list ""]
            dict incr BundlesOf $accountJid
        }
        set n [expr {min(2 * [llength [dict getdef $Lists [list $accountJid $p] $devices]],
            $::xmpp::client::omemo::OWN_NODE_MAX)}]
        set serial [incr NodeSerial]
        dict set NodeFetches $serial [tacky::clock after $::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS \
            [mymethod OnOwnNode $Generation $serial $p $asked ""]]
        $self PepGet $accountJid [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
            j items -node [bundlesNode $p] -max_items $n
        }] [mymethod OnOwnNode $Generation $serial $p $asked]
        return {}
    }

    # $stanza "" when the deadline came first.
    method OnOwnNode {gen serial p devices stanza} {
        if {![dict exists $NodeFetches $serial] || [$self Stale $gen "our $p bundles"]} return
        tacky::clock after cancel [dict get $NodeFetches $serial]
        dict unset NodeFetches $serial
        if {$Keys eq ""} return
        set left {}
        # One trust list for them all, not one of all devices per bundle.
        set OwnListHold 1
        foreach dev $devices {
            if {$stanza ne "" && [$self FindBundle $stanza $p $dev] ne ""} {
                # One that raises must keep neither the others from being
                # taken nor our trust list from being told ever after.
                if {[catch {$self OnFetchedBundle $gen $accountJid $dev $p $stanza} err]} {
                    jlog error "OMEMO bundle fetch $accountJid/$dev ($p): $err"
                }
            } else {
                lappend left $dev
            }
        }
        set told [expr {$OwnListHold == 2}]
        set OwnListHold 0
        if {$told} { $self EmitTrustList $accountJid 1 }
        foreach dev $left { $self QueueBundle [list $accountJid $dev $p] 0 }
        $self PumpBundleFetches
    }

    # {*}$cmd once the keys of those of our own $devices that have none here
    # are in, or could not be had: at once when there is nothing to ask for.
    # For what one of them signed (the sync store's items), at a sign-in the
    # keys of all the others wait behind (WarmBundles).
    method OwnKeys {devices cmd} {
        set ask {}
        if {$Keys ne "" && $accountJid ne ""} {
            foreach dev [lsort -unique $devices] {
                if {$dev eq "" || $dev == $Device || [dict getdef [$self Row $accountJid $dev] key ""] ne ""} continue
                foreach p $::xmpp::client::omemo::PROFILES {
                    if {$dev ni [dict getdef $Lists [list $accountJid $p] {}]
                            || [dict getdef $Bundles [list $accountJid $dev $p] failed 0]
                            || [$self RefusedRecently $accountJid $dev $p]} continue
                    lappend ask $dev $p
                    break
                }
            }
        }
        if {![llength $ask]} {
            {*}$cmd
            return
        }
        set serial [incr KeyAskSerial]
        dict set KeyAsks $serial [dict create left [expr {[llength $ask] / 2}] cmd $cmd]
        foreach {dev p} $ask {
            $self FetchBundle $accountJid $dev $p [mymethod OwnKeyIn $serial] 1
        }
    }

    method OwnKeyIn {serial jid dev p ok} {
        if {![dict exists $KeyAsks $serial]} return
        dict with KeyAsks $serial { incr left -1 }
        if {$left > 0} return
        dict unset KeyAsks $serial
        {*}$cmd
    }

    # $key into the bundle queue: at its front when $urgent, else at its end.
    method QueueBundle {key urgent} {
        if {$urgent} {
            dict unset BundleQueue $key
            set seq [incr BundleSeq]
            dict set BundleUrgentAt $key $seq
            lappend BundleUrgent [list $key $seq]
            # The stale entries go once they outnumber the live ones, so
            # asks again cannot grow the stack.
            if {[llength $BundleUrgent] > 2 * [dict size $BundleUrgentAt]} {
                set BundleUrgent [lmap e $BundleUrgent {
                    if {[dict getdef $BundleUrgentAt [lindex $e 0] ""] ne [lindex $e 1]} continue
                    set e
                }]
            }
        } else {
            dict set BundleQueue $key 1
        }
    }

    # $key out of the bundle queue, wherever it is (a stale stack entry stays
    # behind for the pop to skip).
    method UnqueueBundle {key} {
        dict unset BundleQueue $key
        dict unset BundleUrgentAt $key
    }

    # The front of the bundle queue, taken off it; "" when it is empty.
    method PopBundle {} {
        while {[llength $BundleUrgent]} {
            lassign [lpop BundleUrgent] key seq
            if {[dict getdef $BundleUrgentAt $key ""] eq $seq} {
                dict unset BundleUrgentAt $key
                return $key
            }
        }
        # The first key, read without holding the dict (an unset under its
        # `dict for` would copy it).
        set key ""
        dict for {k -} $BundleQueue { set key $k; break }
        if {$key ne ""} { dict unset BundleQueue $key }
        return $key
    }

    # Send queued fetches while there is room; one is on the wire while its
    # deadline runs.
    method PumpBundleFetches {} {
        while {[dict size $BundleTimers] < $::xmpp::client::omemo::MAX_BUNDLE_FETCHES} {
            set key [$self PopBundle]
            if {$key eq ""} break
            $self SendBundleFetch {*}$key
        }
    }

    method SendBundleFetch {jid dev p} {
        set key [list $jid $dev $p]
        dict set BundleTimers $key [tacky::clock after $::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS \
            [mymethod OnBundleFetchTimeout $jid $dev $p]]
        $self PepGet $jid [bundleQuery $p $dev] [mymethod OnFetchedBundle $Generation $jid $dev $p]
    }

    # A key's waiters, taken with its deadline, and the next queued fetch sent
    # in its place; empty when the deadline answered them already.
    method TakeBundleWaiters {key} {
        if {[dict exists $BundleTimers $key]} {
            tacky::clock after cancel [dict get $BundleTimers $key]
            dict unset BundleTimers $key
        }
        $self UnqueueBundle $key
        $self PumpBundleFetches
        if {![dict exists $BundleWaiters $key]} { return [list] }
        set waiters [dict get $BundleWaiters $key]
        dict unset BundleWaiters $key
        set jid [lindex $key 0]
        dict incr BundlesOf $jid -1
        if {[dict get $BundlesOf $jid] <= 0} { dict unset BundlesOf $jid }
        return $waiters
    }

    # A device left pending holds every send to the chat: give up well inside
    # the IQ layer's own timeout.
    method OnBundleFetchTimeout {jid dev p} {
        set waiters [$self TakeBundleWaiters [list $jid $dev $p]]
        if {[$self KeepStaleBundle $jid $dev $p]} {
            jlog debug "OMEMO bundle fetch $jid/$dev ($p): timed out, the bundle fetched before kept"
            notify $waiters $jid $dev $p 1
            $self ResolvedBundleFetch $jid
            return
        }
        jlog debug "OMEMO bundle fetch $jid/$dev ($p): timed out, giving up"
        dict set Bundles [list $jid $dev $p] failed 1
        incr Facts
        if {$jid ne $accountJid} { $self PeerBundleUnavailable $jid $dev $p 0 }
        notify $waiters $jid $dev $p 0
        $self ResolvedBundleFetch $jid
    }

    method OnFetchedBundle {gen jid dev p stanza} {
        # Before the waiters are taken: a stale reply must not answer the
        # new connection's fetch of the same key, which keeps its timer and
        # its waiters for its own reply.
        if {[$self Stale $gen "bundle fetch $jid/$dev ($p)"]} return
        set waiters [$self TakeBundleWaiters [list $jid $dev $p]]
        if {$Keys eq ""} return
        # ok: taken; refused: a bundle, not taken; gone: the server says
        # there is none; failed: no answer to go by (a timeout, forbidden).
        if {[xsearch $stanza -get @type] eq "error"} {
            jlog debug "OMEMO bundle fetch $jid/$dev ($p): error\
                ([xsearch $stanza error * -gather tag])"
            set outcome [expr {[llength [xsearch $stanza error item-not-found]] ? "gone" : "failed"}]
        } else {
            set bnode [$self FindBundle $stanza $p $dev]
            if {$bnode eq ""} {
                jlog debug "OMEMO bundle fetch $jid/$dev ($p): no bundle in reply"
                set outcome gone
            } else {
                set outcome [expr {[$self TakeBundle $jid $dev $p $bnode] ? "ok" : "refused"}]
            }
        }
        # No answer to go by, where a bundle fetched before is at hand (a
        # stale one fetched again: BundleStale): that one is kept, as it
        # was before it went stale. A bundle refused or gone is not.
        if {$outcome eq "failed" && [$self KeepStaleBundle $jid $dev $p]} { set outcome ok }
        set ok [expr {$outcome eq "ok"}]
        if {!$ok} { dict set Bundles [list $jid $dev $p] failed 1 }
        incr Facts
        if {$jid ne $accountJid} {
            switch -- $outcome {
                ok      { $self PeerBundleHad $jid $dev $p }
                refused {
                    # Fetching it again changes nothing.
                    dict unset SendRefetch [list $jid $dev $p]
                }
                default { $self PeerBundleUnavailable $jid $dev $p [expr {$outcome eq "gone"}] }
            }
        } elseif {$outcome eq "gone"} {
            $self OwnBundleGone $dev $p
        } else {
            # Anything but the server's word that it is not there starts over.
            if {$ok} { $self RetryDone OwnNew [list $dev $p] }
            $self OwnGoneDone [list $dev $p]
        }
        notify $waiters $jid $dev $p $ok
        $self ResolvedBundleFetch $jid
    }

    # Whether the bundle in $slot ({jid device profile}) was fetched longer
    # ago than BUNDLE_MAX_AGE_MS, so a session is not started from it before
    # it is fetched again (Plan, Rekey).
    method BundleStale {slot} {
        expr {[tacky::clock milliseconds] - [dict getdef $Bundles $slot at 0]
            > $::xmpp::client::omemo::BUNDLE_MAX_AGE_MS}
    }

    # A stale bundle's fetch again that had no answer to go by: the bundle
    # fetched before is kept, fresh for another BUNDLE_MAX_AGE_MS, so the
    # device is written to from it as it was before it went stale rather
    # than left out of the send (1); 0 when there is none to keep.
    method KeepStaleBundle {jid dev p} {
        set slot [list $jid $dev $p]
        if {[dict getdef $Bundles $slot bundle ""] eq ""
                || [dict getdef $Bundles $slot failed 0]} { return 0 }
        dict set Bundles $slot at [tacky::clock milliseconds]
        return 1
    }

    # A fetched <bundle/> read and taken (SetBundle): 1, or 0 when it was
    # refused, which is warned about once per device and reason a run.
    method TakeBundle {jid dev p bnode} {
        set k [list $jid $dev $p]
        set before [$self Fingerprint $jid $dev]
        set rowBefore [$self Row $jid $dev]
        if {[catch {
            set parsed [bundleFromNode $bnode $p skipped]
            if {[llength $skipped]} {
                # A client numbering its pre-keys from 0 publishes id 0 at
                # every fetch.
                $self WarnOnce SkippedPrekeys $k $skipped "OMEMO bundle fetch $jid/$dev ($p):\
                    ignoring [llength $skipped] pre-key(s) with an unusable id\
                    ([join $skipped {, }]); [llength [dict get $parsed prekeys]] left"
            }
            $self SetBundle $jid $dev $parsed
        } err opts]} {
            set ec [dict get $opts -errorcode]
            if {$ec eq {TACKY_OMEMO UNTRUSTED}} {
                jlog warn "OMEMO $jid/$dev: its bundle carries another identity key\
                    than the one pinned; refused"
                if {[$self Row $jid $dev] ne $rowBefore} { $self OnIdentityChanged $jid $dev }
            } elseif {[lrange $ec 0 1] eq {TACKY_OMEMO EMPTY_BUNDLE}} {
                # A bundle its device never filled in: nothing to fix here.
                jlog inform "OMEMO bundle fetch $jid/$dev ($p): $err;\
                    skipping the device"
                $self KeepRefusal $jid $dev $p $err
            } else {
                $self WarnOnce RefusedBundles $k $err "OMEMO bundle fetch $jid/$dev ($p): $err"
                # Public key material, and what a refusal is diagnosed by.
                jlog debug "OMEMO bundle fetch $jid/$dev ($p): refused $bnode"
                $self KeepRefusal $jid $dev $p $err
            }
            return 0
        }
        dict unset RefusedBundles $k
        $self DropRefusal $jid $dev $p
        # A device seen for the first time got a trust row.
        if {[$self Fingerprint $jid $dev] ne $before} {
            if {$OwnListHold && $jid eq $accountJid} {
                set OwnListHold 2
            } elseif {$jid eq $accountJid} {
                $self EmitTrustList $jid 1
            } else {
                dict set JidsDirty $jid 1
                $self FlushSoon
            }
        }
        jlog debug "OMEMO bundle fetch $jid/$dev ($p): ok"
        return 1
    }

    # $message at warning level when $value is new for $key in the dict
    # $var, which then keeps it; at debug level, marked again, when not.
    method WarnOnce {var key value message} {
        upvar 0 $var seen
        if {[dict getdef $seen $key ""] ne $value} {
            jlog warn $message
            dict set seen $key $value
        } else {
            jlog debug "$message (again)"
        }
    }

    # A peer's device whose bundle could not be had is left out of sends
    # (Plan) until one is taken. One the server said is not there is asked for
    # again a few times, and any of them once more by a send that reaches no
    # one (RefetchForSend), since a device may only not have published yet.
    method PeerBundleUnavailable {jid dev p gone} {
        set key [list $jid $dev $p]
        dict set BundleUnavailable $key [dict exists $SendRefetch $key]
        dict unset SendRefetch $key
        if {!$gone} return
        $self Retry PeerGone $key $::xmpp::client::omemo::PEER_BUNDLE_RECHECK_MS \
            $::xmpp::client::omemo::PEER_BUNDLE_RECHECKS "" [mymethod RecheckPeerBundle $jid $dev $p]
    }

    method PeerBundleHad {jid dev p} {
        set key [list $jid $dev $p]
        dict unset BundleUnavailable $key
        dict unset SendRefetch $key
        $self RetryDone PeerGone $key
    }

    method RecheckPeerBundle {jid dev p} {
        if {![$self RetryFired PeerGone [list $jid $dev $p]]} return
        # Off the list since: nobody wants it.
        if {$dev ni [dict getdef $Lists [list $jid $p] {}]} return
        $self FetchBundle $jid $dev $p
    }

    # A send to $chatJid under $ps reached no one: its listed devices whose
    # bundle could not be had are fetched again (once per failure that was not
    # a send's own fetch), and one being fetched is waited for. Whether the
    # send should wait (TACKY_OMEMO_NOT_READY) rather than fail.
    method RefetchForSend {chatJid ps} {
        set wait 0
        foreach p $ps {
            foreach dev [dict getdef $Lists [list $chatJid $p] {}] {
                set key [list $chatJid $dev $p]
                if {[dict exists $BundleWaiters $key]} {
                    set wait 1
                } elseif {[dict exists $BundleUnavailable $key]
                        && ![dict get $BundleUnavailable $key]} {
                    jlog debug "OMEMO $chatJid/$dev ($p): no bundle yet; a send asks again"
                    dict set SendRefetch $key 1
                    $self FetchBundle $chatJid $dev $p {} 1
                    set wait 1
                }
            }
        }
        return $wait
    }

    # Another device of ours has no bundle under $p (item-not-found, or the :2
    # node without its item): no one can encrypt to it, yet every peer fetches
    # its bundle at every first message. It is taken off our $p list, on the
    # server's word alone (never a failed fetch or a bundle that did not
    # verify), only when a second fetch STALE_OWN_RECHECK_MS later says the
    # same (it may only just have listed itself), and only from that profile.
    # A device still in use puts itself back at its next connect. A
    # reinstalled app's old device, whose bundle stays, is PruneIdleOwn's.
    method OwnBundleGone {dev p} {
        if {$dev == $Device} return
        set key [list $dev $p]
        # Asked again sooner first: until its bundle is in, it has no key for
        # anyone to trust.
        $self Retry OwnNew $key $::xmpp::client::omemo::NEW_OWN_RECHECK_MS \
            $::xmpp::client::omemo::NEW_OWN_RECHECKS "" [mymethod RecheckNewOwn $dev $p]
        if {![dict exists $OwnGone $key]} {
            dict set OwnGone $key [tacky::clock after $::xmpp::client::omemo::STALE_OWN_RECHECK_MS \
                [mymethod RecheckOwnBundle $dev $p]]
            return
        }
        # The recheck has not gone out yet.
        if {[dict get $OwnGone $key] ne ""} return
        dict unset OwnGone $key
        $self PruneOwnDevice $dev $p
    }

    method RecheckNewOwn {dev p} {
        if {![$self RetryFired OwnNew [list $dev $p]]} return
        if {$dev ni [dict getdef $Lists [list $accountJid $p] {}]} return
        $self FetchBundle $accountJid $dev $p
    }

    method RecheckOwnBundle {dev p} {
        set key [list $dev $p]
        if {![dict exists $OwnGone $key]} return
        dict set OwnGone $key ""
        $self FetchBundle $accountJid $dev $p
    }

    # Take $dev off our $p list. The prunes of a burst go out as one publish,
    # and later ones this connection leave the earlier out too, so one not
    # acknowledged yet is not put back.
    method PruneOwnDevice {dev p {why ""}} {
        if {![dict exists $Lists [list $accountJid $p]]} return
        if {$dev ni [dict get $Lists [list $accountJid $p]]} return
        if {$why eq ""} { set why "has no $p bundle" }
        jlog inform "OMEMO our device $dev $why; taking it off our $p device list"
        dict lappend OwnPruned $p $dev
        if {$OwnPruneToken eq ""} {
            set OwnPruneToken [tacky::clock after idle [mymethod FlushOwnPrunes]]
        }
    }

    # The list a prune goes out on is read from the server first: one built
    # from the list as this connection last heard it would put back what
    # that missed, and take a device added since (a new install) off with
    # the pruned one.
    method FlushOwnPrunes {} {
        set OwnPruneToken ""
        if {$Keys eq ""} return
        dict for {p pruned} $OwnPruned {
            set key [list $accountJid $p]
            if {![dict exists $Lists $key]} continue
            # Our bundle under $p is still going out: ReleaseOwnList
            # publishes.
            if {[dict exists $ListHeld $p]} {
                dict set ListHeld $p 1
                continue
            }
            if {![llength [lmap d [dict get $Lists $key] { if {$d ni $pruned} continue; set d }]]} continue
            $self FetchDevicelist $accountJid $p [mymethod PublishPrunes]
        }
    }

    # Our $p list as just read ($known), less this connection's prunes; a
    # list that cannot be read is left as it is.
    method PublishPrunes {jid p devices known {final 0}} {
        if {!$known || $Keys eq ""} return
        set key [list $accountJid $p]
        if {![dict exists $Lists $key]} return
        if {[dict exists $ListHeld $p]} {
            dict set ListHeld $p 1
            return
        }
        set pruned [dict getdef $OwnPruned $p {}]
        set out [lmap d [dict get $Lists $key] {
            if {$d in $pruned} continue
            set d
        }]
        if {$out eq [dict get $Lists $key]} return
        # Our republish with this device may still be in flight.
        if {$Device ni $out && !$Retired} { lappend out $Device }
        $self PublishDevicelist $p $out
    }

    # Our other device $dev was just written a key under $p, as a key
    # exchange ($kex 1) or in a session it has answered ($kex 0): when an
    # exchange was first seen open is kept (OwnKexOpen) until one is answered.
    method NoteOwnKex {dev p kex} {
        set open [$self OwnKexOpenRead]
        set key [list $dev $p]
        if {$kex == [dict exists $open $key]} return
        if {$kex} {
            dict set open $key [tacky::clock seconds]
        } else {
            dict unset open $key
        }
        # Only devices still on our lists are kept, or the row would grow
        # with every reinstall.
        set OwnKexOpen [dict filter $open script {k at} {
            expr {[lindex $k 0] in [dict getdef $Lists [list $accountJid [lindex $k 1]] {}]}
        }]
        catch {$self PutText $::xmpp::client::omemo::OWN_MODULE kex_open $OwnKexOpen}
    }

    method OwnKexOpenRead {} {
        if {$OwnKexOpen ne "-"} { return $OwnKexOpen }
        if {[catch {$self Text $::xmpp::client::omemo::OWN_MODULE kex_open} v]
                || [catch {dict size $v}]} {
            set v {}
        }
        set OwnKexOpen [dict filter $v script {k at} {
            expr {[llength $k] == 2 && [string is wide -strict $at]}
        }]
        return $OwnKexOpen
    }

    # Whether our device $dev is left out of a send under $p: our key
    # exchange to it has been open OWN_KEX_SILENT_DAYS, and nothing of it has
    # read here since it opened (its row's last_active). It is back in once
    # it is heard from: a message of its own, or its answer to the exchange.
    method OwnKexSilent {dev p} {
        set open [$self OwnKexOpenRead]
        set key [list $dev $p]
        if {![dict exists $open $key]} { return 0 }
        set since [dict get $open $key]
        if {[tacky::clock seconds] - $since < $::xmpp::client::omemo::OWN_KEX_SILENT_DAYS * 86400} {
            return 0
        }
        set row [$self Row $accountJid $dev]
        if {$row ne "" && [dict get $row last_active] >= $since} { return 0 }
        jlog debug "OMEMO our device $dev ($p): its key exchange open since\
            [clock format $since -format %Y-%m-%d -gmt 1], nothing heard; no key for it"
        return 1
    }

    # ---- devices that never answer (UNHEARD_MESSAGES, UNHEARD_DAYS) ----

    method UnheardRead {} {
        $self UnheardLoad
        return $Unheard
    }

    # Unheard read from the store once; answers nothing, so a caller that
    # changes it holds no second reference (which would make it a copy).
    method UnheardLoad {} {
        if {$UnheardLoaded} return
        set UnheardLoaded 1
        if {[catch {$self Text $::xmpp::client::omemo::MODULE unheard} v]
                || [catch {dict size $v}]} {
            set v {}
        }
        set Unheard [dict filter $v script {k e} {
            expr {[llength $k] == 2 && ![catch {dict size $e}]
                && [string is wide -strict [dict getdef $e n ""]]
                && [string is wide -strict [dict getdef $e since ""]]}
        }]
        return
    }

    # $heard 1: a count went, which is stored at idle: brought back by a
    # crash it would leave a device out that was heard.
    method StoreUnheardSoon {{heard 0}} {
        if {$heard} {
            tacky::clock after cancel $UnheardToken
            set UnheardToken [tacky::clock after idle [mymethod StoreUnheard]]
            return
        }
        if {$UnheardToken ne ""} return
        set every $::xmpp::client::omemo::UNHEARD_STORE_MS
        set wait [expr {$UnheardStored + $every - [tacky::clock milliseconds]}]
        set UnheardToken [tacky::clock after [expr {max(0, min($wait, $every))}] [mymethod StoreUnheard]]
    }

    method StoreUnheard {} {
        set UnheardToken ""
        if {!$UnheardLoaded} return
        set UnheardStored [tacky::clock milliseconds]
        catch {$self PutText $::xmpp::client::omemo::MODULE unheard $Unheard}
    }

    # A key for $jid's device $dev went into a message of ours.
    # Changed in place: a copy held while it changes (UnheardRead's answer
    # in a local) made each a copy of every device's entry, per device
    # keyed, per send.
    method NoteWritten {jid dev} {
        $self UnheardLoad
        set k [list $jid $dev]
        if {[dict exists $Unheard $k]} {
            dict set Unheard $k n [expr {[dict get $Unheard $k n] + 1}]
        } else {
            dict set Unheard $k [dict create n 1 since [tacky::clock seconds]]
        }
        $self StoreUnheardSoon
    }

    # $jid's device $dev was heard from (a message of its own read here, an
    # answer, a heartbeat), or forgotten: its count starts over.
    method NoteHeard {jid dev} {
        $self UnheardLoad
        set k [list $jid $dev]
        if {![dict exists $Unheard $k]} return
        dict unset Unheard $k
        dict unset UnheardTold $k
        $self StoreUnheardSoon 1
    }

    # Whether $jid's device $dev has been keyed UNHEARD_MESSAGES of our
    # messages over UNHEARD_DAYS with no word from it.
    method UnheardStale {jid dev} {
        set u [$self UnheardRead]
        set k [list $jid $dev]
        if {![dict exists $u $k]} { return 0 }
        set e [dict get $u $k]
        expr {[dict get $e n] >= $::xmpp::client::omemo::UNHEARD_MESSAGES
            && [tacky::clock seconds] - [dict get $e since] >= $::xmpp::client::omemo::UNHEARD_DAYS * 86400}
    }

    # The devices of $jid among $devs that a send leaves out as unheard
    # (UnheardStale). A peer keeps them all when no other usable device of
    # its is left, so the rule never makes a send fail; our own account has
    # this device besides. Each is told once a connection.
    method UnheardOf {jid devs verified {room ""} {blind ""} {guest ""}} {
        set out {}
        foreach dev $devs {
            if {$jid eq $accountJid && $dev == $Device} continue
            if {[$self UnheardStale $jid $dev]} { lappend out $dev }
        }
        if {![llength $out]} { return {} }
        if {$jid ne $accountJid} {
            set kept 0
            foreach dev $devs {
                if {$dev ni $out && [$self Usable $jid $dev $verified $blind $room $guest]} { set kept 1; break }
            }
            if {!$kept} { return {} }
        }
        foreach dev $out {
            set k [list $jid $dev]
            if {[dict exists $UnheardTold $k]} continue
            dict set UnheardTold $k 1
            set e [dict get [$self UnheardRead] $k]
            jlog inform "OMEMO $jid/$dev left out of our sends: [dict get $e n] of our\
                messages since [clock format [dict get $e since] -format %Y-%m-%d -gmt 1]\
                and nothing heard from it; back once it is"
        }
        return $out
    }

    # XEP-0384 §6: a message from a device that is not on its sender's list
    # has the list read again, once a connection per device, unless it was
    # sent before the list was read (an archived message from a device that
    # has left the list since). A list of ours that missed a device we added
    # elsewhere is put right by that device's first message here.
    method AskIfUnlisted {jid dev p when} {
        set key [list $jid $p]
        if {![dict exists $Lists $key] || $dev in [dict get $Lists $key]} return
        set k [list $jid $dev $p]
        if {[dict exists $UnlistedAsked $k]} return
        if {$when > 0 && [dict exists $ListAt $key]
                && $when < [dict get $ListAt $key] - $::xmpp::client::omemo::UNLISTED_SLACK_S} return
        dict set UnlistedAsked $k 1
        jlog debug "OMEMO $jid/$dev ($p) wrote to us and is not on the list we hold; reading it again"
        $self FetchDevicelist $jid $p
    }

    # A device list read again for a message (DoDecrypt, HoldUnlisted):
    # joins a read on the wire, else asks unless a message had it read
    # LIST_REFETCH_MS ago or less, so a run of messages from devices the
    # list does not name is not a read per message.
    method InboundListFetch {jid p {cb ""}} {
        set key [list $jid $p]
        if {![dict exists $ListWaiters $key]} {
            set now [tacky::clock milliseconds]
            set last [dict getdef $InboundListAt $key ""]
            if {$last ne "" && $last <= $now && $now - $last < $::xmpp::client::omemo::LIST_REFETCH_MS} {
                jlog debug "OMEMO $p device list of $jid: read again for a message\
                    [expr {($now - $last) / 1000}] s ago; not asked"
                return
            }
            if {[dict size $InboundListAt] >= 512} {
                set InboundListAt [dict filter $InboundListAt script {k t} {
                    expr {$t <= $now && $now - $t < $::xmpp::client::omemo::LIST_REFETCH_MS}
                }]
            }
            dict set InboundListAt $key $now
        }
        $self FetchDevicelist $jid $p $cb
    }

    # Whether a live key exchange from $jid may spend one of our one-time
    # pre-keys: fewer than KEX_BUDGET (a contact, a room member) or
    # KEX_BUDGET_STRANGER (anyone else) spent for $jid in KEX_BUDGET_MS;
    # counted when it may. Our own account's devices are not counted.
    method KexBudget {jid} {
        if {$jid eq $accountJid} { return 1 }
        set now [tacky::clock milliseconds]
        set window $::xmpp::client::omemo::KEX_BUDGET_MS
        set times [lmap t [dict getdef $KexSpent $jid {}] {
            if {$t > $now || $now - $t >= $window} continue
            set t
        }]
        set max [expr {[$self DecisionPeer $jid]
            ? $::xmpp::client::omemo::KEX_BUDGET : $::xmpp::client::omemo::KEX_BUDGET_STRANGER}]
        if {[llength $times] >= $max} {
            dict set KexSpent $jid $times
            if {[dict getdef $KexTold $jid 0] <= $now} {
                dict set KexTold $jid [expr {[lindex $times 0] + $window}]
                jlog warn "OMEMO $jid: its key exchanges spent [llength $times] of our pre-keys in\
                    [expr {$window / 60000}] min; more are not taken for now"
            }
            return 0
        }
        if {[dict size $KexSpent] >= 512} {
            set KexSpent [dict filter $KexSpent script {j ts} {
                expr {[llength $ts] && $now - [lindex $ts end] < $window}
            }]
            set KexTold [dict filter $KexTold script {j until} { expr {$until > $now} }]
        }
        lappend times $now
        dict set KexSpent $jid $times
        return 1
    }

    # Our other devices on our $p list that went OWN_IDLE_DAYS without a sign
    # of life leave it: a reinstall leaves its old device listed with its
    # bundle, nothing else removes it, and every peer encrypts to it. A sign
    # of life is the latest of
    #   - last_active: its latest message that decrypted here, dated by the
    #     stamp we can vouch for;
    #   - first_seen: when it was first heard from, or first asked after
    #     (NoteSeen), so a fresh install watches a whole window before it
    #     judges, and an archived old message does not make a device look idle;
    #   - the last time this pruned it (IdlePrunedAt): one that put itself back
    #     is in use, and is left alone for another window.
    # Never this device, nor one without a row. A device that only reads is
    # caught, and puts itself back at its next connect.
    method PruneIdleOwn {p devices} {
        set now [tacky::clock seconds]
        $self NoteSeen $accountJid $now
        # The window counts time this device watched, not time it was away
        # (NoteWatching): back after a long absence it would otherwise prune
        # devices used meanwhile. Unknown, nothing is judged.
        if {$AwayFor < 0} return
        $self StoreWatched
        set cutoff [expr {$now - $AwayFor - $::xmpp::client::omemo::OWN_IDLE_DAYS * 86400}]
        set rows [dict getdef $Devs $accountJid {}]
        set pruned [$self IdlePrunedAt]
        set own $Device
        set taken {}
        foreach dev $devices {
            if {$dev == $own || ![dict exists $rows $dev]} continue
            # Once per list a connection: listed again after that, it is our
            # republish or the device putting itself back.
            if {$p in [dict getdef $OwnIdle $dev {}]} continue
            set row [dict get $rows $dev]
            set alive [expr {max([dict get $row last_active], [dict get $row first_seen])}]
            # A prune this connection (off the other list) is no sign of life.
            if {![dict exists $OwnIdle $dev]} {
                set alive [expr {max($alive, [dict getdef $pruned $dev 0])}]
            }
            if {$alive == 0 || $alive >= $cutoff} continue
            set days [expr {($now - $alive) / 86400}]
            $self PruneOwnDevice $dev $p "has not been heard from in $days days"
            dict lappend OwnIdle $dev $p
            lappend taken $dev
        }
        if {[llength $taken]} {
            foreach dev $taken { dict set pruned $dev $now }
            # Prunes older than the window that no list names are forgotten,
            # or the row would grow with every reinstall.
            dict for {dev at} $pruned {
                if {$at < $cutoff} { dict unset pruned $dev }
            }
            catch {$self PutText $::xmpp::client::omemo::OWN_MODULE idle $pruned}
        }
    }

    # How long this device was away before this connection, for PruneIdleOwn:
    # from when it was last known connected (StoreWatched) to now, -1 when
    # that was never stored. What our other devices did meanwhile was not seen
    # here.
    method NoteWatching {} {
        set now [tacky::clock seconds]
        if {[catch {$self Text $::xmpp::client::omemo::OWN_MODULE watched} at]
                || ![string is wide -strict $at] || $at <= 0} {
            set AwayFor -1
        } else {
            set AwayFor [expr {max(0, $now - $at)}]
        }
        $self StoreWatched
    }

    method StoreWatched {} {
        catch {$self PutText $::xmpp::client::omemo::OWN_MODULE watched [tacky::clock seconds]}
    }

    # device -> when PruneIdleOwn last took it off our lists.
    method IdlePrunedAt {} {
        if {[catch {$self Text $::xmpp::client::omemo::OWN_MODULE idle} v]
                || [catch {dict size $v}]} {
            return [dict create]
        }
        return [dict filter $v script {dev at} {
            expr {[string is integer -strict $dev] && [string is wide -strict $at]}
        }]
    }

    # An own device's gone-bundle recheck no longer wanted ({device profile}).
    method OwnGoneDone {key} {
        if {![dict exists $OwnGone $key]} return
        tacky::clock after cancel [dict get $OwnGone $key]
        dict unset OwnGone $key
    }

    method CancelOwnGone {} {
        dict for {key tok} $OwnGone { tacky::clock after cancel $tok }
        set OwnGone [dict create]
        set OwnPruned [dict create]
        set OwnIdle [dict create]
        tacky::clock after cancel $OwnPruneToken
        set OwnPruneToken ""
    }

    # The <bundle/> for $dev in a pubsub reply or event; where one node holds
    # every device's (not perDevice), the item's id must be $dev's.
    method FindBundle {stanza p dev} {
        set perDevice [prof $p perDevice]
        foreach path {{pubsub items item} {event items item}} {
            foreach item [xsearch $stanza {*}$path] {
                if {!$perDevice} {
                    set id [xsearch $item -get @id]
                    if {$id ne "" && $id != $dev} continue
                }
                set found [xsearch $item bundle -ns [ns $p]]
                if {[llength $found]} { return [lindex $found 0] }
            }
        }
        return ""
    }

    # Once nothing is in flight for a peer, wake the sends parked on it; on a
    # failure too, or the last device's failure would leave them parked until
    # the next connection.
    method ResolvedBundleFetch {jid} {
        if {[dict exists $BundlesOf $jid]} return
        # What was held for these is told now (TellHeld).
        if {$HeldLook && ([dict size $JidsDirty] || [dict size $RoomsDirty])} { $self FlushSoon }
        if {$jid eq $accountJid} {
            $client bus publish omemo:<SelfReady>
        } else {
            $client bus publish omemo:<SessionReady> -jid $jid
            $self WakeRoomsOf $jid
        }
    }

    # =====================================================================
    # The account: devices, trust, sessions
    # =====================================================================
    #
    # Whose key a device is pinned to, whom a message goes to, and what one
    # that came in means. Trust is Blind Trust Before Verification (see the
    # header): a device is undecided until the user decides, and an undecided
    # one is encrypted to while blind trust is on and no device of the peer is
    # verified.

    # A device's row ("" for none), and a change of it, written through.
    method Row {jid dev} { dict getdef $Devs $jid $dev {} }
    method PutRow {jid dev row} {
        if {$row ne ""} {
            dict set Devs $jid $dev $row
        } elseif {[dict exists $Devs $jid $dev]} {
            dict unset Devs $jid $dev
        }
        $self Save [list device $jid $dev]
    }

    # The fingerprint a device is shown by: the hex of its pinned key; ours
    # for this device; "" while no key has been seen.
    method Fingerprint {jid dev} {
        if {$Keys ne "" && $jid eq $accountJid && $dev == $Device} { return [$self own_fingerprint] }
        dict getdef [$self Row $jid $dev] key ""
    }

    # Every device of $jid known here, a row's, or a listed one's or one with
    # a choice pending whose key is not in yet, as
    #   {device trust pending active fingerprint new_fingerprint proven listed
    #    first_seen last_active}
    # active: on a list as last fetched; listed: the profiles it is on now;
    # proven: those it showed it speaks; pending: the trust chosen for it
    # before its key came (NewRowTrust), "" for none.
    method Devices {jid} {
        set rows [dict getdef $Devs $jid {}]
        set listed {}
        foreach p $::xmpp::client::omemo::PROFILES {
            foreach dev [dict getdef $Lists [list $jid $p] {}] { dict lappend listed $dev $p }
        }
        set pending {}
        dict for {k state} $PendingTrust {
            if {[lindex $k 0] eq $jid} { dict set pending [lindex $k 1] $state }
        }
        lmap dev [dict keys [dict merge $rows $listed $pending]] {
            set row [dict getdef $rows $dev {}]
            dict create device $dev trust [dict getdef $row trust undecided] \
                pending [expr {$row eq "" ? [dict getdef $pending $dev ""] : ""}] \
                active [dict exists $listed $dev] fingerprint [$self Fingerprint $jid $dev] \
                new_fingerprint [dict getdef $row new_key ""] proven [dict getdef $row proven {}] \
                listed [dict getdef $listed $dev {}] first_seen [dict getdef $row first_seen 0] \
                last_active [dict getdef $row last_active 0]
        }
    }

    # Stamp $now as the first sighting of each row of $jid without one, so no
    # device is judged by its age on data we do not have (PruneIdleOwn).
    method NoteSeen {jid now} {
        set saves {}
        dict for {dev row} [dict getdef $Devs $jid {}] {
            if {[dict get $row first_seen]} continue
            dict set Devs $jid $dev first_seen $now
            lappend saves [list device $jid $dev]
        }
        if {[llength $saves]} { $self Save {*}$saves }
    }

    # Blind Trust Before Verification in one predicate: once the user verified
    # a device of a peer, the rest are not trusted on sight. $blind: the
    # setting, when the caller read it already. $room: the room a send or
    # a status is for, "" for anything else (a chat, a sender's check).
    # $guest: IsGuestIn's answer for $jid there, which is the member's and
    # not a device's, when the caller asked already.
    method Usable {jid dev verified {blind ""} {room ""} {guest ""}} {
        switch -- [$self trustOf $jid $dev] {
            trusted { return 1 }
            untrusted - compromised { return 0 }
        }
        # A guest's device in the MUX room that marked them (IsGuestIn) is
        # always new and never verified: encrypted to there as it is,
        # whatever blind trust says, so a guest never holds a channel up
        # (the OM round's G2). Only there: in a chat with them, a sender's
        # check or another room their devices are weighed as anyone's.
        if {$room ne "" && ($guest eq "" ? [$self IsGuestIn $room $jid $verified] : $guest)} { return 1 }
        if {$blind eq ""} { set blind [$self blind_trust] }
        expr {$blind && !$verified}
    }

    # Whether $room, a MUX room or channel we are in, marked $jid a guest
    # (muc IsGuest). A JID with a device the user verified is no guest: the
    # mark does not speak for their other devices. $verified: AnyVerified,
    # when the caller read it already.
    method IsGuestIn {room jid {verified ""}} {
        if {$jid eq "" || $jid eq $accountJid || $room eq ""} { return 0 }
        if {[catch {$client muc IsGuest $room $jid} g] || !$g} { return 0 }
        if {$verified eq ""} { set verified [$self AnyVerified $jid] }
        expr {!$verified}
    }

    # Whether a new device of $jid goes unannounced (DeviceWaits): a guest
    # of a MUX channel we hold (muc IsGuestInSomeRoom) who is no roster
    # contact of ours, under any subscription, and has no device the user
    # verified. A big channel's guests come and go, each with a fresh
    # device; a contact's prompt is never silenced by a room's mark. Whom a
    # send reaches and a sender's trust do not read this (IsGuestIn).
    method QuietGuest {jid} {
        if {$jid eq "" || $jid eq $accountJid} { return 0 }
        if {[catch {jid norm [jid bare $jid]} bare]} { return 0 }
        if {[catch {$client muc IsGuestInSomeRoom $bare} g] || !$g} { return 0 }
        if {[catch {$client roster itemOf $bare} item] || $item ne ""} { return 0 }
        expr {![$self AnyVerified $bare]}
    }

    # Whether the user verified a device of $jid: one trusted blind does not
    # count.
    method AnyVerified {jid} {
        dict for {dev row} [dict getdef $Devs $jid {}] {
            if {[dict get $row trust] eq "trusted" && ![dict getdef $row blind 0]} { return 1 }
        }
        return 0
    }

    # The new-device prompt: a device whose key just came in (a bundle
    # verified, or a key exchange) and that waits for the user (undecided, and
    # blind trust not deciding for it) is told once as <NewDevice>, for the
    # host to ask: trust, trust blind, or decline. A list fetched again makes
    # no row and so no prompt; a device forgotten and back is a first sighting
    # again.
    method NewRowMade {jid dev} {
        $self KeyWaitOver $jid $dev
        # A decision our other device took about it is put in force before
        # it is asked about: one asked and then answered by the sync at once
        # was a question that closed itself.
        $self TryDecision $jid $dev
        $self RetryDecisions $jid $dev
        $self AtmNewRow $jid $dev
        if {![$self DeviceWaits $jid $dev]} return
        if {[llength [$self ListedProfiles $jid $dev]]} {
            $self EmitNewDevice $jid $dev
        } else {
            dict set Unannounced $jid $dev 1
        }
    }

    # The devices of a list of $jid whose keys came in before it are told now.
    method PromptListed {jid devices} {
        if {![dict exists $Unannounced $jid]} return
        foreach dev [dict keys [dict get $Unannounced $jid]] {
            if {$dev ni $devices} continue
            if {![dict exists $Unannounced $jid $dev]} continue
            dict unset Unannounced $jid $dev
            if {[$self DeviceWaits $jid $dev]} { $self EmitNewDevice $jid $dev }
        }
        if {[dict exists $Unannounced $jid] && ![dict size [dict get $Unannounced $jid]]} {
            dict unset Unannounced $jid
        }
    }

    # Whether $jid/$dev waits for the user: its key in, undecided, not this
    # device, and blind trust not deciding for it.
    method DeviceWaits {jid dev} {
        if {$Keys eq "" || ($jid eq $accountJid && $dev == $Device)} { return 0 }
        if {[$self QuietGuest $jid]} { return 0 }
        set row [$self Row $jid $dev]
        if {$row eq "" || [dict get $row trust] ne "undecided"} { return 0 }
        expr {![$self blind_trust] || [$self AnyVerified $jid]}
    }

    method EmitNewDevice {jid dev} {
        set ps [concat [$self ListedProfiles $jid $dev] [dict getdef [$self Row $jid $dev] proven {}]]
        set ps [lsort -decreasing -unique [lmap p $ps {
            if {$p ni $::xmpp::client::omemo::PROFILES} continue
            set p
        }]]
        $client emit omemo <NewDevice> -jid $jid -device $dev -fingerprint [$self Fingerprint $jid $dev] \
            -profiles $ps -own [expr {$jid eq $accountJid}]
    }

    # pull -event <NewDevice>: told at once, or, while this session's read of
    # our trust decisions is still out (a start: the decisions our other devices
    # took while this one was away come with it), once that read is in or
    # after PULL_HOLD_MS, so a device decided elsewhere is not asked about
    # and then closed by the sync. A session that is not coming up holds
    # nothing: there is no read to wait for.
    method PullNewDevice {only} {
        if {$Keys eq "" || ![$self TrustSettling]} {
            $self PromptWaiting $only
            return
        }
        if {$only ni $PullsHeld} { lappend PullsHeld $only }
        if {$PullHoldToken eq ""} {
            set PullHoldToken [tacky::clock after $::xmpp::client::omemo::PULL_HOLD_MS [mymethod ReleasePulls]]
        }
    }

    # The held pulls told, the trust decisions' read being in (or the bound
    # up).
    method ReleasePulls {args} {
        tacky::clock after cancel $PullHoldToken
        set PullHoldToken ""
        set held $PullsHeld
        set PullsHeld {}
        if {"" in $held} { set held [list ""] }
        foreach only $held { $self PromptWaiting $only }
    }

    # <NewDevice> for every device still waiting (of $only, or of everyone):
    # listed, or of a JID whose lists are not in yet this connection, for a
    # host that asks at its start.
    method PromptWaiting {{only ""}} {
        foreach jid [expr {$only eq "" ? [dict keys $Devs] : [list $only]}] {
            set known 0
            foreach p $::xmpp::client::omemo::PROFILES {
                if {[dict exists $Lists [list $jid $p]]} { set known 1 }
            }
            foreach dev [dict keys [dict getdef $Devs $jid {}]] {
                if {![$self DeviceWaits $jid $dev]} continue
                if {$known && ![llength [$self ListedProfiles $jid $dev]]} continue
                $self EmitNewDevice $jid $dev
            }
        }
    }

    # The session with a device under $p, from memory or the store; "" for
    # none. One that does not load is none, and the next message heals it.
    method Session {jid dev {p legacy}} {
        set key [list $jid $dev $p]
        if {[dict exists $Sessions $key]} { return [dict get $Sessions $key] }
        if {$Keys eq "" || [dict exists $NoSession $key]} { return "" }
        set bytes [$store module_get $accountId $::xmpp::client::omemo::MODULE session/$p/$jid/$dev]
        if {$bytes eq ""} {
            dict set NoSession $key 1
            if {[dict size $NoSession] > $::xmpp::client::omemo::NO_SESSION_MAX} {
                dict for {old _} $NoSession break
                dict unset NoSession $old
            }
            return ""
        }
        if {[catch {tacky::omemo::ratchet session from_bytes $bytes} sess]} {
            jlog warn "OMEMO $p session with $jid/$dev does not load ($sess); taken as none"
            return ""
        }
        dict set Sessions $key $sess
        return $sess
    }

    # $sess as the session with a device under $p ("" for none), the one it
    # replaces freed; saving is the caller's.
    method SetSession {jid dev sess p} {
        set key [list $jid $dev $p]
        if {[dict exists $Sessions $key] && [dict get $Sessions $key] ne $sess} {
            tacky::omemo::ratchet session free [dict get $Sessions $key]
        }
        dict unset NoSession $key
        if {$sess eq "" || ![dict exists $Sessions $key]} { incr Facts }
        if {$sess eq ""} { dict unset Sessions $key } else { dict set Sessions $key $sess }
    }

    # A session from a device's bundle, in place of the one there is (how a
    # heal re-keys where there is none, or one under another identity); a
    # bundle the ratchet refuses raises and leaves the old one.
    method StartSession {jid dev bundle} {
        set p [dict get $bundle profile]
        set sess [tacky::omemo::ratchet session initiate $Keys {*}[BundleOpts $bundle] \
            {*}[popt $p]]
        $self SetSession $jid $dev $sess $p
        $self Save [list session $jid $dev $p]
        return $sess
    }

    # The session $sess with a device started over from its bundle in place,
    # the state it had kept as the ratchet's previous one (Rekey says why),
    # and saved: 1. 0, with nothing changed, when the bundle's identity is
    # not the session's; a bundle the ratchet refuses otherwise raises, as
    # for StartSession.
    method RestartSession {jid dev sess bundle} {
        set p [dict get $bundle profile]
        try {
            tacky::omemo::ratchet session restart $sess $Keys {*}[BundleOpts $bundle]
        } trap {TACKY tacky::omemo -7 IDENTITY} {} {
            return 0
        }
        $self Save [list session $jid $dev $p]
        return 1
    }

    # A bundle as the ratchet's initiate and restart take it: -identity,
    # -signed_prekey, and -prekey one of its one-time pre-keys taken at
    # random, not the first: every client taking the first would drain one
    # key and share the rest.
    proc BundleOpts {bundle} {
        set spk [dict create id [dict get $bundle signed_pre_key_id] \
            key [raw [dict get $bundle signed_pre_key]] \
            signature [dict get $bundle signature]]
        set opts [list -identity [raw [dict get $bundle identity_key]] -signed_prekey $spk]
        set pks [dict get $bundle prekeys]
        if {[llength $pks]} {
            binary scan [tacky::crypto::random 4] Iu r
            set pk [lindex $pks [expr {$r % [llength $pks]}]]
            lappend opts -prekey [dict create id [dict get $pk id] key [raw [dict get $pk key]]]
        }
        return $opts
    }

    # The session with ourselves under $p: this device is a recipient of every
    # message, so a note to oneself from an account with no other device is
    # sealed like any other. No one-time pre-key: nothing reads our own
    # messages back (our own sid is taken as an echo).
    method SelfSession {p} {
        set sess [$self Session $accountJid $Device $p]
        if {$sess ne ""} { return $sess }
        return [$self StartSession $accountJid $Device [dict replace [$self OwnBundle $p] prekeys {}]]
    }

    # A device's fetched bundle, checked, its key pinned at first sight, and
    # kept for sessions to start from (Bundles). Raises, recording nothing but
    # a changed key:
    #   {TACKY_OMEMO ENCODING}   a :2 bundle in OMEMO 0.3's form (below)
    #   {TACKY_OMEMO CRYPTO}     the signed pre-key's signature does not
    #                            verify, so a forged first bundle cannot
    #                            choose the pin
    #   {TACKY_OMEMO UNTRUSTED}  another key than the pin, recorded as the
    #                            device's new key (KeyChanged), or a device
    #                            already compromised
    method SetBundle {jid dev bundle} {
        set p [dict get $bundle profile]
        set ik [dict get $bundle identity_key]
        # OMEMO 2 publishes a 32-byte Ed25519 identity, as every :2 client
        # does. A :2 bundle with the 33-byte X25519 key, its signed pre-key
        # the same and libsignal's signature over it, is a 0.3 bundle under
        # the :2 name, which older builds of this library published. Its
        # signature is the identity's own, but taken as speaking :2 the device
        # would get sessions it cannot read and, once proven, lose 0.3
        # (Downgraded): refused, and named for what it is rather than as a bad
        # signature.
        if {$p eq "v2" && [string length $ik] == 33 && [string index $ik 0] eq "\x05"} {
            return -code error -errorcode {TACKY_OMEMO ENCODING} \
                "its OMEMO 2 bundle carries an OMEMO 0.3 identity key (33 bytes\
                beginning 0x05, where OMEMO 2 publishes a 32-byte Ed25519 key)"
        }
        set ik [raw $ik]
        # 0.3 signs the key with its 0x05 byte (XEdDSA); :2 the 32 bytes
        # (Ed25519 under the identity's Ed25519 form).
        set spk [prof $p keyPrefix][raw [dict get $bundle signed_pre_key]]
        if {[catch {tacky::omemo::ratchet verify $ik $spk [dict get $bundle signature] \
                {*}[popt $p]} ok] || !$ok
                || [catch {pinOf $p $ik} key]} {
            return -code error -errorcode {TACKY_OMEMO CRYPTO} \
                "the signed pre-key's signature does not verify under the identity key"
        }
        set row [$self Row $jid $dev]
        if {$row ne "" && [dict get $row key] ne $key} {
            if {![$self AutoAcceptKey $jid $dev $key]} {
                $self KeyChanged $jid $dev $key
                return -code error -errorcode {TACKY_OMEMO UNTRUSTED} "the identity key changed"
            }
            set row [$self Row $jid $dev]
        }
        if {[dict getdef $row trust ""] eq "compromised"} {
            return -code error -errorcode {TACKY_OMEMO UNTRUSTED} "the device is compromised"
        }
        set pending ""
        if {$row eq ""} {
            set pending [$self NewRowTrust $jid $dev]
            set row [dict create key $key trust [expr {$pending eq "" ? "undecided" : $pending}] \
                new_key "" proven {} first_seen 0 last_active 0]
        }
        set made [expr {[$self Row $jid $dev] eq ""}]
        if {$p ni [dict get $row proven]} { dict lappend row proven $p }
        # The key as OMEMO 2 published it, which labels are checked under: a
        # peer's Ed25519 key may have its sign bit set, which the pin's
        # conversion loses.
        if {$p eq "v2"} { dict set row key_v2 [binary encode hex $ik] }
        if {$row ne [$self Row $jid $dev]} { $self PutRow $jid $dev $row }
        if {$made} { $self NewRowMade $jid $dev }
        incr Facts
        dict set Bundles [list $jid $dev $p] [dict create bundle $bundle failed 0 used 0 \
            at [tacky::clock milliseconds]]
        if {$pending ne ""} {
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state $pending
            $self EmitTrustList $jid
        }
    }

    # The trust a device row made now for $jid/$dev starts with, chosen by
    # the user before its key was in (trust), "" for none: every path that
    # first records a device's key (SetBundle for a bundle, Unwrap for a key
    # exchange) makes its row with it, and the row's write retires the
    # pending/ row (Save). Only a refusal waits for a key: a key the user was
    # never shown is not one they verified.
    method NewRowTrust {jid dev} {
        dict getdef $PendingTrust [list $jid $dev] ""
    }

    # Whom a message to $jids goes to, and under which profile: every usable
    # device (listed, and trusted, or undecided under blind trust: Usable) of
    # $jids and of this account, under $ps, the profiles the chat's mode
    # allows, best first. Each device gets the best profile it is listed
    # under, and this device the best any other got. Never partial: a usable
    # device with no session and no bundle yet holds the whole message, since
    # one left out could never read it; one whose bundle could not be had this
    # connection is left out, and not written under another profile instead.
    # Under a mode that allows :2, a device proven to speak it whose :2 list
    # no longer names it is not written in 0.3 (Downgraded). Returns {status S
    # ...}:
    #   ok             targets {{jid device profile session} ...}, left
    #                  {{jid device why} ...}: why `downgrade`,
    #                  `legacy_only` for a device on a 0.3 list alone under
    #                  modern, or its trust for one not Usable: `undecided`
    #                  (blind trust off, or a device of the peer verified),
    #                  `untrusted` or `compromised`
    #   not_ready      missing_device_lists {{jid profile} ...},
    #                  missing_bundles {{jid device profile} ...}: fetch
    #                  them and try again
    #   no_recipients  unreached {jid ...}, left: peers none of whose
    #                  devices can be reached; every peer is reached or
    #                  nothing is sent, and our devices alone make no send
    method Plan {jids ps {room ""}} {
        set peers [lsearch -all -inline -not -exact $jids $accountJid]
        set targets {}
        set left {}
        set missingLists {}
        set missingBundles {}
        set blind [$self blind_trust]
        foreach jid [linsert $peers end $accountJid] {
            set known 1
            foreach p $ps {
                if {![dict exists $Lists [list $jid $p]]} {
                    lappend missingLists [list $jid $p]
                    set known 0
                }
            }
            if {!$known} continue
            set verified [$self AnyVerified $jid]
            set guest [expr {$room ne "" && [$self IsGuestIn $room $jid $verified]}]
            set devs {}
            foreach p $ps {
                foreach dev [dict get $Lists [list $jid $p]] {
                    if {$dev ni $devs} { lappend devs $dev }
                }
            }
            if {"legacy" ni $ps} {
                # Modern: what a 0.3 list alone names is not reached.
                foreach dev [dict getdef $Lists [list $jid legacy] {}] {
                    if {$dev ni $devs && !($jid eq $accountJid && $dev == $Device)} {
                        lappend left [list $jid $dev legacy_only]
                    }
                }
            }
            # Our own devices take a profile the peers' devices are written
            # in when they are listed under it (the peers come first): one
            # element for everyone, rather than a second one, the payload
            # sealed again, that only our own devices read -- a message to
            # a peer on 0.3 alone from an account with another device on
            # a peer on 0.3 alone from an account with another device on both
            # lists would go out twice over. A device of ours listed
            # under :2 alone is still written in :2.
            set order $ps
            if {$jid eq $accountJid} {
                set used [lsort -unique [lmap t $targets { lindex $t 2 }]]
                set order [concat [lmap q $ps { if {$q ni $used} continue; set q }] \
                    [lmap q $ps { if {$q in $used} continue; set q }]]
            }
            set unheard [$self UnheardOf $jid $devs $verified $room $blind $guest]
            foreach dev $devs {
                if {$jid eq $accountJid && $dev == $Device} continue
                # The best profile it is listed under; past :2 to 0.3 only for
                # a device not proven to speak :2 whose :2 bundle could not be
                # had.
                set p ""
                if {$jid eq $accountJid} {
                    # Our own device: the first profile in order it is
                    # listed under whose slot has a session or a bundle not
                    # failed this connection, so a device on both lists is
                    # written in :2 when the peers' 0.3 slot of it timed
                    # out or is stale; taking the peers' profile outright would skip the
                    # device as failed, every send to that contact unreadable on it. None
                    # usable: the first listed, which the failed check below skips.
                    set first ""
                    foreach q $order {
                        if {$dev ni [dict get $Lists [list $jid $q]]} continue
                        if {$first eq ""} { set first $q }
                        if {[$self Session $jid $dev $q] ne ""
                                || ![dict getdef $Bundles [list $jid $dev $q] failed 0]} {
                            set p $q
                            break
                        }
                    }
                    if {$p eq ""} { set p $first }
                } else {
                    foreach q $order {
                        if {$dev ni [dict get $Lists [list $jid $q]]} continue
                        set p $q
                        if {$q ne "v2" || [$self Session $jid $dev v2] ne ""
                                || ![dict getdef $Bundles [list $jid $dev v2] failed 0]} break
                    }
                }
                if {$p eq "legacy" && "v2" in $ps && [$self Downgraded $jid $dev]} {
                    lappend left [list $jid $dev downgrade]
                    continue
                }
                if {![$self Usable $jid $dev $verified $blind $room $guest]} {
                    # Kept in `left` with its trust, so a send that reaches
                    # no one says why (PlanWith): a key awaiting the user's
                    # decision is theirs to settle.
                    set t [$self trustOf $jid $dev]
                    lappend left [list $jid $dev [expr {$t in {untrusted compromised} ? $t : "undecided"}]]
                    continue
                }
                if {$jid eq $accountJid && [$self OwnKexSilent $dev $p]} continue
                if {$dev in $unheard} continue
                set sess [$self Session $jid $dev $p]
                set slot [list $jid $dev $p]
                if {$sess eq ""} {
                    if {[dict getdef $Bundles $slot failed 0]} continue
                    if {[dict getdef $Bundles $slot bundle ""] eq ""
                            || [$self BundleStale $slot]} {
                        lappend missingBundles $slot
                        continue
                    }
                    dict set Bundles $slot used 1
                    if {[catch {$self StartSession $jid $dev [dict get $Bundles $slot bundle]} sess]} {
                        # It would not on a retry either: left out rather than
                        # hold every message to the peer.
                        jlog warn "OMEMO $jid/$dev ($p): no session from its bundle: $sess"
                        dict set Bundles $slot failed 1
                        incr Facts
                        continue
                    }
                    # Told when the device writes to us (LegacyStarted).
                    if {$p eq "legacy" && $jid ne $accountJid} {
                        dict set LegacyPending [list $jid $dev] 1
                    }
                }
                lappend targets [list $jid $dev $p $sess]
            }
        }
        if {[llength $missingLists] || [llength $missingBundles]} {
            return [dict create status not_ready missing_device_lists $missingLists \
                missing_bundles $missingBundles]
        }
        # This device is a recipient only when no one else is (a note to
        # oneself from an account with no other device), under the best
        # profile allowed: nothing reads our own messages back (our own sid
        # is an echo), and a key to ourselves would ride in every message as a
        # key exchange for good, the self-session never answering it.
        if {![llength $targets]} {
            set p0 [lindex $ps 0]
            lappend targets [list $accountJid $Device $p0 [$self SelfSession $p0]]
        }
        foreach l $left {
            lassign $l jid dev why
            # A device left out for its trust is the user's choice, told by
            # the send that reaches no one (PlanWith), not by every send.
            if {$why ni {downgrade legacy_only}} continue
            jlog inform "OMEMO $jid/$dev left out of the send: [expr {$why eq "downgrade"
                ? "it speaks OMEMO 2 and its :2 list no longer names it"
                : "it speaks OMEMO 0.3 alone and the chat is OMEMO 2 only"}]"
        }
        set reached [lsort -unique [lmap t $targets { lindex $t 0 }]]
        set unreached [lmap jid $peers { if {$jid in $reached} continue; set jid }]
        if {[llength $unreached]} {
            return [dict create status no_recipients unreached $unreached left $left]
        }
        return [dict create status ok targets $targets left $left]
    }

    # $jid's device $dev wrote its first message to $chat in an OMEMO 0.3
    # session started since the client did, on this connection or an
    # earlier one (LegacyPending: by our send's plan from its bundle, or by
    # its key exchange): told to $chat as a notice
    # (omemo:<LegacySession>, message.tcl) under mode auto, so the user sees
    # a device writing 0.3 where :2 was possible. Only a device a message
    # came from, and once per chat and sender per connection (LegacyTold);
    # a session our send
    # starts is told when its device writes, not when it starts. Not under a
    # mode the user chose, not for our own devices, not for what is no
    # message (a key transport, a call's seal: DoDecrypt's $noticeChat "").
    method LegacyStarted {jid dev chat} {
        dict unset LegacyPending [list $jid $dev]
        if {$chat eq "" || $jid eq $accountJid} return
        if {[$self ModeOf $chat] ne "auto"} return
        set told [list $chat $jid]
        if {[dict exists $LegacyTold $told]} {
            jlog debug "OMEMO 0.3 session with $jid/$dev in $chat: not told,\
                device [dict get $LegacyTold $told] was this connection"
            return
        }
        dict set LegacyTold $told $dev
        $client bus publish omemo:<LegacySession> -chat $chat -jid $jid \
            -device $dev -direction in
    }

    # The chat a 1:1 message from $peerJid is filed in, for its notice: a
    # room's private message under room/nick (message.tcl PeerChat), else
    # the peer's bare JID.
    method NoticeChatOf {stanza peerJid} {
        if {[$self PmRoom $stanza] eq ""} { return $peerJid }
        set from [xsearch $stanza -get @from]
        return "[jid norm [jid bare $from]]/[jid resource $from]"
    }

    # Whether a device of $jid proven to speak :2 cannot be written in it now:
    # its :2 list no longer names it, or names it with no bundle to be had and
    # no session. Plan does not write it in 0.3 instead: a server withholding
    # :2 keys is the attack that would choose the downgrade.
    method Downgraded {jid dev} {
        if {"v2" ni [dict getdef [$self Row $jid $dev] proven {}]} { return 0 }
        set key [list $jid v2]
        if {![dict exists $Lists $key]} { return 0 }
        if {$dev ni [dict get $Lists $key]} { return 1 }
        return [expr {[dict getdef $Bundles [list $jid $dev v2] failed 0]
            && [$self Session $jid $dev v2] eq ""}]
    }

    # $material (a payload's key material, or a key transport's key) wrapped
    # for a plan's targets under $p, each session saved: the <key/> dicts of
    # encFromNode.
    method Wrap {targets p material} {
        set keys {}
        set saves {}
        foreach t $targets {
            lassign $t jid dev q sess
            if {$q ne $p} continue
            set w [tacky::omemo::ratchet session encrypt_key $sess $Keys $material]
            dict set Answered [list $jid $dev $p] 1
            if {$jid eq $accountJid && $dev != $Device} {
                $self NoteOwnKex $dev $p [dict get $w prekey]
            }
            if {$jid ne $accountJid || $dev != $Device} { $self NoteWritten $jid $dev }
            lappend keys [dict create device $dev kex [dict get $w prekey] \
                jid [if {[prof $p byJid]} {string cat $jid}] data [dict get $w bytes]]
            lappend saves [list session $jid $dev $p]
        }
        if {[llength $saves]} { $self Save {*}$saves }
        return $keys
    }

    # An empty OMEMO message to one device over its session under $p: a heal,
    # a heartbeat, the answer to a key exchange. The empty key material is
    # PROFILE's; a 0.3 one carries a random <iv/> all the same, since some
    # readers refuse one without. No <payload/> is what marks it.
    method EmptyMessage {jid dev p} {
        set material [prof $p empty]
        set w [tacky::omemo::ratchet session encrypt_key [$self Session $jid $dev $p] $Keys $material]
        dict set Answered [list $jid $dev $p] 1
        $self Save [list session $jid $dev $p]
        dict create profile $p sender_device $Device payload "" \
            iv [expr {[prof $p envelope] ? "" : [tacky::crypto::random 12]}] \
            keys [list [dict create device $dev kex [dict get $w prekey] \
                jid [if {[prof $p byJid]} {string cat $jid}] data [dict get $w bytes]]]
    }

    # A heal's re-key: a session from a bundle fetched since the old one broke
    # (the bundle that made it is no evidence) and the empty message that has
    # the peer adopt it. {status ok enc E}, or why not (self, untrusted,
    # not_ready: no fresh bundle); a bundle the ratchet refuses raises.
    # A session there is starts over in place (RestartSession), its state
    # kept as the ratchet's previous one: what sets a heal off (crypto, and
    # the GAP and PREKEY Unwrap reads as crypto) is refused before anything
    # of it is checked, so anyone can send one, and a heal that threw the
    # session away would lose what the peer still sends under it until our
    # key exchange reaches them. One under another identity than the
    # bundle's is replaced (StartSession): the bundle is the device's word
    # now, and trust has had its say on it.
    method Rekey {jid dev p} {
        if {$jid eq $accountJid && $dev == $Device} { return {status self} }
        if {[$self trustOf $jid $dev] in {untrusted compromised}} { return {status untrusted} }
        set slot [list $jid $dev $p]
        if {[dict getdef $Bundles $slot bundle ""] eq "" || [dict getdef $Bundles $slot used 0]
                || [$self BundleStale $slot]} {
            return {status not_ready}
        }
        dict set Bundles $slot used 1
        set bundle [dict get $Bundles $slot bundle]
        set sess [$self Session $jid $dev $p]
        if {$sess eq "" || ![$self RestartSession $jid $dev $sess $bundle]} {
            $self StartSession $jid $dev $bundle
        }
        dict create status ok enc [$self EmptyMessage $jid $dev $p]
    }

    # Whether identity key $key (pinOf) is pinned for a device of a bare
    # JID other than $jid.
    method KeyPinnedElsewhere {jid key} {
        dict for {j devs} $Devs {
            if {$j eq $jid} continue
            dict for {dev row} $devs {
                if {[dict getdef $row key ""] eq $key} { return 1 }
            }
        }
        return 0
    }

    # Whether the SCE envelope $bytes carries a <from/> affix; 1 when it
    # does not parse (OpenEnvelope refuses it then).
    proc EnvelopeNamesSender {bytes} {
        if {[catch {::tacky::xmpp::sce::parse $bytes} env]} { return 1 }
        foreach c [dict get $env children] {
            if {[dict get $c tag] eq "from" && [dict get $c ns] in [list "" $::tacky::xmpp::sce::NS]} {
                return 1
            }
        }
        return 0
    }

    # Unwrap's answer, D its dict, for a message under an identity key that is
    # pinned for another JID and that names no sender.
    method Unattributed {d jid dev p key} {
        jlog warn "OMEMO $p from $jid/$dev: under an identity key pinned for another JID, and it does not name its sender; refused"
        return [dict replace $d status unattributed sender_fingerprint $key plaintext "" key "" is_key_transport 0]
    }

    # What a read moved goes back (Unwrap): a key exchange's store and
    # session from $kept, a plain message's chain from $sessBefore, which is
    # all a plain message has ($kept is a key exchange's alone).
    method UndoMove {jid dev p kept sessBefore} {
        if {$kept ne ""} {
            lassign $kept storeBytes sessBytes
            tacky::omemo::ratchet store free $Keys
            set Keys [tacky::omemo::ratchet store from_bytes $storeBytes]
            $self SetSession $jid $dev [expr {$sessBytes eq "" ? ""
                : [tacky::omemo::ratchet session from_bytes $sessBytes]}] $p
        } else {
            $self SetSession $jid $dev [tacky::omemo::ratchet session from_bytes $sessBefore] $p
        }
    }

    # One <encrypted/> (encFromNode's dict) from $jid through the ratchet.
    # $when is when it was sent as we can vouch for it, 0 for now. Raises for
    # an element that is not one. Returns
    #   status              ok; not_for_us (no key for this device, or our
    #                       own); untrusted (under another key than the
    #                       pin); duplicate; no_session, crypto (both
    #                       heal; crypto also for a message too far ahead
    #                       of its chain or a key exchange on a pre-key we
    #                       do not hold, the ratchet's GAP and PREKEY,
    #                       and for a live key exchange past its JID's
    #                       budget, KexBudget);
    #                       payload (the key opened, the payload did
    #                       not: altered on the way, the session is fine);
    #                       unlisted (a key exchange from a device its
    #                       sender does not list); no_key ($relayed: a key
    #                       exchange from a device we hold no row for)
    #   sender_device sender_fingerprint sender_trust
    #   refused             with crypto, the ratchet's word when it refused
    #                       before checking anything (gap, prekey), or
    #                       internal for a fault of its own, which is not
    #                       healed; budget for one past KexBudget; else
    #                       empty
    #   trust_changed       what trust_list shows changed
    #   key_changed         it came under another key than the pin
    #   is_key_transport    no payload; `key` the material it carried
    #   plaintext           the payload's bytes
    #   session_established a key exchange built the session
    #   session_new         where there was none under the profile
    #   bundle_changed      a one-time pre-key was spent and refilled
    #   heartbeat_due       53 read since we last sent the device a key
    #   ack_due             a key exchange nothing sent since has answered (the
    #                       sender repeats it until it reads something of ours)
    # $relayed: a room named $jid as the sender (a room message, a room's
    # private message), so nothing in it is the word of $jid's server
    # (invariant 6): no key is pinned, taken or made a key change from it.
    # $live: read as it came, not from an archive (KexBudget).
    method Unwrap {jid enc when {relayed 0} {peek 0} {live 0}} {
        set dev [dict get $enc sender_device]
        set p [dict get $enc profile]
        set popt [popt $p]
        if {![isDeviceId $dev]} {
            error "sender device $dev is no device id"
        }
        set d [dict create status ok sender_device $dev sender_fingerprint "" sender_trust "" \
            refused "" trust_changed 0 key_changed 0 is_key_transport 0 plaintext "" key "" \
            session_established 0 session_new 0 bundle_changed 0 heartbeat_due 0 ack_due 0]
        set mine [$self OurKey $enc]
        if {$mine eq "" || ($jid eq $accountJid && $dev == $Device)} {
            return [dict set d status not_for_us]
        }
        if {[dict get $mine data] eq ""} { error "an empty <key/>" }
        set row [$self Row $jid $dev]
        set rowBefore $row
        set pending ""
        dict set d sender_fingerprint [dict getdef $row key ""]
        # Trust does not decide what is read (invariant 5); another key than
        # the pin does (below).
        # XEP-0384 0.9.1 §5.6: whether the key is an OMEMOKeyExchange is read
        # from its contents, not from the kex/prekey attribute, which senders
        # on QXmpp <= 1.16.0 leave off a repeated exchange (and which nothing
        # stops a sender from setting wrongly the other way).
        set kex [expr {![catch {tacky::omemo::ratchet session prekey_identity \
            [dict get $mine data] {*}$popt}]}]
        set sess [$self Session $jid $dev $p]
        if {$sess eq "" && !$kex} {
            return [dict replace $d status [expr {$peek ? "sealed" : "no_session"}] refused no_session]
        }
        # A plain message moves its session's chain: kept, so a move the store
        # could not take is undone, as a key exchange's is from `kept`.
        set sessBefore [expr {$kex ? "" : [tacky::omemo::ratchet session to_bytes $sess]}]
        # A key exchange from a device we have no row or session for would
        # make both under an id the sender chose: only a listed device may.
        # Before the list is in (the archive's messages above all) the device
        # is provisional, PROVISIONAL_MAX per JID, until the list comes.
        set provisional 0
        if {$kex && $sess eq "" && $row eq ""} {
            set listKey [list $jid $p]
            if {$relayed} {
                # The identity it brings is the room's word: never pinned,
                # and no pre-key spent on it. A device its owner's own list
                # names is read once its bundle is in (DoDecrypt asks for it).
                if {[dict exists $Lists $listKey] && $dev ni [dict get $Lists $listKey]} {
                    return [dict set d status unlisted]
                }
                return [dict set d status no_key]
            }
            if {[dict exists $Lists $listKey]} {
                if {$dev ni [dict get $Lists $listKey]} { return [dict set d status unlisted] }
            } elseif {[dict size [dict getdef $Provisional $jid {}]] >= $::xmpp::client::omemo::PROVISIONAL_MAX} {
                return [dict set d status unlisted]
            } else {
                set provisional 1
            }
        }
        if {$peek} {
            set why [$self PeekRefuses $sess [dict get $mine data] $kex $popt]
            if {$why ne ""} { return [dict replace $d status sealed refused $why] }
        }
        # A key exchange may start the session over and spends a pre-key, and
        # its key is checked against the pin only once the ratchet read it:
        # what it moves is kept aside until then. The pre-key it spends is
        # held a while (SpentGrace), the hold set before the store is kept.
        set kept ""
        set mustStay {}
        if {$kex} {
            $self SpentGrace
            if {$live && !$AccountWalk} { set mustStay [$self SpentRoom] }
            set kept [list [tacky::omemo::ratchet store to_bytes $Keys] \
                [expr {$sess eq "" ? "" : [tacky::omemo::ratchet session to_bytes $sess]}]]
        }
        try {
            if {$sess eq ""} {
                set r [tacky::omemo::ratchet session accept $Keys [dict get $mine data] {*}$popt]
                set sess [dict get $r session]
                $self SetSession $jid $dev $sess $p
            } else {
                try {
                    set r [tacky::omemo::ratchet session decrypt_key $sess $Keys [dict get $mine data] $kex]
                } trap {TACKY tacky::omemo -7 IDENTITY} {} {
                    # The ratchet refused to restart the session under another
                    # identity and moved nothing. Under another key than the
                    # pin this is a key change (below); under the pin the
                    # session was the stale one, and the exchange starts a new
                    # one. Neither out of order: a key change decided on the
                    # newest message would read the older ones, still to
                    # come, under a key the device had left.
                    if {$peek} { return [dict replace $d status sealed refused identity] }
                    set key [pinOf $p \
                        [tacky::omemo::ratchet session prekey_identity [dict get $mine data] {*}$popt]]
                    if {$relayed && $row eq ""} { return [dict set d status no_key] }
                    if {$relayed && [dict get $row key] ne $key} {
                        set changed [$self ClaimedKey $jid $dev $key]
                        return [dict replace $d status untrusted sender_trust [$self trustOf $jid $dev] \
                            trust_changed $changed sender_fingerprint $key]
                    }
                    # Whose exchange it is comes before any change of the pin:
                    # 0.3 never says, OMEMO 2 may inside (below, once read).
                    set elsewhere [$self KeyPinnedElsewhere $jid $key]
                    if {$elsewhere && $p eq "legacy" && !$relayed} {
                        return [$self Unattributed $d $jid $dev $p $key]
                    }
                    if {!$elsewhere && $row ne "" && [dict get $row key] ne $key} {
                        if {![$self MayAutoAccept $jid $dev $key]} {
                            set changed [$self KeyChanged $jid $dev $key 1]
                            return [dict replace $d status untrusted sender_trust [$self trustOf $jid $dev] \
                                trust_changed $changed key_changed $changed sender_fingerprint $key]
                        }
                        set row [$self Row $jid $dev]
                        dict set d trust_changed 1
                    }
                    set r [tacky::omemo::ratchet session accept $Keys [dict get $mine data] {*}$popt]
                    set sess [dict get $r session]
                    $self SetSession $jid $dev $sess $p
                }
            }
        } trap {TACKY tacky::omemo} {err opts} {
            # Out of order nothing the ratchet refuses is its verdict: the
            # walk reads the message in its turn, after what came before it
            # (a key exchange that starts the session, the chain's earlier
            # keys), and says then.
            if {$peek} {
                return [dict replace $d status sealed \
                    refused [string tolower [lindex [dict get $opts -errorcode] 3]]]
            }
            switch -- [lindex [dict get $opts -errorcode] 3] {
                CRYPTO { return [dict set d status crypto] }
                STATE  {
                    # Read before: a key the ratchet has used, or a key
                    # exchange it accepted before and has left. Nothing is
                    # wrong with the session, and nothing is shown.
                    return [dict set d status duplicate]
                }
                GAP - PREKEY {
                    # A message more than 2000 ahead of its chain, or a key
                    # exchange on a pre-key we do not hold (spent, rotated
                    # out, or never ours): refused before any DH, MAC or
                    # signature, so it may be anyone's, and the identity a
                    # key exchange claims is no one's word and changes no
                    # trust. A real one is a session the sender has and we
                    # cannot follow: unreadable, and healed like a broken one
                    # (crypto), within the heal window, by a re-key that
                    # keeps the session there is (Rekey), so a forged one
                    # loses nothing that works. A real key change comes
                    # through an exchange the ratchet authenticated (above)
                    # or the device's next bundle.
                    set why [string tolower [lindex [dict get $opts -errorcode] 3]]
                    jlog inform "OMEMO $p from $jid/$dev: refused unchecked ($why), unreadable"
                    return [dict replace $d status crypto refused $why]
                }
                INTERNAL {
                    # The ratchet's own fault (a panic it caught), not the
                    # message's or the session's: unreadable, and nothing
                    # to heal.
                    jlog error "OMEMO $p from $jid/$dev: the ratchet failed: $err"
                    return [dict replace $d status crypto refused internal]
                }
            }
            return -options $opts $err
        }
        # A live key exchange that spent one of our pre-keys past its JID's
        # budget (KexBudget) is undone: nothing spent, no session replaced,
        # nothing to republish or answer; unreadable, and healed as such.
        if {$kex && $live && [dict getdef $r used_prekey 0] && ![$self KexBudget $jid]} {
            $self UndoMove $jid $dev $p $kept $sessBefore
            return [dict replace $d status crypto refused budget]
        }
        # One that, at the store's cap, pushed out a held pre-key a
        # published bundle may still offer (SpentRoom) is undone the same
        # way, and our bundles go up again soon: the room is the next
        # sender's once they have.
        if {$kex && [dict getdef $r used_prekey 0] && [$self SpentLost $mustStay]} {
            $self UndoMove $jid $dev $p $kept $sessBefore
            jlog warn "OMEMO $p from $jid/$dev: a key exchange while every spent pre-key held is still on our bundles; not taken for now"
            $self RepublishNow
            return [dict replace $d status crypto refused full]
        }
        set saves [list [list session $jid $dev $p]]
        set remote [tacky::omemo::ratchet session remote_identity $sess]
        set key [pinOf $p $remote]
        if {$peek && $row ne "" && [dict get $row key] ne $key} {
            # Another identity than the pin, out of order: not decided here
            # (above); what the exchange moved goes back, or the chain a
            # plain message moved.
            if {$kex} {
                lassign $kept storeBytes sessBytes
                tacky::omemo::ratchet store free $Keys
                set Keys [tacky::omemo::ratchet store from_bytes $storeBytes]
                $self SetSession $jid $dev [expr {$sessBytes eq "" ? "" : [tacky::omemo::ratchet session from_bytes $sessBytes]}] $p
            } else {
                $self SetSession $jid $dev [tacky::omemo::ratchet session from_bytes $sessBefore] $p
            }
            return [dict replace $d status sealed refused identity]
        }
        set material [dict get $r key_material]
        if {![dict getdef $enc has_payload [expr {[dict get $enc payload] ne ""}]]} {
            dict set d is_key_transport 1
            dict set d key $material
        } elseif {[catch {tacky::omemo::ratchet payload open $material [dict get $enc iv] \
                [dict get $enc payload] {*}$popt} pt]} {
            dict set d status payload
        } else {
            dict set d plaintext $pt
        }
        # Whose it is, before anything of it is kept or a pin moves. XEP-0384's
        # <from/> affix is a SHOULD, and an envelope without it opens (sce
        # unwrap); but then nothing the ratchet vouches for names the sender,
        # and it could be another's sent on under this JID (an unknown
        # key-share). So where the identity key is pinned under another bare
        # JID, what does not name its sender is refused, and nothing it moved
        # stays: a key exchange that makes a session, or comes under another
        # key than the pin; and of OMEMO 2, whose envelope can name the
        # sender, any message. OMEMO 0.3 has no envelope: no such exchange of
        # it is taken, a key transport neither (audit 2026-12-07 E2). An
        # OMEMO 2 key transport carries nothing to read and is taken.
        # A payload that does not open names nobody.
        set makes [expr {$kex && ([lindex $kept 1] eq "" || $row eq "" || [dict get $row key] ne $key)}]
        set mute [expr {$p eq "legacy" || [dict get $d status] ne "ok" ||
            ![dict get $d is_key_transport] && ![EnvelopeNamesSender [dict get $d plaintext]]}]
        if {!$relayed && $mute && ($makes || $p eq "v2" && [dict get $d status] eq "ok")
                && [$self KeyPinnedElsewhere $jid $key]} {
            $self UndoMove $jid $dev $p $kept $sessBefore
            return [$self Unattributed $d $jid $dev $p $key]
        }
        if {!$relayed && $row ne "" && [dict get $row key] ne $key
                && [$self MayAutoAccept $jid $dev $key $sess $p]} {
            # Taken under blind trust: the old key's sessions went with it,
            # and the one just read is the device's now (held out of
            # ForgetDevice's reach, which would free it and leave its dead handle
            # behind).
            $self SetSession $jid $dev $sess $p
            set row [$self Row $jid $dev]
            dict set d trust_changed 1
        }
        if {$relayed && $row ne "" && [dict get $row key] ne $key} {
            # The same on a room's word, which moves no trust (ClaimedKey).
            $self UndoMove $jid $dev $p $kept $sessBefore
            set changed [$self ClaimedKey $jid $dev $key]
            return [dict replace $d status untrusted sender_trust [$self trustOf $jid $dev] \
                trust_changed $changed sender_fingerprint $key]
        }
        if {$row ne "" && [dict get $row key] ne $key} {
            # Another identity under this device id: nothing of it stays, and
            # the key is recorded, never pinned (KeyChanged).
            $self UndoMove $jid $dev $p $kept $sessBefore
            set changed [$self KeyChanged $jid $dev $key 1]
            return [dict replace $d status untrusted sender_trust [$self trustOf $jid $dev] \
                trust_changed $changed key_changed $changed sender_fingerprint $key]
        }
        if {$row eq ""} {
            set pending [$self NewRowTrust $jid $dev]
            set row [dict create key $key trust [expr {$pending eq "" ? "undecided" : $pending}] \
                new_key "" proven [list $p] first_seen 0 last_active 0]
            dict set d trust_changed 1
        } elseif {$p ni [dict get $row proven]} {
            # On the trust list only where no list says so already.
            dict lappend row proven $p
            if {$dev ni [dict getdef $Lists [list $jid $p] {}]} { dict set d trust_changed 1 }
        }
        if {$p eq "v2"} { dict set row key_v2 [binary encode hex [raw $remote]] }
        dict set d sender_fingerprint $key
        dict set d sender_trust [dict get $row trust]
        dict set d heartbeat_due [tacky::omemo::ratchet session wants_heartbeat $sess]
        if {$kex} {
            lappend saves ratchet
            dict set d session_established 1
            # A session where there was none under this profile (not a heal or
            # a restart).
            dict set d session_new [expr {[lindex $kept 1] eq ""}]
            # A new exchange wants answering whatever we sent before; a repeat
            # only when nothing went back since.
            if {[lindex $kept 1] eq "" || [dict get $r used_prekey]} {
                dict unset Answered [list $jid $dev $p]
            }
            dict set d ack_due [expr {![dict exists $Answered [list $jid $dev $p]]}]
            if {[dict get $r used_prekey] && [tacky::omemo::ratchet store refill_prekeys $Keys]} {
                dict set d bundle_changed 1
            }
        }
        if {[dict get $d status] eq "ok"} { set row [$self Active $row $when] }
        if {$row ne [$self Row $jid $dev]} {
            dict set Devs $jid $dev $row
            lappend saves [list device $jid $dev]
        }
        # The ratchet moved in memory: if the store will not take it, memory
        # goes back to what the store holds, or the two part ways for good.
        # Raised as a storage failure, not a malformed message.
        if {[catch {$self Save {*}$saves} err]} {
            if {$kex} {
                lassign $kept storeBytes sessBytes
                tacky::omemo::ratchet store free $Keys
                set Keys [tacky::omemo::ratchet store from_bytes $storeBytes]
                $self SetSession $jid $dev [expr {$sessBytes eq "" ? ""
                    : [tacky::omemo::ratchet session from_bytes $sessBytes]}] $p
            } else {
                $self SetSession $jid $dev [tacky::omemo::ratchet session from_bytes $sessBefore] $p
            }
            if {$rowBefore ne ""} {
                dict set Devs $jid $dev $rowBefore
            } elseif {[dict exists $Devs $jid $dev]} {
                dict unset Devs $jid $dev
            }
            return -code error -errorcode {TACKY_OMEMO STORAGE} \
                "what the message moved could not be stored, and is undone: $err"
        }
        if {$rowBefore eq ""} { $self NewRowMade $jid $dev }
        # The device has been heard: a heal's run of resends starts over.
        dict unset HealResends [list $jid $dev $p]
        if {[dict get $d status] eq "ok"} {
            $self NoteHeard $jid $dev
            if {!$relayed} { $self AskIfUnlisted $jid $dev $p $when }
        }
        if {$provisional} {
            dict set Provisional $jid $dev $p
            $self FetchDevicelist $jid $p
        }
        return $d
    }

    # Whether the peek (DoDecrypt's $isMam 3: the catch-up's newest page,
    # read before the walk brings the older messages in order) may unwrap
    # $data, a key for us, now: "" to go on, else why the row stays sealed
    # for the walk. The ratchet's lookahead says what the unwrap would
    # derive and keep for the messages before this one, which the walk then
    # opens from the kept keys with no second derivation. It may not drop
    # kept keys (the ratchet keeps MAX_SKIPPED_KEYS, oldest first out, and
    # the oldest are the walk's next messages), and a key exchange with a
    # new base key is not taken over a session there is: the ratchet keeps
    # one previous state, and the walk still brings what the peer sent
    # under the state before it. What the lookahead refuses (a gap past
    # MAX_SKIP, a replayed exchange, no message at all) the unwrap would
    # refuse the same.
    method PeekRefuses {sess data kex popt} {
        if {[catch {
            if {$sess eq ""} {
                set ahead [tacky::omemo::ratchet session prekey_lookahead $data {*}$popt]
            } else {
                set ahead [tacky::omemo::ratchet session lookahead $sess $data $kex]
            }
        } err opts]} {
            if {[lindex [dict get $opts -errorcode] 0] ne "TACKY"} { return -options $opts $err }
            return [string tolower [lindex [dict get $opts -errorcode] 3]]
        }
        if {[dict get $ahead fresh] && $sess ne ""} { return restart }
        if {![dict get $ahead fits]} { return "[dict get $ahead derive] keys" }
        return ""
    }

    # $row after a message read from its device at $when (0, or ahead of now,
    # is now): last_active moves forward only, by ACTIVE_STEP at least; a row
    # with no first sighting has it now.
    method Active {row when} {
        set now [tacky::clock seconds]
        if {$when <= 0 || $when > $now} { set when $now }
        if {![dict get $row first_seen]} { dict set row first_seen $now }
        set last [dict get $row last_active]
        if {!$last || $when - $last >= $::xmpp::client::omemo::ACTIVE_STEP} { dict set row last_active $when }
        return $row
    }

    # Forget a device of $jid: under $p its session, bundle, heal window and
    # answered exchange; with no profile all of them and its row, so the id's
    # next sighting is a first one.
    method ForgetDevice {jid dev {p ""}} {
        foreach q [expr {$p eq "" ? {legacy v2} : [list $p]}] {
            dict unset Bundles [list $jid $dev $q]
            incr Facts
            dict unset HealAt [list $jid $dev $q]
            dict unset HealResends [list $jid $dev $q]
            dict unset Answered [list $jid $dev $q]
            $self SetSession $jid $dev "" $q
            $self Save [list session $jid $dev $q]
        }
        if {$p in {"" legacy}} { dict unset LegacyPending [list $jid $dev] }
        if {$p eq ""} {
            $self PutRow $jid $dev ""
            $self NoteHeard $jid $dev
            if {$jid eq $accountJid && [dict exists $OwnResources $dev]} {
                dict unset OwnResources $dev
                catch {$self DeleteRows $::xmpp::client::omemo::MODULE [list resource/$dev]}
            } elseif {[dict exists $PeerResources [list $jid $dev]]} {
                dict unset PeerResources [list $jid $dev]
                catch {$self DeleteRows $::xmpp::client::omemo::MODULE [list resource/$jid/$dev]}
            }
        }
    }

    # A message from $from (a full JID) under the OMEMO device $sid, sent at
    # $when (0 for now). Ours: a sent carbon, a copy from another resource,
    # the archive's. A peer's (since 1.3.10): a 1:1 message of theirs, live,
    # carbon-copied or archived, never a room's (its from is the room's). The
    # device's resource as last seen, so a host can tell which session is
    # which device and name a device by its client (presence caps). Display
    # only, never a trust input: any resource of an account may put any sid
    # in a header, so it is noted only once the message opened under that
    # device's session (DispatchDecrypt, decryptForwarded) and only for a
    # device on one of that account's lists (a peer's: or with a row here,
    # which an opened message makes), never one a stanza made up.
    # The newest sighting wins (an older archived copy moves nothing); the
    # row is written when the resource changes or the time by ACTIVE_STEP.
    method NoteResource {from sid when} {
        if {[catch {jid resource $from} res] || $res eq "" || ![isDeviceId $sid]} return
        if {[catch {jid norm [jid bare $from]} jid] || $jid eq ""} return
        set sid [expr {$sid + 0}]
        set own [expr {$jid eq $accountJid}]
        if {$own && $sid == $Device} return
        set listed 0
        foreach p {legacy v2} {
            if {$sid in [dict getdef $Lists [list $jid $p] {}]} { set listed 1 }
        }
        # A peer's device whose message opened has its row (last_active),
        # its list perhaps not read yet: the first message of a session
        # comes before it.
        if {!$own && [dict exists $Devs $jid $sid]} { set listed 1 }
        if {!$listed} return
        set now [tacky::clock seconds]
        if {$when <= 0 || $when > $now} { set when $now }
        set old [expr {$own ? [dict getdef $OwnResources $sid {}]
            : [dict getdef $PeerResources [list $jid $sid] {}]}]
        if {$old ne ""} {
            set at [dict get $old at]
            if {$when < $at} return
            if {[dict get $old resource] eq $res
                    && $when - $at < $::xmpp::client::omemo::ACTIVE_STEP} return
        }
        set v [dict create resource $res at $when]
        if {$own} {
            dict set OwnResources $sid $v
            set row resource/$sid
        } else {
            dict set PeerResources [list $jid $sid] $v
            set row resource/$jid/$sid
        }
        if {[catch {$self PutText $::xmpp::client::omemo::MODULE $row $v} err]} {
            jlog warn "OMEMO: device $sid's resource not stored: $err"
        }
    }

    # Our other device last seen sending from $resource, 0 for none.
    method deviceAt {resource} {
        set best 0
        set seen -1
        dict for {dev v} $OwnResources {
            if {[dict get $v resource] ne $resource || [dict get $v at] <= $seen} continue
            set best $dev
            set seen [dict get $v at]
        }
        return $best
    }

    # The resource fields of device $dev of $jid, our own by default
    # (trust_list, own_devices): this device's bound resource now, another's
    # as last seen.
    method ResourceOf {dev {jid ""}} {
        if {$jid ne "" && $jid ne $accountJid} {
            set v [dict getdef $PeerResources [list $jid $dev] {}]
        } elseif {$Keys ne "" && $dev == $Device} {
            set res ""
            catch {set res [jid resource [$client cget -jid]]}
            return [list resource $res resource_seen [expr {$res eq "" ? 0 : [tacky::clock seconds]}]]
        } else {
            set v [dict getdef $OwnResources $dev {}]
        }
        if {$v eq ""} { return [list resource "" resource_seen 0] }
        list resource [dict get $v resource] resource_seen [dict get $v at]
    }

    # Sign $bytes as this device (XEP-0384's Sig(IK, data)), for chatsync.
    method sign {bytes} { tacky::omemo::ratchet store sign $Keys $bytes }

    # Whether $sig is $jid/$dev's signature over $bytes under the key we hold
    # for it (ours for this device): ok, bad, or unknown with no key held.
    method verify {jid dev bytes sig} {
        if {$jid eq $accountJid && $dev == $Device} {
            set key [tacky::omemo::ratchet store identity $Keys]
        } else {
            set key [dict getdef [$self Row $jid $dev] key ""]
            if {$key eq ""} { return unknown }
            set key [binary decode hex $key]
        }
        if {[catch {tacky::omemo::ratchet verify $key $bytes $sig} ok] || !$ok} { return bad }
        return ok
    }

    # A MUX voice call's binding of our call key to this device's identity
    # (muxvoice, mux-voice-omemo-0): {jid J device D sig SIG}, $bytes signed
    # as `sign` does (XEdDSA under the 0.3 form of the identity, the form
    # every device's row keeps); "" without an identity.
    # megolm/0's binding of a Megolm device to an OMEMO device
    # (matrix.tcl, megolm-0 §8.3). This device's identity key as its rows
    # keep it (32 bytes), "" without one; a peer device's, "" when we hold
    # no key of it; and the user's word on a bound device carried over: a
    # Megolm verification verifies the OMEMO device (an own one only by a
    # SAS or the cross-signing chain), a block untrusts it.
    method MegolmIdentity {} {
        if {!$HaveExtension || $Keys eq "" || $accountJid eq ""} { return "" }
        tacky::omemo::ratchet store identity $Keys
    }
    method MegolmIdentityOf {jid dev} {
        if {!$HaveExtension || $Keys eq ""} { return "" }
        if {$jid eq $accountJid && $dev == $Device} { return [tacky::omemo::ratchet store identity $Keys] }
        set key [dict getdef [$self Row $jid $dev] key ""]
        if {$key eq ""} { return "" }
        binary decode hex $key
    }
    # COMPARED 0 (a bare tap, matrix trust's `manual`) never trusts a
    # device of the account's own: only a comparison does (OWN_VERIFY,
    # since 1.4.0; pte_seal OwnDeviceVerified).
    method MegolmVerified {jid dev compared} {
        if {!$compared && ([catch {jid norm [jid bare $jid]} b] || $b eq $accountJid)} return
        set row [$self Row $jid $dev]
        if {$row eq "" || [dict get $row trust] eq "compromised"} return
        if {[TrustLevel $row] eq "verified"} return
        $self SetTrust -jid $jid -device $dev -state trusted
    }
    method MegolmBlocked {jid dev} {
        set row [$self Row $jid $dev]
        if {$row eq "" || [dict get $row trust] in {untrusted compromised}} return
        $self SetTrust -jid $jid -device $dev -state untrusted
    }
    # The user took back what was decided of the device on the Megolm side:
    # its refusal here too, and, unless they verify it (VERIFIES 1), its
    # verification. Blind trust, no decision of theirs, stays.
    method MegolmUndecided {jid dev verifies} {
        set row [$self Row $jid $dev]
        if {$row eq ""} return
        if {[dict get $row trust] eq "untrusted" || (!$verifies && [TrustLevel $row] eq "verified")} {
            $self SetTrust -jid $jid -device $dev -state undecided
        }
    }
    # A chat turned to Megolm has one mode (megolm-0 §5.1): its OMEMO
    # switch off, where it has one.
    method MegolmTookOver {jid} {
        if {[$self IsRoom $jid] && [$self IsChannel [roomOf $jid]]} return
        catch {$self set_enabled -jid $jid -value 0}
    }

    # This device's id for a call key's binding, "" without an identity.
    method VoiceDevice {} {
        if {!$HaveExtension || $Keys eq "" || $accountJid eq ""} { return "" }
        return $Device
    }

    method VoiceSign {bytes} {
        if {!$HaveExtension || $Keys eq "" || $accountJid eq ""} { return "" }
        if {[catch {$self sign $bytes} sig]} { return "" }
        dict create jid $accountJid device $Device sig $sig
    }

    # What $jid/$dev's signature over a call key ($bytes) is worth:
    # {verify ok|bad|unknown trust T verified 0|1}, T the device's trust
    # (trusted, undecided, untrusted, compromised; "" for a device we hold
    # no key of) and verified 1 for a device the user checked (trusted, not
    # by blind trust). A device whose key we lack has its bundles asked
    # ($then, with no arguments, hears when one came); with no $bytes only
    # its key is wanted, and nothing waits for it (WarmKey).
    method VoiceVouch {jid dev bytes sig {then ""}} {
        if {!$HaveExtension || $Keys eq ""} {
            return [dict create verify unknown trust "" verified 0]
        }
        set v [$self verify $jid $dev $bytes $sig]
        if {$v eq "unknown"} {
            set now [tacky::clock milliseconds]
            if {$jid ne $accountJid && $now - [dict getdef $VoiceAsked [list $jid $dev] -60000] >= 60000} {
                dict set VoiceAsked [list $jid $dev] $now
                if {$bytes eq ""} {
                    $self WarmKey $jid $dev $then
                    return [dict create verify unknown trust "" verified 0]
                }
                foreach p {v2 legacy} {
                    catch {$self FetchBundle $jid $dev $p \
                        [list apply {{then args} { if {$then ne ""} { catch {{*}$then} } }} $then]}
                }
            }
            return [dict create verify unknown trust "" verified 0]
        }
        set row [$self Row $jid $dev]
        set trust [dict getdef $row trust ""]
        if {$jid eq $accountJid && $dev == $Device} { set trust trusted }
        set verified [expr {$v eq "ok" && $trust eq "trusted" && ![dict getdef $row blind 0]}]
        dict create verify $v trust $trust verified $verified
    }

    # A device of $jid claims $key, not its pin, while blind trust still
    # decides for $jid (on, no device of $jid verified): taken, as
    # Conversations does. A device the user never looked at (undecided,
    # trusted blind, or compromised by an earlier change) is no more to be
    # believed under its old key than a new device id, which blind trust takes
    # on sight; stopping at the change left every reinstall of a peer's client
    # compromised for good. As accept_identity does, the old key's sessions
    # and bundles go and the device starts over undecided under $key. Refused
    # (0) once the user verified a device of $jid, and for a device the user
    # checked or refused; KeyChanged keeps those. 1 when taken.
    # AutoAcceptKey as Unwrap asks it: never for our own JID, whose devices'
    # keys come from our own device list and bundles only (a message from
    # "our own device" is whoever can put one
    # before us); $keep, the session Unwrap is reading under $p, is held out
    # of ForgetDevice's reach and put back.
    method MayAutoAccept {jid dev key {keep ""} {p ""}} {
        if {$jid eq $accountJid} { return 0 }
        if {$keep eq ""} { return [$self AutoAcceptKey $jid $dev $key] }
        dict unset Sessions [list $jid $dev $p]
        set taken [$self AutoAcceptKey $jid $dev $key]
        dict set Sessions [list $jid $dev $p] $keep
        return $taken
    }

    method AutoAcceptKey {jid dev key} {
        if {![$self blind_trust] || [$self AnyVerified $jid]} { return 0 }
        set row [$self Row $jid $dev]
        if {$row eq ""} { return 0 }
        set before [dict get $row trust]
        if {$before eq "untrusted" || ($before eq "trusted" && ![dict getdef $row blind 0])} { return 0 }
        foreach q {legacy v2} { $self ForgetDevice $jid $dev $q }
        $self PutRow $jid $dev [dict remove [dict replace $row key $key trust undecided new_key ""] key_v2 blind]
        $self NoteVerified $jid $dev undecided
        $self RetryDecisions $jid $dev
        jlog inform "OMEMO $jid/$dev: identity key changed; taken under blind trust"
        $client emit omemo <FingerprintChanged> -jid $jid -device $dev -fingerprint $key
        if {$before ne "undecided"} {
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state undecided
        }
        $self EmitTrustList $jid
        return 1
    }

    # A device of $jid claims $key, not its pin. The key is never pinned here:
    # it is recorded as new_key for the user to accept, an undecided device
    # (which blind trust alone was encrypting to) becomes compromised, and a
    # trusted or untrusted one keeps the user's choice on its old key, so
    # whoever can send from the peer's JID or serve its bundle cannot undo
    # that choice. Whether the row changed.
    # $fromMessage: the claim came in a message (Unwrap), not from a bundle.
    # For our own JID such a claim is whoever can put a message before us
    # (a gateway's archive, a carbon the server forges): it is recorded as
    # new_key, but one of our own devices is never marked compromised by it;
    # our own devices' keys come from our own device list and bundles only.
    method KeyChanged {jid dev key {fromMessage 0}} {
        set row [$self Row $jid $dev]
        set trust [dict get $row trust]
        if {$trust eq "undecided" && !($fromMessage && $jid eq $accountJid)} { set trust compromised }
        set new [dict replace $row trust $trust new_key $key]
        if {$new eq $row} { return 0 }
        $self RetryDecisions $jid $dev
        jlog warn "OMEMO $jid/$dev: identity key changed; [expr {$trust eq [dict get $row trust]
            ? "still $trust, the new key recorded" : "now $trust"}]"
        $self PutRow $jid $dev $new
        return 1
    }

    # A device of $jid claims $key, not its pin, in a message a room said
    # $jid wrote (Unwrap's $relayed, invariant 6): the room's word, so no
    # trust moves and nothing is told; the key is recorded as new_key only
    # where the row holds none, so a key change a bundle or the peer's own
    # server brought is never written over. Whether the row changed.
    method ClaimedKey {jid dev key} {
        set row [$self Row $jid $dev]
        if {$row eq "" || [dict getdef $row new_key ""] ne ""} { return 0 }
        jlog warn "OMEMO $jid/$dev: a room message claims another identity key than the pin;\
            not read, trust unchanged, the claimed key recorded"
        $self PutRow $jid $dev [dict replace $row new_key $key]
        $self RetryDecisions $jid $dev
        return 1
    }

    # Tell the host a device's key changed (KeyChanged): <FingerprintChanged>
    # with the key it claims, and <TrustChanged> when that made it
    # compromised.
    method OnIdentityChanged {jid dev} {
        set row [$self Row $jid $dev]
        $client emit omemo <FingerprintChanged> -jid $jid -device $dev \
            -fingerprint [dict getdef $row new_key ""]
        if {[dict getdef $row trust ""] eq "compromised"} {
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state compromised
        }
        $self EmitTrustList $jid
    }

    # <TrustList> for $jid, and for each room it reads. $defer 1 (a list or
    # a bundle in, nothing decided) has each room's told once at idle
    # (RoomChanged): a room's list is every member's devices, and joining a
    # room of M members brings M lists, which told one by one were M lists
    # of up to M members each. A key or trust that changed is told at once.
    method EmitTrustList {jid {defer 0}} {
        dict unset JidsDirty $jid
        dict set TrustToldAt $jid [tacky::clock milliseconds]
        $client emit omemo <TrustList> -jid $jid -trustList [$self trust_list -jid $jid]
        # A trust decision or a list moves the versions a send would use.
        $self RefreshChatState $jid
        foreach room [$self RoomsOf $jid] {
            if {![dict exists $Rooms $room]} continue
            if {$defer} {
                $self RoomChanged $room
            } else {
                $client emit omemo <TrustList> -jid $room -trustList [$self trust_list -jid $room]
                $self EmitRoomStatus $room
            }
        }
    }

    # $room's <TrustList> and status told at idle, once for a burst of
    # changes (muc's PeopleChanged does the same for its people); $warm 1
    # has its members' lists fetched first (OnMucMembers).
    method RoomChanged {room {warm 0}} {
        dict set RoomsDirty $room [expr {$warm || [dict getdef $RoomsDirty $room 0]}]
        $self FlushSoon
    }

    # What waits is looked at once at idle, or after $ms (what TellHeld
    # held); an idle look comes before a later one.
    method FlushSoon {{ms idle}} {
        if {$RoomsFlushToken ne ""} {
            if {$ms ne "idle" || !$HeldLook} return
            tacky::clock after cancel $RoomsFlushToken
        }
        set HeldLook [expr {$ms ne "idle"}]
        set RoomsFlushToken [tacky::clock after $ms [mymethod FlushRooms]]
    }

    method FlushRooms {} {
        set RoomsFlushToken ""
        set wait 0
        foreach jid [dict keys $JidsDirty] {
            set held [$self TellHeld $jid [dict exists $BundlesOf $jid]]
            if {!$held} { $self FlushJid $jid } elseif {$held > $wait} { set wait $held }
        }
        foreach room [dict keys $RoomsDirty] {
            # Who its members are is told at once, as muc tells its people:
            # only what lists and bundles bring is held.
            set members [dict get $RoomsDirty $room]
            $self WarmRoom $room
            set held 0
            if {!$members} { set held [$self TellHeld $room [expr {![$self RoomSettled $room]}]] }
            if {!$held} { $self FlushRoom $room } elseif {$held > $wait} { set wait $held }
        }
        if {$wait} { $self FlushSoon $wait }
    }

    # How long (ms) the telling of $key's trust list is held: 0 when nothing
    # of it is on its way ($coming), or it was not told in TRUST_TELL_MS.
    method TellHeld {key coming} {
        if {!$coming || ![dict exists $TrustToldAt $key]} { return 0 }
        set gone [expr {[tacky::clock milliseconds] - [dict get $TrustToldAt $key]}]
        set every $::xmpp::client::omemo::TRUST_TELL_MS
        expr {$gone >= 0 && $gone < $every ? $every - $gone : 0}
    }

    # $jid's <TrustList>, if it waits.
    method FlushJid {jid} {
        if {![dict exists $JidsDirty $jid]} return
        dict unset JidsDirty $jid
        $self EmitTrustList $jid 1
    }

    # The lists of $room's members fetched, when it is marked for that.
    method WarmRoom {room} {
        if {![dict getdef $RoomsDirty $room 0]} return
        dict set RoomsDirty $room 0
        if {![dict exists $Rooms $room] || $Keys eq "" || [llength [$self RoomReasons $room]]} return
        foreach jid [$self RoomMembers $room] {
            if {[catch {$self WarmMember $jid} err]} { jlog warn "OMEMO $room: $jid's device lists not asked: $err" }
        }
    }

    # $room's <TrustList> and status, if they wait for the idle flush: told
    # now, and no longer at idle. A send calls it before it is told as sent
    # (PlanRoom), so the room's list never trails the devices a message went
    # to; what changes meanwhile marks the room again.
    method FlushRoom {room} {
        if {![dict exists $RoomsDirty $room]} return
        $self WarmRoom $room
        dict unset RoomsDirty $room
        # Left meanwhile: nothing to tell (OnMucLeft drops it too).
        if {![dict exists $Rooms $room]} return
        if {[catch {
            $client emit omemo <TrustList> -jid $room -trustList [$self trust_list -jid $room]
            dict set TrustToldAt $room [tacky::clock milliseconds]
            $self EmitRoomStatus $room
        } err]} {
            jlog warn "OMEMO $room: its trust list and status not told: $err"
        }
    }

    # =====================================================================
    # Outgoing
    # =====================================================================

    # The <encrypted/> nodes of a message to $chatJid, in wire order, or
    # raises TACKY_OMEMO_NOT_READY (keys being fetched: the caller keeps the
    # row pending and retries on omemo:<SessionReady>, <DevicelistResolved> or
    # <SelfReady>) or TACKY_OMEMO_TERMINAL (no fetch would help; a chat
    # whose peer no device reaches for its trust raises {TACKY_OMEMO_TERMINAL
    # UNDECIDED} when a key awaits the user's decision, {TACKY_OMEMO_TERMINAL
    # UNTRUSTED} when every one was distrusted, the message saying which, as
    # the row's fail_text). Each device
    # gets one key under the profile Plan chose; devices of both kinds get the
    # double envelope, the 0.3 element first, each under its own payload key.
    # 0.3 encrypts the body text alone, so `extra` (what an envelope carries
    # beside the body: a share, a <replace/>) goes beside its ciphertext,
    # which is message.tcl's (BuildMessageStanza); :2's envelope holds the
    # body and `extra` (SceSeal). A room's chat (room@service?join) is planned
    # by PlanRoom, and its envelope addressed to the room.
    method encrypt_message {chatJid plaintext {extra {}}} {
        set LastLeftOut {}
        if {[string match {*\?join} $chatJid]} {
            set to [roomOf $chatJid]
            set r [$self PlanRoom $to [$self ModeProfiles $to]]
        } else {
            set to [jid bare $chatJid]
            set r [$self PlanWith $chatJid [$self ModeProfiles $chatJid]]
        }
        set out {}
        set ps [lsort -unique [lmap t [dict get $r targets] { lindex $t 2 }]]
        foreach p {legacy v2} {
            if {$p ni $ps} continue
            if {[prof $p envelope]} {
                set payload [$self SceSeal \
                    [list [j body -ns $::xmpp::client::omemo::NS_CLIENT -body $plaintext] {*}$extra] $to]
            } else {
                set payload [encoding convertto utf-8 $plaintext]
            }
            lappend out [$self Element $r $p [tacky::omemo::ratchet payload seal $payload {*}[popt $p]]]
        }
        set LastLeftOut [dict getdef $r left_out {}]
        return $out
    }

    # The OMEMO 2 element of a message to $chatJid whose envelope holds
    # $content and no <body/> (the sealed form of a XEP-0466 negotiation,
    # which PlainOf reads), or "" when the plan reaches
    # a device under 0.3, which has no envelope to read it from. Planned as
    # encrypt_message plans; raises as it does. With $ownLegacyOk a device
    # of our own account under 0.3 does not count: it is left out of the
    # element and the peer side alone decides (a retraction, whose bare
    # clear <retract/> beside the element reaches such a device by carbon).
    # With $ownLegacyOk "all" every device under 0.3 is left out, and ""
    # comes only when no device under OMEMO 2 is reached (chats.tcl: a
    # shared pin sealed for the OMEMO 2 devices, its clear copy beside for
    # the rest; ephemeral.tcl's timer likewise); last_bodiless_legacy then says whether one was.
    method encrypt_bodiless {chatJid content {ownLegacyOk 0}} {
        set LastBodilessLegacy 0
        if {[string match {*\?join} $chatJid]} {
            set to [roomOf $chatJid]
            set r [$self PlanRoom $to [$self ModeProfiles $to]]
        } else {
            set to [jid bare $chatJid]
            set r [$self PlanWith $chatJid [$self ModeProfiles $chatJid]]
        }
        set all [expr {$ownLegacyOk eq "all"}]
        if {$all || [string is true -strict $ownLegacyOk]} {
            set own [jid norm $accountJid]
            set kept [lmap t [dict get $r targets] {
                if {[lindex $t 2] eq "legacy" && ($all || [jid norm [lindex $t 0]] eq $own)} continue
                set t
            }]
            if {[llength $kept] != [llength [dict get $r targets]]} {
                jlog debug "OMEMO bodiless -> $to: [expr {[llength [dict get $r targets]] - [llength $kept]}]\
                    [expr {$all ? "" : "own "}]device(s) on 0.3 left out"
                dict set r targets $kept
                set LastBodilessLegacy 1
            }
        }
        if {[lsort -unique [lmap t [dict get $r targets] { lindex $t 2 }]] ne "v2"} { return "" }
        $self Element $r v2 [tacky::omemo::ratchet payload seal [$self SceSeal $content $to] {*}[popt v2]]
    }

    # The members the last encrypt_message to a room left out (PlanRoom), as
    # bare JIDs; empty after a chat's or one that reached every member.
    # message.tcl reads it right after building a stanza, for the row's
    # omemo_left_out.
    method last_left_out {} { return $LastLeftOut }
    method last_bodiless_legacy {} { return $LastBodilessLegacy }

    # The <encrypted/> under $p of what `payload seal` made, its key wrapped
    # for the plan's targets.
    method Element {r p sealed} {
        encToNode [dict create profile $p sender_device $Device \
            keys [$self Wrap [dict get $r targets] $p [dict get $sealed key_material]] \
            iv [dict getdef $sealed iv ""] payload [dict get $sealed ciphertext]]
    }

    # One <encrypted/> under OMEMO 0.3, for what has no envelope: a call's
    # DTLS fingerprint (calls.tcl), opened by decryptElement. Raises as
    # encrypt_message does, and {TACKY_OMEMO_TERMINAL MODE} for a chat set to
    # OMEMO 2 alone -- unless $anyMode: a group-call leg's seal, which the
    # 1:1 chat's settings have no say over (calls.tcl WantsOmemo), and which
    # the draft seals under 0.3 alone.
    method encrypt {chatJid plaintext {anyMode 0}} {
        set sealed [tacky::omemo::ratchet payload seal [encoding convertto utf-8 $plaintext]]
        $self Element [$self LegacyPlan $chatJid $anyMode] legacy $sealed
    }
    method encryptAnyMode {chatJid plaintext} { $self encrypt $chatJid $plaintext 1 }

    # The plan of a send only OMEMO 0.3 can carry: refused under mode
    # modern unless $anyMode.
    method LegacyPlan {chatJid {anyMode 0}} {
        set room [string match {*\?join} $chatJid]
        set bare [if {$room} {roomOf $chatJid} else {jid bare $chatJid}]
        if {!$anyMode && "legacy" ni [$self ModeProfiles $bare]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL MODE} \
                "$bare is set to OMEMO 2 alone, and this is sent under OMEMO 0.3"
        }
        if {$room} { return [$self PlanRoom $bare legacy] }
        return [$self PlanWith $chatJid legacy]
    }

    # The XEP-0420 envelope of an OMEMO 2 payload, as bytes: $content in
    # <content/> with the affixes XEP-0384 asks for, <rpad/>, <from/> us,
    # <to/> $to (the peer or the room) and <time/> (Contract B,
    # tacky::xmpp::sce).
    method SceSeal {content to {time 1}} {
        set env [::tacky::xmpp::sce::wrap $content -to $to -from $accountJid -time $time -rpad 1]
        return [::tacky::xmpp::sce::serialize $env]
    }

    # Nothing is encrypted from this device while a list of ours that is to
    # name it waits for our bundles (ListHeld): a peer finds a sender by our
    # lists, and one that read them before we are on them cannot open what
    # we sent. ReleaseOwnList's <SelfReady> wakes the sends held.
    method RequireOwnListed {} {
        dict for {p waiting} $ListHeld {
            if {$waiting eq "1" && !$Retired
                    && $Device ni [dict getdef $Lists [list $accountJid $p] {}]} {
                return -code error -errorcode TACKY_OMEMO_NOT_READY \
                    "our device is not on our $p device list yet"
            }
        }
    }

    # The plan for $chatJid's devices and ours under $ps, or raise as
    # encrypt_message does. A list still to come is fetched and holds the
    # send; so are missing bundles, ahead of the queue. A peer reached by no
    # device is asked for its bundles once more before the send fails
    # (RefetchForSend).
    method PlanWith {chatJid ps} {
        if {$Keys eq ""} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "OMEMO account not initialised yet"
        }
        set chatJid [jid bare $chatJid]
        $self RequireOwnListed
        # Our own lists and the plan take every profile allowed, so our
        # devices are reached whichever the peer's speak.
        $self RequirePeerDevices $chatJid $ps
        foreach p $ps {
            if {![dict exists $Lists [list $accountJid $p]]} {
                $self FetchDevicelist $accountJid $p
                return -code error -errorcode TACKY_OMEMO_NOT_READY "own $p device list not fetched yet"
            }
        }
        set r [$self Plan [list $chatJid] $ps]
        switch -- [dict get $r status] {
            ok {
                jlog debug "OMEMO encrypt -> $chatJid: [llength [dict get $r targets]] device(s)\
                    ([join [lmap t [dict get $r targets] { lindex $t 2 }] { }])"
                return $r
            }
            not_ready {
                $self FetchMissing $r 1
                jlog debug "OMEMO encrypt -> $chatJid: not ready\
                    ([llength [dict get $r missing_bundles]] bundle(s),\
                     [llength [dict get $r missing_device_lists]] list(s) to fetch)"
                return -code error -errorcode TACKY_OMEMO_NOT_READY "fetching keys for $chatJid"
            }
        }
        # A device may only not have published its bundle when we asked.
        if {[$self RefetchForSend $chatJid $ps]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "fetching keys for $chatJid again"
        }
        if {[llength [lsearch -all -index 2 -exact [dict get $r left] downgrade]]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL DOWNGRADE} \
                "no usable recipients for $chatJid: its OMEMO 2 keys are withheld"
        }
        # Every device of the peer left out for its trust: say which, so the
        # user can settle it (a key awaiting a decision first: that one is
        # theirs to make, where a distrusted one was made).
        set peerLeft [lsearch -all -inline -exact -index 0 [dict get $r left] $chatJid]
        set undecided [lsearch -all -inline -exact -index 2 $peerLeft undecided]
        if {[llength $undecided]} {
            set n [llength $undecided]
            return -code error -errorcode {TACKY_OMEMO_TERMINAL UNDECIDED} \
                "no usable recipients for $chatJid: [expr {$n == 1 ? "its device's key awaits" : "$n of its devices' keys await"}]\
                 a trust decision[expr {[$self blind_trust] ? "" : " (blind trust is off)"}]"
        }
        if {[llength $peerLeft] && [llength [lsearch -all -inline -not -regexp -index 2 $peerLeft {^(untrusted|compromised)$}]] == 0} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL UNTRUSTED} \
                "no usable recipients for $chatJid: none of its devices is trusted"
        }
        return -code error -errorcode TACKY_OMEMO_TERMINAL "no usable recipients for $chatJid"
    }

    # Fetch what a plan said is missing; bundles first in the queue when
    # $urgent.
    method FetchMissing {r urgent} {
        foreach entry [dict get $r missing_device_lists] {
            lassign $entry jid p
            $self FetchDevicelist $jid $p
        }
        foreach entry [dict get $r missing_bundles] {
            lassign $entry jid dev p
            $self FetchBundle $jid $dev $p {} $urgent
        }
    }

    # A key transport for $peerBare's devices (XEP-0396, JET over OMEMO): an
    # <encrypted/> without payload wrapping a fresh $keyLen-byte file key, its
    # IV in the header's <iv/>, which only 0.3's element has. Returns {enc
    # NODE key K iv V}: the node goes in the Jingle <security/>, K and V seal
    # the file (tacky::omemo::media_encrypt_with). Under a mode that allows
    # :2, a device of the peer on its :2 list, or proven to speak :2 and
    # off it (Downgraded), is left out: it gets
    # JET-OMEMO 2 or no key (docs/proposals/jet-omemo-2.md, section 8),
    # and a peer with no other device fails {TACKY_OMEMO_TERMINAL
    # DOWNGRADE}.
    method keyTransport {peerBare {keyLen 16}} {
        set key [tacky::crypto::random $keyLen]
        set iv [tacky::crypto::random 12]
        set peer [jid bare $peerBare]
        set r [$self LegacyPlan $peer]
        if {"v2" in [$self ModeProfiles $peer]} {
            set v2 [dict getdef $Lists [list $peer v2] {}]
            set kept [lmap t [dict get $r targets] {
                if {[lindex $t 0] eq $peer && ([lindex $t 1] in $v2
                        || [$self Downgraded $peer [lindex $t 1]])} continue
                set t
            }]
            if {[lsearch -exact -index 0 $kept $peer] < 0} {
                return -code error -errorcode {TACKY_OMEMO_TERMINAL DOWNGRADE} \
                    "every device of $peer is on its OMEMO 2 list: no XEP-0396 key for it"
            }
            dict set r targets $kept
        }
        set enc [$self Element $r legacy [dict create key_material $key iv $iv ciphertext ""]]
        return [dict create enc $enc key $key iv $iv]
    }

    # A peer's key transport opened with a message's rules (DoDecrypt).
    # Returns {status ok key K iv V device D trust T fingerprint F}, or
    # {status S reason R device D ...}: not_for_us, untrusted, duplicate,
    # no_session, crypto (not healed for a key transport), not_ready, refused.
    method openKeyTransport {encNode peerJid} {
        # As a message's sender is spelled (message.tcl SenderOf): the rows
        # are kept under the prepared JID.
        set peer [jid norm [jid bare $peerJid]]
        if {$Keys eq ""} {
            return [dict create status not_ready \
                reason "OMEMO account not initialised yet" device ""]
        }
        set r [$self DoDecrypt $encNode $peer 0]
        if {$r eq ""} {
            return [dict create status refused reason "<encrypted/> refused" device ""]
        }
        set dev [dict get $r dev]
        set fp [dict get $r fp]
        set key [dict get $r body]
        if {[dict get $r kind] eq "plaintext"} {
            return [dict create status refused \
                reason "a message with a body, not a key transport" device $dev fingerprint $fp]
        }
        if {[dict get $r kind] ne "keytransport" || $key eq ""} {
            # A payload-less element that does not open is a key transport
            # without a key; why is Unwrap's word.
            set reason [dict get $r status]
            if {$reason eq ""} { set reason [dict get $r kind] }
            return [dict create status $reason reason $reason device $dev fingerprint $fp]
        }
        return [dict create status ok key $key iv [dict get [encFromNode $encNode] iv] \
            device $dev fingerprint $fp trust [$self trustOf $peer $dev]]
    }

    # Whether OMEMO can protect something for $peerJid now: the ratchet is
    # there, the identity loaded, the chat not switched off. tacky_calls asks
    # before it announces its device in a JMI message, which promises to open
    # what comes.
    method usable {peerJid} {
        return [expr {$HaveExtension && $Keys ne "" && [$self IsEnabled $peerJid]}]
    }

    # Whether a call with $peerJid, whose client announced an OMEMO device in
    # its JMI message, is sealed: as `usable`, but the default does not turn
    # it off, since the announcement outweighs a device list the server
    # withholds; only the user's switch does.
    method usableAnnounced {peerJid} {
        if {!$HaveExtension || $Keys eq ""} { return 0 }
        set v [$self ExplicitChoice $peerJid]
        if {$v ne ""} { return $v }
        return 1
    }

    # Whether a device of $peerJid (bare) on record here has an OMEMO 2
    # key: a chat known to be on OMEMO 2, kept across connections (rows),
    # while its lists are fetched again. message.tcl's SealedSignal holds a
    # signal for such a chat rather than send it in the clear.
    method onV2 {peerJid} {
        if {$Keys eq ""} { return 0 }
        dict for {d row} [dict getdef $Devs [jid bare $peerJid] {}] {
            if {[dict getdef $row key_v2 ""] ne ""} { return 1 }
        }
        return 0
    }

    # Whether the identity is loaded: before that no device's trust is known.
    method IdentityLoaded {} { expr {$Keys ne ""} }

    # The trust in a device of a peer, "" for one never seen.
    method trustOf {peerJid dev} {
        if {$Keys eq ""} { return "" }
        dict getdef [$self Row [jid bare $peerJid] $dev] trust ""
    }

    # Whether the device whose pin is $fp, which sent a row, is one the user
    # does not trust now (Message.untrusted_sender): not Usable. Looked for
    # among $jid's devices when we hold any (a 1:1 peer, ourselves), else
    # everyone's (a room's row names an occupant). 0 for a key no device holds
    # any more.
    method senderUntrusted {jid fp} {
        if {$Keys eq "" || $fp eq ""} { return 0 }
        set jids [if {[dict exists $Devs $jid]} {list $jid} else {dict keys $Devs}]
        foreach j $jids {
            dict for {dev row} [dict get $Devs $j] {
                if {[dict getdef $row key ""] ne $fp} continue
                return [expr {![$self Usable $j $dev [$self AnyVerified $j]]}]
            }
        }
        return 0
    }

    # An <encrypted/> not in a <message/> (a call's DTLS fingerprint) opened
    # with a message's rules: the same sessions, trust and heal. The result
    # names the sealing device and its trust, which a "verified" badge is made
    # of; one that did not open carries the ratchet's `cause` (DoDecrypt's
    # status: crypto and no_session are a broken session, which is healing).
    # `plaintext` is the payload's text, under OMEMO 2 its envelope's <body/>;
    # `content` is what else the envelope's <content/> held and `has_body`
    # whether it had a <body/> ({} and 1 under 0.3, whose payload is text).
    method decryptElement {encNode peerJid} {
        # As a message's sender is spelled (message.tcl SenderOf): the rows
        # are kept under the prepared JID.
        set peer [jid norm [jid bare $peerJid]]
        if {$Keys eq ""} {
            return [dict create status not_ready \
                reason "OMEMO account not initialised yet" device ""]
        }
        set r [$self DoDecrypt $encNode $peer 0]
        if {$r eq ""} {
            return [dict create status refused reason "<encrypted/> refused" device ""]
        }
        set kind [dict get $r kind]
        set body [dict get $r body]
        set dev [dict get $r dev]
        if {$kind ne "plaintext"} {
            set reason [if {$body ne ""} {string cat $body} else {string cat $kind}]
            return [dict create status $kind reason $reason device $dev fingerprint [dict get $r fp] \
                cause [dict getdef $r status ""]]
        }
        return [dict create status ok plaintext $body device $dev fingerprint [dict get $r fp] \
            trust [$self trustOf $peer $dev] content [dict get $r content] \
            has_body [expr {[dict exists $r envelope] ? [dict get $r envelope has_body] : 1}]]
    }

    # An OMEMO 2 element for $peerBare's devices (and ours) whose XEP-0420
    # envelope holds $content, a list of nodes, as <content/>: what a 1:1
    # message under mode modern carries, with no body unless $content has
    # one. jinglefile seals two things in it: JET-OMEMO 2's transport secret
    # (https://ns.another.im/jingle/jet-omemo/2, docs/proposals/jet-omemo-2.md) and a
    # file session's DTLS fingerprint. Raises as encrypt_message does, and
    # {TACKY_OMEMO_TERMINAL MODE} for a chat set to OMEMO 0.3 alone.
    method encrypt_content {peerBare content} {
        set peer [jid bare $peerBare]
        if {"v2" ni [$self ModeProfiles $peer]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL MODE} \
                "$peer is set to OMEMO 0.3 alone, and this is sent under OMEMO 2"
        }
        set r [$self PlanWith $peer v2]
        set sealed [tacky::omemo::ratchet payload seal [$self SceSeal $content $peer] -profile v2]
        return [$self Element $r v2 $sealed]
    }

    # The OMEMO 2 element of a message to a chat ($chatJid, a
    # contact's bare JID or room@service?join) whose envelope holds $content
    # alone, no <body/>: groupcall.tcl's XEP-0482 call invites and
    # answers, which have nowhere to go under 0.3, whose element
    # seals a body's text and nothing else. Keyed for the devices on :2
    # lists alone, the chat's and ours; one on the 0.3 list alone is left
    # out (a room's member with no :2 device is left out as PlanRoom leaves
    # one out). Before a contact's plan every list the chat's mode allows
    # is fetched, so that a caller can tell a contact with no OMEMO at all
    # (DefaultPlaintext) from one whose devices speak 0.3 alone. Raises
    # TACKY_OMEMO_NOT_READY (keys being fetched), {TACKY_OMEMO_TERMINAL
    # MODE} for a chat set to 0.3 alone, or another TACKY_OMEMO_TERMINAL
    # when no :2 device of the chat's can be reached.
    method encrypt_envelope {chatJid content} {
        lassign [$self EnvelopePlan $chatJid] to r
        $self Element $r v2 [tacky::omemo::ratchet payload seal \
            [$self SceSeal $content $to] {*}[popt v2]]
    }

    # Whether encrypt_envelope would seal for $chatJid now: "" when it
    # would, else {errorcode message} of what it would raise. Plans, fetches
    # what is missing, encrypts nothing.
    method envelope_check {chatJid} {
        if {[catch {$self EnvelopePlan $chatJid} err opts]} {
            return [list [dict get $opts -errorcode] $err]
        }
        return ""
    }

    # {to plan} of encrypt_envelope.
    method EnvelopePlan {chatJid} {
        set room [string match {*\?join} $chatJid]
        set to [if {$room} {roomOf $chatJid} else {jid bare $chatJid}]
        set ps [$self ModeProfiles $to]
        if {"v2" ni $ps} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL MODE} \
                "$to is set to OMEMO 0.3 alone, and this is sent under OMEMO 2"
        }
        if {$room} { return [list $to [$self PlanRoom $to v2]] }
        if {$Keys eq ""} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "OMEMO account not initialised yet"
        }
        $self RequirePeerDevices $to $ps
        return [list $to [$self PlanWith $to v2]]
    }

    # The inverse, on an OMEMO 2 element from $peerJid outside a message,
    # opened with a message's rules (DoDecrypt: the same sessions, trust and
    # heal) and its envelope's affixes checked (<from/> the peer, <to/> us).
    # Returns {status ok content L body B device D fingerprint F trust T
    # envelope E}, the envelope's <content/> children but its <body/> in L,
    # that body's text in B, and E {time T to J has_body 0|1} (OpenEnvelope:
    # T and J "" when the envelope had no <time/> or <to/>), or {status S
    # reason R device D ...}: not_ready, refused (not an OMEMO 2 element, or
    # refused unread), or the decrypt_error's word.
    method decrypt_content {encNode peerJid} {
        # As a message's sender is spelled (message.tcl SenderOf): the rows
        # are kept under the prepared JID.
        set peer [jid norm [jid bare $peerJid]]
        if {[profileOf $encNode] ne "v2"} {
            return [dict create status refused reason "not an OMEMO 2 element" device ""]
        }
        if {$Keys eq ""} {
            return [dict create status not_ready \
                reason "OMEMO account not initialised yet" device ""]
        }
        set r [$self DoDecrypt $encNode $peer 0]
        if {$r eq ""} {
            return [dict create status refused reason "<encrypted/> refused" device ""]
        }
        set dev [dict get $r dev]
        if {[dict get $r kind] ne "plaintext"} {
            set reason [dict get $r reason]
            if {$reason eq ""} { set reason [dict get $r kind] }
            return [dict create status [dict get $r kind] reason $reason device $dev \
                fingerprint [dict get $r fp]]
        }
        return [dict create status ok content [dict get $r content] body [dict get $r body] \
            device $dev fingerprint [dict get $r fp] trust [$self trustOf $peer $dev] \
            envelope [dict getdef $r envelope {time "" to "" has_body 0}]]
    }

    # -- XEP-0477: OMEMO 2 as a PTE mechanism ---------------------------------
    #
    # A pubsub item encrypted for $targetJid (XEP-0477, pte.tcl): the OMEMO 2
    # element a 1:1 message would carry under mode modern, its envelope
    # holding $payloadNode as <content/>, wrapped in <encrypted
    # xmlns='urn:xmpp:pte:0' by='<our bare JID>' type='urn:xmpp:omemo:2'/>.
    # Raises as encrypt_message does; never under 0.3, which has no envelope
    # to hold it.
    method encrypt_item {targetJid payloadNode} {
        set target [jid bare $targetJid]
        set r [$self PlanWith $target v2]
        set sealed [tacky::omemo::ratchet payload seal \
            [$self SceSeal [list $payloadNode] $target] -profile v2]
        return [::xmpp::client::pte::wrap [jid bare $accountJid] $::xmpp::client::pte::OMEMO2 \
            [$self Element $r v2 $sealed]]
    }

    # The payload node of a PTE item $fromJid published (a contact's PEP, or
    # ours), opened with a message's rules (DoDecrypt) and its envelope's
    # affixes checked (<from/> $fromJid; <to/> us, or for an item of ours
    # whomever it names); `by` must name $fromJid. The ratchet consumes the
    # key, so an item opens once per device and a second open is {TACKY_PTE
    # duplicate}: a reader keeps what it read (XEP-0477 §4). Errors:
    # {TACKY_PTE MALFORMED|TYPE|BY} for the wrapper, TACKY_OMEMO_NOT_READY
    # with no identity yet, {TACKY_PTE <reason>} when it does not open.
    method decrypt_item {pteNode fromJid} {
        set w [::xmpp::client::pte::unwrap $pteNode]
        if {[dict get $w type] ne $::xmpp::client::pte::OMEMO2} {
            return -code error -errorcode {TACKY_PTE TYPE} "not an OMEMO 2 PTE item"
        }
        set peer [jid norm [jid bare $fromJid]]
        if {[catch {jid norm [dict get $w by]} by] || $by ne $peer} {
            return -code error -errorcode {TACKY_PTE BY} "the item names another publisher"
        }
        set enc [dict get $w inner]
        if {[profileOf $enc] ne "v2"} {
            return -code error -errorcode {TACKY_PTE MALFORMED} "no OMEMO 2 <encrypted/> inside"
        }
        if {$Keys eq ""} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "OMEMO account not initialised yet"
        }
        set r [$self DoDecrypt $enc $peer 0 0 [expr {$peer eq [jid norm $accountJid] ? "*" : ""}]]
        if {$r eq ""} {
            return -code error -errorcode {TACKY_PTE refused} "<encrypted/> refused"
        }
        set content [dict get $r content]
        if {[dict get $r kind] ne "plaintext"} {
            set why [dict get $r reason]
            if {$why eq ""} { set why [dict get $r kind] }
            return -code error -errorcode [list TACKY_PTE $why] "the item does not open here: $why"
        }
        if {[dict get $r body] ne "" || [llength $content] != 1} {
            return -code error -errorcode {TACKY_PTE MALFORMED} "the envelope holds no single payload"
        }
        return [lindex $content 0]
    }

    # RequirePeerDevices for all the profiles $peer's chat may use, as a
    # message to it asks before it chooses one: for a caller that chooses the
    # profile itself (jinglefile JetKeys). Nothing without an identity, whose
    # lack the sending itself says.
    method RequireLists {peer} {
        if {!$HaveExtension || $Keys eq ""} return
        set peer [jid bare $peer]
        $self RequirePeerDevices $peer [$self ModeProfiles $peer]
    }

    # Raises unless $chatJid's lists under $ps are all in and one names a
    # device: a list still unknown is fetched and holds the send
    # (TACKY_OMEMO_NOT_READY); a peer with none is TACKY_OMEMO_TERMINAL,
    # unless a list is empty by a refusal older than LIST_REFUSED_RECHECK_MS
    # or by a read older than LIST_EMPTY_RECHECK_MS, which is asked for
    # again and holds the send.
    method RequirePeerDevices {chatJid ps} {
        set unknown [list]
        set any 0
        foreach p $ps {
            if {![dict exists $Lists [list $chatJid $p]]} {
                lappend unknown $p
                $self FetchDevicelist $chatJid $p
            } elseif {[llength [dict get $Lists [list $chatJid $p]]]} {
                set any 1
            }
        }
        if {[llength $unknown]} {
            $self WatchChatState $chatJid
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "device list fetch in flight for $chatJid ($unknown)"
        }
        if {!$any} {
            set again [list]
            set now [tacky::clock milliseconds]
            foreach p $ps {
                set key [list $chatJid $p]
                if {[dict exists $ListWaiters $key]} {
                    lappend again $p
                } elseif {[dict exists $ListRefused $key]} {
                    if {$now - [dict get $ListRefused $key]
                            >= $::xmpp::client::omemo::LIST_REFUSED_RECHECK_MS} {
                        jlog debug "OMEMO $p device list of $chatJid: refused earlier; a send asks again"
                        lappend again $p
                        $self FetchDevicelist $chatJid $p
                    }
                } elseif {[dict exists $ListAt $key] && $now - 1000 * [dict get $ListAt $key]
                        >= $::xmpp::client::omemo::LIST_EMPTY_RECHECK_MS} {
                    jlog debug "OMEMO $p device list of $chatJid: read empty earlier; a send asks again"
                    lappend again $p
                    $self FetchDevicelist $chatJid $p
                }
            }
            if {[llength $again]} {
                return -code error -errorcode TACKY_OMEMO_NOT_READY \
                    "device list fetched again for $chatJid ($again)"
            }
            return -code error -errorcode TACKY_OMEMO_TERMINAL \
                "no devices on $chatJid's [join $ps { or }] device lists"
        }
    }

    # =====================================================================
    # Incoming
    # =====================================================================

    # The <encrypted/> of a stanza to read, "" for none. A dual-stack sender
    # puts one of each profile in a message, legacy first, so document order
    # is the wrong rule:
    #   - two of one namespace: refused;
    #   - the :2 one when it holds a key for this device, else the legacy one
    #     when that does, else the :2 one, whose answer is "not for this
    #     device";
    #   - a :2 one that does not parse is returned as it is, to fail as
    #     malformed: stepping around it to the legacy one would let whoever
    #     broke it choose the downgrade.
    # Only the element returned is decrypted. A refused one is returned marked
    # `refused` (never serialised): the message is OMEMO, and DoDecrypt
    # answers it as malformed.
    method FindEncrypted {stanza} {
        set byProfile [dict create]
        foreach n [xsearch $stanza encrypted] {
            set p [profileOf $n]
            if {$p ne ""} { dict lappend byProfile $p $n }
        }
        dict for {p nodes} $byProfile {
            if {[llength $nodes] > 1} {
                set n [lindex $nodes 0]
                dict set n refused "[llength $nodes] <encrypted/> elements under $p"
                return $n
            }
        }
        set v2 [lindex [dict getdef $byProfile v2 {}] 0]
        set legacy [lindex [dict getdef $byProfile legacy {}] 0]
        if {$v2 eq ""} { return $legacy }
        if {$legacy eq ""} { return $v2 }
        if {[catch {encFromNode $v2 $Device} enc]
                || ![isWireId [dict get $enc sender_device]]
                || [$self KeyedForUs $enc]} {
            return $v2
        }
        if {![catch {encFromNode $legacy $Device} enc] && [$self KeyedForUs $enc]} {
            return $legacy
        }
        return $v2
    }

    # Whether a parsed <encrypted/> carries a key for this device.
    method KeyedForUs {enc} {
        expr {$Keys ne "" && [$self OurKey $enc] ne ""}
    }

    # The <key/> of a parsed <encrypted/> that is this device's, "" for
    # none: where keys are grouped by JID (byJid), in our bare JID's group.
    method OurKey {enc} {
        set byJid [prof [dict get $enc profile] byJid]
        foreach k [dict get $enc keys] {
            if {[dict get $k device] ne $Device} continue
            if {!$byJid || (![catch {jid norm [dict get $k jid]} to]
                    && $to eq [jid norm $accountJid])} {
                return $k
            }
        }
        return ""
    }

    # The encryption a message uses that this client cannot read (XEP-0380),
    # as {namespace name}, or "": an <encryption/> hint naming it, a payload
    # element that is one (OpenPGP, legacy PGP, OMEMO 1), or for OTR, which
    # has no element, a body that is an OTR data message or a fragment of one
    # (a query like "?OTRv3?" stays text). A node this module built is never
    # one. A server could add a hint, but all it can make of a cleartext
    # message is a notice in place of its text, the safe direction.
    method ForeignEncryption {stanza} {
        # Opened already: by OMEMO, or by the Matrix module (matrix.tcl),
        # whose plaintext carries its EME marker.
        if {[dict exists $stanza decrypted] || [dict exists $stanza unreadable]
                || [dict exists $stanza matrix_decrypted]
                || [dict exists $stanza openpgp_decrypted]} { return "" }
        set ns ""
        set name ""
        foreach e [xsearch $stanza encryption -ns $::xmpp::client::omemo::NS_EME] {
            set ns [xsearch $e -get @namespace]
            set name [xsearch $e -get @name]
            if {$ns ne ""} break
        }
        if {$ns eq ""} {
            dict for {pns tag} $::xmpp::client::omemo::ENCRYPTED_PAYLOADS {
                if {[llength [xsearch $stanza $tag -ns $pns]]} { set ns $pns; break }
            }
            if {$ns eq ""} {
                set body [xsearch $stanza body -get body]
                if {[string match {\?OTR:*} $body] || [string match {\?OTR,*} $body]} {
                    set ns urn:xmpp:otr:0
                }
            }
            if {$ns eq ""} { return "" }
        } elseif {![llength [xsearch $stanza body]]} {
            # A hint on a message with nothing to read (a chat state, a
            # marker) hides nothing.
            set payload 0
            dict for {pns tag} $::xmpp::client::omemo::ENCRYPTED_PAYLOADS {
                if {[llength [xsearch $stanza $tag -ns $pns]]} { set payload 1 }
            }
            if {!$payload} { return "" }
        }
        if {[dict exists $::xmpp::client::omemo::EME_NAMES $ns]} {
            set name [dict get $::xmpp::client::omemo::EME_NAMES $ns]
        } elseif {$name eq ""} {
            set name $ns
        }
        return [list $ns $name]
    }

    # The name of an encryption a peer's <encryption/> hint gives (its
    # `name`, or its namespace when it names none), as the notice may show
    # it: C0 and C1 controls made spaces, the invisible format characters
    # (bidi embeddings, overrides and isolates, zero-width ones; nick.tcl
    # CleanCarried's set) taken out, so the name cannot reorder or hide the
    # notice's own words, trimmed and cut at EME_NAME_MAX characters.
    proc CleanName {name} {
        set name [regsub -all {[\x00-\x1f\x7f-\x9f]+} $name " "]
        set name [regsub -all {[\u00ad\u0600-\u0605\u061c\u06dd\u070f\u08e2\u180e\u200b-\u200f\u202a-\u202e\u2060-\u2064\u2066-\u206f\ufeff\ufff9-\ufffb\U000110bd\U000110cd\U0001bca0-\U0001bca3\U0001d173-\U0001d17a\U000e0001\U000e0020-\U000e007f]+} $name ""]
        set name [string trim $name]
        set max $::xmpp::client::omemo::EME_NAME_MAX
        if {[string length $name] > $max} {
            set name "[string trimright [string range $name 0 [expr {$max - 2}]]]\u2026"
        }
        return $name
    }

    # The message the chat gets for one it cannot read: its routing and
    # server-side children, and a notice naming the method in place of the
    # sender's fallback body. `unreadable` on the node (never serialised) is
    # the row's `encryption`, `unreadable:<namespace>`. A Megolm event stays
    # in it: one read before the account's Matrix gateway is known waits for
    # its key after all once it is (matrix.tcl WaitAfterAll). So does an
    # <openpgp/>, which opens once the account's key is here (ox.tcl OpenOld),
    # and a mail gateway's <mail/> beside the notice of OpenPGP, for the
    # module that reads it once it is on (chatmail.tcl OpenOldRow).
    method SynthesiseUnreadable {origStanza ns name} {
        set name [CleanName $name]
        if {$name eq ""} { set name [CleanName $ns] }
        set children [list [dict create tag body tail {} children {} ns {} attrs {} \
            body "\[$name\] This message is encrypted in a way this client cannot read."]]
        foreach c [dict get $origStanza children] {
            if {[inTable $::xmpp::client::omemo::SERVER_SIDE $c]
                    || [inTable $::xmpp::client::omemo::PEER_SIGNALS $c]
                    || [inTable $::xmpp::client::omemo::EITHER_SIDE $c]
                    || ([dict get $c tag] eq "event" && $ns eq "https://ns.another.im/megolm/0"
                        && [dict getdef $c ns ""] eq $ns)
                    || ([dict get $c tag] eq "openpgp" && [dict getdef $c ns ""] eq "urn:xmpp:openpgp:0")
                    || ([dict get $c tag] eq "mail" && $ns eq "urn:xmpp:openpgp:0"
                        && [dict getdef $c ns ""] eq "https://ns.another.im/mail/0")} {
                lappend children $c
            }
        }
        if {$ns eq "urn:xmpp:openpgp:0" && [info commands ::tacky::xmpp::client::ox::Filed] ne ""} {
            ::tacky::xmpp::client::ox::Filed $client $origStanza
        }
        return [dict create tag message body {} tail {} children $children \
            ns [dict get $origStanza ns] attrs [dict get $origStanza attrs] \
            unreadable unreadable:$ns]
    }

    # From client.tcl's message chain: 1 when the stanza was OMEMO, or
    # encrypted in a way we cannot read; the plaintext message made of it goes
    # to tacky_message directly.
    method OnMessage {stanza} {
        # A bounce is our own message back with the server's complaint: read
        # as the peer's it would name a device that does not exist and heal
        # against a bundle that is not there. It is message.tcl's (the failed
        # send).
        if {[xsearch $stanza -get @type] eq "error"} { return 0 }
        set encNode [$self FindEncrypted $stanza]
        # No ratchet (a build without OMEMO, protocols.mk WITH_OMEMO=0, since
        # 1.3.0): an OMEMO message is what a client without OMEMO makes of
        # it, the foreign-encryption notice, and nothing of it is read.
        if {$encNode ne "" && !$HaveExtension} {
            $client message OnMessage [$self SynthesiseUnreadable $stanza [dict get $encNode ns] OMEMO]
            return 1
        }
        if {$encNode eq ""} {
            set foreign [$self ForeignEncryption $stanza]
            if {$foreign eq ""} { return 0 }
            lassign $foreign ns name
            jlog debug "OMEMO: a message from [xsearch $stanza -get @from] encrypted with $name ($ns), unreadable here"
            $client message OnMessage [$self SynthesiseUnreadable $stanza $ns $name]
            return 1
        }
        set sid [xsearch $encNode header -get @sid]
        set from [xsearch $stanza -get @from]
        set peerJid [$self SenderOf $from]
        # A room's private message is its occupant's (RoomSender), never the
        # room's own JID's. Its client encrypts it with the sessions of its
        # 1:1 chat with us, so it is read as a 1:1 message; the plaintext
        # still goes to the room/nick chat (message.tcl PeerChat).
        set room [$self PmRoom $stanza]
        # The stranger rule (message.tcl StrangerBlocked) applies before
        # anything is read: decrypting would build a session, write a trust
        # row, and answer or heal on the wire, each confirming this device to
        # whoever sent it. The sealed message goes to message.tcl, which drops
        # it and tells <Blocked> once. Our own copies are never a stranger's;
        # a room's private message is judged by the room.
        if {$room eq "" && $peerJid ne $accountJid && [$self StrangerBlocked $peerJid $stanza]} {
            jlog debug "OMEMO: <encrypted/> from $peerJid not read: no subscription and messages_from_strangers is off"
            $client message OnMessage $stanza
            return 1
        }
        # No device id to open it with, but a message the sender meant us to
        # see does not vanish with a log line: the `malformed` placeholder, a
        # room's private message told under the occupant's room JID.
        if {![isWireId $sid] || $sid <= 0} {
            jlog warn "OMEMO: invalid sid '$sid'; a placeholder in its place" -stanza $stanza
            $self Failure $stanza [Malformed $encNode] [if {$room ne ""} {string cat $from} else {string cat $peerJid}] $room
            return 1
        }
        if {$Keys eq ""} {
            # No identity yet (a new account still reading its lists, or no
            # ratchet): nothing is keyed for this device.
            jlog warn "OMEMO: no identity yet; message not for this device" -stanza $stanza
            $self Failure $stanza [Failed not_for_us "" [profileOf $encNode] $sid] $peerJid
            return 1
        }
        if {$room ne ""} {
            set peerJid [$self RoomSender $room $stanza 0]
            if {$peerJid eq ""} {
                $self Failure $stanza [Failed unknown_sender "" [profileOf $encNode] $sid] $from $room
                return 1
            }
        }
        # The server's echo of our own stanza; our other devices' carbons have
        # their own sid and are read like a peer's.
        if {$peerJid eq $accountJid && $sid == $Device} {
            jlog debug "OMEMO drop: reflected own stanza (sid=$sid)"
            return 1
        }
        $self DispatchDecrypt $stanza $encNode $peerJid [expr {$room ne ""}]
        return 1
    }

    # When a live message was sent, in seconds, as far as we can vouch: its
    # <delay/> when the party that may stamp it did (message.tcl
    # TrustedStamp), else 0, now. A peer's own stamp would date a device's
    # last activity wherever the peer liked.
    method SentAt {chatJid stanza} {
        if {[catch {$client message TrustedStamp $chatJid $stanza} us] || ![string is wide -strict $us]} {
            return 0
        }
        return [expr {$us / 1000000}]
    }

    # The room a 1:1 message comes from as a private message (from
    # room@service/nick of a room we know), or "".
    method PmRoom {stanza} {
        if {[xsearch $stanza -get @type] eq "groupchat"} { return "" }
        set from [xsearch $stanza -get @from]
        if {$from eq "" || ![jid valid $from] || [jid resource $from] eq ""} { return "" }
        set room [roomOf [jid bare $from]]
        if {$room eq "" || $room eq $accountJid || ![$self PmRoomIs $room]} { return "" }
        return $room
    }

    # Whether message.tcl's stranger rule drops a 1:1 stanza from $peerJid; a
    # client without the rule (a test's stand-in) has none.
    method StrangerBlocked {peerJid stanza} {
        tacky_stranger $client $peerJid $stanza
    }

    # A live 1:1 message's <encrypted/> opened (DoDecrypt), and what it said
    # handed to tacky_message; a failure is told as <DecryptFailed> too.
    method DispatchDecrypt {stanza encNode peerJid {relayed 0}} {
        if {[catch {$self DoDecrypt $encNode $peerJid 0 [$self SentAt $peerJid $stanza] \
                [$self ExpectedTo $stanza $peerJid] 0 [$self NoticeChatOf $stanza $peerJid] $relayed} r opts]} {
            $client message OnMessage [$client message Unopened $stanza $r $opts $peerJid]
            return
        }
        if {$r eq ""} {
            jlog warn "OMEMO: malformed <encrypted/>; a placeholder in its place" -stanza $stanza
            set r [Malformed $encNode]
        }
        if {!$relayed && [dict getdef $r status ""] eq "ok"
                && [$self SenderOf [xsearch $stanza -get @from]] eq $peerJid} {
            $self NoteResource [xsearch $stanza -get @from] [dict get $r dev] [$self SentAt $peerJid $stanza]
        }
        set r [$self Unshown $stanza $r $peerJid]
        set kind [dict get $r kind]
        if {$kind in {keytransport duplicate dropped}} {
            jlog debug "OMEMO $kind from $peerJid/[dict get $r dev]"
            return
        }
        if {[$self HoldUnlisted $stanza $encNode $peerJid $relayed $r]} return
        if {[$self KeyWait $stanza $r $peerJid [expr {$ReplayingUnlisted ? "held" : ""}]]} {
            $client message OnMessage [$self Waiting $stanza $r $peerJid]
            return
        }
        if {$kind eq "decrypt_error"} { $self TellFailed $r $peerJid }
        set bodiless [expr {$kind eq "plaintext" && [dict get $r p] eq "v2"
            && ![dict get [dict getdef $r envelope {has_body 1}] has_body]}]
        # XEP-0450: a trust message rides in a :2 envelope; one with no body
        # is nothing for the chat.
        if {$kind eq "plaintext" && [dict get $r p] eq "v2"} {
            set tm [$self AtmFind [dict get $r content]]
            if {$tm ne ""} {
                if {[$self AtmOnce $stanza $peerJid]} {
                    $self AtmReceived $peerJid [dict get $r dev] $tm [$self AtmWhen $r $peerJid $stanza]
                }
                if {$bodiless} {
                    $self NoteSignal $stanza $peerJid
                    return
                }
            }
        }
        $client message OnMessage [$self Opened [$self PlainOf $stanza $r] $stanza $r $peerJid]
        # A marker or a receipt is taken before any row is looked for. Noted
        # once it was taken: one lost on the way is not hidden as read.
        if {$bodiless} { $self NoteSignal $stanza $peerJid }
    }

    # A live 1:1 key exchange from a device its sender's list does not name
    # (XEP-0384 §6: the list is read again, DoDecrypt) is not refused yet:
    # the list we hold may be older than the device -- read before its
    # account ever signed in, or before the device was added. The message
    # waits for that read, and is read again once it is in: opened when the
    # list names the device now, refused as unlisted otherwise
    # (ReplayUnlisted). Not a room's message (its sender's list is read
    # only for a member of a room of ours), nor one read again already.
    # Answers 1 when held.
    method HoldUnlisted {stanza encNode peerJid relayed r} {
        if {$ReplayingUnlisted || $relayed} { return 0 }
        if {[dict get $r kind] ne "decrypt_error" || [dict get $r reason] ne "unlisted"} { return 0 }
        set p [dict get $r p]
        # With when it came, for a process that reads it later. (An error of
        # the store is the stanza's: it is not acked, and comes again.)
        set at [tacky::clock microseconds]
        set kept [format %020lld-%06d $at [incr HeldUnlistedSeq]]
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId $HELD_UNLISTED $kept \
            [list $peerJid $p $at $stanza $encNode]]]
        jlog debug "OMEMO $peerJid/[dict get $r dev] ($p): not on the list we hold; held while it is read again"
        $self HoldForList $peerJid $p [list $stanza $encNode $relayed $kept]
        return 1
    }

    method HoldForList {peerJid p held} {
        set key [list $peerJid $p]
        set first [expr {![dict exists $HeldUnlisted $key]}]
        dict lappend HeldUnlisted $key $held
        dict set HeldUnlistedReads $key [dict getdef $ListReads $key 0]
        if {$first} {
            dict set HeldUnlistedTimer $key [tacky::clock after $::xmpp::client::omemo::UNLISTED_HOLD_MS \
                [mymethod ReplayUnlisted $peerJid $p]]
            # Joins the read DoDecrypt asked for, or asks for one; one
            # read lately (InboundListFetch) leaves it to the timer.
            $self InboundListFetch $peerJid $p [mymethod ReplayUnlisted $peerJid $p]
        }
    }

    # The held messages as the store has them: those of a process that died,
    # and after a burst rolled back. With no stream they wait there for the
    # next.
    method LoadHeldUnlisted {} {
        if {[catch {$store module_prefix $accountId $HELD_UNLISTED ""} rows]} return
        set was {}
        dict for {- held} $HeldUnlisted { foreach h $held { dict set was [lindex $h 3] $h } }
        dict for {- timer} $HeldUnlistedTimer { tacky::clock after cancel $timer }
        set HeldUnlistedTimer {}
        set HeldUnlisted {}
        if {!$Connected} return
        foreach {kept value} $rows {
            if {[catch {
                lassign [encoding convertfrom utf-8 $value] jid p at stanza encNode
                dict get $stanza attrs
                dict get $encNode children
                if {$p ni $::xmpp::client::omemo::PROFILES || ![string is wide -strict $at]} { error "malformed" }
            } err]} {
                jlog warn "OMEMO: a held message in the store is not one, and goes: $err"
                catch {$self DropHeldUnlisted $kept}
                continue
            }
            if {[dict exists $was $kept]} {
                set held [dict get $was $kept]
            } else {
                # Its time is when it came, or what our server wrote on it
                # (message.tcl CopyStamp; no XML sets this key).
                if {![llength [xsearch $stanza delay -ns urn:xmpp:delay]]} {
                    catch {$client message ToServerClock $at} server
                    if {[string is wide -strict $server]} { set at $server }
                    dict set stanza room_stamp "[clock format [expr {$at / 1000000}] \
                        -format %Y-%m-%dT%H:%M:%S -gmt 1].[format %06d [expr {$at % 1000000}]]Z"
                }
                set held [list $stanza $encNode 0 $kept]
            }
            $self HoldForList $jid $p $held
        }
    }

    method DropHeldUnlisted {kept} {
        $store commit [list [::tacky::core::storage::op_module_delete $accountId $HELD_UNLISTED $kept]]
    }

    # One held message read again: its key's step, its row and its going out
    # of the store are one commit (client.tcl asOne), or none of them is.
    method ReadHeldUnlisted {jid held} {
        lassign $held stanza encNode relayed kept
        if {[$store module_get_text $accountId $HELD_UNLISTED $kept] eq ""} return
        if {[catch {$self DispatchDecrypt $stanza $encNode $jid $relayed} err opts]} {
            if {[::tacky_messagestore::StorageError $err $opts]} { return -options $opts $err }
            jlog error "OMEMO: a held message from $jid not read again: $err"
        }
        $self DropHeldUnlisted $kept
    }

    # The store failed one of them: it is as it was, and all that are left
    # are held anew (<RolledBack>, LoadHeldUnlisted) and tried again when that
    # wait is over, for as long as the store fails: nothing waits for it, no
    # ack is held. A failure that does not pass lets it go, with a fault row.
    method HeldFailed {jid held err opts} {
        lassign $held stanza - - kept
        jlog error "OMEMO: the store failed a held message from $jid: $err"
        if {[::tacky_messagestore::StoragePasses $err $opts]} return
        catch {$client message UnsavedRow $stanza}
        if {[catch {$self DropHeldUnlisted $kept} err]} {
            jlog error "OMEMO: and it was not taken out: $err"
        }
        $self LoadHeldUnlisted
    }

    # Whether any is held: handed over by the server, and in no row yet.
    method holdsUnlisted {} { expr {[dict size $HeldUnlisted] > 0} }

    # The list a held message waited for is in, or could not be read (a
    # waiter's arguments, notify): every message held for it is read again,
    # in the order it came.
    method ReplayUnlisted {jid p args} {
        set key [list $jid $p]
        if {![dict exists $HeldUnlisted $key]} return
        set held [dict get $HeldUnlisted $key]
        dict unset HeldUnlisted $key
        if {[dict exists $HeldUnlistedTimer $key]} {
            tacky::clock after cancel [dict get $HeldUnlistedTimer $key]
            dict unset HeldUnlistedTimer $key
        }
        set ReplayingUnlisted 1
        try {
            foreach h $held {
                if {[catch {$client asOne [mymethod ReadHeldUnlisted $jid $h]} err opts]} {
                    $self HeldFailed $jid $h $err $opts
                    return
                }
            }
        } finally {
            set ReplayingUnlisted 0
        }
    }

    # Whether the message $stanza that $r says cannot be read waits for its
    # sender's device: a key exchange of a device of $jid nothing here
    # knows yet. A room's word pins no key (no_key), so its message needs
    # the device's own bundle; and a list read before the message may be
    # older than the device (unlisted), the usual case of a member who has
    # just come in. Nothing of it was read: no pre-key spent, no session
    # touched, no row made. So reading it again, later, is reading it the
    # first time, against the list and the key the sender's server gives
    # then, and a forged one is refused then as it would be now.
    # message.tcl keeps it sealed (KeyWaits there, the bounds too) and reads
    # it again at omemo:<DeviceKeyed> (KeyWaitOver) and now and then.
    # $how: "" for a message come now; held for one HoldUnlisted held;
    # wait for one read again; end for one that waits no longer.
    method KeyWait {stanza r jid {how ""}} {
        if {[dict get $r kind] ne "decrypt_error" || $how eq "end" || $jid eq ""
                || [dict get $r reason] ni $::xmpp::client::omemo::KEY_WAIT_REASONS} { return 0 }
        if {[dict get $r reason] eq "unlisted" && $how ne ""} {
            set key [list $jid [dict get $r p]]
            set reads [dict getdef $stanza omemo_reads 0]
            if {$how eq "held"} { set reads [dict getdef $HeldUnlistedReads $key 0] }
            # Read since, and it does not name the device either.
            if {[dict getdef $ListReads $key 0] > $reads} { return 0 }
        }
        if {$how ne "wait" && ([catch {$client message KeyWaitRoom $jid $stanza} ok] || !$ok)} { return 0 }
        dict set KeyWaits [list $jid [dict get $r dev]] 1
        return 1
    }

    # The node message.tcl files for a message that waits: a placeholder that
    # says so, the stanza as it came beside it.
    method Waiting {stanza r jid} {
        set out [$self SynthesisePlain $stanza $::xmpp::client::omemo::KEY_WAIT_TEXT "" [dict get $r p]]
        dict set out omemo_waiting [dict create jid $jid \
            reads [dict getdef $ListReads [list $jid [dict get $r p]] 0]]
        dict set out omemo_wire [::tacky::core::xml::write $stanza]
        return $out
    }

    # Waiting for the room to say who wrote it, $said being whom its own item
    # names (message.tcl KeyWaitNamed).
    method WaitingSender {stanza r said} {
        set out [$self Waiting $stanza $r [xsearch $stanza -get @from]]
        dict set out omemo_waiting said $said
        return $out
    }

    # A device a message waits for is known now, or its owner's list was
    # read: message.tcl reads what waits for it, once this is through.
    method KeyWaitOver {jid dev} {
        set slot [list $jid $dev]
        if {![dict exists $KeyWaits $slot]} return
        dict unset KeyWaits $slot
        tacky::clock after idle [list $client bus publish omemo:<DeviceKeyed> -jid $jid -device $dev]
    }

    method ReplayAllUnlisted {} {
        foreach key [dict keys $HeldUnlisted] {
            $self ReplayUnlisted {*}$key
        }
    }

    # A list read as absent (ListAbsent) is read again once the contact
    # shows it has OMEMO now: its first presence whose caps carry a device
    # list's +notify (resolved now, or once they are: OnCapsForAbsent), or a
    # subscription become mutual (both). Once per absent read.
    method RereadAbsent {jid {why ""}} {
        foreach p $::xmpp::client::omemo::PROFILES {
            set key [list $jid $p]
            if {![dict exists $ListAbsent $key]} continue
            if {$why eq "caps"
                    && ([catch {$client caps peerHas $jid [list [devicesNode $p]+notify]} has] || ![string is true -strict $has])} continue
            dict unset ListAbsent $key
            jlog debug "OMEMO $p device list of $jid was read absent; reading it again ($why)"
            $self FetchDevicelist $jid $p
        }
    }

    method HasAbsent {jid} {
        foreach p $::xmpp::client::omemo::PROFILES {
            if {[dict exists $ListAbsent [list $jid $p]]} { return 1 }
        }
        return 0
    }

    # <Presence> STANZA: an available one from a contact whose list was read
    # absent has its caps looked at after the presence module took it.
    method OnPresenceForAbsent {stanza} {
        if {![dict size $ListAbsent]} return
        if {[xsearch $stanza -get @type] ne ""} return
        set from [xsearch $stanza -get @from]
        if {$from eq "" || ![jid valid $from]} return
        set jid [$self SenderOf $from]
        if {$jid eq $accountJid || ![$self HasAbsent $jid]} return
        tacky::clock after 0 [mymethod RereadAbsent $jid caps]
    }

    method OnCapsForAbsent {args} {
        if {![dict size $ListAbsent]} return
        set from [dict getdef $args -jid ""]
        if {$from eq "" || ![jid valid $from]} return
        set jid [$self SenderOf $from]
        if {[$self HasAbsent $jid]} { $self RereadAbsent $jid caps }
    }

    method OnRosterForAbsent {args} {
        if {![dict size $ListAbsent]} return
        if {[dict getdef $args -action ""] ni {add update}} return
        set jid [dict getdef $args -jid ""]
        if {$jid eq "" || ![jid valid $jid]} return
        set jid [jid norm [jid bare $jid]]
        if {![$self HasAbsent $jid]} return
        if {[catch {$client roster subscription -jid $jid} sub] || $sub ne "both"} return
        $self RereadAbsent $jid mutual
    }

    # A live message that does not open: told, and its placeholder to the
    # chat.
    method Failure {stanza r jid {room ""}} {
        set r [$self Unshown $stanza $r $jid]
        if {[dict get $r kind] ne "decrypt_error"} return
        $self TellFailed $r $jid $room
        $client message OnMessage [$self PlainOf $stanza $r]
    }

    # A decrypt_error ($r) for a stanza with no <body/> beside its
    # ciphertext is no message this device missed: what is sealed with no
    # body is a peer signal (a receipt, a marker, a reaction, a retraction:
    # message.tcl SendSignal, WriteRetraction) or another message-less
    # element, and every message, ours and every OMEMO client's, carries
    # XEP-0384's fallback body. Such a failure is `dropped`: no placeholder
    # row, no day's run, no <DecryptFailed>, whether it came live, as a
    # carbon (ours or a peer's) or from the archive: a reinstalled device
    # would otherwise store our other devices' sealed receipts, not yet
    # keyed for it, as our own "[OMEMO] Message not encrypted for this
    # device". `untrusted` stays: it tells a changed identity key once
    # (Outcome), whatever carried it. The session repair a failure asks for
    # was queued by DoDecrypt already.
    method Unshown {stanza r {jid ""}} {
        if {[dict get $r kind] ne "decrypt_error" || [dict get $r reason] eq "untrusted"} { return $r }
        # Nor is an element with no <payload/> (a key transport, a heartbeat),
        # a body beside it or not: opened, it is no message either.
        if {[llength [xsearch $stanza body]] && ([dict get $r reason] ni {not_for_us crypto}
                || [llength [xsearch $stanza encrypted payload]])} { return $r }
        jlog debug "OMEMO $jid/[dict get $r dev]: [dict get $r reason] on a stanza with no body\
            or no payload (a sealed signal, a key transport); no placeholder"
        return [dict replace $r kind dropped body ""]
    }

    # <DecryptFailed> for a decrypt_error, under $jid, with the room for a
    # room's message.
    method TellFailed {r jid {room ""}} {
        $client emit omemo <DecryptFailed> -jid $jid -device [dict get $r dev] \
            -reason [dict get $r reason] -text [dict get $r body] \
            {*}[expr {$room ne "" ? [list -room $room] : {}}]
    }

    # The plaintext message (SynthesisePlain) a decrypt result stands for:
    # bodyless for one with nothing to show.
    method PlainOf {stanza r} {
        set r [$self Unshown $stanza $r]
        set kind [dict get $r kind]
        # A room's message that opened: the room was encrypted here
        # (WasEncrypted).
        if {$kind eq "plaintext" && [xsearch $stanza -get @type] eq "groupchat"} {
            catch {
                set from [jid norm [jid bare [xsearch $stanza -get @from]]]
                # Not in a room OMEMO is not on in: anybody may write there.
                # Nor in one that has not said what it is (RoomUnheard).
                if {([$self IsChannel $from] && ![$self RoomUnheard $from])
                        || ![llength [$self RoomReasons $from]]} { $self NoteEncrypted $from }
            }
        }
        if {$kind in {keytransport duplicate dropped own}} {
            return [$self SynthesiseBodyless $stanza [dict get $r p]]
        }
        set out [$self SynthesisePlain $stanza [dict get $r body] [dict get $r fp] [dict get $r p] \
            [dict get $r content] [if {$kind in {decrypt_error sealed}} {dict get $r reason}] \
            [expr {$kind eq "sealed"}]]
        # Whose device sealed a room's message (RoomDecrypt), on the node
        # dict alone as omemo_profile is (message.tcl SealedBy).
        if {[dict exists $out omemo_profile] && [dict getdef $r sender ""] ne ""} {
            dict set out omemo_from [dict get $r sender]
        }
        # A :2 envelope with no <body/> that names a XEP-0466 timer is that
        # timer's negotiation sealed (ephemeral.tcl), read bodiless as one in
        # the clear is: an empty text would make a message of it.
        if {$kind eq "plaintext" && [dict get $r p] eq "v2"
                && ![dict get [dict getdef $r envelope {has_body 1}] has_body]
                && [llength [lmap c [dict get $r content] {
                    if {![inTable $::xmpp::client::omemo::EITHER_SIDE $c]} continue
                    set c
                }]]} {
            dict set out children [lmap c [dict get $out children] {
                if {[dict get $c tag] eq "body"} continue
                set c
            }]
        }
        return $out
    }

    # What an <encrypted/> came to (DoDecrypt), a dict:
    #   kind     plaintext: `body` is the text; decrypt_error: `body` is the
    #            placeholder, `reason` its DECRYPT_FAILED word; keytransport:
    #            `body` is the key it carried, "" for none; duplicate,
    #            dropped (and `own`, RoomDecrypt's): nothing to show
    #   fp p dev the sender device's fingerprint, the profile, the device
    #   content  the rest of a :2 envelope's <content/>, for SynthesisePlain
    #   status   Unwrap's status, where it got that far
    proc Result {kind body fp p dev {reason ""} {content {}}} {
        dict create kind $kind body $body fp $fp p $p dev $dev reason $reason \
            content $content status ""
    }
    # A decrypt_error for a DECRYPT_FAILED word.
    proc Failed {reason fp p dev} {
        Result decrypt_error [dict get $::xmpp::client::omemo::DECRYPT_FAILED $reason] \
            $fp $p $dev $reason
    }

    # The decrypt_error a live message gets for an <encrypted/> refused
    # unread, under its sid when that is a device id, else 0.
    proc Malformed {encNode} {
        set sid [xsearch $encNode header -get @sid]
        if {![isDeviceId $sid]} { set sid 0 }
        return [Failed malformed "" [profileOf $encNode] $sid]
    }

    # One <encrypted/> from $peerJid through Unwrap, with every side effect:
    # trust events, the heartbeat or answer, a republish, a heal (each held
    # until mam:<QueryEnd> during an archive query, $isMam 1; $isMam 2, a new
    # account's first walk, heals nothing; $isMam 3, the catch-up's peek, the
    # newest page read out of order, unwraps only what costs the ratchet
    # nothing the walk needs (PeekRefuses) and takes no refusal as a verdict:
    # the `sealed` result, for a row the walk opens in its turn). The result
    # is Outcome's, "" for an element refused unread (malformed). $when is when it was sent as we
    # can vouch for it (SentAt), 0 for now: the device's last activity.
    # $sceTo and $sceGroup are OpenEnvelope's. $noticeChat is the chat a
    # message is filed in, where a 0.3 session's first message is told
    # (LegacyStarted); "" for what is no message (a key transport, a call's
    # seal, a JET key, a PTE item). $relayed: the room named $peerJid as the
    # sender (Unwrap, invariant 6).
    method DoDecrypt {encNode peerJid isMam {when 0} {sceTo ""} {sceGroup 0} {noticeChat ""} {relayed 0}} {
        set p [profileOf $encNode]
        if {[dict exists $encNode refused]} {
            jlog warn "OMEMO $p from $peerJid: [dict get $encNode refused], refused"
            return {}
        }
        # A key transport has no <payload>. An empty one is a message whose
        # text is "" (its ciphertext is as long as its plaintext).
        set hasPayload [expr {[llength [xsearch $encNode payload]] > 0}]
        # We publish no keys under a profile we do not speak: nothing under
        # it is for this device, and nothing is healed or answered.
        if {$p ni $::xmpp::client::omemo::PROFILES} {
            set dev [xsearch $encNode header -get @sid]
            jlog debug "OMEMO $p from $peerJid/$dev: not read, OMEMO $p is not spoken"
            set r [expr {$hasPayload ? [Failed not_for_us "" $p $dev] : [Result keytransport "" "" $p $dev]}]
            return [dict replace $r status not_for_us]
        }
        if {[catch {$self Unwrap $peerJid [encFromNode $encNode $Device] $when $relayed \
                [expr {$isMam == 3}] [expr {!$isMam}]} d opts]} {
            if {[dict get $opts -errorcode] eq {TACKY_OMEMO STORAGE}} {
                jlog error "OMEMO $p from $peerJid: not read, the store failed: $d"
            } else {
                jlog warn "OMEMO $p from $peerJid: <encrypted/> refused: $d"
            }
            return {}
        }
        set dev [dict get $d sender_device]
        set status [dict get $d status]
        if {[dict get $d key_changed]} {
            $self OnIdentityChanged $peerJid $dev
        } elseif {[dict get $d trust_changed]} {
            $self EmitTrustList $peerJid
        }
        if {$isMam} { set mamHadOmemo 1 }
        jlog debug "OMEMO $p from $peerJid/$dev: $status[expr {$isMam ? " (mam)" : ""}][expr {
            $status eq "sealed" ? ", [dict get $d refused]: for the walk" : ""}]"
        if {$p eq "legacy" && $status in {ok payload}} {
            set slot [list $peerJid $dev]
            if {[dict get $d session_new] && $peerJid ne $accountJid} {
                dict set LegacyPending $slot 1
            }
            if {$noticeChat ne "" && $status eq "ok" && $hasPayload
                    && ![dict get $d is_key_transport] && [dict exists $LegacyPending $slot]} {
                $self LegacyStarted $peerJid $dev $noticeChat
            }
        }
        # One empty message answers both XEP-0384's heartbeat (53 read with
        # none sent back) and a key exchange, which the sender repeats until
        # it reads something of ours; due whatever becomes of this message,
        # since the ratchet has moved.
        if {[dict get $d heartbeat_due] || [dict get $d ack_due]} {
            # The answer to a key exchange is stored for the sender's archive
            # (Heartbeat); a heartbeat alone is not.
            set stored [expr {[dict get $d ack_due] ? 2 : 1}]
            if {$isMam} {
                $self Postpone PostponedBeats [list $peerJid $dev $p] $stored
            } else {
                $client afterStanza [mymethod Heartbeat $peerJid $dev $p [expr {$stored == 2}]]
            }
        }
        # A payload that failed its tag opened its key all the same: what the
        # ratchet did counts, and the session is as good as it was.
        if {$status in {ok payload}} {
            if {[dict get $d bundle_changed]} {
                if {$isMam} { set PostponedRepublish 1 } else { $self SchedulePublishBundle }
            }
            if {[dict get $d session_established]} { $self ResolvedBundleFetch $peerJid }
        }
        # Asked for again: a device that has only just listed itself is read
        # from its next message on (it repeats the key exchange until it is
        # answered).
        # A room names whom it likes: for a room message, what it names is
        # asked for only for a member of a room of ours, whose lists we read
        # anyway (a room no member list is read for is no OMEMO room); a
        # room's private message is written to us, one at a time, and its
        # sender's lists are asked for as a 1:1 sender's are.
        set mayFetch [expr {!$relayed || !$sceGroup || $peerJid eq $accountJid
            || [$self RoomPeer $peerJid]}]
        # A held message read again (ReplayUnlisted) was read against the
        # list just fetched: not asked for once more.
        if {$status eq "unlisted" && $mayFetch && !$ReplayingUnlisted} { $self InboundListFetch $peerJid $p }
        # A room's message from a device we hold no row for: its key comes
        # from its bundle, asked for when its owner's own list names it, and
        # the device's next key exchange is read under it (it repeats one
        # until it is answered).
        if {$status eq "no_key" && $mayFetch} {
            if {[dict exists $Lists [list $peerJid $p]]} {
                $self FetchBundle $peerJid $dev $p
            } else {
                $self InboundListFetch $peerJid $p
            }
        }
        # A broken session heals, but not for a key transport: the heal's
        # answer is another, which our other devices cannot read either, and
        # the heal would ping-pong across the device list. A fault of the
        # ratchet's own (Unwrap logged it) is no broken session either.
        if {$status in {no_session crypto} && $hasPayload} {
            if {[dict get $d refused] eq "internal"} {
                jlog debug "OMEMO $p from $peerJid/$dev: the ratchet's fault, no heal"
            } elseif {$relayed && [$self Session $peerJid $dev $p] eq ""} {
                # A room may name anyone as the sender: no key exchange goes
                # out to a device on its word alone (invariant 6).
                jlog debug "OMEMO $p from $peerJid/$dev: named by a room, no session, no heal"
            } elseif {$isMam == 2} {
                jlog debug "OMEMO $p from $peerJid/$dev: first walk, no heal"
            } elseif {$isMam} {
                $self Postpone PostponedHeals [list $peerJid $dev $p]
            } else {
                $self Heal $peerJid $dev $p
            }
        }
        set r [$self Outcome $d $p $hasPayload $peerJid $sceTo $sceGroup $when]
        if {$r eq ""} { return {} }
        return [dict replace $r status $status]
    }

    # What Unwrap's answer $d means (DoDecrypt), with no side effect but the
    # envelope's log line.
    method Outcome {d p hasPayload peerJid sceTo sceGroup {when 0}} {
        set dev [dict get $d sender_device]
        set fp [dict get $d sender_fingerprint]
        set status [dict get $d status]
        # A payload-less element that does not open has nothing to show: a
        # key transport for our other devices carries no key for us by
        # design.
        if {!$hasPayload && $status in {not_for_us unlisted no_key no_session crypto unattributed}} {
            return [Result keytransport "" $fp $p $dev]
        }
        switch -- $status {
            ok {
                if {[dict get $d is_key_transport]} {
                    return [Result keytransport [dict get $d key] $fp $p $dev]
                }
                if {[prof $p envelope]} { return [$self OpenEnvelope $d $peerJid $sceTo $sceGroup $when] }
                # 0.3's privacy padding is trailing whitespace.
                if {[catch {encoding convertfrom -profile strict utf-8 [dict get $d plaintext]} body]} {
                    return [Failed malformed $fp $p $dev]
                }
                return [Result plaintext [string trimright $body " \t"] $fp $p $dev]
            }
            duplicate { return [Result duplicate "" $fp $p $dev] }
            sealed { return [Result sealed "" $fp $p $dev [dict get $d refused]] }
            untrusted {
                # Told once, when the change is detected; the same new key
                # again has nothing new to say.
                if {[dict get $d trust_changed] && $hasPayload} {
                    return [Failed untrusted $fp $p $dev]
                }
                return [Result dropped "" $fp $p $dev]
            }
            no_session { return [Failed crypto $fp $p $dev] }
            unattributed { return [Failed sce $fp $p $dev] }
            not_for_us - unlisted - no_key - payload - crypto { return [Failed $status $fp $p $dev] }
        }
        return {}
    }

    # A :2 message Unwrap opened ($d): its XEP-0420 envelope unwrapped with
    # its affixes checked (<from/> $peerJid; <to/> $sceTo, our bare JID when
    # "", whatever it names when "*", and present for a room's message, $group
    # 1) into a plaintext result, the <body/> its text and the rest of
    # <content/> its `content`. Affixes that do not check are the `sce`
    # placeholder, no envelope at all the `malformed` one.
    #
    # The <time/> affix is checked against the stanza's time, as XEP-0420
    # has a receiver do: $when, the stamp DoDecrypt was given
    # (SentAt: one we can vouch for, 0 for none, when now stands in). A
    # <time/> more than SCE_AHEAD after it is refused -- no sender encrypts
    # after it sends, so that is a clock gone wrong or a stamp made up -- and,
    # against a vouched stamp, one more than SCE_BEHIND before it: an
    # archive's or offline store's stamp is when the server took the stanza,
    # and a message encrypted that long before it was sent is a replay. With
    # no stamp to vouch for, the past is not bounded: a message may wait in
    # offline storage for as long as its reader stays away.
    method OpenEnvelope {d peerJid sceTo {group 0} {when 0}} {
        set dev [dict get $d sender_device]
        set fp [dict get $d sender_fingerprint]
        if {$sceTo eq ""} { set sceTo $accountJid }
        if {$sceTo eq "*"} {
            # An item of our own (decrypt_item): addressed to whomever it was
            # for.
            set sceTo $accountJid
            catch {
                set to [xsearch [::tacky::xmpp::sce::parse [dict get $d plaintext]] to -get @jid]
                if {$to ne ""} { set sceTo $to }
            }
        }
        if {[string is wide -strict $when] && $when > 0} {
            set timeCheck [list -stamp $when -skew $SCE_AHEAD -behind $SCE_BEHIND]
        } else {
            set timeCheck [list -stamp [tacky::clock seconds] -skew $SCE_AHEAD -behind -1]
        }
        if {[catch {::tacky::xmpp::sce::unwrap [dict get $d plaintext] \
                -from $peerJid -to $sceTo -groupchat $group {*}$timeCheck} env opts]} {
            set ec [dict getdef $opts -errorcode ""]
            jlog warn "OMEMO v2 from $peerJid/$dev: envelope refused ($ec): $env"
            if {[lindex $ec 0] eq "TACKY_SCE" && [lindex $ec 1] in {
                    NO_FROM FROM_MISMATCH NO_TO TO_MISMATCH BAD_TIME TIME_SKEW}} {
                return [Failed sce $fp v2 $dev]
            }
            return [Failed malformed $fp v2 $dev]
        }
        set body ""
        set hasBody 0
        set content {}
        foreach c [dict get $env content] {
            if {[dict get $c tag] eq "body"
                    && [dict get $c ns] in [list $::xmpp::client::omemo::NS_CLIENT ""]} {
                set body [dict get $c body]
                set hasBody 1
                continue
            }
            lappend content $c
        }
        # What decrypt_content's callers check beyond the affixes: the
        # envelope's <time/> (epoch seconds, "" for none; time_us the same in
        # microseconds, time_exact 1 when it had a fraction), its <to/> (""
        # for none, which unwrap allows a 1:1 message) and whether <content/>
        # held a <body/> at all, empty or not.
        return [dict merge [Result plaintext $body $fp v2 $dev "" $content] \
            [dict create envelope [dict create time [dict get $env time] \
                time_us [dict getdef $env time_us ""] time_exact [dict getdef $env time_exact 0] \
                to [dict get $env to] has_body $hasBody]]]
    }

    # The bare JID a 1:1 message's envelope must be addressed to: ours, or,
    # for our own message from another device (a sent carbon, the archive),
    # the one it went to.
    method ExpectedTo {stanza peerJid} {
        if {$peerJid ne $accountJid} { return $accountJid }
        set to [xsearch $stanza -get @to]
        if {$to eq "" || [catch {jid bare $to} bare]} { return $accountJid }
        return $bare
    }

    # The plaintext <message/> in place of an encrypted one: its attributes,
    # and the outer children allowed to stand in the clear (<stanza-id/> above
    # all, which messagestore dedups by). `decrypted`, `sender_fp` and
    # `omemo_profile` are on the node dict alone, never serialised, so no peer
    # can forge them.
    #
    # The rule for the rest is XEP-0420's: a child is either the server's
    # (routing, archiving, ids and stamps) and in the clear, or content inside
    # the envelope, where the ratchet vouches for it. What tacky_message reads
    # here is the sender's word, so an outer child copied in would hand the
    # server what the encryption denies it: a <replace/> pointing the body at
    # another message, an <x oob/> hanging a file on it, a <fallback/> cutting
    # its text. The outer children are read against outsideOk and nothing
    # else; 0.3, which has no envelope, has LEGACY_OUTSIDE.
    #
    # $content, the rest of a :2 envelope's <content/>, is kept beside the
    # body, but for what is the server's to say (SERVER_SIDE, which inside an
    # envelope is the sender's claim about the server) and the encryption's
    # own elements.
    #
    # $failed is a placeholder's DECRYPT_FAILED word. not_for_us, crypto
    # (which heals itself) and unknown_sender mark the node
    # `omemo_unreadable`: message.tcl counts such a message in its chat's run
    # of the day rather than storing it, but for one that arrives live.
    # $sealed: the catch-up's peek left the message for the walk (DoDecrypt,
    # $failed why): an empty message marked `omemo_sealed`, which message.tcl
    # stores as a placeholder with the stanza as it came, to open in order.
    # `untrusted` marks it `omemo_key_changed`: no such message but a
    # warning, a row of its own always (message.tcl Open).
    method SynthesisePlain {origStanza plaintext fp p {content {}} {failed ""} {sealed 0}} {
        set out [dict create tag message body {} tail {} children {} \
            ns [dict get $origStanza ns] attrs [dict get $origStanza attrs] \
            decrypted 1 sender_fp $fp]
        if {$sealed} { dict set out omemo_sealed $failed }
        # The profile that decrypted it, for the row's omemo_profiles: a
        # placeholder has no sender_fp, and so none.
        if {$fp ne "" && $p ne ""} { dict set out omemo_profile $p }
        if {$failed in {not_for_us crypto unknown_sender}} { dict set out omemo_unreadable $failed }
        if {$failed eq "untrusted"} { dict set out omemo_key_changed 1 }
        # An archive's node stays one (message.tcl NickIsOurs).
        if {[dict exists $origStanza archived]} {
            dict set out archived [dict get $origStanza archived]
        }
        # An empty plaintext is a message: an empty one (message.tcl
        # HasBody). What has no message at all is SynthesiseBodyless.
        set bodyChild [dict create tag body body $plaintext tail {} children {} ns {} attrs {}]
        set emeNs [expr {$p eq "" ? [ns legacy] : [ns $p]}]
        set emeChild [dict create tag encryption body {} tail {} children {} \
            ns $::xmpp::client::omemo::NS_EME attrs [dict create namespace $emeNs name OMEMO]]
        set children [list $bodyChild $emeChild]
        set droppedIn {}
        set inside {}
        foreach c $content {
            if {[inTable $::xmpp::client::omemo::EITHER_SIDE $c]} {
                lappend inside [list [dict get $c ns] [dict get $c tag]]
            }
            if {[inTable $::xmpp::client::omemo::SERVER_SIDE $c]
                    || [dict get $c tag] in {body encrypted encryption envelope}} {
                lappend droppedIn [dict get $c tag]
                continue
            }
            lappend children $c
        }
        if {[llength $droppedIn]} {
            jlog debug "OMEMO $p: <[join $droppedIn {/> <}]/> inside the envelope ignored"
        }
        set droppedOut {}
        # A share is read once, and only of a file the sealed body names.
        set shareable [is_aesgcm_url [string trim $plaintext]]
        foreach c [dict get $origStanza children] {
            if {[dict get $c tag] in {encrypted body encryption}} continue
            # The envelope's own <ephemeral/> wins over one beside it.
            if {[list [dict get $c ns] [dict get $c tag]] in $inside} {
                lappend droppedOut [dict get $c tag]
                continue
            }
            if {[outsideOk $c $p [expr {$fp ne "" && $failed eq "" && !$sealed}]]} {
                if {$p eq "legacy" && [dict get $c tag] in {file-sharing reference}} {
                    set c [if {$shareable} { legacyShare $c }]
                    if {$c eq ""} {
                        lappend droppedOut share
                        continue
                    }
                    set shareable 0
                }
                if {[dict get $c tag] eq "fallback"} { dict set c outside 1 }
                # A veil, not its hint: words anybody on the way can write.
                if {$p eq "legacy" && [dict get $c tag] eq "spoiler"} { dict set c body "" }
                lappend children $c
            } else {
                lappend droppedOut [dict get $c tag]
            }
        }
        if {[llength $droppedOut]} {
            jlog debug "OMEMO $p: unencrypted <[join $droppedOut {/> <}]/> beside the ciphertext ignored"
        }
        dict set out children $children
        return $out
    }

    # SynthesisePlain for a result with nothing to show (a key transport, a
    # duplicate, our own send coming back, one we drop): the same stanza
    # with no <body> at all, which message.tcl's ClassifyMessage does not
    # store. (An empty <body/> would be an empty message.)
    method SynthesiseBodyless {origStanza p} {
        set out [$self SynthesisePlain $origStanza "" "" $p]
        dict set out children [lmap c [dict get $out children] {
            if {[dict get $c tag] eq "body"} continue
            set c
        }]
        return $out
    }

    # An archived message (MAM): returned unchanged when it is not OMEMO, else
    # the plaintext message made of it. Every result with nothing to show is a
    # plaintext message with no <body>, never the original, whose fallback
    # text would land in the chat as a phantom message. not_for_us and crypto
    # come back marked `omemo_unreadable`, for message.tcl to count in the
    # day's run. $mode 1 is a new account's first walk (message.tcl
    # FirstWalkLive): its archive predates this device's keys, so no session
    # repair is queued for it (DoDecrypt's isMam 2). $mode `peek` is the
    # catch-up's newest page, read before the walk brings what came before
    # it: what the ratchet may not open out of order comes back as an empty
    # message marked `omemo_sealed` (SynthesisePlain), for message.tcl to
    # keep sealed until the walk's copy opens it in its turn (isMam 3).
    # $mode wait and end: a message that waited for its sender's device
    # (KeyWait), read again, and for the last time.
    method decryptForwarded {msgNode {ts ""} {mode 0}} {
        set when [expr {[string is wide -strict $ts] && $ts > 0 ? $ts / 1000000 : 0}]
        # One that waited (KeyWait) is read as a live message is, its key
        # exchange counted and its answers sent at once.
        set how [expr {$mode in {wait end} ? $mode : ""}]
        set mam [expr {$how ne "" ? 0 : $mode eq "peek" ? 3 : $mode ? 2 : 1}]
        # An archived bounce is still a bounce (OnMessage).
        if {[xsearch $msgNode -get @type] eq "error"} { return $msgNode }
        if {![::xmpp::client::omemo::hasSealParts $msgNode]} { return $msgNode }
        set encNode [$self FindEncrypted $msgNode]
        if {$encNode eq ""} {
            set foreign [$self ForeignEncryption $msgNode]
            if {$foreign eq ""} { return $msgNode }
            return [$self SynthesiseUnreadable $msgNode {*}$foreign]
        }
        set p [profileOf $encNode]
        # The sender is the occupant the room vouches for (RoomDecrypt), never
        # the room's own JID.
        if {[xsearch $msgNode -get @type] eq "groupchat"} {
            set room [roomOf [xsearch $msgNode -get @from]]
            # Opened live, as a 1:1 signal is known below.
            if {$room eq "" || [$self SignalSeen $msgNode "" $room]} {
                return [$self SynthesiseBodyless $msgNode $p]
            }
            set r [$self RoomDecrypt $room $msgNode $encNode $mam $when]
            if {$r eq ""} { return [$self SynthesiseBodyless $msgNode $p] }
            set r [$self Unshown $msgNode $r $room]
            set sender [dict get $r sender]
            if {[$self KeyWait $msgNode $r $sender $how]} { return [$self Waiting $msgNode $r $sender] }
            if {$how eq "" && $sender eq "" && [dict getdef $r reason ""] eq "unknown_sender"
                    && [set said [$self AskArchivedSender $room $msgNode $encNode]] ne ""} {
                return [$self WaitingSender $msgNode $r $said]
            }
            if {$how ne "" && [dict get $r kind] eq "decrypt_error"} {
                $self TellFailed $r [if {$sender ne ""} {string cat $sender} else {xsearch $msgNode -get @from}] $room
            } else {
                $self TellRefused $r $sender $room
            }
            return [$self Opened [$self PlainOf $msgNode $r] $msgNode $r "" $room]
        }
        set sid [xsearch $encNode header -get @sid]
        if {![isWireId $sid] || $sid <= 0} {
            return [$self SynthesiseBodyless $msgNode $p]
        }
        if {$Keys eq ""} { return [$self PlainOf $msgNode [Failed not_for_us "" $p $sid]] }
        set from [xsearch $msgNode -get @from]
        set peerJid [$self SenderOf $from]
        # A room's private message: its occupant's by the occupant-id the room
        # vouches for, or nobody's (RoomSender).
        set room [$self PmRoom $msgNode]
        if {$room ne ""} {
            set peerJid [$self RoomSender $room $msgNode 1]
            if {$peerJid eq ""} { return [$self PlainOf $msgNode [Failed unknown_sender "" $p $sid]] }
        }
        # Our own message echoed by the archive: its row holds the text.
        if {$peerJid eq $accountJid && $sid == $Device} {
            return [$self SynthesiseBodyless $msgNode $p]
        }
        # A message with no body opened live (NoteSignal): no row holds it,
        # and its key is spent. Read again it would fail once the ratchet
        # left its chain, a run's "could not be decrypted" for a receipt
        # long applied.
        if {[$self SignalSeen $msgNode $peerJid]} {
            return [$self SynthesiseBodyless $msgNode $p]
        }
        set r [$self DoDecrypt $encNode $peerJid $mam $when [$self ExpectedTo $msgNode $peerJid] \
            0 [$self NoticeChatOf $msgNode $peerJid] [expr {$room ne ""}]]
        if {$r eq ""} { return [$self SynthesiseBodyless $msgNode $p] }
        if {$room eq "" && [dict getdef $r status ""] eq "ok" && [$self SenderOf $from] eq $peerJid} {
            $self NoteResource $from $sid $when
        }
        set r [$self Unshown $msgNode $r $peerJid]
        if {[$self KeyWait $msgNode $r $peerJid $how]} { return [$self Waiting $msgNode $r $peerJid] }
        if {$how ne "" && [dict get $r kind] eq "decrypt_error"} {
            $self TellFailed $r $peerJid
        } else {
            $self TellRefused $r $peerJid
        }
        # XEP-0450: a trust message the archive kept (one sent while we were
        # away) is read as a live one is, once per stanza (AtmOnce).
        if {[dict get $r kind] eq "plaintext" && [dict get $r p] eq "v2"} {
            set tm [$self AtmFind [dict get $r content]]
            if {$tm ne ""} {
                if {[$self AtmOnce $msgNode $peerJid]} {
                    $self AtmReceived $peerJid [dict get $r dev] $tm [$self AtmWhenArchived $r $ts]
                }
                # One with no body is nothing for the chat, as live.
                if {![dict get [dict getdef $r envelope {has_body 0}] has_body]} {
                    return [$self SynthesiseBodyless $msgNode $p]
                }
            }
        }
        return [$self Opened [$self PlainOf $msgNode $r] $msgNode $r $peerJid]
    }

    # NODE, what the OMEMO message STANZA opened to (its result R), with the
    # keys it is known by (`omemo_opened`, on the node dict alone). Its key
    # is spent, and once the ratchet leaves its chain no copy of it opens
    # again. A message of its own is known by its row; one that changes
    # another (a correction, a retraction, a reaction, with a body or
    # without), answers a call or says nothing to show has none, so
    # message.tcl notes these keys (NoteOpened) when it has applied it, not
    # before. A copy is then neither read nor counted as unreadable
    # (SignalSeen).
    method Opened {node stanza r jid {room ""}} {
        if {[dict get $r kind] ne "plaintext"} { return $node }
        lassign [$self SignalKeys $stanza $jid $room] keys o
        if {![llength $keys]} { set keys $o }
        if {[llength $keys]} { dict set node omemo_opened $keys }
        return $node
    }

    # The keys a message is known by among the bodiless ones opened live:
    # {s ...}, the stanza-ids our server stamped (by our bare JID; an
    # archive's result says its own, message.tcl ParseResultNode), and
    # {c ...}, the sender's bare JID and OMEMO device and a digest of the
    # ciphertext, where no stanza-id does (NoteSignal): a carbon of our own
    # other device's has none of ours, nor has a live message on Openfire,
    # and an origin-id is the sender's word, which senders reuse (a counter
    # reset, a bot). {o ...}, the origin-id in the digest's place, is how
    # versions before 1.5.0-rc1 kept a bodiless one. A message of $room's: {r ...}, the room's stanza-id with
    # the sender's device beside it, so an occupant naming another's id (a
    # room that does not strip one) hides nothing but its own.
    method SignalKeys {stanza peerJid {room ""}} {
        set archiveId [dict getdef $stanza archive_id ""]
        if {$room ne ""} {
            set enc [$self FindEncrypted $stanza]
            set dev [if {$enc ne ""} {xsearch $enc header -get @sid}]
            if {![isWireId $dev] || $dev <= 0} { return [list {} {}] }
            set ids [if {$archiveId ne ""} {list $archiveId}]
            foreach sid [xsearch $stanza stanza-id -ns urn:xmpp:sid:0] {
                set by [xsearch $sid -get @by]
                set id [xsearch $sid -get @id]
                if {$id eq "" || [catch {jid norm $by} by] || $by ne $room} continue
                lappend ids $id
            }
            return [list [lmap id [lsort -unique $ids] { list r $room $id $dev }] \
                [list [list r $room [CipherDigest $enc] $dev]]]
        }
        set s {}
        if {$archiveId ne ""} { lappend s [list s $archiveId] }
        foreach sid [xsearch $stanza stanza-id -ns urn:xmpp:sid:0] {
            set by [xsearch $sid -get @by]
            set id [xsearch $sid -get @id]
            if {$id eq "" || [catch {jid norm $by} by] || $by ne $accountJid} continue
            lappend s [list s $id]
        }
        set o {}
        set oid [xsearch $stanza origin-id -ns urn:xmpp:sid:0 -get @id]
        set enc [$self FindEncrypted $stanza]
        set dev [if {$enc ne ""} {xsearch $enc header -get @sid}]
        if {$oid ne "" && [isWireId $dev] && $dev > 0
                && ![catch {jid norm [jid bare $peerJid]} bare]} {
            set o [list [list o $bare $oid $dev]]
        }
        set c {}
        if {[isWireId $dev] && $dev > 0 && ![catch {jid norm [jid bare $peerJid]} bare]} {
            set c [list [list c $bare $dev [CipherDigest $enc]]]
        }
        return [list $s $c $o]
    }

    proc CipherDigest {enc} {
        set text ""
        foreach p [xsearch $enc payload] { append text [dict get $p body] }
        # A payload-less element is no message; its keys then.
        if {$text eq ""} { set text [::tacky::core::xml::write $enc] }
        string range [binary encode hex [::tacky::omemo::sha256 [encoding convertto utf-8 $text]]] 0 31
    }

    # What a signal's key counts with (SIGNAL_MAX and its rooms').
    proc SignalClass {key} {
        expr {[lindex $key 0] eq "r" ? [list r [lindex $key 1]] : "chats"}
    }

    method LoadSignals {} {
        if {$SignalsLoaded} return
        set SignalsLoaded 1
        set SignalsSeen {}
        if {[catch {$store module_prefix $accountId $::xmpp::client::omemo::SIGNAL_MODULE ""} rows]} return
        foreach {key value} $rows {
            if {[string is wide -strict $value]} { dict set SignalsSeen $key $value }
        }
    }

    # A live OMEMO 2 message with no body was opened: kept by its keys, so
    # the archive's copy is not opened again (decryptForwarded).
    method NoteSignal {stanza peerJid {room ""}} {
        lassign [$self SignalKeys $stanza $peerJid $room] keys o
        # By the stanza-id when there is one; the ciphertext only for a copy
        # that has none to be known by (a carbon).
        if {![llength $keys]} { set keys $o }
        $self NoteOpened $keys
    }

    # The message known by KEYS (Opened) was applied: its copies are read no
    # more.
    method NoteOpened {keys} {
        if {![llength $keys]} return
        $self LoadSignals
        set now [tacky::clock microseconds]
        set ops {}
        foreach k $keys {
            dict set SignalsSeen $k $now
            lappend ops [::tacky::core::storage::op_module_put_text $accountId \
                $::xmpp::client::omemo::SIGNAL_MODULE $k $now]
        }
        # The oldest quarter of a class past its bound goes at once, so the
        # count (one pass) and the sort are rare: counted again only when as
        # many came as the smallest quarter holds.
        if {[incr SignalsSince [llength $keys]] >= $::xmpp::client::omemo::SIGNAL_ROOM_MAX / 4} {
            set SignalsSince 0
            foreach k [$self SignalsOver] {
                dict unset SignalsSeen $k
                lappend ops [::tacky::core::storage::op_module_delete $accountId \
                    $::xmpp::client::omemo::SIGNAL_MODULE $k]
            }
        }
        catch {$store commit $ops}
    }

    # Whether the archived $msgNode from $peerJid is a bodiless message
    # opened live (NoteSignal).
    # The keys past the bounds, the oldest first: each class down to three
    # quarters of its own, then the rooms together to theirs.
    method SignalsOver {} {
        set old [lsort -stride 2 -index 1 -integer $SignalsSeen]
        set count [dict create]
        set rooms 0
        foreach {k _} $old {
            dict incr count [SignalClass $k]
            if {[lindex $k 0] eq "r"} { incr rooms }
        }
        set drop [dict create]
        dict for {class n} $count {
            set max [expr {$class eq "chats" ? $::xmpp::client::omemo::SIGNAL_MAX
                : $::xmpp::client::omemo::SIGNAL_ROOM_MAX}]
            if {$n > $max} { dict set drop $class [expr {$n - $max * 3 / 4}] }
        }
        set out {}
        set left {}
        foreach {k _} $old {
            set class [SignalClass $k]
            if {[dict getdef $drop $class 0] > 0} {
                dict incr drop $class -1
                if {$class ne "chats"} { incr rooms -1 }
                lappend out $k
            } elseif {$class ne "chats"} {
                lappend left $k
            }
        }
        set max $::xmpp::client::omemo::SIGNAL_ROOMS_MAX
        if {$rooms > $max} { lappend out {*}[lrange $left 0 [expr {$rooms - $max * 3 / 4 - 1}]] }
        return $out
    }

    method SignalSeen {msgNode peerJid {room ""}} {
        set keys [concat {*}[$self SignalKeys $msgNode $peerJid $room]]
        if {![llength $keys]} { return 0 }
        $self LoadSignals
        foreach k $keys {
            if {[dict exists $SignalsSeen $k]} { return 1 }
        }
        return 0
    }

    # An archived message whose XEP-0420 envelope was
    # refused (`sce`: a <from/> or <to/> for another conversation, a <time/>
    # out of bounds of the archive's stamp) is told as <DecryptFailed> as a
    # live one is: a message forged or replayed while we
    # were away is a refusal the host hears of, beside its placeholder row.
    # The other failures of a catch-up stay the row alone (a day's run of
    # unreadable ones, message.tcl). Told once: the walk's or a re-walk's
    # copy of a message the ratchet already moved past is a duplicate.
    method TellRefused {r jid {room ""}} {
        if {[dict get $r kind] ne "decrypt_error" || [dict get $r reason] ne "sce"} return
        $self TellFailed $r $jid $room
    }

    # =====================================================================
    # Group chats
    # =====================================================================
    #
    # Who reads a room is the muc module's (MemberList, "Who reads the
    # room"): the room's affiliation lists, asked at each join and kept
    # current by what the room says later, so a member removed is not
    # encrypted to from the next message on, and only someone the room gives
    # an owner, admin or member affiliation is added. This module only reads
    # it: each message's key is wrapped for the members of that moment.

    # The room entry, created on first use.
    method RoomEntry {room} {
        if {![dict exists $Rooms $room]} {
            dict set Rooms $room [dict create profile "" unreachable {} sent 0 shown ""]
        }
        return [dict get $Rooms $room]
    }

    # Whether $jid names a room: a room chat (?join), a room this connection
    # is in or joining, a bookmarked one, or one muc remembers having said
    # what it is (PrivacyOf). A test's client may have no muc or bookmarks.
    method RoomMemo {on} {
        set RoomMemoOf [expr {$on ? [dict create {} 0] : ""}]
    }

    # IsRoom for PmRoom, memoized while a page is filed.
    method PmRoomIs {jid} {
        if {$RoomMemoOf ne "" && [dict exists $RoomMemoOf $jid]} {
            return [dict get $RoomMemoOf $jid]
        }
        set is [$self IsRoom $jid]
        if {$RoomMemoOf ne ""} { dict set RoomMemoOf $jid $is }
        return $is
    }

    method IsRoom {jid} {
        if {[string match {*\?join} $jid]} { return 1 }
        set room [roomOf $jid]
        if {$room eq "" || [jid resource $jid] ne ""} { return 0 }
        if {[dict exists $Rooms $room]} { return 1 }
        if {![catch {$client muc IsKnown $room} known] && $known} { return 1 }
        # A MUX channel known from its room's node, never joined yet.
        if {[$self KnownChannel $room] || [$self IsClear $room]} { return 1 }
        if {![catch {$client bookmarks Row $room} bm] && $bm ne ""} { return 1 }
        # One followed over MUC/Sub alone: a private message to its occupant is
        # no contact's full JID, to be parked for OMEMO keys the room has none of.
        if {![catch {$client muc Subscribed $room} sub] && $sub} { return 1 }
        expr {![catch {$client muc PrivacyOf $room} p] && [dict get $p known]}
    }

    # A row of the group-chat memory (module omemo_muc), "" for none.
    method RoomMemory {key} {
        if {[catch {$self Text $::xmpp::client::omemo::MUC_MODULE $key} v]} {
            return ""
        }
        return $v
    }

    method SetRoomMemory {key value} {
        if {[$self RoomMemory $key] ne $value} {
            $self PutText $::xmpp::client::omemo::MUC_MODULE $key $value
        }
        # Also when the row held it already: the cache may not (a read that
        # failed before).
        if {[string match gateway/* $key]} {
            dict set GatewayOf [string range $key [string length gateway/] end] $value
        }
    }

    # The gateway/ row of $room ("" for none, else 0 or 1), read once: every
    # presence of every room asks it (OnMucPresence, RoomReasons). Its one
    # writer is SetRoomMemory, which keeps it; a rollback drops it. A read
    # that fails answers "" and is not remembered, or the room would stay
    # "not known yet" (PlanRoom) until a restart.
    method GatewayMemory {room} {
        if {[dict exists $GatewayOf $room]} { return [dict get $GatewayOf $room] }
        if {[catch {$self Text $::xmpp::client::omemo::MUC_MODULE gateway/$room} v]} {
            return ""
        }
        dict set GatewayOf $room $v
        return $v
    }

    # Why a room cannot use OMEMO, as words ({} when it can):
    #   unknown           it has not said what it is (not joined this
    #                     connection and never seen, or its disco#info
    #                     unanswered)
    #   not_members_only  anyone may join, so the readers are not known
    #   anonymous         it does not give us its occupants' real JIDs
    #   gateway           a gateway serves it (its service's disco names a
    #                     gateway identity, RoomGateway): the gateway relays
    #                     the text to its network and could not read it
    #                     encrypted, so OMEMO is impossible there, as in a
    #                     1:1 chat with a gateway's user
    #   clear_channel     a MUX channel made without encryption (mux
    #                     IsClearChannel, since 1.5.0-beta1): never encrypted
    #                     into, whatever was chosen or its privacy is
    # The room's privacy is the muc module's (RoomReasons: from its
    # disco#info this connection, else from what it last said, so a message
    # written to a private room before the join is encrypted and waits for
    # the join); this module reads it and adds whether a gateway serves it.
    method RoomReasons {room} {
        if {[catch {$client muc RoomReasons $room} reasons]} { set reasons {unknown} }
        if {[$self IsGatewayRoom $room]} { lappend reasons gateway }
        if {[$self IsClear $room]} { lappend reasons clear_channel }
        return $reasons
    }

    # Whether $room is a MUX channel other than a room's lobby (mux
    # SealedByOmemo; the OM round's ruling, 2026-11-28): an OMEMO room
    # that cannot be switched off, whose sends never go in the clear. An
    # error is no "no": a room mux cannot tell of is encrypted.
    method IsChannel {room} {
        if {[catch {$client has mux} m] || !$m} { return 0 }
        # As the room it is: a bare JID on a gateway's domain may be a person's.
        if {[catch {$client mux SealedByOmemo $room?join} c]} {
            jlog error "OMEMO: whether $room is an encrypted channel is not known ($c); taken as one"
            return 1
        }
        return $c
    }

    # IsChannel where the question is whether a JID is a room at all
    # (IsRoom), or whose word is taken for a sender (ChannelItemSender,
    # MuxOccupantJid): an error makes no contact a room, and vouches for
    # nobody.
    method KnownChannel {jid} {
        expr {![catch {$client has mux} m] && $m && ![catch {$client mux SealedByOmemo $jid} c] && $c}
    }

    # A MUX channel in the clear (mux IsClearChannel).
    method IsClear {room} {
        expr {![catch {$client has mux} m] && $m && ![catch {$client mux IsClearChannel $room} c] && $c}
    }

    # A room's own address on a MUX service that has not said yet whether
    # its lobby is encrypted (mux ModePending, mux-0 §6.4 rule 1; since
    # 1.5.0-rc1): nothing with content goes there until it has, encrypted
    # or not. An error is no "no" either way: mux MustEncrypt then decides
    # (IsChannel), and a room it cannot tell of is encrypted.
    method ModePending {room} {
        expr {![catch {$client has mux} m] && $m && ![catch {$client mux ModePending $room?join} p] && $p}
    }

    # Whether nothing says yet what $room is, for the question whether its
    # lines go encrypted (since 1.5.0-rc1): it has never told this device
    # (muc Heard: no disco#info of this connection, nothing kept, no
    # refusal while it has us), no gateway is known to serve it, and the
    # user has not chosen for the chat. A fresh device knows a room by its
    # bookmark alone; what is written before the room's first answer waited
    # for the join and then went as the row was stamped, in the clear, and
    # its files had gone up so. Now such a room is pending as a MUX lobby
    # that has not said its mode is (mux ModePending asks here), and goes by
    # what it says: a members-only, non-anonymous room encrypted, any other
    # in the clear as before.
    #
    # The user's switch comes first: off, the room is written to in the
    # clear at once; on, it is under OMEMO by the chat's own rule and waits
    # for the room as before. A guest encrypts in no plain room, and a
    # build without the ratchet in none at all: nothing to wait for.
    method RoomUnheard {room} {
        if {!$HaveExtension || [catch {jid norm [roomOf $room]} room] || $room eq ""} { return 0 }
        if {[$self ExplicitChoice $room] ne "" || [$self GatewayMemory $room] eq "1"} { return 0 }
        if {![catch {$client anonymous} anon] && $anon} { return 0 }
        # A client without rooms has none to wait for; where muc cannot
        # say, the room is not taken as heard: an error is no permission
        # to write in the clear.
        if {[catch {$client has muc} m] || !$m} { return 0 }
        expr {[catch {$client muc Heard $room} heard] || !$heard}
    }

    # A room pending for that reason alone (mux OnlyUnheard): one on no MUX
    # service, where the user's switch is a way out.
    method OnlyUnheard {room} {
        expr {![catch {$client has mux} m] && $m && ![catch {$client mux OnlyUnheard $room} u] && $u}
    }

    # What says what $room is changed on our side (the user's switch, a
    # gateway learnt): mux looks again, and what waited goes on.
    method TellHeard {room} {
        if {![catch {$client has mux} m] && $m} { catch {$client mux RoomHeard $room} }
    }

    # mux:<ModeSettled>: the room is pending no more; the host hears what
    # the chat is now.
    method OnModeSettled {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq "" || !$HaveExtension} return
        $self TellRoomNow $room
    }

    # <RoomStatus> and <ChatState> of $room, whether anything in them
    # changed or not: a host that waits for a room to say what it is
    # (reasons `unknown`, chat_state mode_pending) hears that the wait is
    # over when the room has said, encrypted or in the clear, when the wait
    # ran out (the bound), and when the user switched.
    method TellRoomNow {room} {
        catch {$self EmitRoomStatus $room 1}
        catch {$self EmitChatState $room}
    }

    # A room's wait ran out (ChannelWait's timer): what waited fails now,
    # and the host hears of it.
    method WaitOver {room} {
        if {[$self WaitFromJoin $room [tacky::clock milliseconds]]} {
            dict set ChannelWaits $room timer [tacky::clock after $::xmpp::client::omemo::CHANNEL_WAIT_MS \
                [mymethod WaitOver $room]]
            return
        }
        $self WakeRoom $room
        $self TellRoomNow $room
    }

    # Returns once $room's mode is known; while it is pending (ModePending)
    # raises as ChannelWait does: NOT_READY while the room is asked, and
    # {TERMINAL ROOM} once it has not said for CHANNEL_WAIT_MS of a live
    # stream. Every sender of content to a room passes here before anything
    # is built (PlanRoom; message.tcl's own gates for what would go in the
    # clear).
    #
    # Two more of a lobby's states end here (mux.tcl): one that names an
    # encryption this version does not know takes nothing at all ({TERMINAL
    # ROOM}), and one where the user must choose first (mux LobbyChoice
    # `required`, mux-0 §6.4 rule 4) waits for the choice, however long.
    method ModeWait {room} {
        set room [roomOf $room]
        if {$room eq "" || [catch {$client has mux} m] || !$m} return
        if {![catch {$client mux Unwritable $room?join} u] && $u} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL ROOM} \
                "not sent to $room: it is encrypted in a way this version does not know"
        }
        if {![catch {$client mux LobbyChoice $room?join} c] && $c eq "required"} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "whether to go on encrypting in $room is the user's to choose first"
        }
        if {![$self ModePending $room]} return
        # Asked already by the join we are back with, which its one answer
        # ends: no bound that fails what waits (muc RejoinAsks).
        if {![catch {$client muc RejoinAsks $room} once] && $once} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "$room has not said yet whether it is as open as it was"
        }
        $self AskWhatItIs $room
        $self ChannelWait $room "whether $room is encrypted is not known yet" \
            "the room did not say whether it is encrypted" UNKNOWN
    }

    method AskWhatItIs {room} {
        # Asked what it is: by the join that is out or made for the line
        # (muc AskRoom), else followed as a channel never joined is.
        # (muc knows itself whether there is a stream to ask on.)
        catch {$client muc AskRoom $room}
        if {$Connected && ([catch {$client muc is_joined -jid $room} joined] || !$joined)
                && ([catch {$client muc IsKnown $room} known] || !$known)} {
            catch {$client muc FollowChannel $room}
        }
        $self ReAskSoon $room
    }

    # While something waits to hear what $room is, the room is asked again
    # inside the wait (REASK_MS after its start), and at once when it lets
    # us in (OnMucJoined): an answer lost on the way, or a join that came
    # after the first question went unanswered, would otherwise be asked
    # again by muc only after the wait had failed what was written. The
    # chain ends with the wait (ChannelWaitDone).
    typevariable REASK_MS {5000 10000 20000}
    variable ReAsks {}
    method ReAskSoon {room} {
        if {[dict exists $ReAsks $room] || !$Connected} return
        dict set ReAsks $room [lmap ms $REASK_MS { tacky::clock after $ms [mymethod ReAsk $room] }]
    }
    method ReAsk {room} {
        if {!$Connected || (![$self ModePending $room] && "unknown" ni [$self RoomReasons $room])} return
        catch {$client muc AskInfoAgain $room}
    }

    # A MUX channel learnt, or its mode changed: what waited to know goes
    # on (or fails), and the host hears of the switch.
    method OnMuxChannel {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq "" || !$HaveExtension} return
        if {[dict exists $ChannelWaits $room] && ([$self IsClear $room]
                || (![$self IsChannel $room] && ![$self ModePending $room]))} { $self ChannelWaitDone $room }
        $self WakeRoom $room
        if {[dict exists $Rooms $room]} { $self EmitRoomStatus $room }
    }

    # Whether a gateway serves $room, as last known (RoomGateway).
    method IsGatewayRoom {room} {
        expr {[$self GatewayMemory $room] eq "1"}
    }

    # Whether OMEMO is on for a room: eligible, and not switched off. On by
    # default, as in Conversations: a members-only room whose members are all
    # known is the conversation its members expect to be private.
    method IsRoomEnabled {room} {
        if {!$HaveExtension} { return 0 }
        # A MUX channel is always encrypted, whatever was chosen or what it
        # says of itself (PlanRoom fails its sends closed when it cannot
        # be): no switch, never the clear.
        # (So is a lobby that has not said its mode yet, mux ModePending,
        # which mux SealedByOmemo answers 1 for: what is written waits for
        # the answer, PlanRoom ModeWait, and is judged again by it,
        # message.tcl LobbyRejudge.)
        if {[$self IsChannel $room]} { return 1 }
        $self RoomRule $room
    }

    # IsRoomEnabled by the room's own rule alone, whatever mux says of its
    # address: what the room said of itself (this connection, else kept)
    # and the user's switch. message.tcl asks it for a lobby whose mode is
    # pending: a line the rule itself puts under OMEMO is not one written
    # so for the pending mode alone (LobbyNote).
    method RoomRule {room} {
        set reasons [$self RoomReasons $room]
        if {[llength $reasons]} {
            # A room that was encrypted here stays on whatever it, or its
            # service, says of itself now (WasEncrypted): its sends fail
            # (PlanRoom) until the user switches it off.
            # So does one the user switched on (HeldEncrypted).
            return [$self HeldEncrypted $room $reasons]
        }
        set v [$self ExplicitChoice $room]
        expr {$v eq "" ? 1 : $v}
    }

    # Whether $room was encrypted with OMEMO here: a message of ours was
    # written under OMEMO (RoomSent), or one that came was opened
    # while the room was one OMEMO is on in (members-only and
    # non-anonymous as it said then, or a MUX channel). Remembered with the
    # room (omemo_muc encrypted/$room), so a cleared history does not
    # forget it. A room of before this rule is judged by its history: our
    # own OMEMO rows count; rows that came count only while what the room
    # last said of itself (muc's kept features) is eligible, and are taken
    # into the room's memory at the moment it says otherwise (OnMucPrivacy).
    # A message that came into a room not eligible never counts: no
    # stranger in a public room holds it to OMEMO. Rows of another
    # encryption (a Matrix gateway room's Megolm) are not OMEMO's.
    # Since 1.5.0-rc1.
    #
    # Such a room is never written to in the clear by anybody's word but
    # the user's: not when its service starts to name itself a gateway,
    # nor when the room says it is no longer members-only or shows no
    # addresses any more. IsRoomEnabled stays on there, PlanRoom fails
    # what is written, and `set_enabled 0` is the one way to the clear.
    # A room never encrypted here goes as it says, as before.
    variable EncryptedRooms {}
    method WasEncrypted {room} {
        if {[dict exists $EncryptedRooms $room]} { return [dict get $EncryptedRooms $room] }
        set was [expr {[$self RoomMemory encrypted/$room] eq "1"}]
        if {!$was} {
            # A store that cannot say is no word that it never was.
            if {[catch {$client message messagestore wasEncrypted ${room}?join omemo 1} was]} { return 1 }
            if {!$was && ![catch {$client muc RoomReasons $room 1} kept] && ![llength $kept]} {
                if {[catch {$client message messagestore wasEncrypted ${room}?join omemo} was]} { return 1 }
            }
            if {$was} { catch {$self SetRoomMemory encrypted/$room 1} }
        }
        dict set EncryptedRooms $room $was
        return $was
    }

    # The room, eligible until now, says it is not any more: whatever was
    # encrypted in it here holds it (WasEncrypted), a message that came too.
    method HoldIfEncrypted {room} {
        if {[dict getdef $EncryptedRooms $room 0]} return
        if {[catch {$client message messagestore wasEncrypted ${room}?join omemo} was] || $was} {
            $self NoteEncrypted $room
        }
    }

    # Whether a room not eligible for $reasons is held to OMEMO all the
    # same: it was encrypted here (WasEncrypted), or the user switched
    # OMEMO on in it, which holds as in a chat with a contact (their word
    # is not undone by the room's). Never one the user switched off, nor a
    # MUX channel made in the clear, which is never encrypted into.
    method HeldEncrypted {room reasons} {
        if {"clear_channel" in $reasons} { return 0 }
        set v [$self ExplicitChoice $room]
        expr {$v ne "0" && ($v eq "1" || [$self WasEncrypted $room])}
    }

    # A message of ours was written to $room under OMEMO, or one was
    # opened while OMEMO is on there.
    method NoteEncrypted {room} {
        if {[dict getdef $EncryptedRooms $room 0]} return
        dict set EncryptedRooms $room 1
        catch {$self SetRoomMemory encrypted/$room 1}
    }

    # Whether $room's service is a gateway, asked of the service once a
    # session (roster IfGateway) whenever the room describes itself, and kept
    # with the room, so the next connection knows before the answer.
    #
    # Until the first answer a room's sends wait (PlanRoom: NOT_READY) and
    # are woken by it: a gateway's room then takes a message the default
    # alone marked `omemo` in the clear (DefaultPlaintext) and fails one the
    # user switched on; any other room sends it encrypted. A service that
    # does not answer is no gateway (roster IfGateway: an error or the iq's
    # timeout is no), so a send never waits past that timeout and is then
    # encrypted: never plaintext into a room that may be a private one, and
    # never OMEMO into a room known to be a gateway's.
    method RoomGateway {room} {
        if {[catch {
            $client roster IfGateway [jid domain $room] \
                [mymethod OnRoomGateway $room 1] [mymethod OnRoomGateway $room 0]
        } err]} {
            jlog debug "OMEMO $room: whether its service is a gateway not asked ($err); taken as no"
            $self OnRoomGateway $room 0
        }
    }

    method OnRoomGateway {room gateway} {
        set gateway [expr {$gateway ? 1 : 0}]
        set before [$self GatewayMemory $room]
        if {$before eq $gateway} return
        # Eligible until this word: what was encrypted here holds it.
        if {$gateway && ![llength [$self RoomReasons $room]]} { $self HoldIfEncrypted $room }
        set was [$self IsRoomEnabled $room]
        set unheard [$self OnlyUnheard $room]
        $self SetRoomMemory gateway/$room $gateway
        if {$unheard} { $self TellHeard $room }
        if {[$self IsRoomEnabled $room] != $was} {
            $client emit omemo <Enabled> -jid $room -value [$self IsRoomEnabled $room]
        }
        # Sends parked for the answer, or on a room no longer eligible, go
        # on (or fail) now.
        $self WakeRoom $room
        $self EmitRoomStatus $room
    }

    # The rooms $jid is a member of (those a message to it is encrypted to):
    # none a gateway serves.
    method RoomsOf {jid} {
        if {[catch {$client muc RoomsOfMember $jid} rooms]} { return {} }
        set out {}
        foreach room $rooms {
            if {![$self IsGatewayRoom $room]} { lappend out $room }
        }
        return $out
    }

    # Whether $jid is a member of a room we know.
    method RoomPeer {jid} {
        expr {[llength [$self RoomsOf $jid]] > 0}
    }

    # The room's member list as muc keeps it: {list L members {jid affil ...}}.
    method MemberList {room} {
        if {[catch {$client muc MemberList $room} m]} {
            return [dict create list none members {}]
        }
        return $m
    }

    # none, pending, complete, partial or presence (MemberList).
    method RoomMemberList {room} {
        dict get [$self MemberList $room] list
    }

    # The members a message to $room is encrypted to, less our own account:
    # none in a room a gateway serves.
    method RoomMembers {room} {
        set out {}
        if {[$self IsGatewayRoom $room]} { return $out }
        dict for {m affil} [dict get [$self MemberList $room] members] {
            if {$m ne $accountJid && $m ne $room} { lappend out $m }
        }
        return [lsort $out]
    }

    # A member's lists (and through them its bundles), unless known.
    method WarmMember {jid} {
        foreach p $::xmpp::client::omemo::PROFILES {
            if {![dict exists $Lists [list $jid $p]]} {
                $self FetchDevicelist $jid $p
            }
        }
    }

    method OnMucJoining {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        dict unset Rooms $room
        $self RoomEntry $room
    }

    # Joined: muc asks the member list of a room that can use OMEMO.
    method OnMucJoined {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        $self RoomEntry $room
        $self EmitRoomStatus $room
        # Something waits to hear what the room is, and the room has us
        # now: asked at once (ReAsk).
        if {[dict exists $ReAsks $room]} { $self ReAsk $room }
        # What waited for the room's members is driven again from inside,
        # where its lists are asked (PlanRoom).
        if {[$self RoomMemberList $room] in {none pending}} { $self WakeRoom $room }
    }

    # Who else reads $room, for the last gate before a line is written
    # (message.tcl AloneGate): `alone` when its members are known and none
    # but us is among them, `others` when the list names somebody, and
    # `unknown` while the list is not in or was not shown to us from inside
    # (muc MemberList). Not known is not nobody.
    method RoomOthers {room} {
        set room [roomOf $room]
        if {$room eq "" || [$self RoomMemberList $room] in {none pending}} { return unknown }
        expr {[llength [$self RoomMembers $room]] ? "others" : "alone"}
    }

    # Whether the OMEMO in $stanza carries keys for devices of our own
    # account alone: every OMEMO 2 <keys/> is ours, every OMEMO 0.3 key is
    # for a device of ours. 0 for a stanza without OMEMO, or with no key.
    method SealedForUsAlone {stanza} {
        set any 0
        set own [list $Device {*}[dict keys [dict getdef $Devs $accountJid {}]]]
        foreach enc [xsearch $stanza encrypted] {
            switch -- [::xmpp::client::omemo::profileOf $enc] {
                v2 {
                    foreach j [xsearch $enc header keys -gather @jid] {
                        set any 1
                        if {[catch {jid norm [jid bare $j]} n] || $n ne $accountJid} { return 0 }
                    }
                }
                legacy {
                    foreach rid [xsearch $enc header key -gather @rid] {
                        set any 1
                        if {$rid ni $own} { return 0 }
                    }
                }
            }
        }
        return $any
    }

    # The room's members changed (muc MemberList): a new member's lists are
    # fetched, so a send finds them warm; the room's trust_list is its
    # members' and is told, since a member whose device list is known
    # already (a contact read for a 1:1, a room joined earlier) has no list
    # fetch to tell it, and a host that asked before the join holds the
    # empty list of a room with no members yet; a settled list wakes the
    # room's parked sends. The fetches and what is told wait for idle
    # (RoomChanged): a join brings one change per occupant's presence, and
    # each walked every member. A send woken meanwhile fetches the lists it
    # lacks itself (PlanRoom).
    method OnMucMembers {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        $self RoomEntry $room
        set m [$self MemberList $room]
        $self RoomChanged $room 1
        if {[dict get $m list] ni {none pending}} { $self WakeRoom $room }
    }

    method OnMucLeft {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        dict unset Rooms $room
        dict unset RoomsDirty $room
        dict unset ProfilesOf $room
        # Left on purpose: the occupant-ids it vouched for are of no more use
        # (a room that put us out is rejoined, and keeps them).
        if {![string is true -strict [dict getdef $args -involuntary 0]]} {
            $self ForgetOccupants $room
        }
    }

    # Every occupant-id kept for $room, from the store and the cache.
    method ForgetOccupants {room} {
        catch {
            set rows [$store module_prefix $accountId $::xmpp::client::omemo::MUC_MODULE occ/$room/]
            $self DeleteRows $::xmpp::client::omemo::MUC_MODULE [dict keys $rows]
        }
        dict unset OccupantJids $room
        dict unset OccupantCount $room
    }

    # The room's disco#info: its status says what it is.
    method OnMucRoomInfo {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq "" || ![dict getdef [dict get $args -info] fetched 0]} return
        $self EmitRoomStatus $room
        $self RoomGateway $room
    }

    # Whether the room's readers are known changed (muc RoomReasons, against
    # what it said the time before): a room that can use OMEMO now has the
    # occupants OnMucPresence skipped taken, and one that became eligible or
    # stopped being says so (<Enabled>); sends parked on a room no longer
    # eligible fail now. A gateway's room, as last known, is no room for
    # OMEMO whatever it says of itself.
    method OnMucPrivacy {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        set gateway [$self IsGatewayRoom $room]
        set was [expr {!$gateway && ![llength [dict get $args -was]]}]
        set now [expr {!$gateway && ![llength [dict get $args -reasons]]}]
        if {$was && !$now} { $self HoldIfEncrypted $room }
        if {$now && !$was} {
            if {![catch {$client muc occupants -jid $room} occs]} {
                foreach occ $occs {
                    catch {$self TakeOccupant $room [$client muc Shown $room $occ]}
                }
            }
        }
        if {$now != $was} {
            $client emit omemo <Enabled> -jid $room -value [$self IsRoomEnabled $room]
            $self WakeRoom $room
        }
        $self EmitRoomStatus $room
    }

    # An occupant as the room describes it: the occupant-id where the room
    # vouches for one, with the real JID its presence carried (who is a
    # member is muc's). Only in a room that can use OMEMO: any other (a big
    # public one, or one cycling fresh JIDs) would have us keep their
    # occupant-ids for good. A room not known yet is caught up when its
    # disco#info says it is eligible.
    method OnMucPresence {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        $self RoomEntry $room
        if {[llength [$self RoomReasons $room]]} return
        $self TakeOccupant $room [dict get $args -occupant]
    }

    method TakeOccupant {room occ} {
        if {[dict getdef $occ jid ""] eq "" || [catch {jid norm [jid bare [dict get $occ jid]]} real]} {
            return
        }
        set occId [dict getdef $occ occupant_id ""]
        if {$occId ne ""} { $self LearnOccupant $room $occId $real }
    }

    # An occupant-id the room vouched for and the real JID its presence
    # carried, kept: archived messages are attributed by it (RoomSender). The
    # first JID stays: XEP-0421 gives each real JID its own id, so another JID
    # under the same id is the room contradicting itself.
    method LearnOccupant {room occId real} {
        if {[string length $occId] > 128} return
        set known [$self OccupantJid $room $occId]
        if {$known eq $real} return
        if {$known ne ""} {
            jlog warn "OMEMO $room: occupant-id $occId was $known and is now said to be $real;\
                keeping $known"
            return
        }
        if {![dict exists $OccupantCount $room]} {
            set n 0
            catch {
                set n [expr {[llength [$store module_prefix $accountId \
                    $::xmpp::client::omemo::MUC_MODULE occ/$room/]] / 2}]
            }
            dict set OccupantCount $room $n
        }
        if {[dict get $OccupantCount $room] >= $MAX_ROOM_OCCUPANT_IDS} {
            jlog debug "OMEMO $room: $MAX_ROOM_OCCUPANT_IDS occupant-ids kept already; $occId not kept"
            return
        }
        dict set OccupantJids $room $occId $real
        if {![catch {$self SetRoomMemory occ/$room/$occId $real}]} {
            dict incr OccupantCount $room
        }
    }

    # The real bare JID a channel of the MUX room $muxRoom paired with the
    # occupant id $occId (a room's occupant ids are the same in all its
    # channels, the MUX design §3.2): from the presences of its channels
    # we are in or have kept occupant ids of; "" when none did (muxvoice
    # Vouch: a call key's binding names whom).
    method MuxOccupantJid {muxRoom occId} {
        if {$occId eq ""} { return "" }
        foreach r [lsort -unique [concat [dict keys $Rooms] [dict keys $OccupantJids]]] {
            if {[catch {$client mux RoomOf $r} owner] || $owner ne $muxRoom || ![$self KnownChannel $r]} continue
            set j [$self OccupantJid $r $occId]
            if {$j ne ""} { return $j }
        }
        return ""
    }

    method OccupantJid {room occId} {
        if {![dict exists $OccupantJids $room $occId]} {
            set v [$self RoomMemory occ/$room/$occId]
            if {$v eq ""} { return "" }
            dict set OccupantJids $room $occId $v
        }
        return [dict get $OccupantJids $room $occId]
    }

    # Who wrote a room message: the real bare JID the room gives its occupant,
    # "" when it has not. Live, from the presence under that nick, but where
    # the room vouches for occupant-ids only if the message's id is the
    # presence's (another is a nick that changed hands, or history). Then, and
    # for the archive, by the occupant-id alone. Never by an archived
    # message's nick, nor by anything the occupant wrote (the envelope's
    # <from/>, which is checked against this); a MUX channel's own
    # muc#user <item/> last (ChannelItemSender).
    method RoomSender {room stanza isMam} {
        # One read again (KeyWait) is whose the room said when it came.
        if {[dict exists $stanza omemo_sender]} { return [dict get $stanza omemo_sender] }
        set from [xsearch $stanza -get @from]
        if {![jid valid $from]} { return "" }
        set nick [jid resource $from]
        set occId ""
        if {![catch {$client muc TrustsOccupantId $room} vouched] && $vouched} {
            set occId [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
        }
        if {!$isMam && $nick ne ""
                && ![catch {$client muc occupant -jid $room -nick $nick} occ]
                && $occ ne "" && [dict getdef $occ jid ""] ne ""} {
            set held [dict getdef $occ occupant_id ""]
            if {$occId eq "" || $held eq "" || $occId eq $held} {
                return [jid norm [jid bare [dict get $occ jid]]]
            }
        }
        if {$occId ne ""} {
            if {![catch {$client muc my_occupant_id -jid $room} mine] && $mine ne "" && $mine eq $occId} {
                return $accountJid
            }
            set known [$self OccupantJid $room $occId]
            if {$known ne ""} { return $known }
        }
        set j [$self ChannelItemSender $room $stanza]
        if {$j ne ""} { return $j }
        # One who writes without being in the room (MUC/Sub): said now, by
        # the room's list of its subscribers; from an archive, or the history
        # a room replays, by the message's one item where the room says the
        # same of its nick, which may have been another's then.
        if {!$isMam && ![SaidBefore $stanza]} { return [$self SubscriberOf $room $nick] }
        set j [$self ArchivedItem $room $stanza]
        if {$j eq "" || [$self OtherOccupant $room $j $occId]
                || [$self NickHolder $room $nick $occId] ne $j} { return "" }
        return $j
    }

    # Whether a live line is not of now: the history a join replays.
    proc SaidBefore {stanza} { expr {[llength [xsearch $stanza delay -ns urn:xmpp:delay]] > 0} }

    # The real bare JID in the muc#user <item/> of an archived message, "" with
    # none, or more than one. ejabberd's archive puts it there; it counts
    # only together with the room's own word (NickHolder).
    method ArchivedItem {room stanza} {
        if {[llength [$self RoomReasons $room]]} { return "" }
        set items [xsearch $stanza x -ns http://jabber.org/protocol/muc#user item -gather @jid]
        if {[llength $items] != 1} { return "" }
        set j [lindex $items 0]
        if {$j eq "" || [catch {jid norm [jid bare $j]} j] || ![jid valid $j]} { return "" }
        return $j
    }

    # The real bare JID the room itself gives for $nick: its occupant's, by
    # the presence (none where that has another occupant-id than $occId), else
    # its subscriber's.
    method NickHolder {room nick occId} {
        if {[catch {$client muc occupant -jid $room -nick $nick} occ] || $occ eq ""} {
            return [$self SubscriberOf $room $nick]
        }
        set held [dict getdef $occ occupant_id ""]
        if {[dict getdef $occ jid ""] eq "" || ($occId ne "" && $held ne "" && $occId ne $held)} { return "" }
        return [jid norm [jid bare [dict get $occ jid]]]
    }

    # Whether the room gave $real another occupant-id than $occId: each real
    # JID has one of its own (XEP-0421).
    method OtherOccupant {room real occId} {
        if {$occId eq ""} { return 0 }
        if {$real eq $accountJid} {
            return [expr {![catch {$client muc my_occupant_id -jid $room} mine] && $mine ni [list "" $occId]}]
        }
        foreach {key j} [$store module_prefix $accountId $::xmpp::client::omemo::MUC_MODULE occ/$room/] {
            if {$j eq $real && $key ne "occ/$room/$occId"} { return 1 }
        }
        return 0
    }

    # A message whose sender the room has not named: whether the room is
    # asked who is subscribed to it, the message waiting meanwhile under the
    # occupant's address (message.tcl KeyWaitNamed).
    method AskSender {room stanza} {
        set from [xsearch $stanza -get @from]
        if {[llength [$self RoomReasons $room]] || [jid resource $from] eq ""
                || [catch {$client message KeyWaitRoom $from $stanza} ok] || !$ok} { return 0 }
        # A room followed alone was not asked for its members: before its
        # subscribers, so both are known when those are.
        if {[$self RoomMemberList $room] eq "none"} { catch {$client muc FetchMembers $room} }
        expr {![catch {$client muc AskSubscribers $room [jid resource $from] [mymethod SenderAsked $room $from]} asked] && $asked}
    }

    # AskSender for an archived or replayed message sealed for this device,
    # and only one whose item the room's word may still bear out: whom it
    # names, "" for one that does not wait.
    method AskArchivedSender {room stanza encNode} {
        set j [$self ArchivedItem $room $stanza]
        if {$j eq "" || [catch {encFromNode $encNode $Device} enc] || ![$self KeyedForUs $enc]} { return "" }
        set occId ""
        if {![catch {$client muc TrustsOccupantId $room} vouched] && $vouched} {
            set occId [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
        }
        set nick [jid resource [xsearch $stanza -get @from]]
        if {[$self OtherOccupant $room $j $occId]
                || ![catch {$client muc occupant -jid $room -nick $nick} occ] && $occ ne ""
                || [$self SubscriberOf $room $nick] ne "" || ![$self AskSender $room $stanza]} { return "" }
        return $j
    }

    method SenderAsked {room from} {
        $client message KeyWaitNamed $from [$self SubscriberOf $room [jid resource $from]]
    }

    # The member of $room, or our own account, that its list of subscribers
    # has under $nick (muc SubscriberJid), "" for none.
    method SubscriberOf {room nick} {
        if {[catch {$client muc SubscriberJid $room $nick} j]
                || ($j ne $accountJid && $j ni [$self RoomMembers $room])} { return "" }
        return $j
    }

    # A MUX channel's archived or MUC/Sub copy of a message names its
    # sender's real JID in a muc#user <item jid/> the service puts there
    # (the OM round's IO-1; the service strips any the sender wrote, before
    # relaying and archiving: mux b211480): taken in a channel when no
    # occupant-id this client paired with a JID named someone. The
    # service's word as its member lists and presences are: not checked
    # against the member list as it is now, which at a catch-up is not in
    # yet, or no longer names someone who wrote while we were away and
    # left since (interop IO-3: a third-party member's message filed
    # unreadable). The pairing with the copy's occupant-id is kept, where
    # the room vouches for occupant ids, for the next copy and for a call
    # key's binding (MuxOccupantJid).
    method ChannelItemSender {room stanza} {
        if {![$self KnownChannel $room]} { return "" }
        set j [xsearch $stanza x -ns http://jabber.org/protocol/muc#user item -get @jid]
        if {$j eq "" || [catch {jid norm [jid bare $j]} j] || ![jid valid $j]} { return "" }
        set occId [xsearch $stanza occupant-id -ns urn:xmpp:occupant-id:0 -get @id]
        if {$occId ne "" && $j ne $accountJid
                && ![catch {$client muc TrustsOccupantId $room} vouched] && $vouched} {
            catch {$self LearnOccupant $room $occId $j}
        }
        return $j
    }

    # One room message's <encrypted/> through DoDecrypt as its sender: the
    # result with `sender` added, kind `own` for our own message reflected
    # (its row holds the text), "" for a malformed element. A sender the room
    # has not named is `unknown_sender`.
    method RoomDecrypt {room stanza encNode isMam {when 0}} {
        set p [profileOf $encNode]
        set sid [xsearch $encNode header -get @sid]
        if {![isWireId $sid] || $sid <= 0} { return "" }
        # No identity yet: nothing is keyed for this device, and the room gets
        # the placeholder rather than lose the message as malformed.
        if {$Keys eq ""} { return [dict replace [Failed not_for_us "" $p $sid] sender ""] }
        set sender [$self RoomSender $room $stanza $isMam]
        if {$sender eq ""} {
            jlog debug "OMEMO $room: [xsearch $stanza -get @from] is no occupant whose\
                real JID the room gave; not decrypted"
            return [dict replace [Failed unknown_sender "" $p $sid] sender ""]
        }
        if {$sender eq $accountJid && $sid == $Device} {
            return [dict replace [Result own "" "" $p $sid] sender $sender]
        }
        set r [$self DoDecrypt $encNode $sender $isMam $when $room 1 $room?join 1]
        if {$r eq ""} { return "" }
        return [dict replace $r sender $sender]
    }

    # A live groupchat message, from tacky_muc: the stanza to take in (itself
    # when not OMEMO, else the plaintext message made of it), or "" when there
    # is nothing to show. A failure is told as <DecryptFailed> with the room,
    # and the chat gets its placeholder.
    method decryptRoomMessage {room stanza} {
        set encNode [$self FindEncrypted $stanza]
        if {$encNode eq ""} { return $stanza }
        set room [roomOf $room]
        set r [$self RoomDecrypt $room $stanza $encNode 0 [$self SentAt ${room}?join $stanza]]
        if {$r eq ""} {
            jlog warn "OMEMO: malformed <encrypted/> in $room; a placeholder in its place" -stanza $stanza
            set r [dict replace [Malformed $encNode] sender ""]
        }
        set r [$self Unshown $stanza $r $room]
        set kind [dict get $r kind]
        set sender [dict get $r sender]
        if {$kind in {keytransport duplicate dropped}} {
            jlog debug "OMEMO $kind from $room ($sender/[dict get $r dev])"
            return ""
        }
        if {[$self KeyWait $stanza $r $sender]} { return [$self Waiting $stanza $r $sender] }
        if {$sender eq "" && [dict getdef $r reason ""] eq "unknown_sender" && ![SaidBefore $stanza]
                && [$self AskSender $room $stanza]} {
            return [$self Waiting $stanza $r [xsearch $stanza -get @from]]
        }
        if {$sender eq "" && [dict getdef $r reason ""] eq "unknown_sender" && [SaidBefore $stanza]
                && [set said [$self AskArchivedSender $room $stanza $encNode]] ne ""} {
            return [$self WaitingSender $stanza $r $said]
        }
        if {$kind eq "decrypt_error"} {
            $self TellFailed $r [if {$sender ne ""} {string cat $sender} else {xsearch $stanza -get @from}] $room
        }
        return [$self Opened [$self PlainOf $stanza $r] $stanza $r "" $room]
    }

    # Nothing in flight that the room's next send waits on.
    method RoomSettled {room} {
        set jids [dict create $accountJid 1]
        foreach m [$self RoomMembers $room] {
            if {[dict exists $BundlesOf $m]} { return 0 }
            dict set jids $m 1
        }
        if {[dict exists $BundlesOf $accountJid]} { return 0 }
        dict for {key cbs} $ListWaiters {
            if {[dict exists $jids [lindex $key 0]]} { return 0 }
        }
        return 1
    }

    # Retry the room's parked sends (message.tcl OnOmemoSessionReady takes the
    # room's chat as the peer).
    method WakeRoom {room} {
        $client bus publish omemo:<SessionReady> -jid ${room}?join
    }

    # A member's (or our own) keys moved: wake each settled room it reads.
    method WakeRoomsOf {jid} {
        set rooms [expr {$jid eq $accountJid ? [dict keys $Rooms] : [$self RoomsOf $jid]}]
        foreach room $rooms {
            if {[$self RoomMemberList $room] in {none pending}} continue
            if {![$self RoomSettled $room]} continue
            $self WakeRoom $room
        }
    }

    # In the words of a send that failed because a room whose switch is on
    # did not say what it is: message.tcl WaitStamped knows such a row of an
    # earlier version by it.
    typevariable HELD_ON "switched on"

    # The plan of a room message under $ps, as PlanWith makes one for a chat,
    # or raise:
    #   TACKY_OMEMO_NOT_READY           the member list, a device list or a
    #                                   bundle is being fetched
    #   {TACKY_OMEMO_TERMINAL ROOM}     the room is not eligible
    #   {TACKY_OMEMO_TERMINAL MEMBERS}  no member but us can be encrypted
    #                                   to (<MembersUnreachable> says who)
    # A member with no device listed under $ps, or none that can be encrypted
    # to (untrusted, undecided past blind trust, held back by the downgrade
    # rule, no bundle to be had), is left out of the send and the others get
    # it; <MembersUnreachable> -sent 1 and the plan's `left_out` say who,
    # and the row keeps them (Message omemo_left_out). Trust still decides
    # whom a key goes to: nothing is sent to a device it would not be sent
    # to in a chat, and nothing goes in the clear. Only a room where no
    # member but us is reached fails. Each member's devices get
    # their own best profile, so a room of mixed members gets the double
    # envelope.
    method PlanRoom {room ps} {
        # A lobby whose mode is not known yet takes nothing: it waits to
        # hear, whatever is known of the room otherwise.
        $self ModeWait $room
        if {$Keys eq ""} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "OMEMO account not initialised yet"
        }
        $self RequireOwnListed
        set reasons [$self RoomReasons $room]
        # A MUX channel that has not said what it is yet (never joined
        # here, its disco#info to come) waits for it: it is encrypted
        # whatever it turns out to be.
        if {$reasons eq "unknown" && [$self IsChannel $room]} {
            # Not joined as XEP-0045 does (the native join alone): followed,
            # so it is asked what it is.
            if {[catch {$client muc is_joined -jid $room} joined] || !$joined} {
                catch {$client muc FollowChannel $room}
            }
            $self ChannelWait $room "the channel $room has not said who reads it yet"
        }
        if {[llength $reasons]} {
            if {[$self HeldEncrypted $room $reasons]} {
                # Not known this time what it is: it says at the join, and
                # is waited for as one never heard is (ModeWait).
                if {$reasons eq "unknown"} {
                    $self AskWhatItIs $room
                    $self ChannelWait $room "$room has not said what it is yet" \
                        "the room did not say what it is, and encryption is $HELD_ON for this\
                         chat: switch it off to write there without" UNKNOWN
                }
                return -code error -errorcode {TACKY_OMEMO_TERMINAL ROOM} \
                    "$room can no longer be encrypted ([join $reasons {, }]): not sent.\
                     Switch encryption off for this chat to write there"
            }
            return -code error -errorcode {TACKY_OMEMO_TERMINAL ROOM} \
                "$room cannot use OMEMO ([join $reasons {, }])"
        }
        # An ordinary room followed alone (muc FollowedAlone): its list is
        # asked for a send, and the wait for it has an end as a channel's.
        if {[catch {$client muc FollowedAlone $room} alone]} { set alone 0 }
        # It has said what it is; a channel's wait goes on below.
        if {!$alone && ![$self IsChannel $room]} { $self ChannelWaitDone $room }
        # Never encrypted before the room's service has said whether it is a
        # gateway (RoomGateway, asked when the room described itself).
        if {[$self GatewayMemory $room] eq ""} {
            if {[$self IsChannel $room]} {
                $self ChannelWait $room "whether a gateway serves $room is not known yet"
            }
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "whether a gateway serves $room is not known yet"
        }
        $self RoomEntry $room
        # Those in a room know who wrote from outside it by the occupant id
        # it stamps, or not at all: with none the line would reach them and
        # be read by nobody. It goes once we are in.
        if {$alone && (([catch {$client muc TrustsOccupantId $room} ids]) || !$ids)} {
            $self ChannelWait $room "written from outside the room" \
                "the people there could not read it; join the room to write"
        }
        set list [$self RoomMemberList $room]
        if {$alone && [$client muc MembersStale $room]} { set list none }
        if {$list in {none pending}} {
            # Asked of a room we are in, and of one followed over MUC/Sub
            # alone (muc FetchMembers takes either).
            if {$list eq "none"} {
                if {![catch {$client muc is_joined -jid $room} joined] && $joined} {
                    catch {$client muc FetchMembers $room}
                } elseif {$alone || [$self IsChannel $room]} {
                    catch {$client muc FollowChannel $room}
                }
            }
            if {$alone} {
                $self ChannelWait $room "the member list of $room is not in yet" \
                    "the room did not say who reads it"
            }
            if {[$self IsChannel $room]} {
                $self ChannelWait $room "the member list of $room is not in yet"
            }
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "the member list of $room is not in yet"
        }
        $self ChannelWaitDone $room
        set members [$self RoomMembers $room]
        set unknown 0
        foreach jid [list $accountJid {*}$members] {
            foreach p $ps {
                if {![dict exists $Lists [list $jid $p]]} {
                    $self FetchDevicelist $jid $p
                    set unknown 1
                }
            }
        }
        if {$unknown} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "device lists of $room's members are being fetched"
        }
        set left [dict create]
        set reach {}
        set refetched 0
        set now [tacky::clock milliseconds]
        foreach m $members {
            set any 0
            foreach p $ps {
                if {[llength [dict getdef $Lists [list $m $p] {}]]} { set any 1 }
            }
            # An empty list read earlier may be stale: a room's member is
            # seldom a roster contact, whose list changes would reach us
            # (+notify needs a subscription), and a member who signed in
            # after we read theirs (a fresh guest, a new install) is
            # listed now. Asked again once per EMPTY_LIST_RECHECK_MS before
            # they are left out; the send waits for the answer.
            if {!$any && $now - [dict getdef $EmptyListAsked $m -1000000000] >= $::xmpp::client::omemo::EMPTY_LIST_RECHECK_MS} {
                dict set EmptyListAsked $m $now
                foreach p $ps { $self FetchDevicelist $m $p }
                set refetched 1
                continue
            }
            if {$any} { lappend reach $m } else { dict set left $m no_devices }
        }
        if {$refetched} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "device lists of $room's members without devices asked again"
        }
        # A room of us alone is planned for our own devices.
        if {[llength $reach] || ![llength $members]} {
            set r [$self Plan $reach $ps $room]
            if {[dict get $r status] eq "no_recipients"} {
                # As for a chat: a member reached by no device is asked once
                # more; the send waits for that, and leaves out whom it
                # still does not reach.
                set wait 0
                foreach m [dict get $r unreached] {
                    if {[$self RefetchForSend $m $ps]} { set wait 1 }
                    dict set left $m no_usable_device
                }
                if {$wait} {
                    return -code error -errorcode TACKY_OMEMO_NOT_READY \
                        "fetching keys for $room's members again"
                }
                set reach [lmap m $reach { if {[dict exists $left $m]} continue; set m }]
                if {[llength $reach]} { set r [$self Plan $reach $ps $room] }
            }
            switch -- [dict get $r status] {
                not_ready {
                    $self FetchMissing $r 0
                    jlog debug "OMEMO encrypt -> $room: not ready\
                        ([llength [dict get $r missing_bundles]] bundle(s) to fetch)"
                    return -code error -errorcode TACKY_OMEMO_NOT_READY \
                        "fetching keys for $room's members"
                }
                ok {
                    if {[llength $reach] || ![llength $members]} {
                        set used [lmap t [dict get $r targets] { lindex $t 2 }]
                        jlog debug "OMEMO encrypt -> $room: [llength $reach] of\
                            [llength $members] member(s), [llength [dict get $r targets]]\
                            device(s) ([join $used { }])"
                        # The room's list as this send saw it, before the
                        # send is told: a device that came in this burst
                        # waits for idle otherwise (RoomChanged).
                        $self FlushRoom $room
                        $self RoomSent $room [expr {"v2" in $used ? "v2" : "legacy"}] $left
                        dict set r left_out [lsort [dict keys $left]]
                        return $r
                    }
                }
            }
        }
        $self RoomLeftOut $room $left 0
        return -code error -errorcode {TACKY_OMEMO_TERMINAL MEMBERS} \
            "not sent to $room: no usable OMEMO device for [join [dict keys $left] {, }]"
    }

    # A MUX channel's sends wait for what it is and who reads it (its
    # disco#info, whether a gateway serves it, its member lists) for
    # CHANNEL_WAIT_MS at most from the first send that waited: then the
    # room is woken, and that send and every later one fail (`encrypt`,
    # TERMINAL ROOM) until the channel answers, rather than stay parked
    # with nothing said. Raises NOT_READY with $why while the time runs.
    #
    # The time runs on a live stream alone (since 1.5.0-rc1): offline
    # nothing can answer, so a send made then waits for the next stream and
    # the wait starts with it (OnDisconnect drops the waits); the bound on
    # a send that never gets out stays message.tcl's ParkedTooLong.
    method ChannelWait {room why {failed ""} {code ""}} {
        if {!$Connected || [catch {$client conn state} state] || $state ne "connected"} {
            $self ChannelWaitDone $room
            return -code error -errorcode TACKY_OMEMO_NOT_READY "$why (offline)"
        }
        if {$failed eq ""} { set failed "the channel did not say who reads it" }
        set now [tacky::clock milliseconds]
        if {![dict exists $ChannelWaits $room]} {
            dict set ChannelWaits $room [dict create since $now first $now \
                timer [tacky::clock after $::xmpp::client::omemo::CHANNEL_WAIT_MS [mymethod WaitOver $room]]]
        }
        $self WaitFromJoin $room $now
        if {$now - [dict get $ChannelWaits $room since] >= $::xmpp::client::omemo::CHANNEL_WAIT_MS} {
            jlog warn "OMEMO $room: $why after [expr {$::xmpp::client::omemo::CHANNEL_WAIT_MS / 1000}] s; not sent"
            return -code error -errorcode [list TACKY_OMEMO_TERMINAL ROOM {*}$code] \
                "not sent to $room: $failed ($why)"
        }
        return -code error -errorcode TACKY_OMEMO_NOT_READY $why
    }

    # A room we mean to be in and are not (its service away, the join waiting
    # its turn) can not say anything of itself: the wait's time starts when we
    # are in, or CHANNEL_OUT_WAIT_MS after it began. 1 when it starts at $now.
    method WaitFromJoin {room now} {
        if {![dict exists $ChannelWaits $room]} { return 0 }
        if {[catch {$client muc OutForNow $room} out]} { set out 0 }
        set was [dict getdef $ChannelWaits $room out 0]
        dict set ChannelWaits $room out $out
        if {$now - [dict get $ChannelWaits $room first] >= $::xmpp::client::omemo::CHANNEL_OUT_WAIT_MS
                || (!$out && !$was)} { return 0 }
        dict set ChannelWaits $room since $now
        return 1
    }

    # The channel answered: the next wait starts afresh.
    method ChannelWaitDone {room} {
        if {[dict exists $ReAsks $room]} {
            foreach t [dict get $ReAsks $room] { catch {tacky::clock after cancel $t} }
            dict unset ReAsks $room
        }
        if {![dict exists $ChannelWaits $room]} return
        catch {tacky::clock after cancel [dict get $ChannelWaits $room timer]}
        dict unset ChannelWaits $room
    }

    # A send that went out: under which profile, and whom it left out.
    method RoomSent {room p {left {}}} {
        # A message of ours is written under OMEMO, which PlanRoom lets
        # happen in a room eligible now alone: the room was encrypted here
        # from this moment, whether its reflection comes or not, and
        # whatever becomes of the history (WasEncrypted). Nobody but us
        # causes this.
        $self NoteEncrypted $room
        dict set Rooms $room profile $p
        if {[dict size $left]} {
            $self RoomLeftOut $room $left 1
            return
        }
        dict set Rooms $room unreachable {}
        dict set Rooms $room sent 0
        # A send changes neither the members nor their keys: made anew and
        # compared only when something behind it changed.
        if {[dict getdef $ChatShown $room -] ne ""
                && [dict getdef $Rooms $room facts ""] eq [$self RoomFacts $room]} return
        $self EmitRoomStatus $room
    }

    # What $room's status (RoomStatus) and its chat's state (ChatState) are
    # made of, to be compared: equal, both are as they were told.
    method RoomFacts {room} {
        set st [dict getdef $Rooms $room {}]
        if {[catch {$client muc GuestMarks $room} guests]} { set guests {} }
        list $Facts [$self RoomReasons $room] [$self MemberList $room] $guests \
            [$self blind_trust] [$self ExplicitChoice $room] [$self ModeOf $room?join] \
            [$self IsRoomEnabled $room] [$self ModePending $room] [$self IsChannel $room] \
            [$self OnlyUnheard $room] [dict getdef $st profile ""] \
            [dict getdef $st unreachable {}] [dict getdef $st sent 0]
    }

    # Who a send left out ($sent 1: it went to the others) or who stopped it
    # ($sent 0: no one else was reached), told once per send.
    method RoomLeftOut {room left sent} {
        set list [$self UnreachableList $left]
        dict set Rooms $room unreachable $left
        dict set Rooms $room sent $sent
        jlog warn "OMEMO $room: [expr {$sent ? "sent, leaving out" : "not sent; no usable device for"}]\
            [join [lmap e $list {format %s:%s [dict get $e jid] [dict get $e reason]}] {, }]"
        $client emit omemo <MembersUnreachable> -jid $room -members $list -sent $sent
        $self EmitRoomStatus $room
    }

    method UnreachableList {left} {
        set out {}
        foreach m [lsort [dict keys $left]] {
            lappend out [dict create jid $m reason [dict get $left $m]]
        }
        return $out
    }

    # {jid eligible reasons enabled offered member_list members attention
    # profile unreachable unreachable_sent}. offered: whether there is a switch to show (the
    # room qualifies, or it is on and can be switched off). members: each
    # member's MemberKeys, those needing attention first, then by JID.
    method RoomStatus {room} {
        set reasons [$self RoomReasons $room]
        # A pending room (chat_state mode_pending) says `unknown` here too,
        # also where its features are kept and only its mode is not said.
        if {"unknown" ni $reasons && [$self ModePending $room]} { set reasons [linsert $reasons 0 unknown] }
        set st [expr {[dict exists $Rooms $room] ? [dict get $Rooms $room] : {}}]
        set enabled [$self IsRoomEnabled $room]
        # A room that has only not said what it is yet is no channel: its
        # switch is there (OnlyUnheard).
        set channel [expr {[$self IsChannel $room] && ![$self OnlyUnheard $room]}]
        # Those needing attention first, each part by JID: RoomMembers comes
        # sorted, so a stable split is that order (a comparison per pair, a
        # Tcl lambda each, was most of a big room's status).
        set first {}
        set rest {}
        # The setting read once, not per member's device (Usable).
        set blind [$self blind_trust]
        foreach m [$self RoomMembers $room] {
            set k [$self MemberKeys $room $m $blind]
            if {[dict get $k attention]} { lappend first $k } else { lappend rest $k }
        }
        set attention [llength $first]
        set members [list {*}$first {*}$rest]
        return [dict create \
            jid         $room \
            eligible    [expr {![llength $reasons]}] \
            reasons     $reasons \
            enabled     $enabled \
            offered     [expr {!$channel && ($enabled || ![llength $reasons])}] \
            channel     $channel \
            member_list [$self RoomMemberList $room] \
            members     $members \
            attention   $attention \
            profile     [dict getdef $st profile ""] \
            unreachable [$self UnreachableList [dict getdef $st unreachable {}]] \
            unreachable_sent [expr {[dict size [dict getdef $st unreachable {}]]
                && [dict getdef $st sent 0]}]]
    }

    # A member's keys as a room message sees them: {jid keys trusted undecided
    # untrusted compromised attention reason}, counting devices still listed.
    # reason: why the last send left them out (or, reaching no one else,
    # failed), "" if it did not.
    # attention: it did, or no device of theirs would be encrypted
    # to, or an undecided one would hold a send up, or a key of theirs is
    # compromised.
    method MemberKeys {room member {blind ""}} {
        set verified [$self AnyVerified $member]
        set guest [$self IsGuestIn $room $member $verified]
        set k [dict create jid $member keys 0 trusted 0 undecided 0 \
            untrusted 0 compromised 0 guest $guest]
        set usable 0
        set held 0
        if {$Keys ne ""} {
            foreach row [$self Devices $member] {
                if {![dict get $row active] || [dict get $row fingerprint] eq ""} continue
                set trust [dict get $row trust]
                dict incr k keys
                dict incr k $trust
                if {[$self Usable $member [dict get $row device] $verified $blind $room $guest]} {
                    incr usable
                } elseif {$trust eq "undecided"} {
                    incr held
                }
            }
        }
        set reason [dict getdef [dict getdef $Rooms $room {}] unreachable $member ""]
        dict set k attention [expr {$reason ne "" || !$usable || $held
            || [dict get $k compromised] > 0}]
        dict set k reason $reason
        return $k
    }

    # A muc person's `keys`: a member's MemberKeys where the room can use
    # OMEMO, {} otherwise and for us.
    method PersonKeys {room real} {
        set room [jid norm $room]
        if {$real eq "" || $real eq $accountJid || $Keys eq ""} { return {} }
        if {![dict exists [dict get [$self MemberList $room] members] $real]} { return {} }
        if {[llength [$self RoomReasons $room]]} { return {} }
        return [$self MemberKeys $room $real]
    }

    # <RoomStatus> when it says something new; the room's people change with
    # it.
    # $always: told also when nothing in it changed (TellRoomNow).
    method EmitRoomStatus {room {always 0}} {
        # Its members' lists and trust are its versions too.
        $self RefreshChatState $room
        set facts [$self RoomFacts $room]
        set status [$self RoomStatus $room]
        if {[dict exists $Rooms $room]} {
            dict set Rooms $room facts $facts
            if {!$always && [dict get $Rooms $room shown] eq $status} return
            dict set Rooms $room shown $status
        }
        $client emit omemo <RoomStatus> -jid $room -status $status
        catch {$client muc PeopleChanged $room}
    }

    # room_status -jid $room.
    tackymethod room_status {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} { return -code error "not a room JID: [dict get $args -jid]" }
        return [$self RoomStatus $room]
    }

    # =====================================================================
    # Healing
    # =====================================================================

    # Rebuild a broken session: fetch the device's bundle afresh (the one that
    # made the broken session is no evidence) and send the empty message of a
    # session built from it, which the peer adopts. At most once per device
    # and profile in HEAL_WINDOW_MS, so two confused clients cannot re-key in
    # a loop; $force (reset_sessions) goes past the window. Only a listed
    # device is healed, its list read first when unknown: the sid is the
    # sender's to choose, and each heal costs a fetch and a deadline.
    # Deadlines passed, or further ahead than a window (a clock set back), are
    # forgotten; past HEAL_MAX of them no heal runs.
    method Heal {jid dev p {force 0}} {
        if {$p ni $::xmpp::client::omemo::PROFILES} return
        set listKey [list $jid $p]
        if {![dict exists $Lists $listKey]} {
            $self FetchDevicelist $jid $p [mymethod HealIfListed $dev $force]
            return
        }
        if {$dev ni [dict get $Lists $listKey]} {
            jlog debug "OMEMO heal $jid/$dev ($p): not on the $p device list, not healed"
            return
        }
        set key [list $jid $dev $p]
        set now [tacky::clock milliseconds]
        set window $::xmpp::client::omemo::HEAL_WINDOW_MS
        set HealAt [dict filter $HealAt script {k at} {
            expr {$at > $now && $at - $now <= $window}
        }]
        if {!$force && [dict exists $HealAt $key]} {
            jlog debug "OMEMO heal $jid/$dev: inside the window, skipped"
            return
        }
        if {!$force && [dict size [dict filter $HealAt script {k at} {
                expr {[lindex $k 0] eq $jid}}]] >= $::xmpp::client::omemo::HEAL_JID_MAX} {
            jlog debug "OMEMO heal $jid/$dev ($p): $::xmpp::client::omemo::HEAL_JID_MAX devices of $jid\
                healed inside the window, skipped"
            return
        }
        if {![dict exists $HealAt $key] && [dict size $HealAt] >= $::xmpp::client::omemo::HEAL_MAX} {
            jlog warn "OMEMO heal $jid/$dev ($p): [dict size $HealAt] heals inside the window, skipped"
            return
        }
        dict set HealAt $key [expr {$now + $window}]
        # A session our last heal restarted and the peer has not answered
        # yet: another restart would let go of the state before it, which
        # the peer may still be sending under (Rekey). The key exchange
        # goes again on the current state instead, nothing fetched -- for
        # HEAL_RESENDS heals in a row with nothing read from the device;
        # the next one starts over from a fresh bundle, as does the user's
        # reset.
        if {!$force && $Keys ne ""} {
            set sess [$self Session $jid $dev $p]
            set resends [dict getdef $HealResends $key 0]
            if {$sess ne "" && [tacky::omemo::ratchet session restart_pending $sess]
                    && $resends < $::xmpp::client::omemo::HEAL_RESENDS} {
                if {[$self trustOf $jid $dev] in {untrusted compromised}} {
                    jlog debug "OMEMO heal $jid/$dev ($p): untrusted, not healed"
                    return
                }
                dict set HealResends $key [incr resends]
                $self SendEmpty $jid $p [$self EmptyMessage $jid $dev $p]
                jlog debug "OMEMO heal $jid/$dev ($p): the last re-key is unanswered, its key exchange sent again ($resends)"
                return
            }
        }
        dict unset HealResends $key
        jlog debug "OMEMO heal $jid/$dev ($p): fetching bundle[expr {$force ? " (reset)" : ""}]"
        $self FetchBundle $jid $dev $p [mymethod AfterHealBundle]
    }

    # The list a heal waited for: it goes ahead when the list names the
    # device.
    method HealIfListed {dev force jid p devices known {final 1}} {
        if {!$known || $dev ni $devices} {
            jlog debug "OMEMO heal $jid/$dev ($p): not on the $p device list, not healed"
            return
        }
        $self Heal $jid $dev $p $force
    }

    method AfterHealBundle {jid dev p ok} {
        if {!$ok || $Keys eq ""} {
            jlog debug "OMEMO heal $jid/$dev: no usable bundle"
            return
        }
        # A bundle the ratchet refuses raises; logged here, the old session
        # left in place.
        if {[catch {$self Rekey $jid $dev $p} h]} {
            jlog warn "OMEMO heal $jid/$dev ($p): the bundle did not build a session: $h"
            return
        }
        if {[dict get $h status] ne "ok"} {
            jlog debug "OMEMO heal $jid/$dev: [dict get $h status]"
            return
        }
        $self SendEmpty $jid $p [dict get $h enc]
        jlog debug "OMEMO heal $jid/$dev ($p): re-keyed, key transport sent"
        $self ResolvedBundleFetch $jid
    }

    # An empty OMEMO message over the session there is, nothing fetched or
    # rebuilt: the reply a sending chain's forward secrecy waits for
    # (XEP-0384: after 53 messages with none sent back), or the answer a key
    # exchange repeats itself until it has.
    # $answer: the message answers a key exchange, and is stored for the
    # sender's archive; a heartbeat alone is not (SendEmpty).
    method Heartbeat {jid dev p {answer 0}} {
        if {$Keys eq "" || $p ni $::xmpp::client::omemo::PROFILES} return
        if {[$self Session $jid $dev $p] eq ""} {
            jlog debug "OMEMO heartbeat $jid/$dev ($p): no session"
            return
        }
        $self SendEmpty $jid $p [$self EmptyMessage $jid $dev $p] $answer
        jlog debug "OMEMO [expr {$answer ? "answer" : "heartbeat"}] $jid/$dev ($p): sent"
    }

    # The message around a payload-less <encrypted/>: no body, since there
    # is nothing for a client without OMEMO to show; under :2 an EME hint
    # names it, under 0.3 none, as 0.3 clients write it. A store hint when
    # $stored, so it reaches a device that is offline through its archive:
    # a heal's re-key and the answer to a key exchange, which the sender
    # repeats on every message until it reads one. A 0.3 heartbeat carries
    # one too, as OMEMO 0.3 asks ("SHOULD include a <store/> hint"), so an
    # offline peer device takes its ratchet step from it. An OMEMO 2
    # heartbeat alone (XEP-0384
    # 6: so the sender takes a ratchet step) is not stored: OMEMO 2 asks
    # nothing of the kind, a device offline takes the same step from our
    # next message, and every stored heartbeat is a row each of our devices
    # reads again at every catch-up.
    method SendEmpty {jid p enc {stored 1}} {
        if {$p eq "legacy"} { set stored 1 }
        $client write [j message -to $jid -type chat {
            j #as-is [encToNode $enc]
            if {$p eq "v2"} {
                j encryption -ns $::xmpp::client::omemo::NS_EME -namespace [ns v2]
            }
            if {$stored} { j store -ns $::xmpp::client::omemo::NS_HINTS }
        }]
    }

    # =====================================================================
    # Our own identities, listed and wiped by hand
    # =====================================================================
    #
    # An account collects identities: every install publishes a device id and
    # a bundle under both profiles. What is pruned automatically
    # (OwnBundleGone, PruneIdleOwn) is conservative by design; the rest is
    # wiped by hand, all at once or one by one, under either profile. Nothing
    # here goes through FetchDevicelist or ApplyDevicelist: a listing changes
    # nothing, a wipe only what it was asked to.
    #
    #   own_devices                                  -> OmemoOwnDevice list
    #   wipe_own_device -device D ?-profile P?       -> OmemoWipe
    #   wipe_own_devices ?-profile P? ?-include_self 0|1?   -> OmemoWipe
    #   retire                                       -> OmemoWipe (below)
    #
    # P is legacy, v2 or both (the default). Each reads the server first and
    # answers through -command; a refusal before anything changed goes to
    # -onerror (a wipe running, no identity, no such device, our publications
    # unreadable), and what failed during a wipe is in its reply, per device
    # and profile.
    #
    # This device under a profile we speak cannot simply be wiped: it would
    # run on unlisted and unreachable. Wiping it (by its id, or -include_self
    # 1) is taken as a reinstall: its publications, keys and sessions go, a
    # new identity is drawn against our lists and published (RenewIdentity),
    # and the host hears <IdentityReady>; the old id leaves both lists.
    #
    # Nothing puts a wiped device back: our list's +notify republishes only to
    # add this device, and a publish built from the list before the wipe
    # leaves out what a wipe in flight takes off (PublishDevicelist, Wiped).
    # Another client still running under a wiped id puts itself back at its
    # next connect, as every client does.
    #
    # A wiped device of ours loses its session under the profile wiped and,
    # once no list of ours names it, its row (ForgetDevice).

    # own_devices: our published identities under both profiles, read from the
    # server now: one per device id a list of ours names or that has a bundle,
    # and this device whatever the server holds.
    method own_devices {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client omemo own_devices $opts(-command) $opts(-onerror)]
        $self TakeInventory [mymethod OnOwnDevicesInventory $opts(-command) $opts(-onerror)]
    }

    method OnOwnDevicesInventory {cb onerr inv err} {
        if {$err ne ""} {
            answerError $onerr {OMEMO OWN_UNREADABLE} $err
            return
        }
        answer $cb [$self OwnDeviceRows $inv]
    }

    method OwnDeviceRows {inv} {
        set own [expr {$Keys eq "" ? 0 : $Device}]
        # Its trust and last activity here, as trust_list's rows have them.
        set known [dict getdef $Devs $accountJid {}]
        set rows [list]
        foreach dev [inventoryDevices $inv $own] {
            set label ""
            set entry [dict getdef [dict get $inv labels] $dev {}]
            if {$entry ne ""} { set label [dict get $entry label] }
            lappend rows [dict create \
                device      $dev \
                this        [expr {$dev == $own}] \
                lists       [lmap p {legacy v2} {
                    if {$dev ni [dict get $inv lists $p]} continue
                    set p
                }] \
                bundles     [lmap p {legacy v2} {
                    if {$dev ni [dict get $inv bundles $p]} continue
                    set p
                }] \
                label       $label \
                fingerprint [$self OwnDeviceFingerprint $inv $dev $own] \
                trust       [dict getdef $known $dev trust ""] \
                last_active [dict getdef $known $dev last_active 0] \
                {*}[$self ResourceOf $dev]]
        }
        return $rows
    }

    # The fingerprint a device of ours is known by: this device's own, its 0.3
    # bundle's key, else the one on record, "" for none (a :2 bundle carries
    # the Ed25519 form, whose hex is not this fingerprint).
    method OwnDeviceFingerprint {inv dev own} {
        if {$Keys ne "" && $dev == $own} { return [$self own_fingerprint] }
        set key [raw [dict getdef [dict get $inv keys] $dev ""]]
        if {[string length $key] == 32} { return [binary encode hex $key] }
        if {$Keys eq ""} { return "" }
        return [$self Fingerprint $accountJid $dev]
    }

    # wipe_own_device -device D ?-profile P?: D off our list and its bundle
    # deleted under each profile named; NO_DEVICE when it is on none of them.
    method wipe_own_device {args} {
        array set opts {-command "" -onerror "" -profile both}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client omemo wipe_own_device \
                $opts(-command) $opts(-onerror)]
        if {![info exists opts(-device)] || ![isDeviceId $opts(-device)]} {
            return -code error -errorcode {OMEMO BAD_ARGS} \
                "wipe_own_device: -device must be a device id"
        }
        $self WipeOwn [expr {$opts(-device) + 0}] $opts(-profile) 1 \
            $opts(-command) $opts(-onerror)
    }

    # wipe_own_devices ?-profile P? ?-include_self 0|1?: every device of ours
    # published under the profiles named, but this device under a profile it
    # speaks unless -include_self.
    method wipe_own_devices {args} {
        array set opts {-command "" -onerror "" -profile both -include_self 0}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client omemo wipe_own_devices \
                $opts(-command) $opts(-onerror)]
        $self WipeOwn all $opts(-profile) [string is true -strict $opts(-include_self)] \
            $opts(-command) $opts(-onerror)
    }

    method WipeOwn {which profile includeSelf cb onerr} {
        switch -- $profile {
            legacy - v2 { set profiles [list $profile] }
            both        { set profiles {legacy v2} }
            default {
                return -code error -errorcode {OMEMO BAD_ARGS} \
                    "-profile must be legacy, v2 or both, not \"$profile\""
            }
        }
        if {$Keys eq ""} {
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        if {$Wiping} {
            return -code error -errorcode {OMEMO BUSY} "a wipe is already running"
        }
        set Wiping 1
        $self TakeInventory [mymethod WipeWithInventory $which $profiles $includeSelf $cb $onerr]
    }

    # With what the server holds read: per profile, one request per change.
    # The list republished without the targets (its node deleted when none is
    # left), each bundle deleted (its 0.3 node, or its item on the :2 node,
    # the whole node when every item goes).
    method WipeWithInventory {which profiles includeSelf cb onerr inv err} {
        if {$err ne ""} {
            set Wiping 0
            answerError $onerr {OMEMO OWN_UNREADABLE} $err
            return
        }
        if {$Keys eq ""} {
            set Wiping 0
            answerError $onerr {OMEMO NOT_READY} "OMEMO is not ready"
            return
        }
        set own $Device
        # pending counts this setup too, so no answer can finish the wipe
        # before every request is out.
        set Wipe [dict create cb $cb pending 1 inv $inv results {} remaining {} own $own]
        foreach p $profiles {
            set listed [dict get $inv lists $p]
            set bundled [dict get $inv bundles $p]
            set here [lsort -unique -integer [concat $listed $bundled]]
            if {$which eq "all"} {
                set targets [lmap d $here {
                    if {$d == $own && !$includeSelf && $p in $::xmpp::client::omemo::PROFILES} continue
                    set d
                }]
            } else {
                set targets [expr {$which in $here ? [list $which] : {}}]
            }
            if {![llength $targets]} continue
            foreach d $targets {
                dict set Wipe results [list $d $p] [dict create \
                    list   [expr {$d in $listed ? "pending" : "absent"}] \
                    bundle [expr {$d in $bundled ? "pending" : "absent"}]]
            }
            set off [lmap d $targets { if {$d ni $listed} continue; set d }]
            set left [lmap d $listed { if {$d in $off} continue; set d }]
            dict set Wipe remaining $p $left
            if {[llength $off]} {
                dict set Wiped $p $off
                $self WipeOwnList $p $left $off [dict get $inv labels]
            }
            $self WipeOwnBundles $p [lmap d $targets {
                if {$d ni $bundled} continue
                set d
            }] [dict get $inv v2items]
        }
        if {![dict size [dict get $Wipe results]]} {
            set Wipe {}
            set Wiping 0
            set Wiped {}
            if {$which eq "all"} {
                answer $cb [dict create ok 1 renewed 0 device $own results {}]
            } else {
                answerError $onerr {OMEMO NO_DEVICE} \
                    "device $which is on none of our [join $profiles { or }] lists\
                     and has no bundle there"
            }
            return
        }
        $self WipeOpDone
    }
    # The wipe in flight: its callback, what it read, and results {device
    # profile} -> {list S bundle S}, S pending, removed, absent (nothing to
    # remove) or the server's error condition.
    variable Wipe {}

    method WipeOwnList {p left off labels} {
        dict incr Wipe pending
        set node [devicesNode $p]
        if {![llength $left]} {
            $client iq request -type set -payload \
                [nodeDelete $node] \
                -command [mymethod OnWipeOwnList $p $left $off]
            return
        }
        # Every other entry and label as published: only the wiped go.
        set labels [dict filter $labels script {dev entry} { expr {$dev in $left} }]
        # Not by Publish, which drops an ack once the connection is gone: the
        # wipe has to end then too (the request is answered with an error).
        $client pubsub publishItem $node \
            [j item -id current { j #as-is [deviceListToNode $p $left $labels] }] \
            {pubsub#access_model open} [mymethod OnWipeOwnList $p $left $off]
    }

    method OnWipeOwnList {p left off stanza} {
        set cond [errorCondition $stanza]
        # A list node already gone takes no one off.
        set outcome [expr {$cond eq "" ? "removed"
            : $cond eq "item-not-found" ? "absent" : $cond}]
        if {$outcome ne $cond && $p in $::xmpp::client::omemo::PROFILES && $Keys ne ""} {
            # What the server holds now, as OnDevicelistPublished records it.
            dict set Lists [list $accountJid $p] $left
        }
        if {$outcome eq $cond} {
            jlog warn "OMEMO wiping our $p device list: $cond"
        }
        foreach d $off { dict set Wipe results [list $d $p] list $outcome }
        $self WipeOpDone
    }

    method WipeOwnBundles {p devices v2items} {
        if {![llength $devices]} return
        if {$p eq "legacy"} {
            foreach d $devices {
                dict incr Wipe pending
                $client iq request -type set -payload \
                    [nodeDelete [bundlesNode legacy $d]] -command [mymethod OnWipeOwnBundle $p [list $d]]
            }
            return
        }
        set node [bundlesNode v2]
        if {[llength [lmap id $v2items { if {$id in $devices} continue; set id }]] == 0} {
            # Nothing would be left on the :2 bundles node: delete it.
            dict incr Wipe pending
            $client iq request -type set -payload \
                [nodeDelete $node] \
                -command [mymethod OnWipeOwnBundle $p $devices]
            return
        }
        foreach d $devices {
            dict incr Wipe pending
            $client iq request -type set -payload [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
                j retract -node $node -notify true { j item -id $d }
            }] -command [mymethod OnWipeOwnBundle $p [list $d]]
        }
    }

    method OnWipeOwnBundle {p devices stanza} {
        set cond [errorCondition $stanza]
        set outcome [expr {$cond eq "" ? "removed"
            : $cond eq "item-not-found" ? "absent" : $cond}]
        if {$outcome eq $cond} {
            jlog warn "OMEMO wiping our $p bundle of [join $devices {, }]: $cond"
        }
        foreach d $devices { dict set Wipe results [list $d $p] bundle $outcome }
        $self WipeOpDone
    }

    method WipeOpDone {} {
        if {![dict size $Wipe]} return
        dict incr Wipe pending -1
        if {[dict get $Wipe pending] <= 0} { $self FinishWipe }
    }

    # Every request answered: forget what went, renew this device's identity
    # when it was wiped under a profile it speaks, and answer.
    method FinishWipe {} {
        set w $Wipe
        set Wipe {}
        set Wiping 0
        set Wiped {}
        set own [dict get $w own]
        set inv [dict get $w inv]
        set results [dict get $w results]
        set ok 1
        set renew 0
        # A device's publications under a profile are gone when neither
        # request came back with an error.
        set gone [dict create]
        dict for {key r} $results {
            lassign $key d p
            set clean [expr {[dict get $r list] in {removed absent}
                && [dict get $r bundle] in {removed absent}}]
            if {!$clean} { set ok 0; continue }
            dict lappend gone $d $p
        }
        # Devices of ours now on no list: told on the bus (omemo:<Wiped>),
        # for what else they published to go too.
        set offAll {}
        dict for {d ps} $gone {
            set listed 0
            foreach q {legacy v2} {
                if {$d in [dict getdef [dict get $w remaining] $q [dict get $inv lists $q]]} { set listed 1 }
            }
            if {!$listed} { lappend offAll $d }
        }
        if {$Keys ne ""} {
            dict for {d ps} $gone {
                if {$d == $own} {
                    foreach p $ps { if {$p in $::xmpp::client::omemo::PROFILES} { set renew 1 } }
                    continue
                }
                # Still on our other profile's list: only this profile's state
                # goes. On none: the device is forgotten.
                set listed 0
                foreach q {legacy v2} {
                    set now [dict getdef [dict get $w remaining] $q [dict get $inv lists $q]]
                    if {$d in $now} { set listed 1 }
                }
                if {$listed} {
                    foreach p $ps { $self ForgetDevice $accountJid $d $p }
                } else {
                    $self ForgetDevice $accountJid $d
                }
                foreach p $ps { $self OwnGoneDone [list $d $p] }
            }
        }
        if {$renew} {
            # None of the ids our publications hold, the old device's
            # included.
            set taken [list $own]
            foreach q {legacy v2} {
                lappend taken {*}[dict get $inv lists $q] {*}[dict get $inv bundles $q]
            }
            $self RenewIdentity [lsort -unique -integer $taken] [dict get $w remaining]
        }
        # This device was to go and did not: a list read meanwhile went out
        # without it (Wiped), or its publish came through unanswered. Read
        # again, a list that lacks it is put right (ApplyDevicelist).
        if {!$renew && $Connected && $Keys ne ""} {
            foreach p $::xmpp::client::omemo::PROFILES {
                if {[dict exists $results [list $own $p]]} { $self FetchDevicelist $accountJid $p }
            }
        }
        if {$Keys ne ""} { $self EmitTrustList $accountJid }
        if {[llength $offAll]} { $client bus publish omemo:<Wiped> -devices $offAll }
        set rows [list]
        foreach key [lsort -index 0 -integer [dict keys $results]] {
            lassign $key d p
            lappend rows [dict create device $d profile $p this [expr {$d == $own}] \
                {*}[dict get $results $key]]
        }
        answer [dict get $w cb] [dict create ok $ok renewed $renew \
            device [expr {$Keys eq "" ? 0 : $Device}] results $rows]
    }

    # A fresh identity in place of this device's, which a wipe took off a list
    # it speaks: a reinstall without the reinstall. Keys and sessions go; what
    # we know of peers stays (EnsureAccount). The new id is clear of $taken;
    # it goes onto our lists as they now stand ($remaining, profile ->
    # devices) and its bundle is published, as at a new account's first
    # connect.
    method RenewIdentity {taken remaining} {
        set old $Device
        $self CloseKeys
        set Retired 0
        set Answered {}
        $self DeleteRows $::xmpp::client::omemo::MODULE ratchet
        jlog inform "OMEMO this device ($old) was wiped from our lists; making a new identity"
        $self EnsureAccount $taken
        foreach p $::xmpp::client::omemo::PROFILES {
            # The old id leaves every list, not only the one wiped.
            set devices [lsearch -all -inline -not -exact [dict getdef $remaining $p \
                [dict getdef $Lists [list $accountJid $p] {}]] $old]
            dict unset Lists [list $accountJid $p]
            $self PublishBundle $p 1
            $self ApplyDevicelist $accountJid $p $devices
        }
    }

    # ---- this device signed out (retire) ----
    #
    # retire: this device off both of our lists and its bundles removed, for a
    # host about to remove the account, answered with an OmemoWipe: a row per
    # profile. Its keys and sessions stay here; `account remove` does not call
    # this itself.
    #
    #   read    both lists are read. One that cannot be read ends it with
    #           nothing changed ({OMEMO OWN_UNREADABLE}); one that another
    #           device changed while the other was being read is read again.
    #   write   each list that names this device goes out as it was read, less
    #           this device's element: every other entry as its device wrote it.
    #           An empty list is published empty, which tells peers.
    #   remove  the bundle goes under each profile whose list no longer names
    #           this device; under one that kept it (the publish refused) the
    #           bundle is `kept`, since peers still encrypt to it.
    #
    # PEP has no compare-and-swap: a list another device publishes between our
    # read and our publish is written over. Its +notify comes ahead of our
    # publish's ack, so the list is read once more then, and what ours lost
    # is put back (RetireRead2). A list can also come to name this device after
    # it was read or its publish acked: a publish of ours from before the
    # retire (ReleaseOwnList, just after a connect), or another device's
    # built from the older list. So before the answer each list known to name
    # this device again is read and published without it, RETIRE_ROUNDS times
    # at most; one that still names it then is `conflict` (RetireCheck).
    # Retired (2), nothing here puts this device or
    # its bundles back before the next <Ready> (PublishDevicelist,
    # PublishBundle), and a list that comes to name it again, written by a
    # device that had the older one, is read and published without it
    # (RetireLook).
    #
    # Retire: {n N cb C onerr E phase read|write pending N round N
    #   lists {p {node X devices L}} seq {p N} came {p L} look {p L} looks {p N}
    #   results {p {list S bundle S}}}; look: the lists to read again before
    #   the answer, each with the devices ours was written over.
    method retire {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        set opts(-onerror) [tacky_onerror $client omemo retire $opts(-command) $opts(-onerror)]
        if {$Keys eq "" || !$Connected} {
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        if {$Wiping} {
            return -code error -errorcode {OMEMO BUSY} "a wipe is already running"
        }
        set Wiping 1
        set Retire [dict create n [incr RetireSerial] cb $opts(-command) onerr $opts(-onerror) \
            phase read pending 0 round 0 lists {} seq {} came {} look {} looks {} results {}]
        $self RetireRead $::xmpp::client::omemo::PROFILES
        return
    }

    method RetireRead {ps} {
        dict incr Retire round
        dict incr Retire pending [llength $ps]
        foreach p $ps {
            dict set Retire seq $p [dict getdef $OwnListSeq $p 0]
            $client iq request -type get -payload [itemsQuery [devicesNode $p]] \
                -command [mymethod OnRetireRead [dict get $Retire n] $p]
        }
    }

    # Whether the retire $n is the one in flight.
    method Retiring {n} { expr {[dict getdef $Retire n 0] == $n} }

    method OnRetireRead {n p stanza} {
        if {![$self Retiring $n]} return
        set cond [errorCondition $stanza]
        if {$cond ni {"" item-not-found}} {
            $self RetireRefused "our $p device list could not be read: $cond"
            return
        }
        set node [expr {$cond eq "" ? [listElementOf $stanza $p] : ""}]
        if {$node eq "" && $cond eq "" && [llength [xsearch $stanza pubsub items item]]} {
            $self RetireRefused "our $p device list could not be read: its item holds no list"
            return
        }
        dict set Retire lists $p [dict create node $node \
            devices [expr {$node eq "" ? {} : [deviceListFromNode $node]}]]
        dict incr Retire pending -1
        if {[dict get $Retire pending] > 0} return
        set moved [lmap q $::xmpp::client::omemo::PROFILES {
            if {[dict getdef $OwnListSeq $q 0] == [dict get $Retire seq $q]} continue
            set q
        }]
        if {[llength $moved]} {
            if {[dict get $Retire round] >= $::xmpp::client::omemo::RETIRE_ROUNDS} {
                $self RetireRefused "our device lists keep changing"
                return
            }
            $self RetireRead $moved
            return
        }
        $self RetireWrite
    }

    # Nothing was changed.
    method RetireRefused {message} {
        set onerr [dict get $Retire onerr]
        set Retire {}
        set Wiping 0
        answerError $onerr {OMEMO OWN_UNREADABLE} $message
    }

    method RetireWrite {} {
        set Retired 2
        dict set Retire phase write
        # One for this loop, so that no answer ends it before all are out.
        dict set Retire pending 1
        set n [dict get $Retire n]
        foreach p $::xmpp::client::omemo::PROFILES {
            dict set Retire results $p [dict create list absent bundle pending]
            set devices [dict get $Retire lists $p devices]
            if {$Device ni $devices} {
                $self RetireBundle $p
                continue
            }
            dict set Retire results $p list pending
            $self RetireList $p [dict get $Retire lists $p node] $devices {}
        }
        $self RetireOpDone
    }

    # Our $p list as read ($node, naming $devices) published without this
    # device, every other element as it was, and with the devices $lost.
    method RetireList {p node devices lost} {
        set left [concat [lsearch -all -inline -not -exact $devices $Device] $lost]
        if {[llength $lost] || $node eq ""} {
            set add [deviceListToNode $p $lost [dict getdef $Labels $accountJid {}]]
            if {$node eq ""} { set node $add } else { dict lappend node children {*}[dict get $add children] }
        }
        dict set node children [lmap c [dict get $node children] {
            if {[dict getdef $c tag ""] eq "device" && [isDeviceId [xsearch $c -get @id]]
                    && [xsearch $c -get @id] == $Device} continue
            set c
        }]
        dict unset Retire came $p
        dict lappend OwnInFlight $p [lsort -integer $left]
        dict incr Retire pending
        $self Publish [devicesNode $p] current $node 0 \
            [mymethod OnRetireList [dict get $Retire n] $p $left]
    }

    method OnRetireList {n p left stanza} {
        set flying [dict getdef $OwnInFlight $p {}]
        set at [lsearch -exact $flying [lsort -integer $left]]
        if {$at >= 0} { dict set OwnInFlight $p [lreplace $flying $at $at] }
        if {![$self Retiring $n]} return
        set cond [errorCondition $stanza]
        set first [expr {[dict get $Retire results $p list] eq "pending"}]
        if {$cond ne ""} {
            jlog warn "OMEMO retiring this device from our $p device list: $cond"
            dict set Retire results $p list $cond
            if {$first} { dict set Retire results $p bundle kept }
            $self RetireOpDone
            return
        }
        dict set Retire results $p list removed
        if {$first} { $self RetireBundle $p }
        if {[dict exists $Retire came $p]} {
            # Ours was written over a list that came after the read, or it
            # over ours: read which.
            dict set Retire look $p [lmap d [dict get $Retire came $p] {
                if {$d == $Device || $d in $left} continue
                set d
            }]
        } else {
            dict set Lists [list $accountJid $p] $left
        }
        $self RetireOpDone
    }

    # Nothing out any more: each list that was changed meanwhile, or is known
    # to name this device, is read again; with none the retire ends. A
    # publish of ours from before it, still out with this device on, is
    # waited for (OnDevicelistPublished).
    method RetireCheck {} {
        if {[dict getdef $Retire phase ""] ne "write" || [dict get $Retire pending] > 0} return
        foreach p $::xmpp::client::omemo::PROFILES {
            foreach flying [dict getdef $OwnInFlight $p {}] { if {$Device in $flying} return }
        }
        foreach p $::xmpp::client::omemo::PROFILES {
            if {[dict get $Retire results $p list] ni {removed absent}} continue
            if {![dict exists $Retire look $p]
                    && $Device ni [dict getdef $Lists [list $accountJid $p] {}]} continue
            if {[dict getdef $Retire looks $p 0] >= $::xmpp::client::omemo::RETIRE_ROUNDS} {
                jlog warn "OMEMO our $p device list keeps naming this device, retired"
                dict set Retire results $p list conflict
                continue
            }
            set lost [dict getdef $Retire look $p {}]
            dict unset Retire look $p
            dict set Retire looks $p [expr {[dict getdef $Retire looks $p 0] + 1}]
            dict incr Retire pending
            $client iq request -type get -payload [itemsQuery [devicesNode $p]] \
                -command [mymethod RetireRead2 [dict get $Retire n] $p $lost]
        }
        if {[dict get $Retire pending] <= 0} { $self FinishRetire }
    }

    method RetireRead2 {n p lost stanza} {
        if {![$self Retiring $n]} return
        set cond [errorCondition $stanza]
        if {$cond ni {"" item-not-found}} {
            jlog warn "OMEMO our $p device list could not be read again: $cond"
            dict set Retire results $p list $cond
            $self RetireOpDone
            return
        }
        set node [expr {$cond eq "" ? [listElementOf $stanza $p] : ""}]
        set devices [expr {$node eq "" ? {} : [deviceListFromNode $node]}]
        set lost [lmap d $lost { if {$d in $devices} continue; set d }]
        if {$Device in $devices || [llength $lost]} {
            $self RetireList $p $node $devices $lost
        } else {
            dict set Lists [list $accountJid $p] $devices
        }
        $self RetireOpDone
    }

    # A list of ours names this device though it is retired: read, and
    # published without it if it still does. While a retire is out, it looks
    # itself (RetireCheck).
    method RetireLook {p} {
        if {[dict size $Retire] || [dict exists $RetireLooking $p]} return
        dict set RetireLooking $p 1
        $self FetchDevicelist $accountJid $p [mymethod RetireMend]
    }

    method RetireMend {jid p devices known {final 0}} {
        dict unset RetireLooking $p
        # A list cut at the bound is not all of it (ParseDevicelist).
        if {!$known || $Retired != 2 || $Device ni $devices
                || [llength $devices] >= $::xmpp::client::omemo::MAX_LIST_DEVICES
                || [dict getdef $RetireAgain $p 0] >= $::xmpp::client::omemo::RETIRE_ROUNDS} return
        dict incr RetireAgain $p
        $self PublishDevicelist $p $devices
    }

    # The request that removes this device's $p bundle: its 0.3 node, or its
    # item on the :2 node.
    method OwnBundleRemoval {p} {
        set node [bundlesNode $p $Device]
        if {[prof $p perDevice]} { return [nodeDelete $node] }
        set dev $Device
        j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
            j retract -node $node -notify true { j item -id $dev }
        }
    }

    method RetireBundle {p} {
        dict incr Retire pending
        $client iq request -type set -payload [$self OwnBundleRemoval $p] \
            -command [mymethod OnRetireBundle [dict get $Retire n] $p]
    }

    method OnRetireBundle {n p stanza} {
        if {![$self Retiring $n]} return
        set cond [errorCondition $stanza]
        if {$cond ni {"" item-not-found}} {
            jlog warn "OMEMO removing this device's $p bundle: $cond"
        }
        dict set Retire results $p bundle [expr {$cond eq "" ? "removed"
            : $cond eq "item-not-found" ? "absent" : $cond}]
        $self RetireOpDone
    }

    method RetireOpDone {} {
        dict incr Retire pending -1
        $self RetireCheck
    }

    method FinishRetire {} {
        set w $Retire
        set Retire {}
        set Wiping 0
        set ok 1
        set off 0
        set rows {}
        foreach p {legacy v2} {
            if {![dict exists $w results $p]} continue
            set res [dict get $w results $p]
            if {[dict get $res bundle] ne "kept"} { set off 1 }
            foreach k {list bundle} {
                if {[dict get $res $k] ni {removed absent}} { set ok 0 }
            }
            lappend rows [dict create device $Device profile $p this 1 {*}$res]
        }
        # Taken off neither list, its bundles kept: it goes on as it was.
        if {!$off} { set Retired 0 }
        answer [dict get $w cb] [dict create ok $ok renewed 0 device $Device results $rows]
    }

    # The connection went under a retire: before anything was written nothing
    # is changed, after it what the server did not answer is said so.
    method RetireCut {} {
        if {![dict size $Retire]} return
        if {[dict get $Retire phase] eq "read"} {
            $self RetireRefused "our device lists could not be read: disconnected"
            return
        }
        dict for {p res} [dict get $Retire results] {
            foreach k {list bundle} {
                if {[dict get $res $k] ne "pending"} continue
                # The bundle of a list not answered for was not asked for yet.
                dict set Retire results $p $k [expr {$k eq "bundle" && [dict get $res list] eq "pending"
                    ? "kept" : "remote-server-timeout"}]
            }
        }
        $self FinishRetire
    }

    # ---- reading what we have published (TakeInventory) ----

    # Read everything our account published under both profiles (both lists,
    # the :2 bundles node, and each 0.3 bundle node disco#items on our JID
    # shows, or every device the rest names where it shows none), then
    #   {*}$cb $inventory $error
    # $error is "" or what could not be read; item-not-found is an answer.
    # $inventory:
    #   lists    profile -> devices on that list
    #   labels   device -> {label L labelsig S}, the :2 list's
    #   bundles  profile -> devices with a bundle under it
    #   v2items  the item ids on the :2 bundles node
    #   keys     device -> its 0.3 bundle's identity key
    method TakeInventory {cb} {
        set n [incr InventorySerial]
        dict set Inventories $n [dict create cb $cb pending 0 phase 1 error "" \
            lists {legacy {} v2 {}} labels {} bundles {legacy {} v2 {}} \
            v2items {} keys {} nodes "unknown"]
        foreach p {legacy v2} {
            $self InventoryAsk $n [itemsQuery [devicesNode $p]] [list InventoryList $p]
        }
        $self InventoryAsk $n [itemsQuery [bundlesNode v2]] InventoryV2Bundles
        $self InventoryAsk $n [j query -ns $::xmpp::client::omemo::NS_DISCO_ITEMS] \
            InventoryNodes $accountJid
    }

    method InventoryAsk {n payload handler {to ""}} {
        dict update Inventories $n inv { dict incr inv pending }
        set to [expr {$to eq "" ? {} : [list -to $to]}]
        $client iq request -type get {*}$to -payload $payload \
            -command [mymethod OnInventoryReply $n $handler]
    }

    method OnInventoryReply {n handler stanza} {
        if {![dict exists $Inventories $n]} return
        $self {*}$handler $n $stanza
        dict update Inventories $n inv { dict incr inv pending -1 }
        set inv [dict get $Inventories $n]
        if {[dict get $inv pending] > 0} return
        if {[dict get $inv phase] == 1 && [dict get $inv error] eq ""} {
            dict set Inventories $n phase 2
            $self InventoryLegacyBundles $n
            if {[dict get $Inventories $n pending] > 0} return
            set inv [dict get $Inventories $n]
        }
        dict unset Inventories $n
        set cb [dict get $inv cb]
        set err [dict get $inv error]
        foreach k {cb pending phase error nodes} { dict unset inv $k }
        {*}$cb $inv $err
    }

    # What could not be read; the first is what the caller hears.
    method InventoryFailed {n what stanza} {
        set cond [errorCondition $stanza]
        jlog warn "OMEMO reading our $what: $cond"
        if {[dict get $Inventories $n error] eq ""} {
            dict set Inventories $n error "our $what could not be read: $cond"
        }
    }

    method InventoryList {p n stanza} {
        set cond [errorCondition $stanza]
        if {$cond eq "item-not-found"} return
        if {$cond ne ""} { $self InventoryFailed $n "$p device list" $stanza; return }
        set node [listElementOf $stanza $p]
        if {$node eq ""} return
        set labels {}
        if {[catch {deviceListFromNode $node skipped labels} devices]} {
            jlog warn "OMEMO our $p device list unreadable: $devices"
            set devices {}
        }
        dict set Inventories $n lists $p $devices
        if {[prof $p labels]} { dict set Inventories $n labels $labels }
    }

    method InventoryV2Bundles {n stanza} {
        set cond [errorCondition $stanza]
        if {$cond eq "item-not-found"} return
        if {$cond ne ""} { $self InventoryFailed $n "OMEMO 2 bundles" $stanza; return }
        set ids {}
        set with {}
        foreach item [xsearch $stanza pubsub items item] {
            set id [xsearch $item -get @id]
            if {![isWireId $id]} continue
            lappend ids $id
            if {[llength [xsearch $item bundle -ns [ns v2]]]} { lappend with $id }
        }
        dict set Inventories $n v2items $ids
        dict set Inventories $n bundles v2 $with
    }

    # disco#items on our JID: the PEP nodes we own, the 0.3 bundle nodes among
    # them. A server that does not answer costs a fetch per device.
    method InventoryNodes {n stanza} {
        if {[errorCondition $stanza] ne ""} return
        set prefix [prof legacy bundles]
        set devs {}
        foreach item [xsearch $stanza query item] {
            set node [xsearch $item -get @node]
            if {![string match $prefix* $node]} continue
            set id [string range $node [string length $prefix] end]
            if {[isWireId $id] && $id > 0} { lappend devs $id }
        }
        dict set Inventories $n nodes $devs
    }

    method InventoryLegacyBundles {n} {
        set inv [dict get $Inventories $n]
        set own [expr {$Keys eq "" ? 0 : $Device}]
        set nodes [dict get $inv nodes]
        set want [lsort -unique -integer [concat \
            [dict get $inv lists legacy] [dict get $inv lists v2] \
            [dict get $inv bundles v2] [expr {$nodes eq "unknown" ? {} : $nodes}] \
            [expr {$own ? [list $own] : {}}]]]
        foreach dev $want {
            if {$nodes ne "unknown" && $dev ni $nodes} continue
            $self InventoryAsk $n [itemsQuery [bundlesNode legacy $dev]] \
                [list InventoryLegacyBundle $dev]
        }
    }

    method InventoryLegacyBundle {dev n stanza} {
        set cond [errorCondition $stanza]
        if {$cond eq "item-not-found"} return
        if {$cond ne ""} { $self InventoryFailed $n "legacy bundle of $dev" $stanza; return }
        set bnode [$self FindBundle $stanza legacy $dev]
        if {$bnode eq ""} return
        set have [dict get $Inventories $n bundles legacy]
        dict set Inventories $n bundles legacy [linsert $have end $dev]
        set ik [lindex [xsearch $bnode identityKey] 0]
        if {$ik ne "" && ![catch {::xmpp::client::omemo::b64in [dict get $ik body]} key]} {
            dict set Inventories $n keys $dev $key
        }
    }

    # =====================================================================
    # Public introspection / control
    # =====================================================================

    tackymethod own_fingerprint {args} {
        if {$Keys eq ""} { return {} }
        return [binary encode hex [tacky::omemo::ratchet store identity $Keys]]
    }

    # 0 until the identity exists (XEP-0384's ids start at 1).
    tackymethod device_id {args} {
        if {$Keys eq ""} { return 0 }
        return $Device
    }

    # Our device id once our 0.3 list on the server names it (a call's sealed
    # elements are 0.3), 0 before. A device a peer is told of (a call's JMI
    # <device/>) must be one it can find, and a fresh identity's list goes out
    # some round trips after it exists (the bundle first: ListHeld).
    method listed_device_id {} {
        if {$Keys eq "" || "legacy" ni [$self ListedProfiles $accountJid $Device]} {
            return 0
        }
        return $Device
    }

    # Whether listed_device_id is still to come on this stream: our own 0.3
    # list is not read yet, or it is and our device is on its way onto it (a
    # first sign-in). A retired device is on none.
    method awaitsListing {} {
        expr {$Connected && $Keys ne "" && !$Retired && [$self listed_device_id] == 0}
    }

    tackymethod account_jid {args} { return $accountJid }

    # device_list -jid J: the peer's devices under either profile, as known
    # this connection.
    tackymethod device_list {args} {
        set peerJid [dict get $args -jid]
        set out [list]
        foreach p $::xmpp::client::omemo::PROFILES {
            foreach d [dict getdef $Lists [list $peerJid $p] {}] {
                if {$d ni $out} { lappend out $d }
            }
        }
        return $out
    }

    # prepare_chat -jid J: fetch both of a peer's lists (and so its bundles)
    # so a later send finds them; -command gets the peer's devices once both
    # answered, -onerror which list could not be read when one a message to the
    # chat needs still is not known (UnknownLists). A caller with no -onerror
    # gets the devices as known; one with it fails {OMEMO NOT_READY} before our
    # own identity exists. A second call for the same peer waits for the
    # same fetches.
    method prepare_chat {args} {
        array set opts {-command {apply {args {}}} -onerror ""}
        array set opts $args
        set peerJid $opts(-jid)
        if {$Keys eq "" && $HaveExtension && $opts(-onerror) ne ""} {
            # Nothing of a peer's lists is kept before our identity exists.
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        set waiter [list $opts(-command) $opts(-onerror)]
        if {[dict exists $PrepareState $peerJid]} {
            dict with PrepareState $peerJid { lappend cbs $waiter }
            return
        }
        $self WatchChatState $peerJid
        dict set PrepareState $peerJid \
            [dict create pending [llength $::xmpp::client::omemo::PROFILES] cbs [list $waiter]]
        foreach p $::xmpp::client::omemo::PROFILES {
            $self FetchDevicelist $peerJid $p [mymethod AfterPrepareChat]
        }
    }
    # peerJid -> {pending N cbs {{C E} ...}}: the prepare_chat calls waiting,
    # each its -command and -onerror.
    variable PrepareState {}

    method AfterPrepareChat {peerJid p devices known {final 1}} {
        if {![dict exists $PrepareState $peerJid]} return
        set state [dict get $PrepareState $peerJid]
        dict incr state pending -1
        if {[dict get $state pending] > 0} {
            dict set PrepareState $peerJid $state
            return
        }
        $self AnswerPrepared $peerJid
    }

    # Answer every prepare_chat waiting for $peerJid with its devices as known
    # now. A dropped link answers them too (OnDisconnect): a fetch it cut
    # short is never answered, and a host's request must be.
    method AnswerPrepared {peerJid} {
        if {![dict exists $PrepareState $peerJid]} return
        set cbs [dict get $PrepareState $peerJid cbs]
        dict unset PrepareState $peerJid
        set devices [$self device_list -jid $peerJid]
        set unknown [expr {[$self PeerSupport $peerJid] eq "no" ? {} : [$self UnknownLists $peerJid]}]
        foreach waiter $cbs {
            lassign $waiter cb onerr
            set answer [list {*}$cb $devices]
            if {[llength $unknown] && $onerr ne ""} {
                set names [join [lmap p $unknown {
                    expr {$p eq "v2" ? "OMEMO 2 (v2)" : "OMEMO 0.3 (legacy)"}
                }] { and }]
                set answer [list answerError $onerr {OMEMO LIST_UNKNOWN} \
                    "the $names device list of $peerJid could not be read"]
            }
            if {[catch $answer err]} {
                jlog warn "OMEMO prepare_chat $peerJid: the answer failed: $err"
            }
        }
    }

    # trust_list -jid J: an OmemoTrust per device known for the peer
    # (Devices): {jid device trust pending active fingerprint new_fingerprint
    # label profiles downgrade first_seen last_active verified resource
    # resource_seen} (ResourceOf; a peer's devices too since 1.3.10). pending is the trust
    # chosen for a device whose key is not in yet (untrusted), "" for none;
    # new_fingerprint is the key a device claims since its key changed
    # (KeyChanged), profiles what it speaks that we do (listed now, or
    # proven), label its :2 list's when it verifies, downgrade whether the
    # downgrade rule holds it back. For a
    # room, the rows of every member's devices, each naming its member in
    # `jid`.
    tackymethod trust_list {args} {
        if {$Keys eq ""} { return [list] }
        set jid [dict get $args -jid]
        if {[$self IsRoom $jid]} {
            set out [list]
            foreach m [$self RoomMembers [roomOf $jid]] {
                lappend out {*}[$self TrustRows $m]
            }
            return $out
        }
        $self TrustRows $jid
    }

    # trust_list's rows of one JID, no room's.
    method TrustRows {jid} {
        set megolm [$self MayBindMegolm $jid]
        lmap row [$self Devices $jid] {
            set extra [$self ResourceOf [dict get $row device] $jid]
            dict create {*}$extra jid $jid \
                device          [dict get $row device] \
                trust           [dict get $row trust] \
                pending         [dict get $row pending] \
                active          [dict get $row active] \
                fingerprint     [dict get $row fingerprint] \
                new_fingerprint [dict get $row new_fingerprint] \
                label           [$self device_label -jid $jid -device [dict get $row device]] \
                profiles        [lmap p $::xmpp::client::omemo::PROFILES {
                    if {$p ni [concat [dict get $row listed] [dict get $row proven]]} continue
                    set p
                }] \
                downgrade       [expr {"legacy" in [dict get $row listed]
                    && [$self Downgraded $jid [dict get $row device]]}] \
                first_seen      [dict get $row first_seen] \
                last_active     [dict get $row last_active] \
                verified        [expr {[dict get $row trust] eq "trusted"
                    && [$self Verified $jid [dict get $row device] [dict get $row fingerprint]]}] \
                megolm_device   [if {$megolm} {$self MegolmDeviceOf $jid [dict get $row device]}]
        }
    }

    # Whether a device of $jid can have one bound at all (matrix.tcl), asked
    # once for all of them.
    method MayBindMegolm {jid} {
        expr {![catch {$client has matrix} has] && $has
            && ![catch {$client matrix MayBind $jid} may] && $may ne "0"}
    }

    # The Megolm device bound to OMEMO device $dev of $jid (megolm/0's
    # binding, matrix.tcl), "" for none.
    method MegolmDeviceOf {jid dev} {
        if {[catch {$client has matrix} has] || !$has
                || [catch {$client matrix BoundMegolm $jid $dev} id]} { return "" }
        return $id
    }

    # find_key -fingerprint F: the trust_list rows, of any JID, whose key is
    # F (case, spaces and colons ignored). A room's private message is read
    # with the occupant's real JID's sessions (RoomSender), so its sender_fp
    # is a key of that JID's list, which a host showing the room/nick chat
    # cannot name; this names it. Our own other devices are among them,
    # this device is not (trust_list leaves it out). A room's JID is never a key's owner: a
    # row pinned under one by an older version is left out.
    tackymethod find_key {args} {
        if {$Keys eq ""} { return [list] }
        set fp [string tolower [string map {" " "" ":" ""} [dict get $args -fingerprint]]]
        if {$fp eq ""} { return [list] }
        set jids {}
        dict for {jid devs} $Devs {
            dict for {dev row} $devs {
                if {[dict getdef $row key ""] ne $fp} continue
                if {$jid ni $jids && ![$self IsRoom $jid]} { lappend jids $jid }
                break
            }
        }
        set out [list]
        foreach jid $jids {
            foreach row [$self trust_list -jid $jid] {
                if {[dict get $row fingerprint] eq $fp} { lappend out $row }
            }
        }
        return $out
    }

    # blind_trust: the setting omemo.blind_trust, on unless switched off.
    tackymethod blind_trust {args} {
        set v [$self Setting omemo.blind_trust]
        expr {$v eq "" || [string is true -strict $v]}
    }

    tackymethod set_blind_trust {args} {
        set v [expr {!![string is true -strict [dict get $args -value]]}]
        $client setting set -key omemo.blind_trust -value $v
        $client emit omemo <BlindTrust> -value $v
        # Blind trust decides which undecided keys hold a room's send up.
        foreach room [dict keys $Rooms] { $self EmitRoomStatus $room }
        return $v
    }

    # Whether a message to $peerJid is encrypted (tacky_message asks at the
    # send). The user's choice (omemo.enabled.<jid>) wins. Without one the
    # chat follows the peer (PeerSupport): on when it has shown OMEMO, or
    # while its lists are still to come (the send waits); off when every list
    # is known and empty (a client without OMEMO, a gateway), so the message
    # goes in the clear rather than fail for good. Switched on by hand, a chat
    # whose peer has no device keeps failing closed.
    #
    # Without the ratchet, off: such a build cannot encrypt, and the default
    # would park every message for good. It also claims no OMEMO (the
    # constructor), and is_enabled saying off shows the loss. The stored
    # switch is left alone, so the default comes back with the ratchet.
    method IsEnabled {peerJid} {
        if {!$HaveExtension} { return 0 }
        # A guest: OMEMO in a MUX channel alone (always on there).
        if {![catch {$client anonymous} anon] && $anon} {
            return [expr {[$self IsRoom $peerJid] && [$self IsChannel [roomOf $peerJid]]}]
        }
        # A room: eligible, then on unless switched off.
        if {[$self IsRoom $peerJid]} {
            return [$self IsRoomEnabled [roomOf $peerJid]]
        }
        # A room's private message goes in the clear: its occupant has no
        # devices to look up by that address. A contact's full JID (a call's
        # JMI) is no room's. Nor is a full JID whose bare JID is no roster
        # contact of ours: a chat JID with a resource is a room's private
        # chat (message.tcl files nothing else so), and one of a room this
        # client has nothing of yet (an empty store, a room never joined)
        # would be taken for a contact's and fail "no devices on ...'s device
        # lists".
        if {[jid resource $peerJid] ne ""} {
            set bare [jid bare $peerJid]
            if {[$self IsRoom $bare]} { return 0 }
            if {[jid norm $bare] ne [$client bare]
                    && ![catch {$client roster itemOf $bare} item] && $item eq ""} { return 0 }
        }
        set v [$self ExplicitChoice $peerJid]
        if {$v ne ""} { return $v }
        return [expr {[$self PeerSupport $peerJid] ne "no"}]
    }

    # The user's own switch for a chat (a room by its bare JID): 1, 0, or "".
    method ExplicitChoice {jid} {
        set v [$self Setting omemo.enabled.$jid]
        if {$v eq ""} { return "" }
        return [expr {!![string is true -strict $v]}]
    }

    # What a 1:1 chat's peer has shown of OMEMO:
    #   yes      a device listed this connection, or one on record here: once a
    #            peer was seen with OMEMO, a server withholding its list later
    #            cannot turn the chat to plaintext (the send fails closed)
    #   no       every list known (fetched, or a settled error) and empty, and
    #            nothing on record
    #   unknown  a list still to come, or no identity yet
    # Our own account always speaks it. A domain-only JID (a component, a
    # bot, a gateway: `bot.example.org`) is no account and has no PEP for a
    # device list: no, at once, so its chat goes in the clear rather than
    # wait on a list a component may never answer for.
    method PeerSupport {peerJid} {
        if {$Keys eq ""} { return unknown }
        if {$peerJid eq $accountJid} { return yes }
        if {[string first @ $peerJid] < 0 && [jid resource $peerJid] eq ""
                && ![dict size [dict getdef $Devs $peerJid {}]]} { return no }
        if {[dict size [dict getdef $Devs $peerJid {}]]} { return yes }
        set unknown 0
        foreach p $::xmpp::client::omemo::PROFILES {
            if {![dict exists $Lists [list $peerJid $p]]} {
                set unknown 1
                continue
            }
            if {[llength [dict getdef $Lists [list $peerJid $p] {}]]} { return yes }
        }
        return [expr {$unknown ? "unknown" : "no"}]
    }

    # Whether a message the default alone marked `omemo` may go in the clear:
    # no switch of the user's, and a peer with no OMEMO at all. tacky_message
    # asks for a send held while the peer's lists were to come.
    # A room: one a gateway turned out to serve while the send waited
    # (RoomGateway), never switched on by the user, where OMEMO is
    # impossible and the message goes as the room does.
    method DefaultPlaintext {chatJid} {
        if {!$HaveExtension} { return 0 }
        if {[$self IsRoom $chatJid]} {
            set room [roomOf $chatJid]
            if {[$self IsChannel $room] || [$self IsClear $room]} { return 0 }
            # Never a room that was encrypted here (WasEncrypted).
            return [expr {"gateway" in [$self RoomReasons $room]
                          && [$self ExplicitChoice $room] eq ""
                          && ![$self WasEncrypted $room]}]
        }
        if {[$self ExplicitChoice $chatJid] ne ""} { return 0 }
        return [expr {[$self PeerSupport $chatJid] eq "no"}]
    }

    # chat_state -jid J: OmemoChatState, what is_enabled answers and why, as
    # one word:
    #   explicit           on, switched on by the user
    #   default            on by default (the peer has OMEMO, or its lists are
    #                      still to come)
    #   off_by_user        off, switched off by the user
    #   peer_unsupported   off by default: the peer shows no OMEMO device
    #   room_not_eligible  a room that is not members-only and non-anonymous,
    #                      or that a gateway serves
    #   unavailable        this build has no OMEMO
    #   channel            on, always: a MUX channel (IsChannel), no switch
    # with its recipients' versions (ChatProfiles) and the peer's lists still
    # unknown (UnknownLists).
    method ChatState {jid} {
        set isRoom [$self IsRoom $jid]
        if {$isRoom} {
            set chat [roomOf $jid]
            set reasons [$self RoomReasons $chat]
            set supports [expr {$reasons eq "unknown" ? "unknown"
                : [llength $reasons] ? "no" : "yes"}]
        } else {
            set chat $jid
            set supports [$self PeerSupport $jid]
        }
        # A room that is pending (not heard yet, or its mode not said):
        # whatever is kept of it, the host is told one thing here and in
        # room_status (RoomStatus): not known.
        if {$isRoom && [$self ModePending $chat]} { set supports unknown }
        set explicit [expr {[$self ExplicitChoice $chat] ne ""}]
        set enabled [$self IsEnabled $chat]
        set out [dict create jid $chat]
        if {!$HaveExtension} {
            set reason unavailable
        } elseif {$isRoom && ([$self ModePending $chat]
                || ($enabled && !$explicit && "unknown" in $reasons))} {
            # Not known yet whether it is encrypted: what is written waits.
            # So does what is written to a room that is on (a channel, an
            # encrypted lobby kept from before, one encrypted here) and has
            # not said on this connection or before what it is: who reads
            # it is not known, room_status says `unknown`, and so does this.
            set reason mode_pending
            set supports unknown
        } elseif {$isRoom && [$self IsChannel $chat]} {
            set reason channel
        } elseif {$enabled && $isRoom && $supports eq "no"} {
            # On although the room is not eligible: it was encrypted here
            # or switched on by the user (HeldEncrypted), and only the
            # user turns it off.
            set reason room_was_encrypted
        } elseif {$enabled} {
            set reason [expr {$explicit ? "explicit" : "default"}]
        } elseif {$isRoom && $supports ne "yes"} {
            set reason room_not_eligible
        } elseif {$explicit} {
            set reason off_by_user
        } else {
            set reason peer_unsupported
        }
        dict set out enabled $enabled
        dict set out explicit $explicit
        dict set out peer_supports $supports
        dict set out reason $reason
        dict set out unknown_lists [expr {$isRoom || $supports eq "no" ? {} : [$self UnknownLists $chat]}]
        return [dict merge $out [$self ChatProfiles $jid]]
    }

    # The versions the chat with $peerJid may be written in whose device list
    # of the peer is not known this connection: not read yet, or its read
    # failed for a passing reason and is tried again. A send waits for each
    # (RequirePeerDevices).
    method UnknownLists {peerJid} {
        if {!$HaveExtension || [catch {jid bare $peerJid} bare] || $bare eq $accountJid} { return {} }
        lmap p [$self ModeProfiles $bare] {
            if {[dict exists $Lists [list $bare $p]]} continue
            set p
        }
    }

    # Tell the host of $jid's chat at the next change or failed list read
    # (RefreshChatState), though it was told nothing of it yet: a send or
    # prepare_chat waits for the peer's lists.
    method WatchChatState {jid} {
        if {![dict exists $ChatShown $jid]} { dict set ChatShown $jid "" }
    }

    tackymethod chat_state {args} {
        set st [$self ChatState [dict get $args -jid]]
        dict set ChatShown [dict get $st jid] $st
        return $st
    }

    method EmitChatState {jid} {
        set st [$self ChatState $jid]
        dict set ChatShown [dict get $st jid] $st
        $client emit omemo <ChatState> -jid [dict get $st jid] -state $st
    }

    # <ChatState> again for a chat the host was told of, when it changed.
    method RefreshChatState {jid} {
        if {![dict exists $ChatShown $jid]} return
        if {[$self ChatState $jid] ne [dict get $ChatShown $jid]} {
            $self EmitChatState $jid
        }
    }

    # room -> {facts answer} of ChatProfiles, for the rooms we are in.
    variable ProfilesOf {}

    # The OMEMO versions of a chat's recipients (the peer's devices, or a
    # room's members'; not ours), as {profiles L legacy_jids L}:
    #   profiles     what a message would be written in now, best first: v2,
    #                legacy, both (the double envelope), or none; each usable
    #                device under the profile Plan would choose (DeviceProfile)
    #   legacy_jids  the recipients with a usable device on a 0.3 list and
    #                not their :2 one: who keeps a chat in 0.3 under auto,
    #                or is not reached under modern
    # From the lists as known; nothing is fetched.
    method ChatProfiles {jid} {
        set out [dict create profiles {} legacy_jids {}]
        if {!$HaveExtension || $Keys eq ""} { return $out }
        set room ""
        set facts ""
        # The setting read once, not per device (Usable).
        set blind [$self blind_trust]
        if {[$self IsRoom $jid]} {
            set chat [roomOf $jid]
            set room $chat
            # A room's as last made while nothing it is made of changed. Not
            # in one that marks guests, who are judged by more than is kept.
            if {[catch {$client muc GuestMarks $room} guests] || $guests eq ""} {
                set facts [list $Facts [$self MemberList $room] [$self IsGatewayRoom $room] \
                    $blind [$self ModeOf $chat]]
                lassign [dict getdef $ProfilesOf $room {}] had answer
                if {$had eq $facts} { return $answer }
            }
            set peers [$self RoomMembers $chat]
        } else {
            if {[catch {jid bare $jid} chat]} { set chat $jid }
            set peers [list $chat]
        }
        set ps [$self ModeProfiles $chat]
        set used {}
        set legacyJids {}
        foreach peer $peers {
            if {$peer eq $accountJid} continue
            set verified [$self AnyVerified $peer]
            set guest [expr {$room ne "" && [$self IsGuestIn $room $peer $verified]}]
            set v2 [dict getdef $Lists [list $peer v2] {}]
            set devs [lsort -unique [concat $v2 [dict getdef $Lists [list $peer legacy] {}]]]
            foreach dev $devs {
                if {![$self Usable $peer $dev $verified $blind $room $guest]} continue
                if {$dev ni $v2} { dict set legacyJids $peer 1 }
                set p [$self DeviceProfile $peer $dev $ps]
                if {$p ne "" && $p ni $used} { lappend used $p }
            }
        }
        dict set out profiles [lmap p $::xmpp::client::omemo::PROFILES {
            if {$p ni $used} continue; set p }]
        dict set out legacy_jids [lsort [dict keys $legacyJids]]
        if {$facts ne "" && [dict exists $Rooms $room]} { dict set ProfilesOf $room [list $facts $out] }
        return $out
    }

    # Whether a message to $chatJid would now reach its recipients in an
    # OMEMO 2 envelope, the one place content beside the body (a link's
    # preview) can ride: "v2" among ChatProfiles' profiles, or for the chat
    # with oneself among those of our other usable devices. From the lists
    # as known, nothing fetched: lists not known yet answer 0, as does a
    # chat set to OMEMO 0.3 alone or one whose recipients speak only it.
    method CarriesContent {chatJid} {
        if {!$HaveExtension || $Keys eq ""} { return 0 }
        if {![$self IsRoom $chatJid] && ![catch {jid norm [jid bare $chatJid]} bare]
                && $bare eq [jid norm $accountJid]} {
            set me $accountJid
            set ps [$self ModeProfiles $me]
            set verified [$self AnyVerified $me]
            set devs [lsort -unique [concat {*}[lmap p $ps {
                dict getdef $Lists [list $me $p] {} }]]]
            foreach dev $devs {
                if {$dev eq $Device || ![$self Usable $me $dev $verified]} continue
                if {[$self DeviceProfile $me $dev $ps] eq "v2"} { return 1 }
            }
            return 0
        }
        expr {"v2" in [dict get [$self ChatProfiles $chatJid] profiles]}
    }

    # Whether a message to $chatJid would now go out in an OMEMO 2 envelope
    # alone, with no 0.3 element beside it for any device: what an album's
    # announcement needs (message.tcl send_album), whose
    # thumbnails, hashes and references ride in the envelope and which a
    # reader of 0.3, having none, could not be given. Under mode modern
    # always (a device on a 0.3 list alone is left out, never written in
    # 0.3); under legacy never; under auto when the room's member list is
    # in and every list of the recipients' (the peer, or a room's members)
    # and of our own account is
    # known, and no usable device of theirs or of our other devices would be
    # written in 0.3 (DeviceProfile, Plan's rule), at least one of theirs in
    # :2. From the lists as known; nothing is fetched, so a chat whose lists
    # are still to come answers 0.
    method EnvelopeAlone {chatJid} {
        if {!$HaveExtension || $Keys eq ""} { return 0 }
        set room [$self IsRoom $chatJid]
        if {$room} {
            set chat [roomOf $chatJid]
        } elseif {[catch {jid bare $chatJid} chat]} {
            return 0
        }
        set ps [$self ModeProfiles $chat]
        if {"v2" ni $ps} { return 0 }
        if {"legacy" ni $ps} { return 1 }
        # A room whose member list is not in yet is not known: PlanRoom
        # waits for it, and its members may be on 0.3.
        if {$room && [$self RoomMemberList $chat] in {none pending}} { return 0 }
        set peers [if {$room} {$self RoomMembers $chat} else {list $chat}]
        set peers [lsearch -all -inline -not -exact $peers $accountJid]
        # The chat with oneself: our other devices are its recipients.
        set selfChat [expr {!$room && ![llength $peers]}]
        set any 0
        foreach jid [linsert $peers end $accountJid] {
            set own [expr {$jid eq $accountJid}]
            foreach p $ps {
                if {![dict exists $Lists [list $jid $p]]} { return 0 }
            }
            set verified [$self AnyVerified $jid]
            set devs [lsort -unique [concat {*}[lmap p $ps { dict get $Lists [list $jid $p] }]]]
            foreach dev $devs {
                if {$own && $dev == $Device} continue
                if {![$self Usable $jid $dev $verified "" [if {$room} {string cat $chat}]]} continue
                set p [$self DeviceProfile $jid $dev $ps]
                if {$p eq "legacy"} { return 0 }
                if {$p eq "v2" && (!$own || $selfChat)} { set any 1 }
            }
        }
        return $any
    }

    # The profile Plan would write $jid's device $dev in under $ps, "" when it
    # would not write to it (Plan's rule, reading only).
    method DeviceProfile {jid dev ps} {
        set p ""
        foreach q $ps {
            if {$dev ni [dict getdef $Lists [list $jid $q] {}]} continue
            set p $q
            if {$q ne "v2" || ![dict getdef $Bundles [list $jid $dev v2] failed 0]
                    || [$self Session $jid $dev v2] ne ""} break
        }
        if {$p eq ""} { return "" }
        if {$p eq "legacy" && "v2" in $ps && [$self Downgraded $jid $dev]} { return "" }
        if {[dict getdef $Bundles [list $jid $dev $p] failed 0]
                && [$self Session $jid $dev $p] eq ""} { return "" }
        return $p
    }

    # set_enabled -jid J -value 0|1. A room's switch is kept under its bare
    # JID; switching on one that is not eligible is refused with the reasons.
    tackymethod set_enabled {args} {
        set peerJid [dict get $args -jid]
        set v [expr {!![string is true -strict [dict get $args -value]]}]
        if {[$self IsRoom $peerJid]} {
            set room [roomOf $peerJid]
            set reasons [$self RoomReasons $room]
            # A MUX channel is always encrypted: there is nothing to switch.
            # A room that has not said what it is yet, on no MUX service,
            # is none: switched off, it is written to in the clear at once.
            set unheard [$self OnlyUnheard $room]
            if {!$unheard && [$self IsChannel $room]} {
                if {!$v} {
                    return -code error -errorcode [list OMEMO CHANNEL_ENCRYPTED] \
                        "This channel is end-to-end encrypted ($room); OMEMO cannot be switched off"
                }
                return 1
            }
            if {$v && "clear_channel" in $reasons} {
                return -code error -errorcode [list OMEMO ROOM_NOT_ELIGIBLE {*}$reasons] \
                    "This channel is not encrypted ($room); a channel's encryption is chosen when it is made"
            }
            if {$v && "gateway" in $reasons} {
                return -code error -errorcode [list OMEMO ROOM_NOT_ELIGIBLE {*}$reasons] \
                    "OMEMO is not possible in $room: a gateway serves it, and could not\
                     read an encrypted message"
            }
            if {$v && [llength $reasons]} {
                return -code error -errorcode [list OMEMO ROOM_NOT_ELIGIBLE {*}$reasons] \
                    "OMEMO needs a members-only, non-anonymous room; $room is not\
                     ([join $reasons {, }])"
            }
            $client setting set -key omemo.enabled.$room -value $v
            if {$unheard} {
                $self TellHeard $room
                # A line that waited in the room for its answer (muc LineGate).
                if {!$v} { catch {$client muc AskWaitersAgain $room} }
            }
            $client emit omemo <Enabled> -jid $room -value [$self IsRoomEnabled $room]
            $self EmitRoomStatus $room 1
            $self EmitChatState $room
            $self ChatChoiceChanged $room
            # The room's sends parked for keys fail (message OnOmemoSwitchedOff).
            if {!$v} { $client bus publish omemo:<SwitchedOff> -jid $room }
            return $v
        }
        $client setting set -key omemo.enabled.$peerJid -value $v
        $client emit omemo <Enabled> -jid $peerJid -value [$self IsEnabled $peerJid]
        $self EmitChatState $peerJid
        $self ChatChoiceChanged $peerJid
        if {!$v} { $client bus publish omemo:<SwitchedOff> -jid [jid bare $peerJid] }
        return $v
    }

    tackymethod is_enabled {args} {
        return [$self IsEnabled [dict get $args -jid]]
    }

    # pull -event <Ev> ?-jid J?: a pullable event again, with current state.
    tackymethod pull {args} {
        array set opts $args
        switch -- $opts(-event) {
            <TrustList>  { $self EmitTrustList $opts(-jid) }
            <BlindTrust> { $client emit omemo <BlindTrust> -value [$self blind_trust] }
            <NewDevice>  { $self PullNewDevice [if {[info exists opts(-jid)]} {string cat $opts(-jid)}] }
            <Enabled>    {
                $client emit omemo <Enabled> -jid $opts(-jid) -value [$self IsEnabled $opts(-jid)]
            }
            <ChatState>  { $self EmitChatState $opts(-jid) }
            <RoomStatus> {
                set room [roomOf $opts(-jid)]
                $client emit omemo <RoomStatus> -jid $room -status [$self RoomStatus $room]
            }
            default {
                return -code error "omemo pull: event $opts(-event) is not pullable"
            }
        }
    }

    # trust -jid J -device D -state S ?-blind 1? ?-fingerprint F?: undecided, trusted and
    # untrusted move freely; compromised is the module's to set, and only
    # accept_identity leaves it. {OMEMO TRUST_TRANSITION} for a move not
    # allowed (this device's own trust included), {OMEMO TRUST_NO_DEVICE} for
    # a device never seen, {OMEMO TRUST_NO_KEY} for trusting a device whose
    # key is not in yet. F is the fingerprint the user was shown (issue
    # #154): while blind trust decides, an undecided device's key is replaced
    # without asking (AutoAcceptKey), and the word would go to a key never
    # seen. When the device's key is another by now, for whatever state S,
    # {OMEMO FINGERPRINT_MISMATCH} and nothing changes.
    # -blind 1, with trusted alone, is the new-device prompt's "trust blind":
    # trusted but not verified (the row's `blind`, nothing in omemo_verified),
    # so it does not end blind trust for the JID's other devices. It syncs to
    # our other devices as `blind` (RecordDecision), or as a verification
    # taken back when it was one.
    # A device of the account's own is trusted only through a comparison
    # (since 1.4.0, the owner's second ruling of 2026-12-12): -state
    # trusted, with -blind or without, is refused for one with
    # {OMEMO OWN_VERIFY} and nothing changes; verify start is the way.
    # untrusted and undecided stay (decline, a trust taken back). The
    # paths that compare a key or carry a comparison made elsewhere call
    # SetTrust, which the wire cannot reach: verify/0 (verify.tcl),
    # apply_trust_uri (a scanned code), the device link (omemolink.tcl),
    # MegolmVerified; a synced decision or a trust message writes its row
    # itself (TryDecision, AtmKeyDecision).
    tackymethod trust {args} {
        set peerJid [dict get $args -jid]
        if {[dict get $args -state] eq "trusted" && $accountJid ne ""
                && ![catch {jid norm [jid bare $peerJid]} bare] && $bare eq $accountJid
                && !($Keys ne "" && [dict get $args -device] == $Device)} {
            return -code error -errorcode {OMEMO OWN_VERIFY} \
                "OWN_VERIFY: a device of this account is trusted only by comparing keys: use verify start -device [dict get $args -device]"
        }
        $self SetTrust {*}$args
    }

    # The -fingerprint of trust's and accept_identity's arguments, as a
    # row's key is written; "" when none was given.
    proc ShownKey {argv} {
        string tolower [regsub -all {[\s:]} [dict getdef $argv -fingerprint ""] ""]
    }

    # Their error for a device whose key is not the one shown.
    proc AnotherKey {jid dev verb} {
        return -level 2 -code error -errorcode {OMEMO FINGERPRINT_MISMATCH} \
            "$jid/$dev now $verb another key than the one shown"
    }

    # trust's work, for the callers that compared a key (above); the same
    # arguments and errors.
    method SetTrust {args} {
        set peerJid  [dict get $args -jid]
        set peerDev  [dict get $args -device]
        set newState [dict get $args -state]
        set blind    [string is true -strict [dict getdef $args -blind 0]]
        if {$newState ni {undecided trusted untrusted compromised}} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "unknown trust state: $newState"
        }
        if {$blind && $newState ne "trusted"} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "-blind 1 goes with -state trusted alone"
        }
        if {$newState eq "compromised"} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "compromised is system-set only"
        }
        if {$Keys eq ""} {
            return -code error -errorcode {OMEMO TRUST_NO_DEVICE} \
                "no trust row for $peerJid/$peerDev"
        }
        if {[jid bare $peerJid] eq $accountJid && $peerDev == $Device} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "this device's own trust is not settable"
        }
        set shown [ShownKey $args]
        set row [$self Row $peerJid $peerDev]
        if {$row eq ""} {
            # Listed but its key not in yet (a device just logged in). A
            # refusal is kept with the device (pending/, trust_list's
            # `pending`) and becomes its trust when the key first comes, by
            # whatever path (NewRowTrust); its bundle is fetched meanwhile.
            # Trust is refused: the user would be trusting a key they were
            # never shown. undecided takes a refusal back.
            set k [list $peerJid $peerDev]
            set ps [$self ListedProfiles $peerJid $peerDev]
            if {![llength $ps] && ![dict exists $PendingTrust $k]} {
                return -code error -errorcode {OMEMO TRUST_NO_DEVICE} \
                    "no trust row for $peerJid/$peerDev"
            }
            if {$shown ne ""} { AnotherKey $peerJid $peerDev has }
            if {$newState eq "trusted"} {
                return -code error -errorcode {OMEMO TRUST_NO_KEY} \
                    "$peerJid/$peerDev: its key is not in yet, and an unseen key cannot be trusted"
            }
            set before [dict getdef $PendingTrust $k ""]
            set after [expr {$newState eq "untrusted" ? "untrusted" : ""}]
            if {$after ne $before} {
                set saved $PendingTrust
                if {$after eq ""} { dict unset PendingTrust $k } else { dict set PendingTrust $k $after }
                if {[catch {$self Save [list pending $peerJid $peerDev]} err opts]} {
                    set PendingTrust $saved
                    return -options $opts $err
                }
                $self EmitTrustList $peerJid
            }
            if {$after ne ""} {
                foreach p $ps { $self FetchBundle $peerJid $peerDev $p "" 1 }
            }
            return
        }
        set current [dict get $row trust]
        if {$current eq "compromised"} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} "compromised is sticky"
        }
        if {$shown ne "" && $shown ne [dict get $row key]} { AnotherKey $peerJid $peerDev has }
        set new [dict remove [dict replace $row trust $newState] kept]
        if {$blind} { dict set new blind 1 } else { dict unset new blind }
        set moved [expr {[TrustLevel $new] ne [TrustLevel $row]}]
        set wasVerified [expr {[TrustLevel $row] eq "verified"}]
        $self PutRow $peerJid $peerDev $new
        $self NoteVerified $peerJid $peerDev [expr {$blind ? "blind" : $newState}]
        # The user's word syncs to our other devices. A blind trust that
        # takes back a verification (here, or the one the list holds) goes as
        # `undecided` marked blind (TakeBackBlind); any other as `blind`,
        # trusted there too but never verified. Blind trust the setting
        # gives on its own never comes through here and is never synced:
        # each device derives it itself.
        if {!$blind} {
            $self RecordDecision $peerJid $peerDev $newState $moved
        } elseif {$wasVerified || [$self DecidedTrusted $peerJid $peerDev]} {
            $self RecordDecision $peerJid $peerDev undecided $moved 1
        } elseif {$moved || ![$self DecidedTakeBack $peerJid $peerDev]} {
            # A take-back kept for this key already says trusted blind.
            $self RecordDecision $peerJid $peerDev blind $moved
        }
        # XEP-0450: and goes out as trust messages when auto trust is on.
        if {!$blind} { $self AtmDecided $peerJid $peerDev $newState }
        if {$current eq $newState} {
            if {$new ne $row} { $self EmitTrustList $peerJid }
            return
        }
        $client emit omemo <TrustChanged> -jid $peerJid -device $peerDev -state $newState
        $self EmitTrustList $peerJid
    }

    # forget_inactive -jid J: forget every device of $jid no list names any
    # more (ForgetDevice), so it leaves trust_list; how many. The server's
    # lists leave them out already. A device listed again later is a new one.
    tackymethod forget_inactive {args} {
        set jid [dict get $args -jid]
        if {$Keys eq ""} { return 0 }
        set n 0
        foreach row [$self Devices $jid] {
            set dev [dict get $row device]
            if {[dict get $row active]} continue
            if {$jid eq $accountJid && $dev == $Device} continue
            $self ForgetDevice $jid $dev
            if {[dict exists $PendingTrust [list $jid $dev]]} {
                dict unset PendingTrust [list $jid $dev]
                $self Save [list pending $jid $dev]
            }
            catch {$self PutText $::xmpp::client::omemo::VERIFIED_MODULE "$jid $dev" ""}
            incr n
        }
        if {$n} { $self EmitTrustList $jid }
        return $n
    }

    # The profiles whose list of $jid names $dev.
    method ListedProfiles {jid dev} {
        set out {}
        foreach p $::xmpp::client::omemo::PROFILES {
            if {$dev in [dict getdef $Lists [list $jid $p] {}]} { lappend out $p }
        }
        return $out
    }

    # Whether $dev may be a device of ours: one of our lists names it, or
    # none of them is in yet this connection (pte_seal: an item signed by a
    # device whose key has not come is not read yet rather than refused).
    method mayBeOwn {dev} {
        if {[llength [$self ListedProfiles $accountJid $dev]]} { return 1 }
        foreach p $::xmpp::client::omemo::PROFILES {
            if {[dict exists $Lists [list $accountJid $p]]} { return 0 }
        }
        return 1
    }


    # Whether the user trusted this key themselves rather than blindly: the
    # fingerprint they trusted is kept, so a key changed since is not
    # verified.
    method Verified {jid dev fp} {
        if {$fp eq ""} { return 0 }
        if {[catch {$self Text $::xmpp::client::omemo::VERIFIED_MODULE "$jid $dev"} v]} {
            return 0
        }
        return [expr {$v eq $fp}]
    }

    # What this device holds of $jid's devices that a signature of theirs is
    # judged by: {DEVICE {TRUST FINGERPRINT} ...}, and under "" whether blind
    # trust is on and whether one is verified, which judge the undecided ones.
    method TrustsOf {jid} {
        if {$Keys eq ""} { return {} }
        set out [dict create "" [list [$self blind_trust] [$self HasVerified $jid]]]
        dict for {dev row} [dict getdef $Devs $jid {}] {
            dict set out $dev [list [dict getdef $row trust ""] [$self Fingerprint $jid $dev]]
        }
        return $out
    }

    # Whether trust_list has a `verified` row for $jid, without making the
    # list: the seal rule asks it for every signer of every sealed item, and
    # a list is a signature check a device (an account of forty devices spent
    # most of a sign-in there).
    method HasVerified {jid} {
        if {$Keys eq ""} { return 0 }
        dict for {dev row} [dict getdef $Devs $jid {}] {
            if {[dict getdef $row trust ""] eq "trusted"
                    && [$self Verified $jid $dev [$self Fingerprint $jid $dev]]} { return 1 }
        }
        return 0
    }

    # The user's own choice for a device: trusted keeps its key as verified,
    # anything else forgets it.
    method NoteVerified {jid dev state} {
        set fp [if {$state eq "trusted"} {$self Fingerprint $jid $dev}]
        catch {$self PutText $::xmpp::client::omemo::VERIFIED_MODULE "$jid $dev" $fp}
    }

    # reset_sessions -jid J: every device of the peer known this connection
    # gets a fresh bundle and a key transport, a heal past the heal window;
    # trust is untouched. How many; refused while no device is known.
    tackymethod reset_sessions {args} {
        set peerJid [dict get $args -jid]
        if {$Keys eq ""} {
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        set n 0
        foreach p $::xmpp::client::omemo::PROFILES {
            foreach dev [dict getdef $Lists [list $peerJid $p] {}] {
                $self Heal $peerJid $dev $p 1
                incr n
            }
        }
        if {$n == 0} {
            return -code error -errorcode {OMEMO NO_DEVICES} \
                "no OMEMO device of $peerJid is known yet"
        }
        return $n
    }

    # accept_identity -jid J -device D ?-fingerprint F?: the user checked the
    # new key. The device starts over pinned to the key it claims at once,
    # rather than at its next bundle, so no third key can slip in. F is the
    # fingerprint the user was shown: when the device claims another since,
    # {OMEMO FINGERPRINT_MISMATCH} and nothing changes. It starts over
    # undecided, or untrusted if it was: a new key does not undo a refusal.
    # A device of the account's own is refused with {OMEMO OWN_VERIFY}
    # (since 1.4.0): its new key is looked at in the verify window, whose
    # start re-pins it (AcceptOwnKey).
    tackymethod accept_identity {args} {
        set peerJid [dict get $args -jid]
        set peerDev [dict get $args -device]
        if {$accountJid ne "" && ![catch {jid norm [jid bare $peerJid]} bare] && $bare eq $accountJid} {
            return -code error -errorcode {OMEMO OWN_VERIFY} \
                "OWN_VERIFY: a new key of a device of this account is taken only by comparing it: use verify start -device $peerDev"
        }
        set row [$self Row $peerJid $peerDev]
        if {$row eq "" || [dict getdef $row new_key ""] eq ""} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "$peerJid/$peerDev has no new key to accept"
        }
        set newKey [dict get $row new_key]
        set shown [ShownKey $args]
        if {$shown ne "" && $shown ne $newKey} { AnotherKey $peerJid $peerDev claims }
        $self AcceptKey $peerJid $peerDev $newKey
        $self RecordDecision $peerJid $peerDev accepted
    }

    # The device's old key's sessions and bundles go under both profiles, and
    # it starts over pinned to $newKey, undecided or untrusted as it was; what
    # it proved to speak and when it was active stay. A device of our own
    # account too (here by verify start, AcceptOwnKey, or on a device of
    # ours whose `accepted` TryDecision applies): it is trusted again only
    # through a comparison.
    method AcceptKey {peerJid peerDev newKey} {
        set row [$self Row $peerJid $peerDev]
        set before [dict get $row trust]
        set trust [expr {$before eq "untrusted" ? "untrusted" : "undecided"}]
        foreach q {legacy v2} { $self ForgetDevice $peerJid $peerDev $q }
        $self PutRow $peerJid $peerDev [dict remove [dict replace $row key $newKey trust $trust new_key ""] key_v2 blind]
        $self NoteVerified $peerJid $peerDev $trust
        if {$trust ne $before} {
            $client emit omemo <TrustChanged> -jid $peerJid -device $peerDev -state $trust
        }
        $self EmitTrustList $peerJid
    }

    # verify start on our own device $dev whose key changed (compromised,
    # or a new key claimed): pressing Verify is the user's word that the
    # claimed key is the one to compare, so it is pinned now, the device
    # left undecided (untrusted stays) for the window to decide. 1 when a
    # key was pinned, 0 when none was claimed.
    method AcceptOwnKey {dev} {
        set row [$self Row $accountJid $dev]
        if {$row eq "" || [dict getdef $row new_key ""] eq ""} { return 0 }
        jlog inform "OMEMO $accountJid/$dev: the new key claimed pinned for a verification"
        $self AcceptKey $accountJid $dev [dict get $row new_key]
        return 1
    }

    # -- Synced with our other devices: the chats' switches and modes --------
    #
    # Since 1.4.0 each chat with an explicit choice is one entry of the
    # sync store's verified tier (sync.tcl, docs/protocol/sync-0.md section
    # 7.4), merged per key, the newer (ts, dev) winning:
    #   omemo-chat/<jid>  {"enabled":true|false,"mode":"auto|modern|legacy"}
    # <jid> the chat's bare JID (a room's without ?join); `enabled` left out
    # when the user never switched the chat, `mode` always written, auto when
    # not set. A chat back to the default (no switch, mode auto) is a
    # tombstone. The tier is read only from this device or one of ours the
    # user verified, so the server cannot switch a chat's encryption
    # off, nor replay an old "off" (the store's stamps).
    #
    # Before, the choices went as one list on our private node
    # https://ns.another.im/omemo-chats/0 (pte_seal.tcl), stamped
    # omemo.chats_ts:
    #   <chats xmlns='https://ns.another.im/omemo-chats/0'>
    #     <chat jid='J' enabled='0|1' mode='auto|modern|legacy'/>...
    #   </chats>
    # a newer list replacing the choices whole. That node is read once per
    # device, to move its list into the store (MoveStart), and never written.

    # The entry of $jid's choice as the settings hold it: its JSON, "" for
    # the default (no entry).
    method ChatEntry {jid} {
        set en [$self Setting omemo.enabled.$jid]
        set mode [$self Setting omemo.mode.$jid]
        if {![dict exists $::xmpp::client::omemo::MODES $mode]} { set mode auto }
        if {$en ne ""} { set en [expr {!![string is true -strict $en]}] }
        ChatJson $en $mode
    }

    proc ChatJson {en mode} {
        if {$en eq "" && $mode eq "auto"} { return "" }
        set m [list mode [::tacky::core::json::string $mode]]
        if {$en ne ""} { set m [list enabled [expr {$en ? "true" : "false"}] {*}$m] }
        ::tacky::core::json::object {*}$m
    }

    # A choice changed here: its entry into the store, a tombstone for the
    # default. The choice stays here when the store cannot take it.
    method ChatChoiceChanged {jid} {
        if {[catch {
            set T [$self SyncTier]
            set json [$self ChatEntry $jid]
            if {$json eq ""} {
                $T own_delete omemo-chat/$jid
            } else {
                $T own_set omemo-chat/$jid $json
            }
        } err]} {
            jlog inform "OMEMO: the choice for $jid stays on this device, not synced: $err"
        }
    }

    # The store's entry for a chat ($key, $entry as own_list gives it)
    # applied here: a tombstone back to the default; an entry whose jid is no
    # chat's bare JID, whose enabled is no boolean or whose mode is none left
    # out. 1 when the choice here moved.
    method ApplyChatEntry {key entry} {
        set jid [string range $key [string length omemo-chat/] end]
        if {[string match {*\?join} $jid] || ![::tacky_chatsync::IsChatJid $jid]} { return 0 }
        set en ""
        set mode auto
        if {![dict get $entry del]} {
            if {[catch {::tacky::core::json::parse [dict get $entry value]} v] || [catch {dict size $v}]} {
                return 0
            }
            set en [dict getdef $v enabled ""]
            set mode [dict getdef $v mode auto]
            if {$en ni {"" true false} || ![dict exists $::xmpp::client::omemo::MODES $mode]} { return 0 }
            if {$en ne ""} { set en [expr {$en eq "true"}] }
        }
        if {[ChatJson $en $mode] eq [$self ChatEntry $jid]} { return 0 }
        set unheard [$self OnlyUnheard $jid]
        $client setting set -key omemo.enabled.$jid -value $en
        $client setting set -key omemo.mode.$jid -value [expr {$mode eq "auto" ? "" : $mode}]
        if {$unheard} { $self TellHeard $jid }
        $self ChatChoiceTold $jid
        return 1
    }

    # The hosts hear of a choice moved by another device as they would of
    # the user's own switch.
    method ChatChoiceTold {jid} {
        if {[$self IsRoom $jid]} {
            $client emit omemo <Enabled> -jid $jid -value [$self IsRoomEnabled $jid]
            $self EmitRoomStatus $jid
        } else {
            $client emit omemo <Enabled> -jid $jid -value [$self IsEnabled $jid]
        }
        $self EmitChatState $jid
    }

    # The store's watcher: what another device of ours changed, applied;
    # this device's own writes are what it holds already. Until this device
    # moved its list the store's entries wait (MoveChats applies those that
    # won), so an older one does not overwrite a choice the move puts.
    method ChatEntryChanged {key entry remote} {
        if {$remote && [MovedHere $client omemo-chats]} { $self ApplyChatEntry $key $entry }
    }

    # -- the old node, read once (1.3.10's list) --

    # A newer list from the node (checked by pte_seal under 1.3.10's rules):
    # each entry {jid J enabled 0|1|"" mode M}, one whose jid is no chat's
    # bare JID, whose enabled is no 0 or 1 or whose mode is no mode left out,
    # a repeated JID kept once (its first); an error for XML that is no such
    # list.
    method ApplyChatsItem {ts xml from} {
        set ns $::xmpp::client::omemo::NS_CHATS
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "chats" || [dict get $node ns] ne $ns} {
            error "not a list of $ns"
        }
        set entries {}
        set seen {}
        xsearch $node chat -script chatNode {
            set jid [xsearch $chatNode -get @jid]
            set en [xsearch $chatNode -get @enabled]
            set mode [xsearch $chatNode -get @mode]
            if {$mode eq ""} { set mode auto }
            if {[string match {*\?join} $jid] || ![::tacky_chatsync::IsChatJid $jid]} continue
            if {$en ni {"" 0 1} || ![dict exists $::xmpp::client::omemo::MODES $mode]
                    || [dict exists $seen $jid]} continue
            dict set seen $jid 1
            lappend entries [dict create jid $jid enabled $en mode $mode]
        }
        $self applyRemoteChats $ts $entries
    }

    # The old list's stamp here (1.3.10's omemo.chats_ts), 0 for none.
    method chatsTs {} { $self StampSetting omemo.chats_ts }

    # A list stamp kept in setting $key, 0 for none; one too far ahead (kept
    # before 1.4.0 bounded them) is 1, and saved so (pte_seal healed).
    method StampSetting {key} {
        set v [$self Setting $key]
        if {![string is entier -strict $v]} { return 0 }
        set h [::xmpp::client::pte_seal::healed $v]
        if {$h != $v} { catch {$client setting set -key $key -value $h} }
        return $h
    }

    # {ts entries}: every chat with an explicit choice, by JID, each {jid J
    # enabled 0|1|"" mode auto|legacy|modern} ("" for no switch).
    method chatsSnapshot {} {
        set chats {}
        foreach key [$client setting list] {
            if {![regexp {^omemo\.(enabled|mode)\.(.+)$} $key -> kind jid]} continue
            set v [$client setting get -key $key]
            if {$kind eq "enabled"} {
                if {$v eq ""} continue
                dict set chats $jid enabled [expr {!![string is true -strict $v]}]
            } elseif {[dict exists $::xmpp::client::omemo::MODES $v] && $v ne "auto"} {
                dict set chats $jid mode $v
            }
        }
        set out {}
        foreach jid [lsort [dict keys $chats]] {
            lappend out [dict create jid $jid enabled [dict getdef $chats $jid enabled ""] \
                mode [dict getdef $chats $jid mode auto]]
        }
        list [$self chatsTs] $out
    }

    # The old node's newer list: it replaces the choices here whole, a chat
    # it does not list back to the default, as 1.3.10 applied it (what the
    # store holds newer is applied over it right after, MoveChats). The
    # hosts hear what moved.
    method applyRemoteChats {ts entries} {
        set want {}
        foreach e $entries { dict set want [dict get $e jid] $e }
        set before [lindex [$self chatsSnapshot] 1]
        set had {}
        foreach e $before { dict set had [dict get $e jid] $e }
        set touched {}
        dict for {jid e} $had {
            if {![dict exists $want $jid]} { lappend touched $jid }
        }
        dict for {jid e} $want {
            if {[dict getdef $had $jid ""] ne $e} { lappend touched $jid }
        }
        foreach jid $touched {
            set e [dict getdef $want $jid {enabled "" mode auto}]
            set en [dict get $e enabled]
            set mode [dict get $e mode]
            $client setting set -key omemo.enabled.$jid -value $en
            $client setting set -key omemo.mode.$jid -value [expr {$mode eq "auto" ? "" : $mode}]
        }
        $client setting set -key omemo.chats_ts -value $ts
        foreach jid $touched { $self ChatChoiceTold $jid }
        return $touched
    }

    # The move of the list here into the store (docs/protocol/sync-0.md
    # section 7.5): every choice put at the list's stamp (the clock's when
    # it has none), puts only; then every entry the store holds applied
    # here, so what another device wrote since wins over the old list.
    method MoveChats {T} {
        lassign [$self chatsSnapshot] ts entries
        foreach e $entries {
            set jid [dict get $e jid]
            set at [expr {$ts > 0 ? [list $ts] : {}}]
            if {[catch {$T own_set omemo-chat/$jid [ChatJson [dict get $e enabled] [dict get $e mode]] {*}$at} err]} {
                jlog inform "OMEMO: the choice for $jid was not moved into the sync store: $err"
            }
        }
        foreach {key entry} [$T own_list omemo-chat/ -deleted 1] { $self ApplyChatEntry $key $entry }
    }

    # The move of the decisions kept here into the store: each at its own
    # stamp, waiting or in force, puts only; then every entry the store
    # holds taken as another device's would be (newer per device wins).
    method MoveTrust {T} {
        $self LoadDecisions
        $self CarryBlind
        $client setting set -key omemo.trust_blind_carried -value 1
        dict for {k d} $Decisions {
            if {[catch {$T own_set [TrustKey {*}$k] [TrustJson $d] [dict get $d ts]} err]} {
                jlog inform "OMEMO: the trust decision about [join $k /] was not moved into the sync store: $err"
            }
        }
        foreach {key entry} [$T own_list omemo-trust/ -deleted 1] { $self TrustEntryChanged $key $entry 1 }
    }

    # What 1.3.10 never recorded, made decisions for the move (since 1.4.0,
    # after beta1): until 1.3.10 a blind trust by hand (`omemo trust -blind
    # 1`, the prompt's "Blind trust", a row trusted and blind) recorded
    # nothing unless it took a verification back, so a list moved as it
    # stood carried a contact's verification without the blind trusts of
    # their other devices, and another device of ours, where those were
    # only undecided under the setting, stopped encrypting to them when
    # the verification came. Each row of a contact trusted blind here goes
    # as `blind`: at stamp 1 when no decision is kept about its device (when
    # it was trusted is not known, so any decision by hand outranks it),
    # else just past the decision in force that the row left behind (a
    # refusal or a take-back before the tap, an accepted or an older key);
    # a `trusted` kept for the row's key (a verification moved to blind
    # trust before 1.2.5, which recorded nothing) goes as the verification
    # taken back (undecided marked blind). A decision still waiting, a
    # device of our own (never trusted blind from an entry), a row without
    # a key and one KeepBlindTrusted made (the row's `kept`: no word of
    # the user's) are left alone. The keys of the decisions made.
    method CarryBlind {} {
        if {$Keys eq ""} { return {} }
        $self LoadDecisions
        set out {}
        dict for {jid rows} $Devs {
            if {$jid eq $accountJid} continue
            dict for {dev row} $rows {
                if {[dict get $row trust] ne "trusted" || ![dict getdef $row blind 0]
                        || [dict getdef $row kept 0]} continue
                set fp [dict getdef $row key ""]
                if {![::xmpp::client::omemo::isFingerprint $fp]} continue
                set k [list $jid $dev]
                set kept [dict getdef $Decisions $k {}]
                set d [dict create fp $fp state blind ts 1 done 1]
                if {$kept ne ""} {
                    if {![dict get $kept done]} continue
                    set ks [dict get $kept state]
                    if {[dict get $kept fp] eq $fp} {
                        if {$ks eq "blind" || ($ks eq "undecided" && [dict getdef $kept blind 0])} continue
                        if {$ks eq "trusted"} { set d [dict replace $d state undecided blind 1] }
                    }
                    dict set d ts [expr {[dict get $kept ts] + 1}]
                }
                $self PutDecision $jid $dev $d
                lappend out $k
            }
        }
        if {[llength $out]} {
            jlog inform "OMEMO: [llength $out] blind trust(s) taken before 1.4.0 go to our other devices"
        }
        return $out
    }

    # The same on a device that moved its decisions before this was done
    # (1.4.0-beta1), once (omemo.trust_blind_carried), at a settle of the
    # verified tier: each such decision into the store, where a device of
    # ours that lost a contact's devices to the moved verification takes
    # them back as trusted blind.
    method CarryBlindOnce {} {
        if {$Keys eq "" || [$self Setting omemo.trust_blind_carried] eq "1"} return
        foreach k [$self CarryBlind] { $self SyncDecision {*}$k [dict get $Decisions $k] }
        $client setting set -key omemo.trust_blind_carried -value 1
    }

    # When this device moved its decisions (omemo.trust_moved_at,
    # microseconds; on one that moved under 1.4.0-beta1, the first settle
    # of a later version): "" while it has not. A verification stamped
    # before it was taken before this device read the store (LegacyTrust).
    method TrustMovedAt {} {
        set v [$self Setting omemo.trust_moved_at]
        expr {[string is entier -strict $v] ? $v : ""}
    }

    # Whether the decision $d, just in from another device of ours, is from
    # before this device moved: one this device never applied while it ran
    # 1.3.10 (whose signer rule left out an own device trusted by a bare
    # tap) or that the other device moved after.
    method LegacyTrust {d} {
        set at [$self TrustMovedAt]
        expr {$at eq "" || [dict get $d ts] < $at}
    }

    # A verification of $jid's device $dev from before the move is about to
    # end blind trust for $jid here: the JID's other devices this device
    # encrypts to under the setting alone (undecided, their key pinned)
    # stay as they are used, trusted blind, rather than drop out of every
    # send with nobody asked; 1.3.10's list could not say whether the
    # device that verified trusted them blind (CarryBlind). Local: no
    # decision is recorded, and the row is marked `kept` (until the user
    # next decides about it) so the move does not carry it to our other
    # devices as a blind trust by hand. A device that shows up after is asked about as
    # ever, and a verification taken since the move ends blind trust as
    # it always did.
    method KeepBlindTrusted {jid dev} {
        if {$jid eq $accountJid || ![$self blind_trust] || [$self AnyVerified $jid]} return
        dict for {v row} [dict getdef $Devs $jid {}] {
            if {$v == $dev || [dict get $row trust] ne "undecided" || [dict getdef $row key ""] eq ""} continue
            $self PutRow $jid $v [dict replace $row trust trusted blind 1 kept 1]
            $self NoteVerified $jid $v blind
            jlog inform "OMEMO $jid/$v: stays trusted blind, a verification of $jid/$dev\
                from before 1.4.0 came from another device of ours"
            $client emit omemo <TrustChanged> -jid $jid -device $v -state trusted
        }
    }

    # -- The move into the sync store (docs/protocol/sync-0.md section 7.5) --
    #
    # Once per device and type (omemo-chats, omemo-trust), at the first
    # sync:<Settled> of the verified tier with a session up: a device that
    # held the list before (HeldBefore: a stamp or an element), or one whose
    # tier holds no moved/<type> yet, reads the old node once under 1.3.10's
    # rules (pte_seal want, then the list's -settled: MoveDone); a fresh
    # device on an account moved already skips it, the old node being stale
    # by then. MoveDone puts every element held here into the store at its
    # own stamp (puts only), applies what the store holds newer, writes
    # moved/<type> and marks the device (sync_moved:<type>), and retires the
    # old list: it is not read again nor written, and is deleted
    # (sync.tcl OldRun). Without an OMEMO identity the store is local
    # and a list held here moves without the old node (one that holds none
    # waits for the identity). A store too full for the marker leaves the
    # move to be tried at the next session.
    variable SyncWatched 0
    # type -> 1 while this session's read of the old node is out.
    variable Moving {}
    # type -> 1 when this device held the type's list before the upgrade
    # (made in the constructor, before the store changes anything here).
    variable HeldBefore {}

    proc MovedHere {client type} {
        expr {![catch {$client setting get -key sync_moved:$type} v] && $v eq "1"}
    }

    # Whether this device holds the type's list (a stamp or an element).
    method HeldHere {type} {
        switch -- $type {
            omemo-chats {
                expr {[$self chatsTs] > 0 || [llength [lindex [$self chatsSnapshot] 1]]}
            }
            omemo-trust {
                # The store's rows, not loaded here (LoadDecisions is lazy).
                expr {[$self TrustSyncTs] > 0
                    || (![catch {$store module_prefix $accountId $::xmpp::client::omemo::DECISION_MODULE ""} rows]
                        && [llength $rows])}
            }
        }
    }

    # The type's old node, kept to be read once (pte_seal's -legacy list).
    method DeclareOld {type} {
        switch -- $type {
            omemo-chats {
                $client pte_seal sync omemo-chats -node $::xmpp::client::omemo::NS_CHATS -legacy 1 \
                    -what "OMEMO chat choices" -list "an OMEMO chat list" -signer verified \
                    -stamp [mymethod chatsTs] -apply [mymethod ApplyChatsItem] \
                    -settled [mymethod MoveDone omemo-chats] -unread [mymethod MoveUnread omemo-chats]
            }
            omemo-trust {
                $client pte_seal sync omemo-trust -node $::xmpp::client::omemo::NS_TRUST -legacy 1 \
                    -what "OMEMO trust decisions" -list "an OMEMO trust list" -signer verified \
                    -stamp [mymethod TrustSyncTs] -apply [mymethod ApplyDecisionsItem] \
                    -settled [mymethod MoveDone omemo-trust] -unread [mymethod MoveUnread omemo-trust]
            }
        }
    }

    # The verified tier, its watchers set once (before the tier's first
    # read merges anything, OnReady).
    method SyncTier {} {
        set T [$client sync tier verified]
        if {!$SyncWatched} {
            set SyncWatched 1
            $T watch omemo-chat/ [mymethod ChatEntryChanged]
            $T watch omemo-trust/ [mymethod TrustEntryChanged]
            $self LoadDecisions
            $self LowerTrustEntries
        }
        return $T
    }

    method OnSyncSettled {args} {
        if {[dict getdef $args -tier ""] ne "verified"} return
        if {[catch {$self SyncTier}]} return
        foreach type {omemo-chats omemo-trust} {
            $self MoveStart $type [dict getdef $args -state ready]
        }
        # The decisions our other devices took while this one was away are
        # in (or, on a device not moved yet, come with the old node's read):
        # the pulls held for them are told.
        if {![dict exists $Moving omemo-trust]} { $self ReleasePulls }
    }

    method MoveStart {type state} {
        if {[MovedHere $client $type]} {
            catch {$client pte_seal retire $type}
            if {$type eq "omemo-trust" && $state eq "ready"} {
                # Moved under 1.4.0-beta1: the stamp it did not keep, and
                # the blind trusts it did not carry.
                if {[$self TrustMovedAt] eq ""} {
                    $client setting set -key omemo.trust_moved_at -value [tacky::clock microseconds]
                }
                $self CarryBlindOnce
            }
            return
        }
        if {[dict exists $Moving $type]} return
        set held [dict getdef $HeldBefore $type 0]
        # No identity yet (a fresh install makes one at its first session):
        # nothing here to move, and the old node waits for the identity.
        if {$state ne "ready" && !$held} return
        dict set Moving $type 1
        if {$state ne "ready" || !($held || ![$client sync was_moved verified $type])} {
            $self MoveDone $type
            return
        }
        jlog debug "OMEMO: $type moves into the sync store: its old node is read once"
        if {[catch {$client pte_seal want $type}]} {
            $self MoveDone $type
        } elseif {![$client pte_seal settling $type]} {
            # Read this session already, and not moved since the store had
            # no room (MoveDone): the next session's.
            dict unset Moving $type
        }
    }

    # The old node's read failed (a timeout, the stream gone, an error
    # other than item-not-found): nothing moves, nothing is marked, and the
    # node is read again at a later read of the tier, the next session's at
    # the latest (sync-0.md 7.5); the pulls held for it are told.
    method MoveUnread {type} {
        if {![dict exists $Moving $type]} return
        dict unset Moving $type
        jlog inform "OMEMO: the old $type list was not read; moved at the next session"
        if {$type eq "omemo-trust"} { $self ReleasePulls }
    }

    # The old node read (or skipped): the list here moved into the store.
    method MoveDone {type} {
        if {![dict exists $Moving $type]} return
        dict unset Moving $type
        if {[catch {$self SyncTier} T]} return
        switch -- $type {
            omemo-chats { $self MoveChats $T }
            omemo-trust {
                $self MoveTrust $T
                $self ReleasePulls
            }
        }
        if {[catch {$client sync mark_moved verified $type} err]} {
            jlog inform "OMEMO: $type not marked moved, tried again next session: $err"
            return
        }
        catch {$client pte_seal retire $type}
        if {$type eq "omemo-trust" && [$self TrustMovedAt] eq ""} {
            $client setting set -key omemo.trust_moved_at -value [tacky::clock microseconds]
        }
        jlog debug "OMEMO: $type moved into the sync store"
    }

    # Whether a session is up or coming up whose read of the decisions our
    # other devices took is not in yet: the tier's read, and on a device not
    # moved yet the old node's (PullNewDevice).
    method TrustSettling {} {
        if {[dict exists $Moving omemo-trust]} { return 1 }
        if {[catch {$client sync tier verified} T] || [$T ready]} { return 0 }
        expr {[$client conn state] in {connecting authenticating binding connected}}
    }

    # -- Synced with our other devices: trust decisions ----------------------
    #
    # What the user decided about a device (trusted after checking it;
    # trusted blind, `blind`, after 1.3.10; untrusted; back to undecided, or
    # to trusted blind from verified, undecided marked blind; or a new key
    # accepted) goes to our other devices through the sync store's verified
    # tier (since 1.4.0; sync.tcl, docs/protocol/sync-0.md section 7.4),
    # one entry per device decided about, bound to the key it was about:
    #   omemo-trust/<jid>/<device>  {"fp":F,"state":S,"blind":true}
    # stamped with the decision's own stamp, `blind` only on an undecided
    # (a verification taken back, the key left trusted blind). Here each is
    # a row of omemo_decision: {jid device} -> {fp F state S ts T done D
    # ?blind 1?}. Per
    # device the newest stamp wins. One from elsewhere is applied only to the
    # same key, and only once this device has itself pinned it (trusted,
    # untrusted, undecided) or seen it claimed (accepted), so a synced entry
    # never pins anything (invariant 3); until then it waits (RetryDecisions).
    # A synced `trusted` ends blind trust for the JID, as a verification here
    # does; a synced `blind` makes the device trusted blind, never touching
    # one verified here (TryDecision). A compromised device moves only by an
    # `accepted` for the key it claims. What another device of ours decided
    # about this one is kept, never applied (no device decides its own
    # trust). The tier is read only from this device or one of ours the user
    # verified, so a device the server added cannot decide a key.
    # Until 1.3.10 the decisions went as one list on our private node
    # https://ns.another.im/omemo-trust/0 (pte_seal.tcl, below), merged per
    # device; that node is read once per device to move its list into the
    # store (MoveStart) and never written again.
    variable Decisions {}
    variable DecisionsLoaded 0
    # jid -> Decisions' keys about that JID -> 1, in Decisions' order: a
    # list's arrival judges or retries its JID's decisions without walking
    # every decision ever synced (CompactDecisions, RetryDecisions). Written
    # wherever Decisions is (LoadDecisions, PutDecision, DropDecisions).
    variable DecisionsOf {}
    # NoteSignal's rows, read at the first use.
    variable SignalsSeen {}
    variable SignalsLoaded 0
    variable SignalsSince 0
    # {jid dev} -> 1: waiting decisions to try again at idle.
    variable DecisionRetry {}
    variable DecisionRetryToken ""
    # {jid dev} -> the stamp of the decision a compaction dropped: an entry
    # no newer from the node does not bring it back.
    variable DecisionStones {}

    method LoadDecisions {} {
        if {$DecisionsLoaded} return
        set DecisionsLoaded 1
        set Decisions {}
        set DecisionsOf {}
        if {[catch {$store module_prefix $accountId $::xmpp::client::omemo::DECISION_MODULE ""} rows]} return
        set DecisionStones {}
        # A stamp more than the sync store's bound past now (GC_SKEW_US,
        # sync TooFar), kept before 1.4.0 bounded the store's clock, is
        # healed by the decision's direction, so in doubt a refusal stands:
        # one granting trust (trusted, blind, accepted) is stamped 1, which
        # any real decision since outranks; one refusing it (untrusted,
        # undecided) and a stone are stamped now. A decision stamped ahead
        # of now counts as taken now at the latest (`at`, AtmInOrder).
        # Saved so.
        set now [tacky::clock microseconds]
        set most [expr {$now + $::tacky_sync::GC_SKEW_US}]
        set healed {}
        foreach {key value} $rows {
            set d [encoding convertfrom utf-8 $value]
            if {[llength $key] == 3 && [lindex $key 0] eq "gone"} {
                if {[string is entier -strict $d]} {
                    if {$d > $most} {
                        set d $now
                        lappend healed $key $d
                    }
                    dict set DecisionStones [lrange $key 1 2] $d
                }
                continue
            }
            if {[catch {dict get $d ts} ts] || [llength $key] != 2} continue
            if {[string is entier -strict $ts] && $ts > $most} {
                if {[dict getdef $d state ""] in {trusted blind accepted}} {
                    set d [dict replace $d ts 1 at 1]
                    lappend LowerTrust $key
                } else {
                    set d [dict replace $d ts $now at $now]
                }
                lappend healed $key $d
            } elseif {[string is entier -strict $ts] && $ts > $now && ![dict exists $d at]} {
                dict set d at $now
                lappend healed $key $d
            }
            dict set Decisions $key $d
            dict set DecisionsOf [lindex $key 0] $key 1
        }
        foreach {key d} $healed {
            catch {$self PutText $::xmpp::client::omemo::DECISION_MODULE $key $d}
        }
        $self LowerTrustEntries
    }

    # The store's entries of granting decisions healed to stamp 1
    # (LoadDecisions): lowered there too, so the store's own heal (which
    # stamps this device's entries now) does not make them outrank a
    # refusal another device made since. Kept until the tier answers.
    variable LowerTrust {}
    method LowerTrustEntries {} {
        if {![llength $LowerTrust] || [catch {$client sync tier verified} T]} return
        foreach k $LowerTrust { catch {$T own_lower [TrustKey {*}$k] 1} }
        set LowerTrust {}
    }

    # A decision kept carries `at`, when it was taken here (this device's
    # clock, microseconds): its stamp, or now when the stamp is later (a
    # clock ahead made it). Never synced; AtmInOrder orders trust messages
    # by it.
    method PutDecision {jid dev d} {
        set k [list $jid $dev]
        set old [dict getdef $Decisions $k {}]
        if {![dict exists $d at] || $old eq "" || [dict get $old ts] != [dict get $d ts]} {
            set now [tacky::clock microseconds]
            set ts [dict get $d ts]
            dict set d at [expr {$ts > $now ? $now : $ts}]
        }
        dict set Decisions $k $d
        dict set DecisionsOf $jid $k 1
        catch {$self PutText $::xmpp::client::omemo::DECISION_MODULE $k $d}
        if {[dict exists $DecisionStones $k]} {
            dict unset DecisionStones $k
            catch {$self DeleteRows $::xmpp::client::omemo::DECISION_MODULE [list [list gone $jid $dev]]}
        }
    }

    # What a row shows the user: verified (trusted, not blind), blind
    # (trusted blind: "Accepted"), or its trust state.
    proc TrustLevel {row} {
        set t [dict get $row trust]
        if {$t ne "trusted"} { return $t }
        expr {[dict getdef $row blind 0] ? "blind" : "verified"}
    }

    # Whether the decision kept about $jid's device $dev is a verification
    # of the key it holds now.
    method DecidedTrusted {jid dev} {
        set fp [dict getdef [$self Row $jid $dev] key ""]
        if {$fp eq ""} { return 0 }
        $self LoadDecisions
        set kept [dict getdef $Decisions [list $jid $dev] {}]
        expr {$kept ne "" && [dict get $kept fp] eq $fp && [dict get $kept state] eq "trusted"}
    }

    # Whether the decision kept about $jid's device $dev is a verification
    # of the key it holds now taken back, the key left trusted blind
    # (undecided marked blind).
    method DecidedTakeBack {jid dev} {
        set fp [dict getdef [$self Row $jid $dev] key ""]
        if {$fp eq ""} { return 0 }
        $self LoadDecisions
        set kept [dict getdef $Decisions [list $jid $dev] {}]
        expr {$kept ne "" && [dict get $kept fp] eq $fp && [dict get $kept state] eq "undecided"
            && [dict getdef $kept blind 0]}
    }

    # The user decided $state about $jid's device $dev here: kept, in force,
    # and published. The same decision as the one kept goes up again when
    # the device's row moved ($moved): something changed it since without a
    # decision, and the other devices may hold what the row no longer says.
    # $blind 1 with undecided: a verification taken back while the key
    # stays trusted blind (TakeBackBlind).
    method RecordDecision {jid dev state {moved 0} {blind 0}} {
        if {$Keys eq "" || ($jid eq $accountJid && $dev == $Device)} return
        set fp [dict getdef [$self Row $jid $dev] key ""]
        if {$fp eq ""} return
        $self LoadDecisions
        set kept [dict getdef $Decisions [list $jid $dev] {}]
        if {!$moved && $kept ne "" && [dict get $kept fp] eq $fp && [dict get $kept state] eq $state
                && [dict getdef $kept blind 0] == $blind && [dict get $kept done]} return
        # The store's next tick (past the clock and every stamp it has seen,
        # so past what another device decided before this one saw it), the
        # last decision about the device and 1.3.10's last list (TrustSyncTs).
        set ts [tacky::clock microseconds]
        catch { set ts [[$self SyncTier] Tick] }
        # Each floor at most as far past now as the store's clock follows
        # (half GC_SKEW_US, sync Saw): a stamp kept from a clock further
        # ahead does not carry this decision there, and the entry takes
        # the decision's own stamp.
        set most [expr {[tacky::clock microseconds] + $::tacky_sync::GC_SKEW_US / 2}]
        set floors [list [dict getdef $kept ts 0] [$self TrustSyncTs]]
        foreach floor $floors {
            if {$floor > $most} { set floor $most }
            if {$ts <= $floor} { set ts [expr {$floor + 1}] }
        }
        set d [dict create fp $fp state $state ts $ts done 1]
        if {$blind} { dict set d blind 1 }
        # The same decision again for a row that moved: the store keeps a
        # value it holds at its old stamp, so the entry goes through a
        # tombstone to come back newer, and the other devices apply it again.
        if {$moved} {
            catch {
                set T [$self SyncTier]
                set cur [$T own_get [TrustKey $jid $dev]]
                if {$cur ne "" && ![dict get $cur del] && [dict get $cur value] eq [TrustJson $d]} {
                    $T own_delete [TrustKey $jid $dev] $ts
                    dict set d ts [incr ts]
                }
            }
        }
        $self PutDecision $jid $dev $d
        $self SyncDecision $jid $dev $d
    }

    proc TrustKey {jid dev} { return omemo-trust/$jid/$dev }

    # A decision's entry value: {"fp":F,"state":S} and "blind":true on a
    # verification taken back.
    proc TrustJson {d} {
        set m [list fp [::tacky::core::json::string [dict get $d fp]] \
            state [::tacky::core::json::string [dict get $d state]]]
        if {[dict getdef $d blind 0]} { lappend m blind true }
        ::tacky::core::json::object {*}$m
    }

    # A decision taken here into the store at its stamp; one the store
    # cannot take stays in force here, and is said.
    method SyncDecision {jid dev d} {
        if {[catch {[$self SyncTier] own_set [TrustKey $jid $dev] [TrustJson $d] [dict get $d ts]} err]} {
            jlog inform "OMEMO: the trust decision about $jid/$dev stays on this device, not synced: $err"
        }
    }

    # The store's watcher: another device's decision taken here by the
    # rules below (TakeDecision), its tombstone (a compaction there) drops
    # an older accepted key here too. An entry whose key, fingerprint or
    # state is none of ours is left out; this device's own writes are what
    # it holds already.
    method TrustEntryChanged {key entry remote} {
        if {!$remote || $Keys eq ""} return
        if {![regexp {^omemo-trust/(.+)/([^/]+)$} $key -> jid dev]} return
        if {[catch {jid norm $jid} bare] || $bare ne $jid || [jid bare $jid] ne $jid} return
        if {![::xmpp::client::omemo::isDeviceId $dev]} return
        set ts [dict get $entry ts]
        $self LoadDecisions
        if {[dict get $entry del]} {
            $self DecisionGone $jid $dev $ts
            return
        }
        if {[catch {::tacky::core::json::parse [dict get $entry value]} v] || [catch {dict size $v}]} return
        set fp [dict getdef $v fp ""]
        set state [dict getdef $v state ""]
        if {![::xmpp::client::omemo::isFingerprint $fp]
                || $state ni $::xmpp::client::omemo::TRUST_STATES} return
        set e [dict create jid $jid device $dev fingerprint $fp state $state ts $ts]
        # `blind` marks a take-back of a verification alone; elsewhere it is
        # left out and the entry read as its state.
        if {$state eq "undecided" && [dict getdef $v blind ""] eq "true"} { dict set e blind 1 }
        $self TakeDecision $e
    }

    # Another device dropped its decision about $jid/$dev (its tombstone
    # stamped $ts): an older accepted key goes here too, leaving its stone;
    # a decision by hand stays (only an accepted key is ever compacted).
    method DecisionGone {jid dev ts} {
        set k [list $jid $dev]
        if {![dict exists $Decisions $k]} return
        set kept [dict get $Decisions $k]
        if {[dict get $kept ts] >= $ts || [dict get $kept state] in {trusted blind untrusted undecided}} return
        $self DropDecisions [list $k] 0
    }

    # Every decision kept, in force or waiting, {jid J device D fingerprint F
    # state S ts T ?blind 1?}: what goes to the node.
    method decisionsSnapshot {} {
        if {$Keys eq ""} { return {} }
        $self LoadDecisions
        set out {}
        foreach k [lsort [dict keys $Decisions]] {
            lassign $k jid dev
            set d [dict get $Decisions $k]
            set e [dict create jid $jid device $dev fingerprint [dict get $d fp] \
                state [dict get $d state] ts [dict get $d ts]]
            if {[dict getdef $d blind 0]} { dict set e blind 1 }
            lappend out $e
        }
        return $out
    }

    # Decisions from another device of ours (checked by the tier or, for
    # 1.3.10's list, by pte_seal): each newer than the one kept for its
    # device replaces it and is tried here, one about this device kept as
    # done and never tried.
    method applyRemoteDecisions {entries} {
        if {$Keys eq ""} { return 0 }
        $self LoadDecisions
        foreach e $entries { $self TakeDecision $e }
        return 0
    }

    # One decision {jid J device D fingerprint F state S ts T ?blind 1?}
    # from another device of ours.
    method TakeDecision {e} {
        set jid [dict get $e jid]
        set dev [dict get $e device]
        set k [list $jid $dev]
        if {[dict exists $Decisions $k] && [dict get $Decisions $k ts] >= [dict get $e ts]} return
        # Dropped here (a stone no older), or one that would be: not taken
        # back in.
        set d [dict create fp [dict get $e fingerprint] state [dict get $e state] \
            ts [dict get $e ts] done 0]
        if {[dict getdef $e blind 0]} { dict set d blind 1 }
        if {(![dict exists $Decisions $k] && [dict exists $DecisionStones $k]
                && [dict get $DecisionStones $k] >= [dict get $e ts])
                || [$self DecisionDroppable $jid $dev $d]} {
            return
        }
        set own [expr {$jid eq $accountJid && $dev == $Device}]
        $self PutDecision $jid $dev [dict replace $d done $own]
        if {!$own} { $self TryDecision $jid $dev 1 }
    }

    # 1.3.10's list as it went to the node, every decision each time:
    #   <decisions xmlns='https://ns.another.im/omemo-trust/0'>
    #     <device jid='J' id='D' fp='F' state='S' ts='T' ?blind='1'?/>...
    #   </decisions>
    # a <device/> per device decided about: its bare JID and device id, F
    # the fingerprint of the key the decision is about (as trust_list's), S
    # trusted (the user checked the key; never a blind trust), blind (the
    # user trusted the key without checking it; after 1.3.10), untrusted,
    # undecided (a decision taken back; blind='1' when the key stays trusted
    # blind, the verification alone taken back: TakeBackBlind) or accepted
    # (F accepted as the device's new key), T when, in microseconds. Merged per device, the
    # newest stamp winning, so a list no newer than the last applied or
    # published (omemo.trust_sync_ts) is not read. Since 1.4.0 it is read
    # once, to move it into the store (MoveTrust), and never written.

    # -- What the list keeps -------------------------------------------------
    #
    # Each decision is kept on every device, so the list would only grow,
    # mostly with devices long gone from their owners' lists, contacts no
    # longer in the roster, or our own pruned ones. A decision the user
    # made by hand -- trusted (verified), blind, untrusted, or
    # undecided (a verification taken back) -- is kept for good; an
    # accepted key only while its device is on one of its owner's lists.
    # The take-back stays because it outranks what another device of ours
    # may still hold: one offline across the compaction keeps the older
    # `trusted`, finds it missing from the node and puts it back up, and a
    # new verified-signer device adopts it -- the device's old key, which a
    # server could re-list, trusted again;
    # the stone against that return is this device's alone. Judged when the owner's lists are all known
    # this connection and one of them changed (ApplyDevicelist; the first
    # answer of a connection counts as a change), and once at the upgrade
    # (CompactDecisionsOnce) for those of JIDs that are no peer at all.
    # What is dropped leaves a stone ({gone J D} -> the dropped stamp), so
    # 1.3.10's list or another device's entry that still carries it does
    # not bring it back unless newer; and its entry in the store becomes a
    # tombstone just past it, which drops it on our other devices too
    # (DecisionGone) unless they hold a newer decision.

    # Whether the decision $d about $jid's device $dev may go.
    method DecisionDroppable {jid dev d} {
        if {[dict get $d state] in {trusted blind untrusted undecided}} { return 0 }
        if {$jid eq $accountJid && $dev == $Device} { return 0 }
        foreach p $::xmpp::client::omemo::PROFILES {
            if {![dict exists $Lists [list $jid $p]]} { return 0 }
        }
        expr {![llength [$self ListedProfiles $jid $dev]]}
    }

    # $jid's decisions that may go, gone.
    method CompactDecisions {jid} {
        if {$Keys eq ""} return
        $self LoadDecisions
        set gone {}
        foreach k [dict keys [dict getdef $DecisionsOf $jid {}]] {
            lassign $k j v
            if {[$self DecisionDroppable $j $v [dict get $Decisions $k]]} { lappend gone $k }
        }
        $self DropDecisions $gone
    }

    # Once, at the first connect of a version that compacts (the mark
    # omemo.trust_compacted, when it ran): what may go of the decisions
    # about JIDs that are no peer at all -- not our own, no roster contact
    # we share presence with, no transport's user, no member of a room we
    # know -- since their lists are never read again to judge them by. Put
    # off while the stored roster is empty (a fresh install, whose roster
    # has not come yet).
    method CompactDecisionsOnce {} {
        if {$Keys eq "" || [$self Setting omemo.trust_compacted] ne ""} return
        if {[catch {$client roster get} items] || ![llength $items]} return
        $self LoadDecisions
        set gone {}
        dict for {k d} $Decisions {
            lassign $k j v
            if {[dict get $d state] in {trusted blind untrusted undecided} || $j eq $accountJid} continue
            if {[$self DecisionPeer $j]} continue
            lappend gone $k
        }
        $client setting set -key omemo.trust_compacted -value [tacky::clock microseconds]
        $self DropDecisions $gone
    }

    method DecisionPeer {jid} {
        if {![catch {$client roster subscription -jid $jid} sub] && $sub in {to from both}} { return 1 }
        if {![catch {$client roster transportUser $jid} tu] && $tu eq "1"} { return 1 }
        $self RoomPeer $jid
    }

    # The decisions $keys gone here, each leaving its stone and, with
    # $synced 1 (a drop of this device's), a tombstone in the store; the
    # count.
    method DropDecisions {keys {synced 1}} {
        if {![llength $keys]} { return 0 }
        set stones {}
        foreach k $keys {
            set ts [dict get $Decisions $k ts]
            if {$synced} {
                catch {[$self SyncTier] own_delete [TrustKey {*}$k] [expr {$ts + 1}]}
            }
            dict unset Decisions $k
            set j [lindex $k 0]
            if {[dict exists $DecisionsOf $j $k]} {
                dict unset DecisionsOf $j $k
                if {![dict size [dict get $DecisionsOf $j]]} { dict unset DecisionsOf $j }
            }
            dict unset DecisionRetry $k
            dict set DecisionStones $k $ts
            lappend stones [list gone {*}$k] $ts
        }
        catch {
            $self DeleteRows $::xmpp::client::omemo::DECISION_MODULE $keys
            $store commit [lmap {key ts} $stones {
                ::tacky::core::storage::op_module_put_text $accountId \
                    $::xmpp::client::omemo::DECISION_MODULE $key $ts
            }]
        }
        jlog debug "OMEMO trust list: [llength $keys] decision(s) about devices no longer listed dropped,\
            [dict size $Decisions] kept"
        return [llength $keys]
    }

    # The newest stamp of 1.3.10's list this device applied or published.
    method TrustSyncTs {} { $self StampSetting omemo.trust_sync_ts }

    # A newer list from the node: entries {jid J device D fingerprint F
    # state S ts T}, one whose jid is no bare JID, whose id is no device id,
    # whose fp is no hex key, whose state is none of ours or whose ts is no
    # positive integer left out, of two for one device the newer; merged
    # here (applyRemoteDecisions); an error for XML that is no such list.
    # 1.3.10's list, read once (MoveStart).
    method ApplyDecisionsItem {ts xml from} {
        set ns $::xmpp::client::omemo::NS_TRUST
        if {[catch {::tacky::core::xml::parse $xml} node]
                || [dict get $node tag] ne "decisions" || [dict get $node ns] ne $ns} {
            error "not a list of $ns"
        }
        set out {}
        xsearch $node device -script d {
            set jid [xsearch $d -get @jid]
            set dev [xsearch $d -get @id]
            set fp [xsearch $d -get @fp]
            set state [xsearch $d -get @state]
            set t [xsearch $d -get @ts]
            if {[catch {jid norm $jid} bare] || $bare ne $jid || [jid bare $jid] ne $jid} continue
            if {![::xmpp::client::omemo::isDeviceId $dev]} continue
            if {![::xmpp::client::omemo::isFingerprint $fp]
                    || $state ni $::xmpp::client::omemo::TRUST_STATES} continue
            if {![string is entier -strict $t] || $t <= 0} continue
            set k [list $jid $dev]
            if {[dict exists $out $k] && [dict get $out $k ts] >= $t} continue
            dict set out $k [dict create jid $jid device $dev fingerprint $fp state $state ts $t]
            # blind='1' marks a take-back of a verification alone; elsewhere
            # it is left out and the entry read as its state.
            if {$state eq "undecided" && [xsearch $d -get @blind] eq "1"} {
                dict set out $k blind 1
            }
        }
        $client setting set -key omemo.trust_sync_ts -value $ts
        $self applyRemoteDecisions [dict values $out]
    }

    # The waiting decisions about $jid ($dev, or all of the JID's), tried
    # again at idle, after the message that made a row or changed a key.
    method RetryDecisions {jid {dev ""}} {
        $self LoadDecisions
        foreach k [dict keys [dict getdef $DecisionsOf $jid {}]] {
            if {[dict get $Decisions $k done]} continue
            lassign $k j v
            if {$dev ne "" && $v != $dev} continue
            dict set DecisionRetry $k 1
        }
        if {[dict size $DecisionRetry] && $DecisionRetryToken eq ""} {
            set DecisionRetryToken [tacky::clock after idle [mymethod RunDecisionRetry]]
        }
    }

    method RunDecisionRetry {} {
        set DecisionRetryToken ""
        set due $DecisionRetry
        set DecisionRetry {}
        dict for {k _} $due { $self TryDecision {*}$k }
    }

    # Whether the decision $d from elsewhere, applied to $row, takes a
    # verification back and leaves the key trusted blind: an `undecided`
    # marked blind (the user moved a verified key to "Accepted" there) on a
    # row trusted here. On a row not trusted here it is a plain take-back:
    # never trusted from it, not even blind.
    proc TakeBackBlind {d row} {
        expr {[dict get $d state] eq "undecided" && [dict getdef $d blind 0]
            && [dict get $row trust] eq "trusted"}
    }

    # A decision from elsewhere, put in force when its key is the one this
    # device holds for the device; left waiting otherwise. $arrived: it
    # just came in (TakeDecision), rather than waited for a key: a
    # verification from before the move then leaves the JID's devices in
    # use trusted blind (KeepBlindTrusted).
    method TryDecision {jid dev {arrived 0}} {
        set k [list $jid $dev]
        set d [dict getdef $Decisions $k {}]
        if {$d eq "" || [dict get $d done] || $Keys eq ""} return
        set row [$self Row $jid $dev]
        if {$row eq "" || [dict get $row trust] eq "compromised" && [dict get $d state] ne "accepted"} return
        set fp [dict get $d fp]
        set state [dict get $d state]
        if {$state eq "accepted"} {
            if {[dict get $row key] eq $fp} {
                # Accepted here already, or taken under blind trust.
            } elseif {[dict getdef $row new_key ""] eq $fp} {
                jlog inform "OMEMO $jid/$dev: a new key accepted on another device of ours, accepted here"
                $self AcceptKey $jid $dev $fp
            } else {
                return
            }
        } else {
            if {[dict get $row key] ne $fp} return
            set before [dict get $row trust]
            set said ""
            if {$state eq "blind" && $jid eq $accountJid} {
                # A device of our own is trusted only through a comparison
                # (since 1.4.0): a blind trust of one, which a device of
                # 1.3.10 or round one of 1.4.0 could still write, is not
                # applied; it is kept and carried on like any decision.
                jlog inform "OMEMO $jid/$dev: trusted blind on another device of ours, not applied:\
                    our own devices are trusted only by comparing keys"
                $self PutDecision $jid $dev [dict replace $d done 1]
                return
            } elseif {$state eq "blind"} {
                # Trusted blind there: trusted, not verified, here too. One
                # trusted here already stays as it is: a blind trust never
                # takes a verification back (only an undecided marked blind
                # does), and a key verified here stays verified.
                set state trusted
                set new $row
                if {$before ne "trusted"} { set new [dict replace $row trust trusted blind 1] }
                set changed [expr {$new ne $row}]
                set noted blind
                set said "trusted blind"
            } elseif {[TakeBackBlind $d $row]} {
                set state trusted
                set new [dict replace $row blind 1]
                set changed [expr {$new ne $row || [$self Verified $jid $dev $fp]}]
                set noted blind
                set said "no longer verified"
            } else {
                set new [dict remove [dict replace $row trust $state] blind kept]
                set changed [expr {$new ne $row || ($state eq "trusted" && ![$self Verified $jid $dev $fp])}]
                set noted $state
            }
            if {$changed} {
                if {$arrived && $noted eq "trusted" && [$self LegacyTrust $d]} {
                    $self KeepBlindTrusted $jid $dev
                }
                $self PutRow $jid $dev $new
                $self NoteVerified $jid $dev $noted
                jlog inform "OMEMO $jid/$dev: [expr {$said ne "" ? $said : $state}]\
                    on another device of ours, here too"
                if {$before ne $state} {
                    $client emit omemo <TrustChanged> -jid $jid -device $dev -state $state
                }
                $self EmitTrustList $jid
            }
        }
        $self PutDecision $jid $dev [dict replace $d done 1]
    }

    # set_mode -jid J -mode auto|legacy|modern, mode -jid J: which profiles a
    # chat's messages go out under:
    #   auto    both, each device under the best it speaks, the default
    #   legacy  OMEMO 0.3 alone: a device on the :2 list alone is not reached
    #   modern  OMEMO 2 alone: a device on a 0.3 list alone is not reached (a
    #           peer or member with nothing else fails the send)
    # Kept per chat (omemo.mode.<jid>, a room under its bare JID). Reading is
    # never limited by it.
    tackymethod set_mode {args} {
        set mode [dict get $args -mode]
        if {![dict exists $::xmpp::client::omemo::MODES $mode]} {
            return -code error -errorcode {OMEMO BAD_ARGS} \
                "-mode must be legacy, modern or auto, not \"$mode\""
        }
        set key [$self ModeKey [dict get $args -jid]]
        $client setting set -key omemo.mode.$key \
            -value [expr {$mode eq "auto" ? "" : $mode}]
        $self RefreshChatState $key
        $self ChatChoiceChanged $key
        return ""
    }
    tackymethod mode {args} {
        return [$self ModeOf [dict get $args -jid]]
    }

    # The chat a mode is kept for: a room's bare JID, else the bare JID.
    method ModeKey {jid} {
        if {[string match {*\?join} $jid]} { return [roomOf $jid] }
        if {[catch {jid norm [jid bare $jid]} bare]} { return $jid }
        return $bare
    }

    method ModeOf {jid} {
        set v [$self Setting omemo.mode.[$self ModeKey $jid]]
        if {![dict exists $::xmpp::client::omemo::MODES $v]} { return auto }
        return $v
    }

    # The profiles a message to $jid may go out under, best first.
    method ModeProfiles {jid} {
        dict get $::xmpp::client::omemo::MODES [$self ModeOf $jid]
    }

    # -- XEP-0450 Automatic Trust Management over XEP-0434 trust messages -----
    #
    # Spoken per account and on by default since 1.4.0-rc2 (set_auto_trust;
    # the omemo_atm module's `enabled` row). Keys are OMEMO 2's: a device's
    # Ed25519 identity as its :2 bundle published it (the row's key_v2, our
    # own from the ratchet), so a device known under 0.3 alone takes no part.
    # A key is authenticated when the user verified its device (trusted, not
    # blind: Verified) or an authenticated trust message said so; our own
    # device always is.
    #
    # Sending (AtmDecided, on every trust the user sets by hand, a scanned
    # Trust Message URI's included, never a blind trust): a trust message
    # (tm.tcl, usage urn:xmpp:atm:1, encryption urn:xmpp:omemo:2) in an
    # OMEMO 2 SCE envelope keyed for the recipient's and our own devices
    # whose keys are authenticated alone (AtmEncrypt), a <store/> hint and
    # no body. Authenticating a contact's key
    # tells our own devices that key, and the contact our own authenticated
    # keys; authenticating one of our devices tells our devices every key we
    # have authenticated and distrusted, and each contact with a device we
    # authenticated that device's key (§4.2.1.1); a distrust
    # goes to our own devices, and one of an own device's key to those
    # contacts as well (§4.3.1, since 1.4.0-rc2).
    # A send whose keys are not fetched yet is tried again (ATM_RETRY_MS, at
    # most ATM_TRIES times).
    #
    # Receiving (AtmReceived, from DispatchDecrypt: a live 1:1 OMEMO 2
    # message whose envelope holds a <trust-message/>, exactly one: one with
    # more is refused whole; one with no body ends there): ignored with auto trust off, or when not ATM's or not OMEMO 2's;
    # from a device whose key is not authenticated it is kept (postponed, at
    # most ATM_MAX_POSTPONED) and acted on once that key is; from one of our
    # devices every owner counts, from a contact's only that contact's own
    # keys (§5.2). A trust makes the device trusted and verified, a distrust
    # untrusted (a compromised device stays so; our own device is never
    # touched); a key no device holds yet is kept (bykey, at most
    # ATM_MAX_BYKEY) and applied when a device with it first comes
    # (NewRowMade). A trust message older than what was decided about the
    # key since -- by the user, here or on another device of ours, or by a
    # newer trust message -- is not applied (AtmInOrder, by the envelope's
    # <time/>, which ours write to the millisecond). Each JID whose devices
    # changed is told as <TrustSynced>
    # beside <TrustChanged> and <TrustList>. A trust message we send goes to
    # the peer's authenticated devices alone (AtmEncrypt), never to a
    # blind-trusted one. A trust message the archive kept (sent
    # while we were away: by our own other devices, by a contact) is read by
    # the catch-up (decryptForwarded) with the same rules, its time its
    # envelope's or the archive's stamp (AtmWhenArchived); each stanza is
    # applied once, live, carbon or archived (AtmOnce).
    #
    # trust_uri and apply_trust_uri are XEP-0434 §8's Trust Message URI for a
    # QR code: the keys of a JID we have authenticated (ours, this device's
    # first, for our own) and distrusted, and the user's scan of one applied
    # as their own decisions (trust, with what that sends).

    variable AtmTimers {}

    method AtmText {key} {
        if {[catch {$self Text $::xmpp::client::omemo::ATM_MODULE $key} v]} { return "" }
        return $v
    }
    method AtmPut {key value} {
        catch {$self PutText $::xmpp::client::omemo::ATM_MODULE $key $value}
    }

    # On unless the user turned it off (since 1.4.0-rc2): an account whose
    # store has no `enabled` row -- a new one, or one that never touched the
    # switch -- is on; only the row set_auto_trust wrote as 0 keeps it off.
    method AtmEnabled {} { expr {[$self AtmText enabled] ne "0"} }

    method AtmOn {} { expr {$Keys ne "" && [$self AtmEnabled]} }

    tackymethod set_auto_trust {args} {
        set on [string is true -strict [dict get $args -enabled]]
        $self AtmPut enabled [expr {$on ? 1 : 0}]
        $self AtmAdvertise
        if {$on} { $self AtmReplayAll }
        return ""
    }

    # urn:xmpp:tm:1 and urn:xmpp:atm:1 in our disco#info (and
    # so our caps ver) exactly while the account's auto trust is on, so a
    # peer's client can tell we read and send trust messages.
    # $start: the module's own start, where off has nothing to take back.
    method AtmAdvertise {{start 0}} {
        set on [$self AtmEnabled]
        if {!$on && $start} return
        set how [expr {$on ? "addFeature" : "removeFeature"}]
        foreach ns [list $::tacky::tm::NS $::tacky::atm::NS] {
            catch {$client caps $how $ns}
        }
    }

    tackymethod auto_trust {args} {
        $self AtmEnabled
    }

    # A device's OMEMO 2 key, raw (32 bytes), "" when it published none.
    method AtmKey {jid dev} {
        if {$Keys eq ""} { return "" }
        if {$jid eq $accountJid && $dev == $Device} {
            return [tacky::omemo::ratchet store identity $Keys {*}[popt v2]]
        }
        set hex [dict getdef [$self Row $jid $dev] key_v2 ""]
        if {$hex eq "" || [catch {binary decode hex $hex} k]} { return "" }
        return $k
    }

    method AtmAuthenticated {jid dev} {
        if {$jid eq $accountJid && $dev == $Device} { return 1 }
        set row [$self Row $jid $dev]
        if {$row eq "" || [dict get $row trust] ne "trusted" || [dict getdef $row blind 0]} { return 0 }
        return [$self Verified $jid $dev [dict get $row key]]
    }

    # {jid J trust {K ..} distrust {K ..}}: the keys of $jid's devices we
    # authenticated and distrusted, this device's first for our own.
    method AtmOwner {jid} {
        set trust {}
        set distrust {}
        if {$jid eq $accountJid} {
            set k [$self AtmKey $jid $Device]
            if {$k ne ""} { lappend trust $k }
        }
        foreach dev [lsort -integer [dict keys [dict getdef $Devs $jid {}]]] {
            if {$jid eq $accountJid && $dev == $Device} continue
            set k [$self AtmKey $jid $dev]
            if {$k eq ""} continue
            if {[$self AtmAuthenticated $jid $dev]} {
                lappend trust $k
            } elseif {[dict get [$self Row $jid $dev] trust] in {untrusted compromised}} {
                lappend distrust $k
            }
        }
        dict create jid $jid trust $trust distrust $distrust
    }

    proc AtmHasKeys {owner} {
        expr {[llength [dict get $owner trust]] || [llength [dict get $owner distrust]]}
    }

    # The user set $jid/$dev to $state by hand.
    method AtmDecided {jid dev state} {
        if {$state eq "trusted"} { $self AtmReplay $jid $dev }
        if {![$self AtmOn] || $state ni {trusted untrusted}} return
        set k [$self AtmKey $jid $dev]
        if {$k eq ""} return
        set kind [expr {$state eq "trusted" ? "trust" : "distrust"}]
        set owner [dict create jid $jid trust {} distrust {}]
        dict set owner $kind [list $k]
        if {$state eq "trusted" && $jid eq $accountJid} {
            # Our new device learns everything we decided; our others learn it.
            set owners {}
            foreach j [lsort -unique [linsert [dict keys $Devs] 0 $accountJid]] {
                set o [$self AtmOwner $j]
                if {[AtmHasKeys $o]} { lappend owners $o }
                if {[llength $owners] >= $::xmpp::client::omemo::ATM_MAX_OWNERS} break
            }
            $self AtmSend $accountJid $owners
            $self AtmTellContacts $owner
            return
        }
        $self AtmSend $accountJid [list $owner]
        # XEP-0450 §4.3.1 (its Example 6): a refused device of our own is
        # told to the contacts as its authentication is.
        if {$jid eq $accountJid} { $self AtmTellContacts $owner }
        if {$state eq "trusted"} {
            set own [$self AtmOwner $accountJid]
            dict set own distrust {}
            $self AtmSend $jid [list $own]
        }
    }

    # XEP-0450 §4.2.1.1 and §4.3.1 (Examples 3 and 6): each contact with a
    # device whose key we authenticated learns what the user decided about
    # a device of our own ($owner, our JID's), keyed for those devices
    # alone (AtmEncrypt); a contact with none gets nothing. Only on the
    # user's decision, never at a start.
    method AtmTellContacts {owner} {
        foreach j [lsort [dict keys $Devs]] {
            if {$j eq $accountJid} continue
            set any 0
            foreach d [dict keys [dict get $Devs $j]] {
                if {[$self AtmAuthenticated $j $d]} { set any 1; break }
            }
            if {$any} { $self AtmSend $j [list $owner] }
        }
    }

    # encrypt_content for a trust message: keyed for authenticated devices
    # alone (XEP-0450 4: "to each own endpoint with an already authenticated
    # key", "to the endpoint whose key has been authenticated", "to each
    # other endpoint with an already authenticated key"), so a device we did
    # not authenticate -- a planted one among them -- never reads which keys
    # we trust and refuse. Raises {TACKY_OMEMO_TERMINAL ATM} when none is left.
    method AtmEncrypt {to content} {
        set peer [jid bare $to]
        if {"v2" ni [$self ModeProfiles $peer]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL MODE} \
                "$peer is set to OMEMO 0.3 alone, and this is sent under OMEMO 2"
        }
        set r [$self PlanWith $peer v2]
        set keep {}
        foreach t [dict get $r targets] {
            lassign $t jid dev
            if {$jid eq $accountJid && $dev == $Device} continue
            if {[$self AtmAuthenticated $jid $dev]} { lappend keep $t }
        }
        if {![llength $keep]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL ATM} \
                "no authenticated device to send a trust message to"
        }
        dict set r targets $keep
        # Its <time/> to the millisecond: a receiver orders trust messages and
        # its own decisions by it (AtmInOrder).
        set sealed [tacky::omemo::ratchet payload seal [$self SceSeal $content $peer ms] -profile v2]
        return [$self Element $r v2 $sealed]
    }

    # One trust message to $to (a bare JID), sealed under OMEMO 2.
    method AtmSend {to owners {tries 0}} {
        if {![llength $owners]} return
        if {[catch {::tacky::atm::message $owners} tm]} {
            jlog warn "ATM: no trust message for $to: $tm"
            return
        }
        if {[catch {$self AtmEncrypt $to [list $tm]} enc opts]} {
            set ec [dict getdef $opts -errorcode ""]
            if {[lindex $ec 0] eq "TACKY_OMEMO_NOT_READY" && $tries < $::xmpp::client::omemo::ATM_TRIES} {
                set t ""
                set t [tacky::clock after $::xmpp::client::omemo::ATM_RETRY_MS [list catch [list $self AtmResend $to $owners [expr {$tries + 1}]]]]
                lappend AtmTimers $t
                return
            }
            jlog inform "ATM: no trust message to $to: $enc"
            return
        }
        $client write [j message -to $to -type chat {
            j #as-is $enc
            j encryption -ns $::xmpp::client::omemo::NS_EME -namespace [ns v2]
            j store -ns $::xmpp::client::omemo::NS_HINTS
        }]
        jlog debug "ATM: trust message to $to ([llength $owners] key owner(s))"
    }

    method AtmResend {to owners tries} {
        set AtmTimers [lrange $AtmTimers 1 end]
        $self AtmSend $to $owners $tries
    }

    # The <trust-message/> of a :2 envelope's other content, {} for none.
    method AtmFind {content} {
        set tms [lmap c $content {
            if {[dict get $c tag] ne "trust-message" || [dict get $c ns] ne $::tacky::tm::NS} continue
            set c
        }]
        if {![llength $tms]} { return {} }
        # XEP-0434 §4: a message carries exactly one. Two or more are
        # refused all together, none applied.
        if {[llength $tms] > 1} {
            jlog debug "ATM: [llength $tms] trust messages in one envelope, none applied"
            return {}
        }
        if {[catch {::tacky::tm::parse [lindex $tms 0]} parsed]} {
            jlog debug "ATM: a malformed trust message: $parsed"
            return {}
        }
        return $parsed
    }

    # When a trust message was sent, {US EXACT}: its envelope's <time/> (in
    # microseconds; EXACT 1 when the stamp had a fraction, 0 for whole
    # seconds), else its trusted <delay/> (whole seconds), else now. A
    # <time/> more than ATM_AHEAD past now is the sender's word only: it
    # counts as now, so a trust message stamped far ahead (the envelope
    # takes a day, SCE_AHEAD) cannot make every later one about that key
    # read as older (AtmInOrder).
    method AtmWhen {r peerJid stanza} {
        set env [dict getdef $r envelope {}]
        set us [dict getdef $env time_us ""]
        if {[string is wide -strict $us]} {
            set now [tacky::clock microseconds]
            if {$us > $now + $::xmpp::client::omemo::ATM_AHEAD * 1000000} { return [list $now 1] }
            return [list $us [dict getdef $env time_exact 0]]
        }
        set sent [$self SentAt $peerJid $stanza]
        if {$sent > 0} { return [list [expr {$sent * 1000000}] 0] }
        return [list [tacky::clock microseconds] 1]
    }

    # When an archived trust message was sent, as AtmWhen: its envelope's
    # <time/>, else the archive's stamp $ts (microseconds, our server's
    # word), else now.
    method AtmWhenArchived {r ts} {
        set env [dict getdef $r envelope {}]
        set us [dict getdef $env time_us ""]
        set now [tacky::clock microseconds]
        if {[string is wide -strict $us]} {
            if {$us > $now + $::xmpp::client::omemo::ATM_AHEAD * 1000000} { return [list $now 1] }
            return [list $us [dict getdef $env time_exact 0]]
        }
        if {[string is wide -strict $ts] && $ts > 0 && $ts <= $now} { return [list $ts 0] }
        return [list $now 1]
    }

    # 1 the first time the trust message in $stanza is seen, 0 after: live,
    # as a carbon or from the archive (the catch-up's peek and its walk
    # both read the newest page), each copy is known by the keys SignalKeys
    # gives it (our server's stanza-id, else the sender's origin-id and
    # device), kept in the omemo_atm row `seen` (at most ATM_MAX_SEEN). A
    # stanza with no key at all is read each time; the order check
    # (AtmInOrder) still keeps a copy from undoing a newer decision.
    method AtmOnce {stanza peerJid} {
        lassign [$self SignalKeys $stanza $peerJid] keys o
        set keys [concat $keys $o]
        if {![llength $keys]} { return 1 }
        set seen [$self AtmText seen]
        if {[catch {dict size $seen}]} { set seen {} }
        set first 1
        foreach k $keys {
            if {[dict exists $seen $k]} { set first 0 }
        }
        set now [tacky::clock microseconds]
        foreach k $keys {
            dict unset seen $k
            dict set seen $k $now
        }
        while {[dict size $seen] > $::xmpp::client::omemo::ATM_MAX_SEEN} {
            set seen [dict remove $seen [lindex [dict keys $seen] 0]]
        }
        $self AtmPut seen $seen
        return $first
    }

    # Whether a trust message of time $at ({US EXACT}, AtmWhen) saying
    # $state of $jid's key $pin (on device $dev, "" for none yet) is newer
    # than what was decided about that key here: the user's own decision
    # (Decisions, by hand here or synced from another device of ours, about
    # that very key) and the last trust message applied to it (AtmText at).
    # An older one is not applied: our own other device echoing what we
    # decided before (a carbon, a copy held for its sender's key) never
    # undoes what the user decided since. XEP-0450 sets no
    # order; the envelope's <time/> is the sender's clock, to the
    # millisecond from us. A whole-second stamp counts as its second's start
    # for a trust and its end for a distrust, so in doubt a refusal stands.
    method AtmInOrder {jid dev pin state at} {
        lassign $at us exact
        if {![string is wide -strict $us]} { return 1 }
        set floor 0
        if {$dev ne ""} {
            $self LoadDecisions
            set kept [dict getdef $Decisions [list $jid $dev] {}]
            # A blind trust is no floor for a trust: a verification may
            # always follow it.
            # The decision counts from when it was taken here (`at`,
            # PutDecision), never later than now: its stamp may run up to a
            # day ahead (the sync store's clock), and a trust message sent
            # since must still count.
            if {$kept ne "" && [dict get $kept fp] eq $pin
                    && !($state eq "trusted" && [dict get $kept state] eq "blind")} {
                set floor [dict getdef $kept at [dict get $kept ts]]
                set now [tacky::clock microseconds]
                if {$floor > $now} { set floor $now }
            }
        }
        set last [$self AtmText at]
        if {![catch {dict size $last}] && [dict exists $last [list $jid $pin]]} {
            set t [dict get $last [list $jid $pin]]
            if {[string is wide -strict $t] && $t > $floor} { set floor $t }
        }
        if {$state ne "trusted"} {
            incr us [expr {$exact eq "1" ? 999 : 999999}]
        }
        return [expr {$us > $floor}]
    }

    # The time of the trust message applied to $jid's key $pin, kept.
    method AtmNoteAt {jid pin at} {
        set us [lindex $at 0]
        if {![string is wide -strict $us]} return
        set last [$self AtmText at]
        if {[catch {dict size $last}]} { set last {} }
        set k [list $jid $pin]
        if {[dict exists $last $k] && [dict get $last $k] >= $us} return
        dict unset last $k
        dict set last $k $us
        while {[dict size $last] > $::xmpp::client::omemo::ATM_MAX_BYKEY} {
            set last [dict remove $last [lindex [dict keys $last] 0]]
        }
        $self AtmPut at $last
    }

    # A trust message from $from's device $dev (a parsed one), sent at $at
    # (AtmWhen).
    method AtmReceived {from dev parsed {at ""}} {
        if {$at eq ""} { set at [list [tacky::clock microseconds] 1] }
        if {![$self AtmOn] || ![::tacky::atm::is_atm $parsed]} return
        if {[dict get $parsed encryption] ne [ns v2]} return
        set from [jid bare $from]
        if {$from eq $accountJid && $dev == $Device} return
        if {![$self AtmAuthenticated $from $dev]} {
            $self AtmPostpone $from $dev $parsed $at
            return
        }
        $self AtmApply $from $dev $parsed $at
    }

    method AtmApply {from dev parsed {at ""}} {
        set own [expr {$from eq $accountJid}]
        set changed {}
        foreach o [dict get $parsed owners] {
            if {[catch {jid norm [jid bare [dict get $o jid]]} j]} continue
            # §5.2: a contact speaks for its own keys alone.
            if {!$own && $j ne $from} continue
            foreach k [dict get $o trust] { $self AtmKeyDecision $j $k trusted changed $at }
            foreach k [dict get $o distrust] { $self AtmKeyDecision $j $k untrusted changed $at }
        }
        dict for {j devs} $changed {
            $client emit omemo <TrustSynced> -jid $j -device_ids $devs
            $self EmitTrustList $j
        }
    }

    # Key $k of $jid to $state, the device holding it found by its pin; one
    # no device holds yet waits for it (bykey). $changedVar: jid -> devices.
    # $at: when the trust message was sent (AtmWhen), "" for no order.
    method AtmKeyDecision {jid k state changedVar {at ""}} {
        upvar 1 $changedVar changed
        if {[string length $k] != 32 || [catch {pinOf v2 $k} pin]} return
        if {$jid eq $accountJid && $pin eq [$self Fingerprint $accountJid $Device]} return
        set dev ""
        dict for {d row} [dict getdef $Devs $jid {}] {
            if {[dict get $row key] eq $pin} { set dev $d; break }
        }
        if {![$self AtmInOrder $jid $dev $pin $state $at]} {
            jlog inform "ATM: [expr {$dev eq "" ? "a key of $jid" : "$jid/$dev"}]: an older trust\
                message ($state) than what was decided since, not applied"
            return
        }
        if {$dev eq ""} {
            $self AtmByKey $jid $pin [list $state {*}$at]
            return
        }
        set row [$self Row $jid $dev]
        set before [dict get $row trust]
        if {$before eq "compromised"} return
        $self AtmNoteAt $jid $pin $at
        if {$state eq "trusted" && [$self AtmAuthenticated $jid $dev]} return
        if {$state eq "untrusted" && $before eq "untrusted"} return
        set new [dict replace $row trust $state]
        dict unset new blind
        $self PutRow $jid $dev $new
        $self NoteVerified $jid $dev $state
        dict lappend changed $jid $dev
        if {$before ne $state} {
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state $state
        }
        jlog inform "ATM: $jid/$dev $state by a trust message"
        if {$state eq "trusted"} { $self AtmReplay $jid $dev }
    }

    # A device of $jid with pin $pin first came: what a trust message said
    # of its key before.
    method AtmNewRow {jid dev} {
        set by [$self AtmText bykey]
        if {$by eq "" || [catch {dict size $by}]} return
        set pin [dict getdef [$self Row $jid $dev] key ""]
        set k [list $jid $pin]
        if {$pin eq "" || ![dict exists $by $k]} return
        # {STATE ?US EXACT?}: what was said and when (none for an older
        # record, or from a scanned URI).
        set at [lassign [dict get $by $k] state]
        dict unset by $k
        $self AtmPut bykey $by
        # One with no time (a scanned URI's) does not lift a refusal the
        # user made for the device before its key came (issue #90).
        if {$state eq "trusted" && ![llength $at]
                && [dict get [$self Row $jid $dev] trust] eq "untrusted"} return
        set changed {}
        set key [$self AtmKey $jid $dev]
        if {$key eq ""} {
            # Known under 0.3 alone so far: its pin is enough here.
            set row [$self Row $jid $dev]
            if {[dict get $row trust] eq "compromised"} return
            if {![$self AtmInOrder $jid $dev $pin $state $at]} return
            $self AtmNoteAt $jid $pin $at
            $self PutRow $jid $dev [dict remove [dict replace $row trust $state] blind]
            $self NoteVerified $jid $dev $state
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state $state
            dict lappend changed $jid $dev
        } else {
            $self AtmKeyDecision $jid $key $state changed $at
        }
        dict for {j devs} $changed {
            $client emit omemo <TrustSynced> -jid $j -device_ids $devs
            $self EmitTrustList $j
        }
    }

    method AtmPostpone {from dev parsed {at ""}} {
        set kept [$self AtmText postponed]
        if {[catch {llength $kept}]} { set kept {} }
        set xml [::tacky::core::xml::write [::tacky::tm::element [dict get $parsed usage] \
            [dict get $parsed encryption] [dict get $parsed owners]]]
        lappend kept [list $from $dev $xml {*}$at]
        if {[llength $kept] > $::xmpp::client::omemo::ATM_MAX_POSTPONED} {
            set kept [lrange $kept end-[expr {$::xmpp::client::omemo::ATM_MAX_POSTPONED - 1}] end]
        }
        $self AtmPut postponed $kept
        jlog debug "ATM: a trust message from $from/$dev kept until its key is authenticated"
    }

    # $jid/$dev was authenticated: what it said before is acted on now.
    method AtmReplay {jid dev} {
        set kept [$self AtmText postponed]
        if {$kept eq "" || [catch {llength $kept}]} return
        set now {}
        set rest {}
        foreach e $kept {
            lassign $e f d xml
            if {$f eq $jid && $d == $dev} { lappend now [list $xml [lrange $e 3 4]] } else { lappend rest $e }
        }
        if {![llength $now]} return
        $self AtmPut postponed $rest
        if {![$self AtmOn]} return
        foreach e $now {
            lassign $e xml at
            if {[catch {::tacky::tm::parse [::tacky::core::xml::parse $xml]} parsed]} continue
            $self AtmApply $jid $dev $parsed $at
        }
    }

    # Auto trust turned on: what waits from devices authenticated meanwhile.
    method AtmReplayAll {} {
        set kept [$self AtmText postponed]
        if {$kept eq "" || [catch {llength $kept}]} return
        foreach e $kept {
            lassign $e f d
            if {[$self AtmAuthenticated $f $d]} { $self AtmReplay $f $d }
        }
    }

    tackymethod trust_uri {args} {
        if {$Keys eq ""} {
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        set jid [dict getdef $args -jid ""]
        set jid [if {$jid eq ""} {string cat $accountJid} else {jid norm [jid bare $jid]}]
        set owner [$self AtmOwner $jid]
        if {![AtmHasKeys $owner]} {
            return -code error -errorcode {OMEMO NO_DEVICES} \
                "no OMEMO 2 key of $jid is authenticated or distrusted here"
        }
        return [::tacky::tm::uri $owner [ns v2]]
    }

    # A Trust Message URI read, nothing applied: {jid J trust {PIN ..}
    # distrust {PIN ..}}, each key as the pin a device row holds (a key that
    # is no OMEMO 2 identity left out). The errors are apply_trust_uri's.
    # verify scan reads it first, to change nothing when the code does not
    # carry the key of the device it verifies (issue #90).
    method TrustUriPins {uri} {
        if {[catch {::tacky::tm::parse_uri $uri} u]} {
            return -code error -errorcode {OMEMO BAD_URI} "not a trust message URI: $u"
        }
        if {[dict get $u encryption] ne [ns v2]} {
            return -code error -errorcode {OMEMO BAD_URI} \
                "the URI's keys are [dict get $u encryption]'s, and only OMEMO 2's are read"
        }
        set owner [dict get $u owner]
        if {[catch {jid norm [jid bare [dict get $owner jid]]} jid]} {
            return -code error -errorcode {OMEMO BAD_URI} "the URI names no JID"
        }
        set out [dict create jid $jid trust {} distrust {}]
        foreach kind {trust distrust} {
            foreach k [dict get $owner $kind] {
                if {[string length $k] != 32 || [catch {pinOf v2 $k} pin]} continue
                dict lappend out $kind $pin
            }
        }
        return $out
    }

    # What a key no device holds yet is to become when its device comes
    # (AtmNewRow), at most ATM_MAX_BYKEY of them, the oldest dropped.
    method AtmByKey {jid pin value} {
        set by [$self AtmText bykey]
        if {[catch {dict size $by}]} { set by {} }
        dict set by [list $jid $pin] $value
        while {[dict size $by] > $::xmpp::client::omemo::ATM_MAX_BYKEY} {
            set by [dict remove $by [lindex [dict keys $by] 0]]
        }
        $self AtmPut bykey $by
    }

    # The user's own refusal (untrusted, Decline) is not lifted by a URI:
    # its trust lists keys the user did not compare one by one, so a device
    # they declined stays declined until they take that back themselves
    # (issue #90). A distrust still applies.
    tackymethod apply_trust_uri {args} {
        if {$Keys eq ""} {
            return -code error -errorcode {OMEMO NOT_READY} "OMEMO is not ready"
        }
        set u [$self TrustUriPins [dict get $args -uri]]
        set jid [dict get $u jid]
        set out {}
        foreach {kind state} {trust trusted distrust untrusted} {
            foreach pin [dict get $u $kind] {
                set dev ""
                dict for {d row} [dict getdef $Devs $jid {}] {
                    if {[dict get $row key] eq $pin} { set dev $d; break }
                }
                if {$dev eq ""} {
                    # A key not seen yet: applied when its device comes.
                    $self AtmByKey $jid $pin $state
                    continue
                }
                if {$jid eq $accountJid && $dev == $Device} continue
                set row [$self Row $jid $dev]
                set before [dict get $row trust]
                if {$before eq "compromised"} continue
                if {$state eq "trusted" && $before eq "untrusted"} {
                    jlog inform "omemo: $jid/$dev declined here, a trust message URI does not trust it"
                    continue
                }
                if {$state eq "trusted" && [$self AtmAuthenticated $jid $dev]} continue
                if {$state eq "untrusted" && $before eq "untrusted"} continue
                $self SetTrust -jid $jid -device $dev -state $state
                lappend out $dev
            }
        }
        return $out
    }
}
namespace eval ::tacky_omemo { namespace path [list ::xmpp::client::omemo {*}[namespace path]] }
