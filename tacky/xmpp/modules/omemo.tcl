# tacky_omemo - OMEMO (XEP-0384) for one account.
#
# The ratchet is tacky-omemo, reached through `tacky::omemo` (ext/omemo):
# X3DH, the Double Ratchet, XEdDSA/Ed25519 and the payload ciphers of both
# profiles, one command per function and nothing of XMPP (each command
# takes `-profile v2` for OMEMO 2's forms; omemo2-spec.md's Contract A).
# OMEMO 2's payload is a XEP-0420 envelope, tacky::xmpp::sce. Everything
# else is here: device lists and bundles, which device is trusted and which
# a message goes to under which profile, whose key a session is pinned to,
# what is kept on disk, and the stanzas. The shape is the first Tacky's
# module over picomemo.
#
# Both deployed profiles are spoken, both ways, under one identity per
# device: OMEMO 0.3 (`legacy`, eu.siacs.conversations.axolotl --
# Conversations, Gajim) and OMEMO 2 (`v2`, urn:xmpp:omemo:2, XEP-0384 >=
# 0.8 -- Kaidan, Dino). Both device lists and both bundles are published
# (the :2 list carries this device's signed label) and both are read for
# peers and ourselves. A message goes to each device once, under the best
# profile it is listed under that the chat's mode allows (Plan; `mode`:
# auto, legacy, modern): a device on the :2 list gets OMEMO 2, one on a
# legacy list alone 0.3, and a chat with both kinds gets the double
# envelope, the 0.3 element first, each under its own payload key
# (EncryptDual: encrypt_message). A :2 message is read out of its envelope,
# whose <from/> and <to/> must be the conversation's (OpenEnvelope).
#
# Downgrade protection: a device proven to speak :2 (a :2 bundle that
# verified, a :2 message that decrypted -- the row's `proven`, kept for
# good) whose :2 list no longer names it, or names it with no bundle to be
# had and no session, is not written in 0.3 instead under a mode that
# allows OMEMO 2: the send fails closed for it (Downgraded; trust_list's
# `downgrade`). A listing alone proves nothing, since the server writes the
# lists: a device never proven to speak :2 whose :2 bundle cannot be had
# is written in 0.3. Its 0.3 messages are read either way.
#
# Public API (UI-facing tackymethods; all accept -command/-onerror):
#   tacky omemo device_id       -acc $jid                    -> int, 0 until
#                     the identity exists (a new account: see <IdentityReady>)
#   tacky omemo account_jid     -acc $jid                    -> bare jid
#   tacky omemo own_fingerprint -acc $jid                    -> hex or {}
#   tacky omemo device_list      -acc $jid -jid $j            -> list of dev ids
#   tacky omemo trust           -acc $jid -jid $j -device $d -state $s ?-blind 1?
#                     -> -blind 1 with trusted: trusted, not verified
#   tacky omemo accept_identity -acc $jid -jid $j -device $d ?-fingerprint F?
#                     -> accept a changed key, the one shown (F) if given
#   tacky omemo reset_sessions  -acc $jid -jid $j            -> devices re-keyed
#   tacky omemo trust_list      -acc $jid -jid $j            -> list of OmemoTrust
#   tacky omemo blind_trust     -acc $jid                    -> 0|1 (BTBV)
#   tacky omemo set_blind_trust -acc $jid -value 0|1
#   tacky omemo set_enabled     -acc $jid -jid $j -value 0|1 -> per-chat toggle
#   tacky omemo is_enabled      -acc $jid -jid $j            -> 0|1
#   tacky omemo chat_state      -acc $jid -jid $j            -> OmemoChatState
#   tacky omemo room_status     -acc $jid -jid $room         -> OmemoRoomStatus
#   tacky omemo own_devices     -acc $jid                    -> OmemoOwnDevice list (async)
#   tacky omemo wipe_own_device -acc $jid -device D ?-profile legacy|v2|both?
#   tacky omemo wipe_own_devices -acc $jid ?-profile P? ?-include_self 0|1?
#                     -> OmemoWipe (async; see "Our own identities")
#   tacky omemo forget_inactive -acc $jid -jid $jid   -> count
#   tacky omemo device_label / set_device_label / prepare_chat / pull
#   tacky omemo mode / set_mode -jid $j ?-mode legacy|modern|auto? (Plan)
#   tacky omemo auto_trust / set_auto_trust                    reserved
#   (is_enabled, set_enabled and trust_list take a room's bare JID too: see
#   "Group chats" below)
#
# Group chats (XEP-0384 §5.7). A room is eligible when it is members-only
# and non-anonymous: only then does the room tell us every reader's real
# JID, which is what the keys are wrapped for. A message to an eligible room
# with OMEMO on is encrypted to every device of every member (owner, admin
# and member affiliations: `muc members` at the join, then each occupant
# presence and each affiliation change) and to our own devices. It fails
# closed per member, as Conversations does: a member none of whose devices
# can be encrypted to stops the send (omemo <MembersUnreachable>) rather
# than being left out of it. A room message is read with the key of its
# sender's real JID, which comes from the room -- the occupant's presence,
# or for the archive the occupant-id the room vouches for -- and never from
# the nick or anything the occupant wrote.
#
# Internal (callers are tacky_message, tacky_muc, tacky_calls, tacky_jinglefile,
# tacky_chatsync):
#   encrypt_message $chat $text ?$extra? -> the <encrypted/> nodes of a
#                     message, legacy first, or -errorcode TACKY_OMEMO_NOT_READY
#                     / TACKY_OMEMO_TERMINAL
#   encrypt $chat $text              -> one 0.3 <encrypted/> node (a call's)
#   OnMessage, decryptForwarded, decryptRoomMessage, FindEncrypted,
#   IsEnabled, DefaultPlaintext, usable, usableAnnounced, trustOf,
#   decryptElement (a call's sealed DTLS fingerprint), keyTransport and
#   openKeyTransport (JET, under 0.3), encrypt_item / decrypt_item
#   (XEP-0477 under OMEMO 2), retireDevice
#   handle           -> this module once the identity exists, "" before: what
#                     chatsync signs and checks with (sign, verify, trustOf,
#                     blind_trust, trust_list, device_id, account_jid)
#
# Events (tacky listen / observe; noun-named ones are pullable):
#   omemo <TrustList>           -jid $peerJid -trustList L         [pullable]
#   omemo <BlindTrust>          -value 0|1                         [pullable]
#   omemo <Enabled>             -jid $peerJid -value 0|1           [pullable]
#   omemo <ChatState>           -jid $peerJid -state S             [pullable]
#                     (again when its recipients' versions change: a device
#                     list, a trust decision, a member, the mode)
#   omemo <TrustChanged>        -jid $peerJid -device D -state S
#   omemo <FingerprintChanged>  -jid $peerJid -device D -fingerprint H
#   omemo <DecryptFailed>       -jid $peerJid -device D -reason R -text T ?-room R?
#   omemo <RoomStatus>          -jid $room -status S               [pullable]
#   omemo <MembersUnreachable>  -jid $room -members L
#   omemo <IdentityReady>       -device D -fingerprint H
#   omemo <NewDevice>           -jid J -device D -fingerprint H -profiles L -own 0|1
#                                                                  [pullable]
#   omemo <LinkVerified>        -device D -fingerprint H -role shown|scanned
#   omemo <LinkVerifyFailed>    -device D -reason key_mismatch -role shown|scanned
#                     (omemolink.tcl: our own device D verified, or not,
#                     through a QR device link)
#
# Internal bus only ($client bus):
#   omemo:<SessionReady>        -jid $peerJid    a peer became sendable-to
#   omemo:<DevicelistResolved>  -jid $peerJid    a peer's list arrived (or is known empty)
#   omemo:<SelfReady>                            our own lists/bundles settled
#   omemo:<Devicelist>          -jid $peerJid -devices L   raw list delta
#   omemo:<LegacySession>       -chat C -jid J -device D -direction out|in
#                     an OMEMO 0.3 session started with a device of chat C
#                     under mode auto (LegacyStarted): message.tcl's notice
#
# Storage: rows of module `omemo` in the account's store, written as each
# change happens -- a ratchet that moved in memory and not on disk is the
# state a crash must not find, so a message's session goes to disk before
# its plaintext goes on:
#   ratchet                   the ratchet store's bytes: our identity, the
#                             signed pre-key and the one before it (for
#                             SPK_FORGET_SECONDS after a rotation), the
#                             one-time pre-keys (tacky::omemo::ratchet store to_bytes)
#   own                       {device N rotated SECS}: our device id, and when
#                             the signed pre-key was last rotated
#   session/<p>/<jid>/<dev>   one session's bytes, per profile (`legacy` or
#                             `v2`: a device speaking both has one of each;
#                             the session with oneself is the one at our own
#                             JID and device)
#   device/<jid>/<dev>        what we know of a device of someone else's, or
#                             of another of ours: {key K trust T new_key K2
#                             proven P first_seen S last_active S},
#                             K the identity key pinned at first sight (hex
#                             of its 0.3, X25519, encoding whichever profile
#                             brought it: pinOf, so one device has one pin
#                             under both; also its fingerprint), P the
#                             profiles it was proven to speak (and key_v2,
#                             the key's hex as OMEMO 2 gave it, once it has:
#                             a :2 label is checked under it), T undecided,
#                             trusted, untrusted or compromised, K2 the key
#                             the device now claims when it changed ("" when
#                             it did not), until accept_identity pins it
# A backup carries the device/ rows alone (backup.tcl): a restored install
# is a new device that keeps what the user decided about others. Blind trust
# and the per-chat switches are settings (omemo.blind_trust,
# omemo.enabled.<jid>, omemo.mode.<jid>, omemo.device_label); the switches
# and modes are synced with our other devices (omemochatsync.tcl, stamped
# omemo.chats_ts: chatsTs, chatsSnapshot, applyRemoteChats), and so are the
# user's trust decisions, bound to the key they were about (omemotrustsync.tcl,
# rows of omemo_decision: see "Synced with our other devices"). The rows of omemo_own, omemo_muc and omemo_verified
# are described where they are used. Device lists and bundles are not kept:
# they are what the server said this connection.
#
# Security invariants:
#   1. A pinned key is replaced by the user (accept_identity, with the
#      fingerprint they were shown, here or on another device of ours for
#      the same key this device sees claimed: TryDecision), or by blind trust while it still decides
#      for the peer: blind trust on and no device of the peer verified, the
#      device one the user never looked at (undecided, trusted blind, or
#      compromised by an earlier change). Then a changed key is taken, as
#      Conversations takes one, since blind trust would encrypt to the same
#      key under a new device id anyway (AutoAcceptKey). Otherwise a changed
#      key -- in a key exchange from whoever can send from the peer's JID, or
#      in a bundle its server serves -- is recorded beside the pin (new_key,
#      <FingerprintChanged>) and its messages are not read. An undecided
#      device becomes `compromised` until then; a trusted or untrusted one
#      keeps what the user decided, still pinned to its old key (KeyChanged).
#   2. encrypt never falls back to cleartext: it returns an <encrypted/> node
#      or raises. tacky_message surfaces the error as a send failure.
#   3. A key is pinned only once its signature (a bundle) or the ratchet (a
#      message) vouched for it, so a forged first sighting chooses nothing.
#   4. A device id is the sender's to choose: a key exchange makes a device
#      known only when the sender's list names it (or, read before the list,
#      provisionally, until the list comes), and only a listed device is
#      healed (Unwrap, Heal).
#   5. Trust decides what is sent, not what is read (upstream tacky e316811,
#      as Conversations does): a message from an untrusted, compromised or
#      undecided device opens under the key pinned for it and is stored, its
#      row flagged (senderUntrusted: Message.untrusted_sender); what comes
#      under another key than the pin is not read (1). A call or a JET file
#      sealed by an untrusted or compromised device is still refused.
#
# Blind trust follows the server's device list: what is encrypted to under
# it is every undecided device the peer's list names, as the peer's server
# serves the list. A device the server adds, with a bundle of its own, is
# encrypted to until the user verifies a device of that peer (see "The
# account" below).

# A build without the ratchet still loads this module: its methods sit on the
# message path whether or not anything is encrypted (extension_present).
catch {package require tacky::omemo 0.2}
package require tacky::crypto
# XEP-0420's envelope, OMEMO 2's payload (tacky/xmpp/sce.tcl).
catch {package require tacky::xmpp::sce}

# The crypto tacky/ uses beside OMEMO, under the names it has always called:
# random bytes, SHA-256 (XEP-0300, a file's hash) and XEP-0454's AES-GCM,
# whose key and IV travel in an aesgcm:// URL or a JET key transport. A
# 32-byte key is AES-256, a 16-byte one (JET's aes-128-gcm-nopadding)
# AES-128; the IV is 12 bytes, or the 16 older XEP-0454 senders used. The
# tag follows the ciphertext. media_encrypt draws its own key and IV;
# media_encrypt_with seals under the caller's, and a key and IV used twice
# give GCM's authentication away, so a fresh pair per file is the caller's
# duty (keyTransport draws one per transfer).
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
}

namespace eval ::xmpp::client::omemo {
    variable NS_PUBSUB       http://jabber.org/protocol/pubsub
    variable NS_PUBSUB_OWNER http://jabber.org/protocol/pubsub#owner
    variable NS_EME          urn:xmpp:eme:0
    variable NS_HINTS        urn:xmpp:hints
    # The cleartext <body/> beside an OMEMO message's ciphertext (XEP-0384
    # §7, message.tcl BuildMessageStanza): what a client that cannot read
    # OMEMO shows. Never shown here: SynthesisePlain puts the decrypted text,
    # or a placeholder, in its place.
    variable FALLBACK_BODY "I sent you an OMEMO encrypted message but your client doesn't support OMEMO."
    variable NS_DISCO_ITEMS  http://jabber.org/protocol/disco#items
    # The profiles spoken, best first: what every device list, bundle and
    # session is fetched and kept under (see the header).
    variable PROFILES {v2 legacy}
    # XEP-0420's envelope, and the namespace its <body/> names.
    variable NS_SCE    urn:xmpp:sce:1
    variable NS_CLIENT jabber:client
    # The per-chat modes (mode, set_mode) and the profiles each lets a
    # message go out under, best first.
    variable MODES {
        auto   {v2 legacy}
        legacy {legacy}
        modern {v2}
    }
    # What an empty OMEMO 2 message encrypts in place of a payload's key
    # material (XEP-0384: "encrypt 32 zero-bytes"): a heartbeat, a
    # heal, the answer to a key exchange.
    variable V2_EMPTY [binary format x32]
    # The module name of our rows (see the header).
    variable MODULE omemo
    # <DecryptFailed>'s `reason`, a word per way a message fails to open, and
    # the placeholder the chat shows in its place (the event's `text`, and
    # the body of the row). The schema lists the same words.
    variable DECRYPT_FAILED {
        not_for_us {[OMEMO] Message not encrypted for this device}
        crypto     {[OMEMO] Could not decrypt message}
        payload    {[OMEMO] Could not decrypt message}
        malformed  {[OMEMO] Could not read message payload}
        untrusted  {[OMEMO] Sender's identity key changed - possible MITM}
        unlisted   {[OMEMO] Message from a device the sender does not list}
        unknown_sender {[OMEMO] Could not decrypt message: the room did not say who sent it}
        sce        {[OMEMO] Message refused: written for another conversation}
    }
    # The module name of the group-chat rows (RoomMemory).
    variable MUC_MODULE omemo_muc
    # The module name of what we remember of our own devices (IdlePrunedAt).
    variable OWN_MODULE omemo_own
    # The module name of the keys the user trusted themselves (Verified):
    # "jid device" -> the fingerprint they trusted. Blind trust writes none,
    # so a key trusted that way is told apart from one a person vouched for.
    variable VERIFIED_MODULE omemo_verified
    # The module name of the trust decisions synced with our other devices
    # (omemotrustsync.tcl): "jid device" -> {fp F state S ts T done D}.
    variable DECISION_MODULE omemo_decision
    # How often, and how soon, a device of ours that has only just been
    # listed is asked for its bundle again when it is not there yet: a new
    # device publishes its list before its bundle (OwnBundleGone).
    variable NEW_OWN_RECHECK_MS 2000
    variable NEW_OWN_RECHECKS 3
    # The affiliations that read a members-only room.
    variable MEMBER_AFFILIATIONS {owner admin member}

    # Why a MucRoomInfo is no room for OMEMO (tacky_omemo RoomReasons).
    proc roomReasons {info} {
        set out {}
        if {![dict getdef $info members_only 0]} { lappend out not_members_only }
        if {![dict getdef $info non_anonymous 0]} { lappend out anonymous }
        return $out
    }

    # The room JID of a room chat (room@service?join, or the room's bare
    # JID), normalised; "" for anything that is no JID.
    proc roomOf {jid} {
        regsub {\?join$} $jid {} jid
        if {$jid eq "" || ![jid valid $jid]} { return "" }
        return [jid norm [jid bare $jid]]
    }
    # How old the signed pre-key may grow before a connect rotates it. The
    # store keeps the one before, so a peer whose copy of our bundle is up to
    # one rotation old can still start a session; rotating faster than peers
    # refetch would strand them.
    variable SPK_ROTATE_SECONDS [expr {7 * 86400}]
    # How long the signed pre-key before is kept once a rotation has taken
    # it out of the bundle, for the pre-key messages made against the bundle
    # before then to arrive (a sender's client that wrote offline, a server
    # still retrying, a peer whose fetch raced the rotation); then the
    # store forgets it (ForgetPreviousSpk), and its secret and the base keys
    # noted against it are gone. XEP-0384 names no figure; three days cover
    # those delays and cut the old key's life from up to two rotations
    # (14 days) to ten. Forgotten only once the connection has been up for
    # SPK_FORGET_DELAY_MS, so what came in while we were away (the catch-up)
    # is read with it first.
    variable SPK_FORGET_SECONDS [expr {3 * 86400}]
    variable SPK_FORGET_DELAY_MS 300000
    # Give-up deadline for a bundle fetch. encrypt holds a send while a device
    # is being fetched, and `iq request` waits a minute on its own, so a server
    # that swallows the IQ would wedge the chat without this.
    variable BUNDLE_FETCH_TIMEOUT_MS 10000
    # Bundle fetches out at once; the rest wait their turn (FetchBundle). A
    # first connect to an account with a hundred devices asked for every
    # bundle together, the server answered the last of them 14 s later, and
    # the ~250 past the deadline were marked failed: a message sent in that
    # window went out without those devices. The deadline runs from when a
    # fetch is sent, so a queued one does not run out waiting.
    variable MAX_BUNDLE_FETCHES 8
    # Another device of ours whose bundle is gone is asked for again after
    # this long before it is taken off our list (OwnBundleGone): a device
    # that has just listed itself may not have published its bundle yet.
    variable STALE_OWN_RECHECK_MS 60000
    # A peer's device whose bundle the server says is not there is asked for
    # again after this long, doubled at each try, PEER_BUNDLE_RECHECKS
    # times (RecheckPeerBundle): a device that has just listed itself may
    # not have published its bundle yet (a fresh account of any client that
    # publishes its list first, or of this one before 2026-10-02), and taken
    # as failed for the whole connection it ended every send to that peer.
    variable PEER_BUNDLE_RECHECK_MS 2000
    variable PEER_BUNDLE_RECHECKS 3
    # Another device of ours that has been neither heard from (a message of
    # its that decrypted) nor newly seen for this many days is taken off our
    # lists (PruneIdleOwn): a reinstalled app's old device, whose bundle is
    # still on the server, is caught by nothing else.
    variable OWN_IDLE_DAYS 90
    # A device's last_active moves only when it moved by this much: it is a
    # "last used" time and a pruning input, not a message log, and a chat
    # must not rewrite the device's row with every message.
    variable ACTIVE_STEP 3600
    # Minimum interval between heals of one peer device. Kept across
    # reconnects (HealAt), so two confused clients cannot re-key in a loop.
    variable HEAL_WINDOW_MS 60000
    # How many devices may be inside their heal window at once (Heal).
    variable HEAL_MAX 512
    # How many heals in a row may only send an unanswered re-key's key
    # exchange again (Heal) before the next one fetches a bundle and starts
    # over: a peer that can never take that exchange (its pre-key spent on
    # both sides, the peer's answers lost past MAX_SKIP) is not left
    # unreadable for good, and a forger keeps a working session's state
    # waiting at most this many heal windows.
    variable HEAL_RESENDS 3
    # How many devices of one JID a key exchange may make known while that
    # JID's device list is not (Unwrap's provisional devices): the list, once
    # read, forgets those it does not name.
    variable PROVISIONAL_MAX 8

    # Whether there is a real ratchet behind `tacky::omemo`.
    #
    # Two things turn on the answer and they have to agree: whether the
    # client advertises the OMEMO feature, and whether it tries to encrypt.
    # Claiming one without the other is how a client comes to promise
    # something it cannot do -- or to sit on messages it will never send.
    #
    # A proc rather than the expression inlined, so a test can build a client
    # that believes it has no extension without uninstalling one.
    proc extension_present {} {
        return [expr {[package provide tacky::omemo] ni {"" 0.0}}]
    }

    # A device id for a fresh identity: 31 bits, never 0 (XEP-0384's are 1 to
    # 2^31-1). A proc, as extension_present is, so a test can have one drawn
    # that it wants to see refused (EnsureAccount).
    proc drawDeviceId {} {
        while 1 {
            binary scan [tacky::crypto::random 4] Iu n
            set n [expr {$n & 0x7fffffff}]
            if {$n} { return $n }
        }
    }

    # Draws of a device id before a fresh identity gives up on finding one
    # that neither of our published lists holds. With ids from 2^31 a second
    # draw is already a curiosity; the bound is only there so a list naming
    # every id cannot spin the loop.
    variable NEW_DEVICE_DRAWS 32
    # A fresh identity waits for our lists; one whose fetch failed for a
    # passing reason is asked for again after this long, doubled at each
    # try, NEW_DEVICE_RETRIES times. Then, or at once on an answer that will
    # not change (listErrorIsFinal), the identity is made against the lists
    # that did answer: a server that never lets us read our list would
    # otherwise leave the account without OMEMO for good (it had none, and
    # dropped every message). A list the server refused for good is
    # published with this device alone, there being none to merge with; one
    # that only kept failing is not published at all until a fetch of it
    # succeeds (OWN_LIST_RETRY_MAX_MS): what is there may well name our
    # other devices, and a list with this device alone would delist them.
    variable NEW_DEVICE_RETRY_MS 5000
    variable NEW_DEVICE_RETRIES 4
    # A peer's list whose fetch failed for a passing reason (a timeout, the
    # peer's server unreachable, a wait-type error) is not recorded -- taken
    # as empty it ended every send to the peer until a reconnect -- and is
    # asked for again after this long, doubled at each try, LIST_RETRIES
    # times; any send to the peer asks for it again too.
    variable LIST_RETRY_MS 5000
    variable LIST_RETRIES 5
    # Our own list whose fetch failed for a passing reason is asked for
    # again the same way, for as long as the connection lasts, the delay
    # doubling up to this: until it is read this device is on no list under
    # that profile, and a send asks for it again too (PlanWith).
    variable OWN_LIST_RETRY_MAX_MS 300000
    # The error conditions on a device list fetch that are the server's
    # settled answer, not a passing failure: there is no list to be had
    # (item-not-found, a server without PEP), or we may not see it. A
    # wait-type error is passing whatever its condition.
    variable LIST_FINAL_ERRORS {
        item-not-found feature-not-implemented service-unavailable forbidden
        not-allowed not-authorized registration-required subscription-required
        not-acceptable bad-request
    }
    proc listErrorIsFinal {stanza} {
        variable LIST_FINAL_ERRORS
        if {[xsearch $stanza error -get @type] eq "wait"} { return 0 }
        return [expr {[errorCondition $stanza] in $LIST_FINAL_ERRORS}]
    }

    # Each profile's namespace and PEP nodes. Legacy has a bundle node per
    # device; :2 one node whose items are the devices ($dev "" names it).
    proc ns {p} {
        expr {$p eq "v2" ? "urn:xmpp:omemo:2" : "eu.siacs.conversations.axolotl"}
    }
    proc devicesNode {p} {
        expr {$p eq "v2" ? "urn:xmpp:omemo:2:devices" : "eu.siacs.conversations.axolotl.devicelist"}
    }
    proc bundlesNode {p {dev ""}} {
        expr {$p eq "v2" ? "urn:xmpp:omemo:2:bundles" : "eu.siacs.conversations.axolotl.bundles:$dev"}
    }

    # The profile a node's namespace belongs to, or "" for a foreign one.
    proc profileOf {node} {
        switch -- [dict get $node ns] {
            eu.siacs.conversations.axolotl { return legacy }
            urn:xmpp:omemo:2               { return v2 }
        }
        return ""
    }

    # Curve25519 keys travel in OMEMO 0.3 as 33 bytes, a 0x05 type byte then
    # the point; the ratchet takes and gives the 32 raw bytes. A :2 key of 33
    # bytes with the type byte, which some clients publish, is the same point.
    proc raw {key} {
        if {[string length $key] == 33 && [string index $key 0] eq "\x05"} {
            return [string range $key 1 end]
        }
        return $key
    }

    # The ratchet's option for a profile (Contract A of the OMEMO 2 work):
    # nothing for legacy, which every command speaks by default, and
    # `-profile v2` for OMEMO 2.
    proc popt {p} { expr {$p eq "v2" ? {-profile v2} : {}} }

    # A device's identity key as its row pins it: the hex of the legacy
    # (X25519) encoding, whichever profile brought the key, so that a device
    # speaking both has one pin, one fingerprint and one trust ($key raw,
    # in profile $p's encoding: Ed25519 for v2).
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
    # What the two profiles disagree about is element names, attribute names
    # and nesting, which is XMPP: this is the only place in the tree that
    # knows an OMEMO element by name. Values travel base64 in the XML and as
    # bytes everywhere else; keys as the wire has them (33 bytes in 0.3, see
    # raw).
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

    # Every device id an inventory (TakeInventory) names, and $own unless 0.
    proc inventoryDevices {inv own} {
        set out [list]
        foreach p {legacy v2} {
            lappend out {*}[dict get $inv lists $p] {*}[dict get $inv bundles $p]
        }
        if {$own} { lappend out $own }
        lsort -unique -integer $out
    }

    # Long values are wrapped by some publishers, so whitespace goes before a
    # strict decode: anything else in there is malformed, not a line break.
    proc b64out {bytes} { binary encode base64 $bytes }
    proc b64in {text} {
        binary decode base64 -strict [regsub -all {[ \t\r\n]} $text ""]
    }

    # ---- device list ----

    proc deviceListTag {p} { expr {$p eq "v2" ? "devices" : "list"} }

    # Ids out of an already-located <list/> or <devices/>. One unusable id does
    # not condemn the rest: dropping the whole list would make every other
    # device of that peer unreachable. An id listed twice is one device, kept
    # once, so nothing is wrapped for it twice.
    proc deviceListFromNode {node {skippedVar ""} {labelsVar ""}} {
        if {$skippedVar ne ""} { upvar 1 $skippedVar skipped }
        if {$labelsVar ne ""} { upvar 1 $labelsVar labels }
        set skipped [list]
        set labels [dict create]
        set ids [list]
        set seen [dict create]
        foreach d [xsearch $node device] {
            set id [xsearch $d -get @id]
            if {[string is entier -strict $id] && $id > 0 && $id <= 0x7fffffff} {
                set id [expr {$id + 0}]
                if {[dict exists $seen $id]} continue
                dict set seen $id 1
                lappend ids $id
                # XEP-0384 0.9: a label counts only with its labelsig (the
                # signature is checked later, against the device's identity
                # key, once that is known). The raw pair is kept as it came, so
                # a rewrite of the list carries it unchanged.
                set label [xsearch $d -get @label]
                set sig [xsearch $d -get @labelsig]
                if {$label ne "" && $sig ne ""} {
                    dict set labels $id [dict create label $label labelsig $sig]
                }
            } else {
                lappend skipped $id
            }
        }
        return $ids
    }

    # The <list/> or <devices/> of a fetched (pubsub/items) or pushed
    # (event/items) stanza under profile $p, "" when there is none: the item
    # `current` when there is one, else the first item holding a list
    # (ParseDevicelist says why).
    proc listElementOf {stanza p} {
        set tag [deviceListTag $p]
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
    # written only under :2 (the legacy list has no label in its schema).
    proc deviceListToNode {p devices {labels {}}} {
        j [deviceListTag $p] -ns [ns $p] {
            foreach dev $devices {
                if {$p eq "v2" && [dict exists $labels $dev]} {
                    j device -id $dev -label [dict get $labels $dev label] \
                        -labelsig [dict get $labels $dev labelsig]
                } else {
                    j device -id $dev
                }
            }
        }
    }

    # ---- bundle ----

    # Where each field of a bundle lives, per profile. Everything else about
    # the element is the same shape in both.
    proc bundleNames {p} {
        if {$p eq "v2"} {
            return {ik ik spk spk spkid id sig spks pk pk pkid id}
        }
        return {ik identityKey spk signedPreKeyPublic spkid signedPreKeyId \
                sig signedPreKeySignature pk preKeyPublic pkid preKeyId}
    }

    # A <bundle/> node as a dict. Raises if a required field is missing; an
    # empty <prekeys/> is not refused, since the ratchet starts a session
    # without a one-time pre-key.
    #
    # Two things a real peer does that a fixture did not. One unusable pre-key
    # is skipped rather than fatal, for the reason the device list gives above:
    # one usable key is enough, and refusing the whole publication makes the
    # device unreachable. And a required element that is present but
    # carries nothing decodes to zero bytes -- a device advertising a bundle it
    # never filled in -- which gets its own error code, so the caller can log
    # that device as skipped instead of as a refusal someone has to diagnose.
    proc bundleFromNode {node p {skippedVar ""}} {
        if {$skippedVar ne ""} { upvar 1 $skippedVar skipped }
        set skipped [list]
        set n [bundleNames $p]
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

    # Pre-key ids are uint32, not device ids: the 2^31 bound and the reserved
    # top bit are XEP-0384's rule for addressing a device, and applying it here
    # threw away bundles a peer had published perfectly well. The signed
    # pre-key takes `min 0`, because a client that never rotated its first one
    # publishes id 0, and other clients accept that.
    proc usableKeyId {id {min 1}} {
        expr {[string is entier -strict $id] && $id >= $min && $id <= 0xffffffff}
    }

    proc bundleToNode {bundle} {
        set p [dict get $bundle profile]
        set n [bundleNames $p]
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

    # Whether two bundles are the same publication. Pre-key order and the
    # base64's line breaks are not differences; the bytes are.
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

    # A key exchange is marked `prekey` in legacy and `kex` in :2, and both
    # spell true either way round.
    # A device id as the one number it names: `string is entier` takes
    # 016, +16, 0x10 and 1_6 as 16 too, and kept as written each would be
    # a device of its own (a row under another key, one LoadDevices does not
    # read back). Anything that is no number is left as it came, for the
    # caller to refuse.
    proc deviceId {id} {
        if {[string is entier -strict $id]} { return [expr {$id + 0}] }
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
            lappend opts [expr {$p eq "v2" ? "-kex" : "-prekey"}] true
        }
        return [j key {*}$opts]
    }

    # An <encrypted/> node as a dict. The caller has already checked @sid;
    # Unwrap checks the rest.
    proc encFromNode {node} {
        set p [profileOf $node]
        if {$p eq ""} { error "not an OMEMO element" }
        set header [lindex [xsearch $node header] 0]
        if {$header eq ""} { error "<encrypted/> has no <header/>" }
        set keys [list]
        if {$p eq "v2"} {
            # :2 groups the keys by the JID they are addressed to.
            foreach group [xsearch $header keys] {
                set to [xsearch $group -get @jid]
                foreach k [xsearch $group key] { lappend keys [keyFromNode $k $to] }
            }
        } else {
            foreach k [xsearch $header key] { lappend keys [keyFromNode $k ""] }
        }
        # Legacy carries the payload IV in the header; :2 derives it from the
        # key material and has no <iv/> at all. A message with no <payload/>
        # is a key transport.
        set iv ""
        set ivNode [lindex [xsearch $header iv] 0]
        if {$ivNode ne ""} { set iv [b64in [dict get $ivNode body]] }
        set payload ""
        set pNode [lindex [xsearch $node payload] 0]
        if {$pNode ne ""} { set payload [b64in [dict get $pNode body]] }
        return [dict create \
            profile       $p \
            sender_device [deviceId [xsearch $header -get @sid]] \
            keys          $keys \
            iv            $iv \
            payload       $payload]
    }

    proc encToNode {enc} {
        set p [dict get $enc profile]
        j encrypted -ns [ns $p] {
            j header -sid [dict get $enc sender_device] {
                if {$p eq "v2"} {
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

    # What may stand beside the ciphertext and still be read off the
    # decrypted message (SynthesisePlain). The first block is the server's
    # side of a stanza -- what it routes on, archives with, stamps and
    # asserts -- which no envelope can carry, since the server never sees
    # inside one; the same block, read the other way, is what an envelope
    # may *not* carry, because inside one it becomes the sender's claim about
    # the server. The second block is a peer's signalling that has no
    # content of its own -- a delivery request, a marker, a typing state --
    # which legacy clients send in the clear and SCE does not forbid there.
    # Everything else is content and comes from the envelope or not at all:
    # <body/>, <replace/>, <retract/>, <reactions/>, <reply/>, <fallback/>,
    # <x oob/>, <file-sharing/>, <reference/>, bob <data/>, <forwarded/> ...
    variable SERVER_SIDE {
        urn:xmpp:hints                        {store no-store no-permanent-store no-copy}
        urn:xmpp:sid:0                        {stanza-id origin-id}
        urn:xmpp:delay                        delay
        urn:xmpp:occupant-id:0                occupant-id
        http://jabber.org/protocol/muc#user   x
        http://jabber.org/protocol/address    addresses
        urn:xmpp:carbons:2                    private
    }
    variable PEER_SIGNALS {
        urn:xmpp:receipts                     {request received}
        urn:xmpp:chat-markers:0               {markable received displayed acknowledged}
        http://jabber.org/protocol/chatstates {active composing paused inactive gone}
    }
    # The legacy profile has no envelope: it encrypts the body text and
    # nothing else, so a correction or a reply under it can only be signalled
    # beside the ciphertext -- where message.tcl's BuildMessageStanza puts
    # them for that profile, and every legacy client with it. Dropping them
    # would end corrections and replies on every legacy chat, this client's
    # own included, for a protocol limit no reader can lift; so they are kept
    # for that profile alone, and only they. They are pointers, not content:
    # the body they point with is still the peer's, and ParseCorrection
    # holds the pointer to the peer's own messages (same author, same
    # fingerprint), which is the most the profile can promise. Anything that
    # *adds* to what the ratchet covered -- a reaction, a retraction, a
    # fallback span over the text -- is dropped even here.
    # The XEP-0201 <thread/> is a pointer of the same kind (the thread a
    # message is in, not what it says) and rides beside the ciphertext under
    # legacy as the other two do; it is jabber:client, which arrives as the
    # stream's namespace or, from a node built in-process, as none.
    #
    # A share is the other exception (reviews/2026-09-28/tacky.md M1): a
    # legacy sender puts its attachment in the body as an aesgcm:// url,
    # which the ratchet covers, and its metadata -- the name, the size, the
    # <length/> that makes a voice note a note -- and a direct file's
    # <p2p/> (JINGLE-FT.md §3.7) have nowhere to go but beside the
    # ciphertext, where message.tcl's BuildMessageStanza puts them for this
    # profile: an uploaded share's as XEP-0385 SIMS (foreign readers ignore
    # it and take the body; a XEP-0447 share there made Dino drop the file,
    # 2026-09-28), a direct file's as XEP-0447 beside its <p2p/>. They
    # describe the body's file, never bring one: SynthesisePlain strips the
    # <sources/> of a kept <file-sharing/> or <media-sharing/>, so its
    # source is the body the ratchet vouched for and nothing a server wrote
    # beside it (ExtractSfsAttachments and ExtractSimsAttachments take the
    # aesgcm:// body). The <fallback/> kept is the direct file's alone
    # (`for='urn:xmpp:sfs:0'`, the whole body); a reply's span over the
    # text is still dropped.
    variable LEGACY_OUTSIDE {
        urn:xmpp:message-correct:0            replace
        urn:xmpp:reply:0                      reply
        jabber:client                         thread
        {}                                    thread
        urn:xmpp:sfs:0                        file-sharing
        urn:xmpp:reference:0                  reference
        urn:tacky:p2p:0                  p2p
        urn:xmpp:fallback:0                   fallback
    }

    # XEP-0380's names for the methods a message may say it is encrypted
    # with, for the notice that stands in for one this client cannot read.
    variable EME_NAMES {
        urn:xmpp:otr:0                  OTR
        jabber:x:encrypted              {Legacy OpenPGP}
        urn:xmpp:openpgp:0              {OpenPGP for XMPP}
        eu.siacs.conversations.axolotl  OMEMO
        urn:xmpp:omemo:1                {OMEMO 1}
        urn:xmpp:omemo:2                {OMEMO 2}
    }
    # Encrypted payloads by their element, for a sender that sends no hint.
    variable ENCRYPTED_PAYLOADS {
        urn:xmpp:openpgp:0              openpgp
        jabber:x:encrypted              x
        urn:xmpp:omemo:1                encrypted
    }

    proc inTable {table node} {
        return [expr {[dict get $node tag] in [dict getdef $table [dict get $node ns] {}]}]
    }
    # Whether an outer child of a message decrypted under $p is kept.
    proc outsideOk {node p} {
        variable SERVER_SIDE; variable PEER_SIGNALS; variable LEGACY_OUTSIDE
        if {[inTable $SERVER_SIDE $node] || [inTable $PEER_SIGNALS $node]} { return 1 }
        if {$p ne "legacy" || ![inTable $LEGACY_OUTSIDE $node]} { return 0 }
        # A file share's fallback, and a reply's: the legacy profile has
        # nowhere else to put a reply's quote marker, and without it the
        # quote stayed in the text under the reply banner (the user,
        # 2026-10-05: "in message with replies both reply and fallback
        # displays"). A reply's is taken only as a quote (SynthesisePlain
        # marks it `outside`; reply::fallback_ranges then cuts nothing but
        # `>` lines at the body's start), so a forged one hides no word of
        # the sender's own.
        if {[dict get $node tag] eq "fallback"} {
            return [expr {[dict getdef [dict get $node attrs] for ""] in {urn:xmpp:sfs:0 urn:xmpp:reply:0}}]
        }
        # A <reference/> only as a SIMS share; a bare XEP-0372 reference is
        # not the share's and stays out.
        if {[dict get $node tag] eq "reference"} {
            foreach ch [dict get $node children] {
                if {[dict get $ch tag] eq "media-sharing"
                        && [dict get $ch ns] eq "urn:xmpp:sims:1"} { return 1 }
            }
            return 0
        }
        return 1
    }
    # A <file-sharing/>, or a SIMS <reference/>'s <media-sharing/>, kept
    # beside a legacy ciphertext, without its <sources/>: the file is the
    # body's (see LEGACY_OUTSIDE).
    proc legacyShare {node} {
        dict set node children [lmap ch [dict get $node children] {
            if {[dict get $ch tag] eq "sources"} continue
            if {[dict get $ch tag] eq "media-sharing"} { set ch [legacyShare $ch] }
            set ch
        }]
        return $node
    }
}

snit::type tacky_omemo {
    option -client -readonly yes

    variable client
    # The account's tacky_store and its storage account id.
    variable store ""
    variable accountId ""
    variable accountJid ""
    # The ratchet store (tacky::omemo::ratchet store: our identity and pre-keys) and
    # our device id. "" and 0 until the identity has been loaded or made,
    # which happens at construction for an existing account and, for a new
    # one, after <Ready> once our device lists have answered
    # (AwaitOwnListsForNewDevice): making an identity belongs to a connected
    # account, and its device id must be free on our lists.
    variable Keys ""
    variable Device 0
    # When the signed pre-key was last rotated, unix seconds (the `own` row).
    variable Rotated 0
    # {jid device profile} -> session handle, for the sessions read from the
    # store or made this run; the store's row is the session, this its cache.
    # A device speaking both profiles has a session under each.
    variable Sessions {}
    # jid -> device -> what we know of it (the device/ rows, see the header),
    # read from the store with the identity, written through.
    variable Devs {}
    # {jid device profile} -> {bundle B failed F used U}: the bundles fetched
    # this connection (B as bundleFromNode makes it, "" while none), whether
    # the device's bundle could not be had (F: sends leave it out rather than
    # wait for it), and whether a session was built from B (U: a heal wants
    # one fetched after the session broke, not the one that made it).
    variable Bundles {}
    # {jid device profile} -> the reason its bundle was last refused
    # (SetBundle), so that a device whose every fetch is refused the same
    # way is warned about once, not at every fetch; forgotten when one is
    # taken. Kept across reconnects, which refetch every bundle.
    variable RefusedBundles {}
    # {jid device profile} -> 1 once a key went to that device since the last key
    # exchange read from it: the answer such an exchange waits for (Unwrap's
    # ack_due). In memory: a reconnect is no answer, and a restart at worst
    # answers one exchange twice.
    variable Answered {}

    # This module, for chatsync to sign and check with as this device (sign,
    # verify and the trust it asks), once there is an identity; "" before.
    method handle {} { expr {$Keys eq "" ? "" : $self} }

    # Device lists as last applied, {jid profile} -> devices; a key present
    # is a list known (an empty one included: no node, or a settled refusal).
    variable Lists
    # jid -> device -> {label L labelsig S}: the labels of its :2 list as
    # last read or (ours) published, unverified (DeviceLabel checks them).
    variable Labels {}
    # Whether our :2 list was republished this connection to put this
    # device's label right (ApplyDevicelist): once, so a server that drops
    # the attribute does not have us republish at every +notify.
    variable LabelFixed 0
    # chat -> the OmemoChatState the host was last told (chat_state,
    # <ChatState>), so a change it did not ask about -- a trust decision, a
    # member's list -- is told once (RefreshChatState).
    variable ChatShown {}
    # In-flight fetches: {jid profile} -> callbacks, {jid device profile} ->
    # callbacks, and the give-up timers for the latter. A bundle fetch has
    # waiters from when it is asked for, and a timer only while it is on the
    # wire; before that its key waits in BundleQueue.
    variable ListWaiters
    variable BundleWaiters
    variable BundleTimers
    variable BundleQueue {}
    # {jid device profile} -> earliest clock-ms a heal may run again. Kept
    # across reconnects on purpose (see HEAL_WINDOW_MS). Per profile, as a
    # session is; so are the two postponements below.
    variable HealAt
    # {jid device profile} -> heals in a row that only sent an unanswered
    # re-key's key exchange again (HEAL_RESENDS); forgotten once a message
    # from the device reads (Unwrap). Kept across reconnects with HealAt.
    variable HealResends
    # MAM postponement: side effects of decrypts during an archive query are
    # held until mam:<QueryEnd>, so a page of old pre-key messages produces one
    # republish and one heal per device and profile rather than one per
    # message.
    variable mamHadOmemo 0
    variable PostponedRepublish 0
    # {jid device profile} -> 1: the heals a MAM page asked for.
    variable PostponedHeals
    # {jid device profile} -> 1: heartbeats a MAM page asked for, sent at
    # mam:<QueryEnd> like the heals, once per device and profile rather than
    # per page.
    variable PostponedBeats
    # `after idle` token coalescing live bundle republishes.
    variable RepublishToken ""
    # `after` token of the forgetting of the previous signed pre-key
    # (ForgetPreviousSpk), armed at a connect, cancelled at <Disconnect>.
    variable SpkForgetToken ""
    # Whether there is a ratchet behind us at all; see the constructor.
    variable HaveExtension 1
    # The connection the replies we wait for belong to: counted up at
    # <Disconnect> and at a fresh <Ready> no <Disconnect> came before
    # (Connected), and stamped on every fetch and publish sent (the
    # -command's first argument), so that a reply to one of them that
    # arrives after the next connection is up -- the IQ layer keeps a
    # request pending across a drop, and answers it itself with a
    # remote-server-timeout if nothing else does -- is told from the new
    # connection's own and dropped (Stale), instead of marking a bundle
    # failed in the fresh cache, answering the new connection's fetch of the
    # same key with the old connection's outcome, or releasing a list held
    # for a bundle still going out.
    variable Generation 0
    # Whether a <Ready> has had no <Disconnect> since. Under -autoreconnect 1
    # (client.tcl) a lost link is only <Interrupted>, and a resume that the
    # server refuses ends in a fresh <Ready> with no <Disconnect> before it:
    # that <Ready> drops the old connection's state first, as <Disconnect>
    # would have. <Interrupted> itself drops nothing, since a resume replays
    # what was asked and its answers are the connection's own.
    variable Connected 0
    # A fresh identity waiting for our published lists (OnReady): whether it
    # is, profile -> the devices listed for each list that has answered, and
    # the timer of a list asked for again.
    variable AwaitingNewDevice 0
    variable NewDeviceLists {}
    variable NewDeviceRetry ""
    # How many times the lists of that fresh identity were asked for again.
    variable NewDeviceTries 0
    # The profiles whose list kept failing for a passing reason through every
    # try: the identity goes ahead without them, and they are published
    # under nothing until a later fetch reads them (OnOwnListForNewDevice).
    variable NewDeviceUnread {}
    # {jid profile} -> {token T tries N}: a peer's list asked for again after
    # a passing failure (OnFetchedDevicelist), T the timer while it waits.
    variable ListRetries {}
    # Our own devices whose bundle was found gone (OwnBundleGone), this
    # connection: {device profile} -> the recheck's timer while it waits, or
    # "" once the recheck has been sent; and profile -> the devices taken off
    # that list, with the `after idle` token of the republish.
    variable OwnGone {}
    # The quick rechecks of a just-listed device of ours: {device profile}
    # -> {token T tries N}, as PeerGone.
    variable OwnNew {}
    # A trust the user chose for a device whose key was not in yet (trust):
    # {jid device} -> the state, applied once its bundle lands.
    variable PendingTrust {}
    # {jid device} -> 1: that trust was chosen blind (trust -blind 1), so the
    # row it makes is trusted without counting as verified (NewRowMade).
    variable PendingBlind {}
    # {jid device} -> 1: a device whose key came in while no list named it
    # (a key exchange read before the list), told as <NewDevice> once a list
    # names it (PromptListed), not before: SettleProvisional may forget it.
    variable Unannounced {}
    # jid -> device -> profile: the devices a key exchange under that
    # profile made known while the JID's list under it was not (Unwrap),
    # until that list comes
    # (SettleProvisional). Kept across reconnects, as the rows are.
    variable Provisional {}
    variable OwnPruned {}
    variable OwnPruneToken ""
    # Whether this device took itself off our lists (retireDevice), until
    # the next <Ready>.
    variable Retired 0
    # Profile -> held while our bundle under it is being checked and
    # published at a connect (PublishBundle with holdList), and our list
    # under it waits until then: published first, the list had peers fetch
    # a bundle that was not there yet, and they took the device as failed.
    # The value says whether a list publish is waiting (1) or not (0).
    variable ListHeld {}
    # Peer devices whose bundle could not be had this connection (an error,
    # a timeout, a reply without it): {jid device profile} -> whether that
    # failure was a send's own fetch (RefetchForSend), after which sends
    # give up on the device; and the ones a send is fetching again now.
    # And the rechecks of a bundle the server said is not there: {jid device
    # profile} -> {token T tries N}, T the timer while it waits.
    variable BundleUnavailable {}
    variable SendRefetch {}
    variable PeerGone {}
    # Our devices PruneIdleOwn took off a list this connection: device ->
    # the profiles.
    variable OwnIdle {}
    # Seconds this device was away before this connection (NoteWatching), -1
    # when unknown.
    variable AwayFor -1
    # Wipes of our own identities (WipeOwn): whether one is running, profile
    # -> the device ids it is taking off that list, which PublishDevicelist
    # leaves out until it is done; and the readings of what we have
    # published that are in flight, serial -> state (TakeInventory).
    variable Wiping 0
    variable Wiped {}
    variable Inventories {}
    variable InventorySerial 0
    # Unwrap's status for the last element DoDecrypt opened; read by
    # openKeyTransport, whose caller wants the reason a key transport did not
    # open where the outcome table folds every payload-less case into one.
    variable KtStatus ""
    # The chat a message's plan is made for while encrypt_message makes it
    # ("" otherwise): where a 0.3 session the plan starts is told
    # (LegacyStarted).
    variable NoticeChat ""
    # Group chats, by room JID (normalised bare): what this connection knows
    # of each room we are in or joining --
    #   members    bare JID -> affiliation, everyone who reads the room
    #   list       the member list: none | pending | complete | partial
    #              (some of the three lists refused) | presence (all
    #              refused: only the members seen in the room are known)
    #   profile    the profile the last message went out under, "" before
    #   unreachable  {jid reason ...} of the last send that failed closed
    #   serial     tells one member-list request from the next
    #   shown      the OmemoRoomStatus last emitted, to emit only changes
    variable Rooms {}
    # {room occupantId} -> real bare JID: the occupant-ids a room vouched
    # for and the real JIDs their presences carried, which is how an archived
    # message is attributed (RoomSender). Kept in the store (RoomMemory),
    # this is a cache of it.
    variable OccupantJids {}
    # room -> how many occupant-ids the store keeps for it (LearnOccupant),
    # counted once a connection; at most MAX_ROOM_OCCUPANT_IDS are kept.
    variable OccupantCount {}
    typevariable MAX_ROOM_OCCUPANT_IDS 2000

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        foreach v {Lists ListWaiters BundleWaiters BundleTimers HealAt HealResends PostponedHeals PostponedBeats} {
            set $v [dict create]
        }
        # Known before the stream binds, so an offline account still answers
        # the introspection methods. Only a test client has no jid to derive.
        catch {set accountJid [jid bare [$client cget -jid]]}

        # Only with a real extension behind us.
        #
        # In a build without the ratchet, loading an identity is impossible
        # and registering these would be worse than doing nothing: the
        # `+notify` feature tells every server and contact that this client
        # does OMEMO, and they would encrypt to something that cannot decrypt.
        #
        # The module itself is still installed, and deliberately. Its methods
        # are called on the message path whether or not anything is encrypted
        # -- `decryptForwarded` returns a plaintext stanza untouched -- so a
        # client without it cannot ingest a message at all. What needs the
        # extension refuses when it is reached, which for a plaintext
        # conversation is never.
        if {![::xmpp::client::omemo::extension_present]} {
            jlog warn "OMEMO is unavailable: no tacky::omemo in this build"
            set HaveExtension 0
            return
        }
        $self LoadAccount
        foreach p $::xmpp::client::omemo::PROFILES {
            set node [::xmpp::client::omemo::devicesNode $p]
            $client pubsub handler $node [mymethod OnDevicelistEvent $p]
            $client caps addFeature ${node}+notify
        }
        $client bus subscribe $self <Ready>        [mymethod OnReady]
        $client bus subscribe $self <Disconnect>   [mymethod OnDisconnect]
        $client bus subscribe $self mam:<QueryEnd> [mymethod OnMamQueryEnd]
        # Group chats: who reads each room (see the header).
        $client bus subscribe $self muc:<Joining>   [mymethod OnMucJoining]
        $client bus subscribe $self muc:<Joined>    [mymethod OnMucJoined]
        $client bus subscribe $self muc:<Left>      [mymethod OnMucLeft]
        $client bus subscribe $self muc:<Presence>  [mymethod OnMucPresence]
        $client bus subscribe $self muc:<Unavailable> [mymethod OnMucUnavailable]
        $client bus subscribe $self muc:<AffiliationChanged> [mymethod OnMucAffiliation]
        $client bus subscribe $self muc:<RoomInfo>  [mymethod OnMucRoomInfo]
        # A room's people (muc people): its absent members are the ones
        # this module asks for, and each member carries their keys.
        catch {
            $client muc SetMemberSource [mymethod PeopleMembers]
            $client muc AddPersonField keys [mymethod PersonKeys]
        }
    }

    destructor {
        catch {$client bus unsubscribe $self}
        foreach p $::xmpp::client::omemo::PROFILES {
            catch {$client pubsub unhandler [::xmpp::client::omemo::devicesNode $p]}
        }
        catch {after cancel $RepublishToken}
        catch {after cancel $SpkForgetToken}
        catch {after cancel $NewDeviceRetry}
        catch {after cancel $DecisionRetryToken}
        dict for {key retry} $ListRetries { catch {after cancel [dict get $retry token]} }
        $self CancelOwnGone
        $self CancelBundleTimers
        $self CloseKeys
    }

    # Let go of the ratchet store and the sessions read from it.
    method CloseKeys {} {
        dict for {key sess} $Sessions { catch {tacky::omemo::ratchet session free $sess} }
        set Sessions {}
        if {$Keys ne ""} { catch {tacky::omemo::ratchet store free $Keys} }
        set Keys ""
        set Device 0
    }

    method CancelBundleTimers {} {
        dict for {key tok} $BundleTimers { catch {after cancel $tok} }
        set BundleTimers [dict create]
        dict for {key recheck} $PeerGone { catch {after cancel [dict get $recheck token]} }
        set PeerGone [dict create]
        dict for {key recheck} $OwnNew { catch {after cancel [dict get $recheck token]} }
        set OwnNew [dict create]
    }

    # =====================================================================
    # Records
    # =====================================================================

    # Write what a call changed, as one storage group, each item one of
    #   ratchet             the ratchet store
    #   own                 our device id and the rotation time
    #   session JID DEV ?P? a session under profile P (legacy when left
    #                       out), or its row deleted when it is gone
    #   device JID DEV      what we know of a device, likewise
    # `commit` rather than `submit`: these rows have no message ack to gate
    # on, and a ratchet that moved in memory and not on disk is the state a
    # crash must not find.
    method Save {args} {
        set ops {}
        foreach what $args {
            lassign $what kind jid dev p
            if {$p eq ""} { set p legacy }
            switch -- $kind {
                ratchet {
                    lappend ops [::tacky::core::storage::op_module_put $accountId \
                        $::xmpp::client::omemo::MODULE ratchet [tacky::omemo::ratchet store to_bytes $Keys]]
                }
                own {
                    lappend ops [::tacky::core::storage::op_module_put_text $accountId \
                        $::xmpp::client::omemo::MODULE own [dict create device $Device rotated $Rotated]]
                }
                session {
                    set key session/$p/$jid/$dev
                    if {[dict exists $Sessions [list $jid $dev $p]]} {
                        lappend ops [::tacky::core::storage::op_module_put $accountId $::xmpp::client::omemo::MODULE \
                            $key [tacky::omemo::ratchet session to_bytes [dict get $Sessions [list $jid $dev $p]]]]
                    } else {
                        lappend ops [::tacky::core::storage::op_module_delete $accountId $::xmpp::client::omemo::MODULE $key]
                    }
                }
                device {
                    set key device/$jid/$dev
                    if {[dict exists $Devs $jid $dev]} {
                        lappend ops [::tacky::core::storage::op_module_put_text $accountId \
                            $::xmpp::client::omemo::MODULE $key [dict get $Devs $jid $dev]]
                    } else {
                        lappend ops [::tacky::core::storage::op_module_delete $accountId $::xmpp::client::omemo::MODULE $key]
                    }
                }
            }
        }
        $store commit $ops
    }

    # The identity from the store, and what we know of others with it. No
    # `ratchet` row is no account (a new one, a backup import, or a store the
    # C library wrote before 2026-10-07, whose rows go when the identity is
    # made: EnsureAccount). A row that does not load is raised: quietly
    # making a new identity over a corrupt one would show every peer a
    # changed key.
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

    method LoadDevices {} {
        set Devs {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE device/] {
            if {![regexp {^device/(.+)/([0-9]+)$} $key -> jid dev]} continue
            set row [encoding convertfrom utf-8 $value]
            if {[catch {dict get $row trust}]} continue
            dict set Devs $jid $dev $row
        }
    }

    # A new identity for an account that has none, keeping what we know of
    # other devices (the device/ rows, which a backup import carries over):
    # what the user decided about them binds the new identity's first
    # session, rather than being TOFU'd afresh. Every other row of the
    # module goes -- the old identity's sessions, or a store of the C
    # library's (identity, prekey/, spk/, session/, peer/, trust/) -- as it
    # belonged to an identity that is gone.
    #
    # $taken are the device ids our published lists already hold. A fresh
    # device id must be none of them: a device publishing under another's id
    # overwrites that device's bundle, and each then reads the other's
    # messages as broken.
    method EnsureAccount {{taken {}}} {
        if {[$self LoadAccount]} return
        for {set draw 1} {1} {incr draw} {
            set dev [::xmpp::client::omemo::drawDeviceId]
            if {$dev ni $taken} break
            jlog inform "OMEMO new device id $dev is already on our device list; drawing again"
            if {$draw >= $::xmpp::client::omemo::NEW_DEVICE_DRAWS} {
                error "OMEMO: no free device id in $draw draws"
            }
        }
        set ops {}
        foreach {key value} [$store module_prefix $accountId $::xmpp::client::omemo::MODULE] {
            if {[string match device/* $key]} continue
            lappend ops [::tacky::core::storage::op_module_delete $accountId $::xmpp::client::omemo::MODULE $key]
        }
        if {[llength $ops]} { $store commit $ops }
        set Keys [tacky::omemo::ratchet store new]
        set Device $dev
        set Rotated [clock seconds]
        $self Save ratchet own
        $self LoadDevices
        # Until now device_id answered 0 and own_fingerprint nothing, and a
        # new account's lists can answer after <CatchupDone>: tell the host.
        $client emit omemo <IdentityReady> -device $Device -fingerprint [$self own_fingerprint]
    }

    # Rotate the signed pre-key once it is SPK_ROTATE_SECONDS old, and bring
    # the one-time pre-keys back to the ratchet's hundred: at each connect,
    # before our bundle is checked against the server's, so what goes out is
    # current. A stamp ahead of the clock (the clock set back since, or
    # running ahead when it was taken) would hold rotation until the clock
    # caught up, for as long as the step: the key's age is counted from now
    # instead, so it rotates SPK_ROTATE_SECONDS later at the latest.
    method Maintain {} {
        set now [clock seconds]
        set changed 0
        if {$Rotated > $now} {
            jlog inform "OMEMO signed pre-key stamp is ahead of the clock; its age counts from now"
            set Rotated $now
            set changed 1
        }
        if {$now - $Rotated >= $::xmpp::client::omemo::SPK_ROTATE_SECONDS} {
            # The rotation itself drops the key before the one it replaces.
            tacky::omemo::ratchet store rotate_signed_prekey $Keys
            set Rotated $now
            set changed 1
        } elseif {$now - $Rotated >= $::xmpp::client::omemo::SPK_FORGET_SECONDS} {
            catch {after cancel $SpkForgetToken}
            set SpkForgetToken [after $::xmpp::client::omemo::SPK_FORGET_DELAY_MS \
                [mymethod ForgetPreviousSpk $Generation]]
        }
        if {[tacky::omemo::ratchet store refill_prekeys $Keys]} { set changed 1 }
        if {$changed} { $self Save ratchet own }
    }

    # The signed pre-key before the current one, SPK_FORGET_SECONDS after
    # the rotation that replaced it and once this connection has been up
    # SPK_FORGET_DELAY_MS (Maintain arms it): forgotten and the store saved.
    # Nothing to forget (done at an earlier connect, or no rotation yet) is
    # nothing to save.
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
        set accountJid [jid bare [$client cget -jid]]
        $self NoteWatching
        if {![$self LoadAccount]} {
            # A fresh identity: its device id is chosen against both of our
            # published lists, so they are read before it exists, and before
            # anything is published under it.
            $self AwaitOwnListsForNewDevice
            return
        }
        $self Maintain
        # The bundle before the list: a list that has to be republished
        # with this device on it waits until the bundle is there (ListHeld).
        foreach p $::xmpp::client::omemo::PROFILES {
            $self PublishBundle $p 1
            $self FetchDevicelist $accountJid $p [list apply {args {}}]
        }
    }

    # Read our lists for a device that does not exist yet. Until both have
    # answered there is no identity, and encrypt says NOT_READY as it does
    # before <Ready>; the lists' <SelfReady> wakes what it held.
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
        # Disconnected since, or created already.
        if {!$AwaitingNewDevice || $Keys ne ""} return
        if {!$known} {
            if {!$final && $NewDeviceTries < $::xmpp::client::omemo::NEW_DEVICE_RETRIES} {
                # A passing failure: the list may be there and we cannot see
                # it yet, so an id cannot be checked against it. Ask again
                # shortly, and a while longer each time.
                jlog warn "OMEMO own $p device list unavailable; the new device waits for it"
                if {$NewDeviceRetry eq ""} {
                    set NewDeviceRetry [after [expr {$::xmpp::client::omemo::NEW_DEVICE_RETRY_MS
                        << $NewDeviceTries}] [mymethod RetryOwnListsForNewDevice]]
                    incr NewDeviceTries
                }
                return
            }
            if {$final} {
                # The server's settled refusal: there is no list to merge
                # with, and this one is published with the device alone.
                jlog warn "OMEMO own $p device list cannot be read; the new device goes\
                    ahead without it"
                set devices {}
            } else {
                # Still nothing after every try. The identity is made, so
                # this device reads what is sent to it and the host hears
                # <IdentityReady>; but the list may be there, naming our
                # other devices, and published with this device alone it
                # would delist them until each put itself back. Nothing is
                # published under $p until a fetch reads it: asked for
                # again below (RetryDevicelist), by every send (PlanWith)
                # and by a +notify.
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
        set AwaitingNewDevice 0
        set NewDeviceLists {}
        set NewDeviceUnread {}
        set NewDeviceTries 0
        catch {after cancel $NewDeviceRetry}
        set NewDeviceRetry ""
        set taken [list]
        dict for {q devs} $lists { lappend taken {*}$devs }
        $self EnsureAccount [lsort -unique -integer $taken]
        # What the fetches said, applied now that there is someone to apply it
        # for: the lists are republished with this device on them, and our
        # other devices' bundles fetched. The bundle goes first and the list
        # waits for it (ListHeld), as XEP-0384 has a new device do: a peer
        # told of the device by the list's +notify fetches its bundle at
        # once, and found none when the list went out first. A list that
        # could not be read is applied by the fetch that reads it, through
        # the same hold while the bundle is still going out.
        foreach q $::xmpp::client::omemo::PROFILES {
            $self PublishBundle $q 1
            if {$q in $unread} {
                $self RetryDevicelist $accountJid $q
            } else {
                $self ApplyDevicelist $accountJid $q [dict get $lists $q]
            }
        }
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
        # Drop what the server said this connection; the next one asks again.
        # HealAt is kept on purpose. What was asked and not answered is
        # abandoned with it: its waiters are dropped below, and its reply,
        # should it still come, is ignored (Generation); a send parked on it
        # is driven again at the next <Ready> (message.tcl RetryPending,
        # omemo:<SelfReady>), whose encrypt asks afresh.
        incr Generation
        set Connected 0
        foreach peerJid [dict keys $PrepareState] { $self AnswerPrepared $peerJid }
        $self StoreWatched
        $self CancelBundleTimers
        catch {after cancel $RepublishToken}
        set RepublishToken ""
        catch {after cancel $SpkForgetToken}
        set SpkForgetToken ""
        catch {after cancel $NewDeviceRetry}
        set NewDeviceRetry ""
        set AwaitingNewDevice 0
        set NewDeviceLists {}
        set NewDeviceUnread {}
        set NewDeviceTries 0
        dict for {key retry} $ListRetries { catch {after cancel [dict get $retry token]} }
        set ListRetries [dict create]
        foreach v {ListHeld BundleUnavailable SendRefetch} { set $v [dict create] }
        $self CancelOwnGone
        foreach v {Lists Labels ListWaiters BundleWaiters PostponedHeals PostponedBeats Rooms} { set $v [dict create] }
        set LabelFixed 0
        set BundleQueue {}
        set mamHadOmemo 0
        set PostponedRepublish 0
        set Bundles {}
    }

    # Whether a reply stamped $gen is from before the last <Disconnect>, and
    # so answers nothing this connection asked; it is logged and dropped.
    method Stale {gen what} {
        if {$gen == $Generation} { return 0 }
        jlog debug "OMEMO $what: answered after the connection it was asked on\
            dropped; ignored"
        return 1
    }

    method OnMamQueryEnd {args} {
        if {!$mamHadOmemo} return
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
        foreach key [dict keys $beats] {
            lassign $key jid dev p
            $self Heartbeat $jid $dev $p
        }
    }

    # =====================================================================
    # Device lists
    # =====================================================================

    # Fetch a device list, coalescing concurrent requests. The callback runs as
    #   {*}$cb $jid $profile $devices $known $final
    # with $known 0 when nothing was recorded (a missing node *is* recorded,
    # as an empty list), and $final 1 when the answer was the server's
    # settled one (listErrorIsFinal), 0 for a passing failure.
    method FetchDevicelist {jid p cb} {
        set key [list $jid $p]
        if {[dict exists $ListWaiters $key]} {
            dict lappend ListWaiters $key $cb
            return
        }
        # A retry waiting for this list is this fetch.
        if {[dict exists $ListRetries $key]} {
            catch {after cancel [dict get $ListRetries $key token]}
            dict set ListRetries $key token ""
        }
        dict set ListWaiters $key [list $cb]
        set to [expr {$jid eq $accountJid ? {} : [list -to $jid]}]
        $client iq request -type get {*}$to \
            -payload [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
                j items -node [::xmpp::client::omemo::devicesNode $p]
            }] \
            -command [mymethod OnFetchedDevicelist $Generation $jid $p]
    }

    method OnFetchedDevicelist {gen jid p stanza} {
        if {[$self Stale $gen "$p device list of $jid"]} return
        set key [list $jid $p]
        set waiters [dict getdef $ListWaiters $key {}]
        dict unset ListWaiters $key
        if {[xsearch $stanza -get @type] eq "error"} {
            # item-not-found is a definitive "no OMEMO under this profile":
            # record an empty list so encrypt can decide, instead of holding
            # every message to this peer. For a peer the server's other
            # settled answers (listErrorIsFinal: forbidden, no PEP, ...) are
            # taken the same way, so the send is decided rather than held. A
            # passing failure (a timeout, the peer's server unreachable, a
            # wait-type error) is no answer: recorded empty it failed every
            # send to the peer
            # until a reconnect, so the list stays unknown, the send waits,
            # and the list is asked for again (RetryDevicelist) and by the
            # next send. Our own list is another matter: recording it empty
            # would republish it with this device alone and drop our other
            # devices, so there only item-not-found counts, and anything else
            # leaves it unknown, asked for again for as long as the
            # connection lasts (RetryDevicelist) and by a later +notify or
            # send -- unless a fresh identity is waiting for it, whose own
            # retries run then (OnOwnListForNewDevice).
            set noNode [expr {[llength [xsearch $stanza error item-not-found]] > 0}]
            set final [::xmpp::client::omemo::listErrorIsFinal $stanza]
            set known [expr {$noNode || ($jid ne $accountJid && $final)}]
            jlog debug "OMEMO $p device list of $jid: error\
                ([xsearch $stanza error * -gather tag])[expr {$noNode ? ", no node" : ""}]"
            if {$known} {
                dict unset ListRetries $key
                $self ApplyDevicelist $jid $p {}
            } elseif {$jid ne $accountJid || !$AwaitingNewDevice} {
                $self RetryDevicelist $jid $p
            }
            foreach cb $waiters { {*}$cb $jid $p {} $known $final }
            return
        }
        dict unset ListRetries $key
        set devices [$self ParseDevicelist $stanza $p]
        jlog debug "OMEMO $p device list of $jid: [llength $devices] device(s) = $devices"
        $self ApplyDevicelist $jid $p $devices
        foreach cb $waiters { {*}$cb $jid $p $devices 1 1 }
    }

    # A list whose fetch failed for a passing reason, asked for again after
    # LIST_RETRY_MS, doubled at each try: a peer's LIST_RETRIES times, our
    # own for as long as the connection lasts, the delay capped at
    # OWN_LIST_RETRY_MAX_MS; the tries are counted until the list is had or
    # the connection drops.
    method RetryDevicelist {jid p} {
        set key [list $jid $p]
        set tries [dict getdef $ListRetries $key tries 0]
        if {$jid ne $accountJid && $tries >= $::xmpp::client::omemo::LIST_RETRIES} {
            jlog warn "OMEMO $p device list of $jid unavailable after $tries tries;\
                asked for again at the next send"
            return
        }
        set delay [expr {$::xmpp::client::omemo::LIST_RETRY_MS << min($tries, 16)}]
        if {$jid eq $accountJid} {
            set delay [expr {min($delay, $::xmpp::client::omemo::OWN_LIST_RETRY_MAX_MS)}]
        }
        set token [after $delay [mymethod FetchDevicelist $jid $p [list apply {args {}}]]]
        dict set ListRetries $key [dict create token $token tries [expr {$tries + 1}]]
    }

    # PEP +notify for one profile's device list node.
    #
    # An event that carries no list -- a retraction, a purge, a node deleted,
    # an item announced without its payload -- is no list, and certainly not
    # an empty one: taken as one it would mark a peer's every device inactive,
    # and for our own account republish the list with this device alone. The
    # node is read again instead, and what the server holds is applied.
    method OnDevicelistEvent {p stanza} {
        set from [xsearch $stanza -get @from]
        set jid [expr {$from eq "" ? $accountJid : [jid bare $from]}]
        # A device list is an account's. An event from a JID with no
        # localpart is a service's -- the domain's pubsub component, a server
        # -- and taken for a contact's it had us fetch a bundle per listed
        # device from something that has none (263 item-not-found replies for
        # pubsub.example.org in one log). Our own account always has one.
        if {$jid ne $accountJid && ([catch {jid username $jid} local] || $local eq "")} {
            jlog debug "OMEMO $p device list +notify from $jid ignored: not an account"
            return
        }
        set devices [$self ParseDevicelist $stanza $p found]
        if {!$found} {
            # A node's configuration changing says nothing about its items.
            if {[llength [xsearch $stanza event configuration]]} return
            jlog debug "OMEMO $p device list +notify from $jid carries no list; fetching it"
            $self FetchDevicelist $jid $p [list apply {args {}}]
            return
        }
        jlog debug "OMEMO $p device list +notify from $jid: [llength $devices] device(s) = $devices"
        $self ApplyDevicelist $jid $p $devices
    }

    # The device ids in a fetched (pubsub/items) or pushed (event/items) list
    # stanza, empty when there is none or it does not parse. $foundVar is set
    # to whether the stanza carried a list element at all.
    #
    # XEP-0384 publishes the list as the item `current`, but a node can hold
    # more than one item -- one left by a client that published under another
    # id, or a node whose max_items is more than 1 -- and the first is not
    # necessarily the current one. So the item `current` is taken when there
    # is one, and otherwise the first item that holds a list, whatever its id.
    #
    # The labels a :2 list carries (device -> {label L labelsig S}, as
    # published and unverified) are kept for the JID (Labels): DeviceLabel
    # checks one against the device's key when it is asked for.
    method ParseDevicelist {stanza p {foundVar ""}} {
        if {$foundVar ne ""} { upvar 1 $foundVar found }
        set found 0
        set node [::xmpp::client::omemo::listElementOf $stanza $p]
        if {$node eq ""} { return [list] }
        set found 1
        set skipped [list]
        set labels [dict create]
        if {[catch {::xmpp::client::omemo::deviceListFromNode $node skipped labels} devices]} {
            jlog warn "OMEMO $p device list unreadable: $devices" -stanza $stanza
            return [list]
        }
        if {[llength $skipped]} {
            jlog warn "OMEMO $p device list from [xsearch $stanza -get @from]:\
                ignoring unusable device id(s) ([join $skipped {, }])"
        }
        if {$p eq "v2"} {
            set from [xsearch $stanza -get @from]
            set jid [expr {$from eq "" ? $accountJid : [jid bare $from]}]
            dict set Labels $jid $labels
        }
        return $devices
    }

    # Record a list and react: republish our own when we are missing from
    # it, tell the sender side a peer's list is known, and fetch bundles for
    # devices we have no session with yet. A device that dropped off the list
    # keeps its row (and trust): it is inactive, and comes back as it was if
    # the list names it again.
    method ApplyDevicelist {jid p devices} {
        if {$Keys eq ""} return
        # What the chat's default was before this list, to tell the host
        # when the list changed it (<ChatState>, <Enabled>).
        set before [expr {$jid eq $accountJid ? "" : [$self ChatState $jid]}]
        set key [list $jid $p]
        set changed [expr {![dict exists $Lists $key]
            || [lsort -integer [dict get $Lists $key]] ne [lsort -integer $devices]}]
        dict set Lists $key $devices
        $self SettleProvisional $jid $p $devices
        $self PromptListed $jid $devices

        if {$jid eq $accountJid} {
            if {$Device ni $devices && !$Retired} {
                if {[dict exists $ListHeld $p]} {
                    # Our bundle is not published yet: ReleaseOwnList does it.
                    dict set ListHeld $p 1
                } else {
                    $self PublishDevicelist $p [linsert $devices end $Device]
                }
            } elseif {$p eq "v2" && !$Retired && !$LabelFixed && ![dict exists $ListHeld $p]
                    && [dict getdef [dict getdef [dict getdef $Labels $accountJid {}] $Device {}] label ""]
                        ne [$self OwnLabel]} {
                # Listed, but not under this device's label (a name changed
                # while offline, or a list another client rewrote): once.
                set LabelFixed 1
                $self PublishDevicelist $p $devices
            }
            $self WarmBundles $jid $p $devices
            $self PruneIdleOwn $p $devices
            # Account-level prerequisites for sending (our own devices are
            # part of every recipient set) are in place: wake parked sends.
            $client bus publish omemo:<SelfReady>
            return
        }
        if {$changed} {
            $client bus publish omemo:<Devicelist> -jid $jid -devices $devices
            $self EmitTrustList $jid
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
        if {$gone} { $self EmitTrustList $jid }
    }

    # Fetch the bundle of every listed device we cannot yet talk to, so the
    # trust UI has fingerprints before any message, and encrypt finds the
    # bundle cached instead of holding the send for a round trip per device.
    # Devices the user blocked are left alone. Blind trust off is *not* a
    # reason to skip: those are the devices whose fingerprint the user needs.
    #
    # A peer's device on the :2 list is not warmed under 0.3: OMEMO 2 is
    # what it gets (Plan), and a chat set to 0.3 alone fetches its legacy
    # bundle when it sends. Our own devices are, under both: what is gone
    # under a profile leaves that list (OwnBundleGone).
    method WarmBundles {jid p devices} {
        foreach dev $devices {
            if {$jid eq $accountJid && $dev == $Device} continue
            if {[$self Session $jid $dev $p] ne ""} continue
            if {$p eq "legacy" && $jid ne $accountJid
                    && $dev in [dict getdef $Lists [list $jid v2] {}]} continue
            if {[$self trustOf $jid $dev] in {untrusted compromised}} continue
            $self FetchBundle $jid $dev $p [list apply {args {}}]
        }
    }

    # Take this device out of the account's published lists. For a session
    # whose identity dies with it -- a transient front end, a test rig --
    # leaving the id behind makes every peer fetch a bundle for, and encrypt
    # to, a device that will never read anything again; after a few dozen
    # such sessions a first message to the account costs as many bundle
    # fetches. The bundles themselves are left: an orphaned bundle costs a
    # peer nothing once the list no longer names it. Nothing happens before
    # the lists have been seen, since there is nothing to take the id out of.
    #
    # Retired, the device stays off: a list held for our bundle (ListHeld)
    # goes out without it (ReleaseOwnList), and our list's +notify without
    # it is not answered by putting it back (ApplyDevicelist), until the
    # next <Ready>.
    method retireDevice {} {
        if {$Keys eq "" || $accountJid eq ""} return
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

    method PublishDevicelist {p devices {withOptions 1}} {
        # A device a wipe in flight is taking off this list stays off it,
        # whatever list this publish was built from (WipeOwn).
        set devices [lmap d $devices {
            if {$d in [dict getdef $Wiped $p {}]} continue
            set d
        }]
        set labels [expr {$p eq "v2" ? [$self ListLabels $devices] : {}}]
        set item [::xmpp::client::omemo::deviceListToNode $p $devices $labels]
        $self Publish [::xmpp::client::omemo::devicesNode $p] current $item $withOptions 0 \
            [mymethod OnDevicelistPublished $p $devices $labels]
    }

    # The labels our :2 list goes out with: every other device's as it was
    # published (Labels), and this device's own (OwnLabel), signed with its
    # identity key as XEP-0384 has it (labelsig: Sig(IK, utf-8 label),
    # base64), when it has one and is on the list.
    method ListLabels {devices} {
        set labels [dict filter [dict getdef $Labels $accountJid {}] script {dev entry} {
            expr {$dev in $devices}
        }]
        dict unset labels $Device
        set mine [$self OwnLabel]
        # The ratchet signs no 32-byte message (nor 33 beginning 0x05: a key
        # as a profile encodes it); such a label goes out unnamed.
        if {$Keys ne "" && $mine ne "" && $Device in $devices
                && ![catch {tacky::omemo::ratchet store sign $Keys \
                    [encoding convertto utf-8 $mine] -profile v2} sig]} {
            dict set labels $Device [dict create label $mine labelsig [binary encode base64 $sig]]
        }
        return $labels
    }

    # This device's label: the account setting omemo.device_label when the
    # user named the device, else what the client calls itself
    # (-client-name, "Example (Qt)"); at most 53 code points (XEP-0384's
    # recommendation), "" when there is nothing to say.
    method OwnLabel {} {
        set label ""
        catch {set label [$client setting get -key omemo.device_label]}
        if {$label eq ""} { catch {set label [$client cget -client-name]} }
        return [string range $label 0 52]
    }

    # set_device_label -label L: the user's name for this device, kept in the
    # account's settings ("" goes back to the client's name), and our :2 list
    # republished with it (only an OMEMO 2 list carries labels, XEP-0384
    # 0.9) once that list has been read this connection.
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

    # device_label -jid J -device D: this device's own is the one
    # set_device_label keeps (OwnLabel). Another device's is its :2 list's,
    # verified against the identity key pinned for it (DeviceLabel).
    tackymethod device_label {args} {
        set jid [dict get $args -jid]
        set device [dict get $args -device]
        if {$Keys ne "" && $jid eq $accountJid && $device == $Device} {
            return [$self OwnLabel]
        }
        return [$self DeviceLabel $jid $device]
    }

    # The label $jid's :2 list gives $dev, when its labelsig verifies under
    # the device's identity key as its :2 bundle or a :2 message gave it
    # (key_v2, which pins to the device's one key); "" when it has none, the
    # signature fails, or no :2 key is known yet.
    method DeviceLabel {jid dev} {
        if {$Keys eq ""} { return "" }
        set entry [dict getdef [dict getdef $Labels $jid {}] $dev {}]
        set ik [dict getdef [$self Row $jid $dev] key_v2 ""]
        if {$entry eq "" || $ik eq ""} { return "" }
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

    # Recorded only on the ack: a failed or unanswered announce stays looking
    # un-announced, so the next +notify or reconnect republishes it.
    method OnDevicelistPublished {p devices labels withOptions stanza} {
        set node [::xmpp::client::omemo::devicesNode $p]
        if {[xsearch $stanza -get @type] ne "error"} {
            dict set Lists [list $accountJid $p] $devices
            if {$p eq "v2"} { dict set Labels $accountJid $labels }
            if {!$withOptions} { $self MakeNodeOpen $node }
            return
        }
        jlog warn "OMEMO $p device list publish rejected\
            ([xsearch $stanza error -get @type]: [xsearch $stanza error * -gather tag])"
        if {$withOptions} { $self PublishDevicelist $p $devices 0 }
    }

    # =====================================================================
    # Publishing, and opening a node
    # =====================================================================

    # Publish $item as $itemId under $node with an open access model, so peers
    # who are not subscribed to our presence can still read our keys. Servers
    # that reject publish-options get a bare publish, then a node
    # configuration (MakeNodeOpen). $maxItems asks for pubsub#max_items=max,
    # which the :2 bundles node needs to hold one item per device.
    method Publish {node itemId item withOptions maxItems onDone} {
        $client iq request -type set -payload [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
            j publish -node $node {
                j item -id $itemId { j #as-is $item }
            }
            if {$withOptions} {
                j publish-options {
                    j x -ns jabber:x:data -type submit {
                        j field -var FORM_TYPE -type hidden {
                            j value -body "http://jabber.org/protocol/pubsub#publish-options"
                        }
                        j field -var pubsub#access_model { j value -body open }
                        if {$maxItems} {
                            j field -var pubsub#max_items { j value -body max }
                        }
                    }
                }
            }
        }] -command [mymethod OnPublished $Generation $onDone $withOptions $node]
    }

    # A publish's ack, to $onDone unless it is from before a <Disconnect>:
    # the new connection reads the node afresh, and a list's publish is
    # recorded only on its ack (OnDevicelistPublished), a bundle's releases
    # the list held for it (OnBundlePublished), both of which belong to the
    # connection that published.
    method OnPublished {gen onDone withOptions node stanza} {
        if {[$self Stale $gen "publish of $node"]} return
        {*}$onDone $withOptions $stanza
    }

    # Widen a node we just published bare. At the server's default access
    # model it stays unreadable to anyone not subscribed to our presence,
    # which leaves us undiscoverable until we message someone first.
    method MakeNodeOpen {node} {
        $client iq request -type get -payload \
            [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB_OWNER { j configure -node $node }] \
            -command [mymethod OnNodeConfigForm $node]
    }

    method OnNodeConfigForm {node stanza} {
        if {[xsearch $stanza -get @type] eq "error"} {
            jlog warn "$node config fetch rejected ([xsearch $stanza error * -gather tag])"
            return
        }
        set formNode [xsearch $stanza pubsub configure x -ns jabber:x:data -get node]
        if {$formNode eq ""} {
            jlog warn "$node config carries no form; access model left alone"
            return
        }
        set form [::tacky::forms::parse $formNode]
        set access ""
        foreach f [dict get $form fields] {
            if {[dict get $f var] eq "pubsub#access_model"} {
                set access [lindex [dict get $f value] 0]
            }
        }
        if {$access eq "open"} return
        if {$access eq ""} {
            jlog warn "$node config offers no access_model field"
            return
        }
        $client iq request -type set -payload \
            [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB_OWNER {
                j configure -node $node {
                    j #as-is [::tacky::forms::serialize \
                        [::tacky::forms::apply $form {pubsub#access_model open}]]
                }
            }] -command [mymethod OnNodeOpened $node]
    }

    method OnNodeOpened {node stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            jlog debug "$node widened to access_model=open"
            return
        }
        jlog warn "$node access_model=open rejected ([xsearch $stanza error * -gather tag])"
    }

    # =====================================================================
    # Bundles
    # =====================================================================

    # Our bundle: fetch the server's copy first and publish only when it
    # differs, as Conversations does, so a reconnect is not a write. With
    # $holdList our list under $p is not published until this is done
    # (ListHeld, ReleaseOwnList).
    method PublishBundle {p {holdList 0}} {
        if {$Keys eq ""} return
        if {$holdList} { dict set ListHeld $p [dict getdef $ListHeld $p 0] }
        set dev $Device
        $client iq request -type get -payload [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
            j items -node [::xmpp::client::omemo::bundlesNode $p $dev] {
                if {$p eq "v2"} { j item -id $dev }
            }
        }] -command [mymethod AfterFetchOwnBundle $Generation $p $holdList]
    }

    method AfterFetchOwnBundle {gen p holdList stanza} {
        if {[$self Stale $gen "own $p bundle"]} return
        if {$Keys eq ""} return
        set local [$self OwnBundle $p]
        if {[xsearch $stanza -get @type] eq "error"} {
            # No node yet: publish to create it. Anything else (auth, server
            # gone): leave it; the next <Ready> or pre-key use retries.
            if {![llength [xsearch $stanza error item-not-found]]} {
                jlog debug "OMEMO $p own bundle fetch failed\
                    ([xsearch $stanza error * -gather tag]); not publishing"
                if {$holdList} { $self ReleaseOwnList $p }
                return
            }
            $self DoPublishBundle $p $local 1 $holdList
            return
        }
        set server [$self FindBundle $stanza $p $Device]
        if {$server ne "" && ![catch {::xmpp::client::omemo::bundleFromNode $server $p} published]
            && [::xmpp::client::omemo::sameBundle $published $local]} {
            if {$holdList} { $self ReleaseOwnList $p }
            return
        }
        $self DoPublishBundle $p $local 1 $holdList
    }

    # Our bundle as bundleFromNode reads one: the ratchet's keys, with the
    # identity key beside them and each key in its wire form: 0.3's with the
    # 0x05 type byte (raw), OMEMO 2's as the 32 bytes, its identity the
    # Ed25519 form of the same key and its signature OMEMO 2's.
    method OwnBundle {p} {
        set popt [::xmpp::client::omemo::popt $p]
        set b [tacky::omemo::ratchet store bundle $Keys {*}$popt]
        set spk [dict get $b signed_prekey]
        set t [expr {$p eq "v2" ? "" : "\x05"}]
        dict create profile $p \
            identity_key      $t[tacky::omemo::ratchet store identity $Keys {*}$popt] \
            signed_pre_key    $t[dict get $spk key] \
            signed_pre_key_id [dict get $spk id] \
            signature         [dict get $spk signature] \
            prekeys           [lmap k [dict get $b prekeys] {
                dict create id [dict get $k id] key $t[dict get $k key]
            }]
    }

    # The element is built here, once per attempt, so a retry without node
    # options republishes the same thing.
    method DoPublishBundle {p bundle {withOptions 1} {holdList 0}} {
        set dev $Device
        set itemId [expr {$p eq "v2" ? $dev : "current"}]
        set item [::xmpp::client::omemo::bundleToNode $bundle]
        $self Publish [::xmpp::client::omemo::bundlesNode $p $dev] $itemId $item $withOptions \
            [expr {$p eq "v2"}] [mymethod OnBundlePublished $p $bundle $holdList]
    }

    method OnBundlePublished {p bundle holdList withOptions stanza} {
        if {[xsearch $stanza -get @type] ne "error"} {
            if {$Keys eq ""} return
            if {!$withOptions} {
                $self MakeNodeOpen [::xmpp::client::omemo::bundlesNode $p $Device]
            }
            if {$holdList} { $self ReleaseOwnList $p }
            return
        }
        jlog warn "OMEMO $p bundle publish rejected\
            ([xsearch $stanza error -get @type]: [xsearch $stanza error * -gather tag])"
        if {$withOptions} {
            $self DoPublishBundle $p $bundle 0 $holdList
            return
        }
        # Refused twice: the list goes out anyway, as it did before it
        # waited, rather than leave this device off it for good.
        if {$holdList} { $self ReleaseOwnList $p }
    }

    # Our bundle under $p is published (or will not be): the list held for
    # it goes out now if one was waiting, built from the list as it stands
    # then, so a +notify applied meanwhile is in it, with this connection's
    # prunes left out (FlushOwnPrunes) and this device on it unless it was
    # retired (retireDevice).
    method ReleaseOwnList {p} {
        if {![dict exists $ListHeld $p]} return
        set waiting [dict get $ListHeld $p]
        dict unset ListHeld $p
        if {!$waiting || $Keys eq ""} return
        set devices [dict getdef $Lists [list $accountJid $p] {}]
        set pruned [dict getdef $OwnPruned $p {}]
        set out [lmap d $devices { if {$d in $pruned} continue; set d }]
        if {!$Retired && $Device ni $out} { lappend out $Device }
        if {$out ne $devices} { $self PublishDevicelist $p $out }
    }

    # One republish per burst: a run of inbound pre-key messages would
    # otherwise publish the same refilled bundle once per message.
    method SchedulePublishBundle {} {
        if {$RepublishToken ne ""} return
        set RepublishToken [after idle [mymethod FlushPublishBundle]]
    }

    method FlushPublishBundle {} {
        set RepublishToken ""
        foreach p $::xmpp::client::omemo::PROFILES { $self PublishBundle $p }
    }

    # Fetch a peer device's bundle and record it (SetBundle), coalescing
    # concurrent requests. The callback runs as
    #   {*}$cb $jid $device $profile $ok
    # $ok 0 means the device cannot be used this connection: the fetch failed,
    # timed out, produced nothing, or the identity key changed.
    #
    # At most MAX_BUNDLE_FETCHES are on the wire; the rest queue, and a
    # device waiting in the queue holds a send exactly as one being fetched
    # does (ResolvedBundleFetch), so a send waits for its recipients rather
    # than going out without them. $urgent puts the fetch at the head of the
    # queue: what a send is waiting for goes before a warm-up's.
    method FetchBundle {jid dev p cb {urgent 0}} {
        set key [list $jid $dev $p]
        if {[dict exists $BundleWaiters $key]} {
            dict lappend BundleWaiters $key $cb
            set at [lsearch -exact $BundleQueue $key]
            if {$urgent && $at > 0} {
                set BundleQueue [linsert [lreplace $BundleQueue $at $at] 0 $key]
            }
            return
        }
        dict set BundleWaiters $key [list $cb]
        if {$urgent} {
            set BundleQueue [linsert $BundleQueue 0 $key]
        } else {
            lappend BundleQueue $key
        }
        $self PumpBundleFetches
    }

    # Send queued fetches while there is room on the wire. A fetch is on the
    # wire while its timer runs.
    method PumpBundleFetches {} {
        while {[llength $BundleQueue]
                && [dict size $BundleTimers] < $::xmpp::client::omemo::MAX_BUNDLE_FETCHES} {
            set BundleQueue [lassign $BundleQueue key]
            $self SendBundleFetch {*}$key
        }
    }

    method SendBundleFetch {jid dev p} {
        set key [list $jid $dev $p]
        dict set BundleTimers $key [after $::xmpp::client::omemo::BUNDLE_FETCH_TIMEOUT_MS \
            [mymethod OnBundleFetchTimeout $jid $dev $p]]
        set to [expr {$jid eq $accountJid ? {} : [list -to $jid]}]
        $client iq request -type get {*}$to \
            -payload [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
                j items -node [::xmpp::client::omemo::bundlesNode $p $dev] {
                    if {$p eq "v2"} { j item -id $dev }
                }
            }] \
            -command [mymethod OnFetchedBundle $Generation $jid $dev $p]
    }

    # Waiters for a key, removing them and their timer, and sending the next
    # queued fetch in its place. Empty when the deadline already fired them:
    # the reply can still arrive afterwards (and answers a fetch of the same
    # key asked for since, queued or not).
    method TakeBundleWaiters {key} {
        if {[dict exists $BundleTimers $key]} {
            catch {after cancel [dict get $BundleTimers $key]}
            dict unset BundleTimers $key
        }
        set at [lsearch -exact $BundleQueue $key]
        if {$at >= 0} { set BundleQueue [lreplace $BundleQueue $at $at] }
        $self PumpBundleFetches
        if {![dict exists $BundleWaiters $key]} { return [list] }
        set waiters [dict get $BundleWaiters $key]
        dict unset BundleWaiters $key
        return $waiters
    }

    # Well inside the IQ layer's own timeout: a device left pending blocks
    # every OMEMO send to that chat, so give up early and send without it.
    method OnBundleFetchTimeout {jid dev p} {
        set waiters [$self TakeBundleWaiters [list $jid $dev $p]]
        jlog debug "OMEMO bundle fetch $jid/$dev ($p): timed out, giving up"
        dict set Bundles [list $jid $dev $p] failed 1
        if {$jid ne $accountJid} { $self PeerBundleUnavailable $jid $dev $p 0 }
        foreach cb $waiters { {*}$cb $jid $dev $p 0 }
        $self ResolvedBundleFetch $jid
    }

    method OnFetchedBundle {gen jid dev p stanza} {
        # Before the waiters are taken: a stale reply must not answer the
        # new connection's fetch of the same key, which keeps its timer and
        # its waiters for its own reply.
        if {[$self Stale $gen "bundle fetch $jid/$dev ($p)"]} return
        set waiters [$self TakeBundleWaiters [list $jid $dev $p]]
        if {$Keys eq ""} return
        set ok 0
        # Whether the server says there is no such bundle, as against failing
        # to say (a timeout, forbidden, a hiccup) or serving a bad one; and
        # whether we got no bundle at all, as against one that was refused.
        set gone 0
        set unavailable 0
        if {[xsearch $stanza -get @type] eq "error"} {
            jlog debug "OMEMO bundle fetch $jid/$dev ($p): error\
                ([xsearch $stanza error * -gather tag])"
            set gone [expr {[llength [xsearch $stanza error item-not-found]] > 0}]
            set unavailable 1
        } else {
            set bnode [$self FindBundle $stanza $p $dev]
            if {$bnode eq ""} {
                jlog debug "OMEMO bundle fetch $jid/$dev ($p): no bundle in reply"
                set gone 1
                set unavailable 1
            } else {
                set before [$self Fingerprint $jid $dev]
                set rowBefore [$self Row $jid $dev]
                set skipped [list]
                if {[catch {
                    set parsed [::xmpp::client::omemo::bundleFromNode $bnode $p skipped]
                    if {[llength $skipped]} {
                        jlog warn "OMEMO bundle fetch $jid/$dev ($p): ignoring\
                            [llength $skipped] pre-key(s) with an unusable id\
                            ([join $skipped {, }]); [llength [dict get $parsed prekeys]]\
                            left"
                    }
                    $self SetBundle $jid $dev $parsed
                } err opts]} {
                    set ec [dict get $opts -errorcode]
                    if {$ec eq {TACKY_OMEMO UNTRUSTED}} {
                        jlog warn "OMEMO $jid/$dev: its bundle carries another identity key\
                            than the one pinned; refused"
                        if {[$self Row $jid $dev] ne $rowBefore} { $self OnIdentityChanged $jid $dev }
                    } elseif {[lrange $ec 0 1] eq {TACKY_OMEMO EMPTY_BUNDLE}} {
                        # Nothing on our side to fix: that device published a
                        # bundle it never filled in. Skipping it is the whole
                        # story, so it does not need a warning.
                        jlog inform "OMEMO bundle fetch $jid/$dev ($p): $err;\
                            skipping the device"
                    } else {
                        set k [list $jid $dev $p]
                        if {[dict getdef $RefusedBundles $k ""] ne $err} {
                            jlog warn "OMEMO bundle fetch $jid/$dev ($p): $err"
                            dict set RefusedBundles $k $err
                        } else {
                            jlog debug "OMEMO bundle fetch $jid/$dev ($p): $err (again)"
                        }
                        # The bundle is public key material, so it can go in
                        # the log; without it a refusal cannot be diagnosed.
                        # It goes in as the node it is -- the XML stayed in
                        # the stream core, which is where it belongs.
                        jlog debug "OMEMO bundle fetch $jid/$dev ($p): refused $bnode"
                    }
                } else {
                    set ok 1
                    dict unset RefusedBundles [list $jid $dev $p]
                    # A device seen for the first time got a trust row.
                    if {[$self Fingerprint $jid $dev] ne $before} { $self EmitTrustList $jid }
                    jlog debug "OMEMO bundle fetch $jid/$dev ($p): ok"
                }
            }
        }
        if {!$ok} { dict set Bundles [list $jid $dev $p] failed 1 }
        if {$jid ne $accountJid} {
            if {$ok} {
                $self PeerBundleHad $jid $dev $p
            } elseif {$unavailable} {
                $self PeerBundleUnavailable $jid $dev $p $gone
            } else {
                # Refused, not missing: fetching it again changes nothing.
                dict unset SendRefetch [list $jid $dev $p]
            }
        } else {
            if {$gone} {
                $self OwnBundleGone $dev $p
            } elseif {$ok && [dict exists $OwnNew [list $dev $p]]} {
                catch {after cancel [dict get $OwnNew [list $dev $p] token]}
                dict unset OwnNew [list $dev $p]
                if {[dict exists $OwnGone [list $dev $p]]} {
                    catch {after cancel [dict get $OwnGone [list $dev $p]]}
                    dict unset OwnGone [list $dev $p]
                }
            } elseif {[dict exists $OwnGone [list $dev $p]]} {
                # Anything but the server's word that it is not there -- a
                # bundle, a bad bundle, another error -- starts over.
                catch {after cancel [dict get $OwnGone [list $dev $p]]}
                dict unset OwnGone [list $dev $p]
            }
        }
        foreach cb $waiters { {*}$cb $jid $dev $p $ok }
        $self ResolvedBundleFetch $jid
    }

    # A peer's device whose bundle could not be had (PeerBundleUnavailable)
    # is left out of sends (Plan) until its bundle is set; these
    # get it back when it appears. A bundle the server said is not there
    # ($gone) is asked for again shortly, a few times (PEER_BUNDLE_RECHECK_MS),
    # and any such device is fetched once more by a send that finds no one
    # else to encrypt to (RefetchForSend), instead of the send failing on a
    # device that had only not published yet.
    method PeerBundleUnavailable {jid dev p gone} {
        set key [list $jid $dev $p]
        dict set BundleUnavailable $key [dict exists $SendRefetch $key]
        dict unset SendRefetch $key
        if {!$gone} return
        set tries [dict getdef $PeerGone $key tries 0]
        if {[dict getdef $PeerGone $key token ""] ne ""} return
        if {$tries >= $::xmpp::client::omemo::PEER_BUNDLE_RECHECKS} return
        dict set PeerGone $key [dict create tries [expr {$tries + 1}] \
            token [after [expr {$::xmpp::client::omemo::PEER_BUNDLE_RECHECK_MS << $tries}] \
                [mymethod RecheckPeerBundle $jid $dev $p]]]
    }

    method PeerBundleHad {jid dev p} {
        set key [list $jid $dev $p]
        dict unset BundleUnavailable $key
        dict unset SendRefetch $key
        if {[dict exists $PeerGone $key]} {
            catch {after cancel [dict get $PeerGone $key token]}
            dict unset PeerGone $key
        }
    }

    method RecheckPeerBundle {jid dev p} {
        set key [list $jid $dev $p]
        if {![dict exists $PeerGone $key]} return
        dict set PeerGone $key token ""
        # Off the list since: nobody asks for it.
        if {$dev ni [dict getdef $Lists [list $jid $p] {}]} return
        $self FetchBundle $jid $dev $p [list apply {args {}}]
    }

    # A send to $chatJid under the profiles $ps found no device to encrypt
    # to. Those of its listed devices whose bundle could not be had are
    # fetched again, once for each failure that was not a send's own
    # fetch, and so is one still being fetched waited for: returns whether
    # the send should wait (TACKY_OMEMO_NOT_READY) rather than fail, the
    # answers waking it as any fetch does (ResolvedBundleFetch).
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
                    $self FetchBundle $chatJid $dev $p [list apply {args {}}] 1
                    set wait 1
                }
            }
        }
        return $wait
    }

    # Another device of ours has no bundle under $p: the server answered
    # item-not-found, or a :2 node without its item. Such a device cannot be
    # encrypted to by anyone under $p, and leaving it listed has every peer
    # fetch its bundle on every first message -- one reinstall at a time, an
    # account's lists grow to a hundred devices. So it is taken off our $p
    # list, conservatively:
    #   - only on the server's word that the bundle is not there, never on a
    #     fetch that failed or timed out, or a bundle that did not verify;
    #   - only when a second fetch, STALE_OWN_RECHECK_MS later, says the same,
    #     so a device that has just listed itself and not yet published its
    #     bundle is not caught in between;
    #   - never this device, and only from the profile whose bundle is gone
    #     (a device may speak one profile and not the other).
    # A device that is still in use is not lost by a mistake here: it puts
    # itself back on the list the next time it connects, as every client
    # does when it is missing from its own list.
    #
    # What this does not catch is the other kind of stale device, the one
    # whose bundle is still there because nothing ever deletes it -- a
    # reinstalled app's old device. That one is told apart by when it was
    # last heard from (PruneIdleOwn).
    method OwnBundleGone {dev p} {
        if {$dev == $Device} return
        set key [list $dev $p]
        # A device that has just logged in lists itself before it publishes
        # its bundle: asked again in a few seconds, a few times, before the
        # slow recheck that may take it off the list. Until it is had, it has
        # no key, so the trust list could show it but nobody could trust it.
        set tries [dict getdef $OwnNew $key tries 0]
        if {[dict getdef $OwnNew $key token ""] eq "" && $tries < $::xmpp::client::omemo::NEW_OWN_RECHECKS} {
            dict set OwnNew $key [dict create tries [expr {$tries + 1}] \
                token [after [expr {$::xmpp::client::omemo::NEW_OWN_RECHECK_MS << $tries}] \
                    [mymethod RecheckNewOwn $dev $p]]]
        }
        if {![dict exists $OwnGone $key]} {
            dict set OwnGone $key [after $::xmpp::client::omemo::STALE_OWN_RECHECK_MS \
                [mymethod RecheckOwnBundle $dev $p]]
            return
        }
        # A recheck still waiting to go out: this is not the second word yet.
        if {[dict get $OwnGone $key] ne ""} return
        dict unset OwnGone $key
        $self PruneOwnDevice $dev $p
    }

    method RecheckNewOwn {dev p} {
        set key [list $dev $p]
        if {![dict exists $OwnNew $key]} return
        dict set OwnNew $key token ""
        if {$dev ni [dict getdef $Lists [list $accountJid $p] {}]} return
        $self FetchBundle $accountJid $dev $p [list apply {args {}}]
    }

    method RecheckOwnBundle {dev p} {
        set key [list $dev $p]
        if {![dict exists $OwnGone $key]} return
        dict set OwnGone $key ""
        $self FetchBundle $accountJid $dev $p [list apply {args {}}]
    }

    # Take $dev off our $p list. The prunes of one burst go out as one
    # publish, and every later prune's publish this connection leaves the
    # earlier ones out too, so one not yet acknowledged is not put back.
    method PruneOwnDevice {dev p {why ""}} {
        if {![dict exists $Lists [list $accountJid $p]]} return
        if {$dev ni [dict get $Lists [list $accountJid $p]]} return
        if {$why eq ""} { set why "has no $p bundle" }
        jlog inform "OMEMO our device $dev $why; taking it off our $p device list"
        dict lappend OwnPruned $p $dev
        if {$OwnPruneToken eq ""} {
            set OwnPruneToken [after idle [mymethod FlushOwnPrunes]]
        }
    }

    method FlushOwnPrunes {} {
        set OwnPruneToken ""
        if {$Keys eq ""} return
        dict for {p pruned} $OwnPruned {
            set key [list $accountJid $p]
            if {![dict exists $Lists $key]} continue
            # Our bundle under $p still going out: the prune waits for it,
            # as a list that adds this device does, and ReleaseOwnList puts
            # it out.
            if {[dict exists $ListHeld $p]} {
                dict set ListHeld $p 1
                continue
            }
            set devices [lmap d [dict get $Lists $key] {
                if {$d in $pruned} continue
                set d
            }]
            if {$devices eq [dict get $Lists $key]} continue
            # The server's list may not have this device yet (its republish
            # is in flight): what goes out has it, as that republish's has.
            set own $Device
            if {$own ni $devices && !$Retired} { lappend devices $own }
            $self PublishDevicelist $p $devices
        }
    }

    # Our other devices on our $p list, as just applied, that have gone
    # OWN_IDLE_DAYS without a sign of life are taken off it: a reinstall
    # leaves its old device listed with its bundle in place, so nothing
    # else ever removes it, and every peer's first message fetches its
    # bundle and encrypts to it (reports/OMEMO_issues.md §10: an account
    # with 108 devices). A device's sign of life is the latest of
    #   - last_active: its latest message that decrypted here, dated by
    #     the stamp we can vouch for (SentAt, the archive's), else now;
    #   - first_seen: when this device first had its row read a message,
    #     or, for a row a bundle made and nothing has stamped yet, when it
    #     was first asked after (NoteSeen, here): a fresh install watches
    #     OWN_IDLE_DAYS before it judges anyone, and
    #     an old message read from the archive does not make a device
    #     look idle to a device that has only just started to watch;
    #   - when we last took it off our lists for this (IdlePrunedAt): a device that put itself back is in use, and is
    #     left alone for as long again, instead of being pruned at every
    #     connect and republishing itself in answer.
    # Never this device, never one without a row (nothing is known of
    # it), and the prunes of both lists go out as one publish each
    # (PruneOwnDevice). A device in use that reads and never writes to us
    # can be caught, and puts itself back when it next connects, as for a
    # gone bundle.
    method PruneIdleOwn {p devices} {
        set now [clock seconds]
        $self NoteSeen $accountJid $now
        # The window counts the time this device watched, not the time it was
        # away (NoteWatching): back after 90 days offline it would otherwise
        # take off our lists every other device that was in use meanwhile,
        # before the archive could show it. With no record of when it last
        # watched (the first start of a build that keeps one) nothing is
        # judged this connection.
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
            # own republish coming back, or the device putting itself back.
            if {$p in [dict getdef $OwnIdle $dev {}]} continue
            set row [dict get $rows $dev]
            set alive [expr {max([dict get $row last_active], [dict get $row first_seen])}]
            # The mark of a prune this connection (off the other list) is no
            # sign of life.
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
            # What no list names any more and is older than the window is
            # forgotten, so the setting does not grow with every reinstall.
            dict for {dev at} $pruned {
                if {$at < $cutoff} { dict unset pruned $dev }
            }
            catch {$store commit [list [::tacky::core::storage::op_module_put_text $accountId \
                $::xmpp::client::omemo::OWN_MODULE idle $pruned]]}
        }
    }

    # How long this device was away before this connection, for PruneIdleOwn:
    # the time from when it was last known connected (StoreWatched, at a
    # disconnect, a connect or a prune) to this connect; -1 when no such
    # time was ever stored (an install from before it was, or a fresh one).
    # What our other devices did in that gap was not seen here, and the
    # archive that would show it is read only after the first list applies.
    method NoteWatching {} {
        set now [clock seconds]
        if {[catch {$store module_get_text $accountId $::xmpp::client::omemo::OWN_MODULE watched} at]
                || ![string is wide -strict $at] || $at <= 0} {
            set AwayFor -1
        } else {
            set AwayFor [expr {max(0, $now - $at)}]
        }
        $self StoreWatched
    }

    method StoreWatched {} {
        catch {$store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            $::xmpp::client::omemo::OWN_MODULE watched [clock seconds]]]}
    }

    # device -> when PruneIdleOwn last took it off our lists (unix seconds).
    method IdlePrunedAt {} {
        if {[catch {$store module_get_text $accountId $::xmpp::client::omemo::OWN_MODULE idle} v]
                || [catch {dict size $v}]} {
            return [dict create]
        }
        return [dict filter $v script {dev at} {
            expr {[string is integer -strict $dev] && [string is wide -strict $at]}
        }]
    }

    method CancelOwnGone {} {
        dict for {key tok} $OwnGone { catch {after cancel $tok} }
        set OwnGone [dict create]
        set OwnPruned [dict create]
        set OwnIdle [dict create]
        catch {after cancel $OwnPruneToken}
        set OwnPruneToken ""
    }

    # The <bundle/> for $dev in a pubsub reply or event. Legacy has one node
    # per device whose item is "current"; :2 has one node whose items are the
    # devices, so there the item id has to match.
    method FindBundle {stanza p dev} {
        foreach path {{pubsub items item} {event items item}} {
            foreach item [xsearch $stanza {*}$path] {
                if {$p eq "v2"} {
                    set id [xsearch $item -get @id]
                    if {$id ne "" && $id != $dev} continue
                }
                set found [xsearch $item bundle -ns [::xmpp::client::omemo::ns $p]]
                if {[llength $found]} { return [lindex $found 0] }
            }
        }
        return ""
    }

    # Once nothing is in flight for a peer, wake the sends parked on it. Also
    # on the failure path: if the last device fetched is the one that failed,
    # nothing else would fire and the row would wait for the next connection.
    method ResolvedBundleFetch {jid} {
        dict for {key waiters} $BundleWaiters {
            if {[lindex $key 0] eq $jid} return
        }
        if {$jid eq $accountJid} {
            $client bus publish omemo:<SelfReady>
        } else {
            $client bus publish omemo:<SessionReady> -jid $jid
            $self WakeRoomsOf $jid
        }
    }

    # A peer became sendable-to (a session was built by an inbound key
    # exchange or a heal). Suppressed while fetches for that peer are still
    # out: encrypt needs every device warm, so an early tick would only drive a
    # retry that is still not ready.
    method NotifySessionReady {jid} {
        $self ResolvedBundleFetch $jid
    }

    # =====================================================================
    # The account: devices, trust, sessions
    # =====================================================================
    #
    # What decides, over the ratchet, whose key a device is pinned to, whom
    # a message goes to and what one that came in means. Trust is Blind
    # Trust Before Verification: a device is undecided until the user
    # decides, and an undecided one is encrypted to while blind trust is on
    # and no device of that peer has been verified; a key that changes makes
    # the device compromised until the user accepts the new one.
    #
    # Blind trust follows the server's device list: what it encrypts to is
    # every undecided device the peer's list names, and the list is what the
    # peer's server serves. A server (or whoever runs it) that adds a device
    # of its own to the list, with a bundle of its own, is encrypted to under
    # blind trust until the user verifies a device of that peer; that is the
    # bargain BTBV makes, and verifying one device is what ends it.

    # What we know of a device (its row, see the header; "" for nothing),
    # and a change of it, written through.
    method Row {jid dev} { dict getdef $Devs $jid $dev {} }
    method PutRow {jid dev row} {
        if {$row ne ""} {
            dict set Devs $jid $dev $row
        } elseif {[dict exists $Devs $jid $dev]} {
            dict unset Devs $jid $dev
        }
        $self Save [list device $jid $dev]
    }

    # The fingerprint a device is shown by: its key's hex, as clients show
    # it; ours for this device, "" while no key has been seen.
    method Fingerprint {jid dev} {
        if {$Keys ne "" && $jid eq $accountJid && $dev == $Device} { return [$self own_fingerprint] }
        dict getdef [$self Row $jid $dev] key ""
    }

    # Every device of $jid we know -- a row's, then a listed one's whose key
    # is not in yet -- as
    #   {device trust active fingerprint new_fingerprint proven listed
    #    first_seen last_active}
    # active: on a list as last fetched; listed: the profiles it is listed
    # under now; proven: those it has shown it speaks, kept for good.
    method Devices {jid} {
        set rows [dict getdef $Devs $jid {}]
        set listed {}
        foreach p $::xmpp::client::omemo::PROFILES {
            foreach dev [dict getdef $Lists [list $jid $p] {}] { dict lappend listed $dev $p }
        }
        lmap dev [dict keys [dict merge $rows $listed]] {
            set row [dict getdef $rows $dev {}]
            dict create device $dev trust [dict getdef $row trust undecided] \
                active [dict exists $listed $dev] fingerprint [$self Fingerprint $jid $dev] \
                new_fingerprint [dict getdef $row new_key ""] proven [dict getdef $row proven {}] \
                listed [dict getdef $listed $dev {}] first_seen [dict getdef $row first_seen 0] \
                last_active [dict getdef $row last_active 0]
        }
    }

    # Stamp $now as the first sighting of every row of $jid that has none
    # (one a bundle made and no message has touched), so a device is never
    # judged by age on data we do not have (PruneIdleOwn).
    method NoteSeen {jid now} {
        set saves {}
        dict for {dev row} [dict getdef $Devs $jid {}] {
            if {[dict get $row first_seen]} continue
            dict set Devs $jid $dev first_seen $now
            lappend saves [list device $jid $dev]
        }
        if {[llength $saves]} { $self Save {*}$saves }
    }

    # Blind Trust Before Verification in one predicate. Once the user has
    # verified a device of a peer they have shown they care about this
    # contact, and the rest are not trusted on sight any more: leaving that
    # out turns BTBV into trusting everything for ever.
    method Usable {jid dev verified} {
        switch -- [$self trustOf $jid $dev] {
            trusted { return 1 }
            untrusted - compromised { return 0 }
        }
        expr {[$self blind_trust] && !$verified}
    }

    # A device trusted blind (trust -blind 1) is not one the user verified,
    # and does not end blind trust for the rest.
    method AnyVerified {jid} {
        dict for {dev row} [dict getdef $Devs $jid {}] {
            if {[dict get $row trust] eq "trusted" && ![dict getdef $row blind 0]} { return 1 }
        }
        return 0
    }

    # The new-device prompt. A device of a contact's, or another of ours,
    # whose key has just come in (its row made: a bundle that verified, or a
    # key exchange) and that waits for the user -- undecided, and not taken
    # by blind trust (it is off, or a device of that JID is verified, so
    # Usable leaves the device out) -- is told once as <NewDevice>, with its
    # fingerprint and the versions it speaks, for the host to ask: trust,
    # trust blind, or decline. A list fetched again makes no row, so it
    # prompts nothing; a device the user forgot (forget_inactive) and that
    # comes back is a first sighting again. `pull -event <NewDevice>` tells
    # every device still waiting (PromptWaiting), for a host that was not
    # there to ask.
    method NewRowMade {jid dev} {
        set k [list $jid $dev]
        $self RetryDecisions $jid $dev
        if {[dict exists $PendingBlind $k]} {
            dict unset PendingBlind $k
            set row [$self Row $jid $dev]
            if {[dict get $row trust] eq "trusted"} { $self PutRow $jid $dev [dict replace $row blind 1] }
        }
        if {![$self DeviceWaits $jid $dev]} return
        if {[llength [$self ListedProfiles $jid $dev]]} {
            $self EmitNewDevice $jid $dev
        } else {
            dict set Unannounced $k 1
        }
    }

    # A list of $jid is in: the devices it names whose keys came in before
    # it did are told now.
    method PromptListed {jid devices} {
        dict for {k _} $Unannounced {
            lassign $k j dev
            if {$j ne $jid || $dev ni $devices} continue
            dict unset Unannounced $k
            if {[$self DeviceWaits $jid $dev]} { $self EmitNewDevice $jid $dev }
        }
    }

    # Whether $jid/$dev waits for the user's word: a key in, undecided, not
    # this device, and blind trust not deciding for it.
    method DeviceWaits {jid dev} {
        if {$Keys eq "" || ($jid eq $accountJid && $dev == $Device)} { return 0 }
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

    # Every device still waiting for the user (of $only, or of everyone), as
    # <NewDevice>: listed, or of a JID whose lists are not in yet this
    # connection (a host asking at its start, before they are fetched).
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

    # The session with a device under profile $p, from memory or the store;
    # "" when there is none. One that does not load is none: the next
    # message heals it.
    method Session {jid dev {p legacy}} {
        set key [list $jid $dev $p]
        if {[dict exists $Sessions $key]} { return [dict get $Sessions $key] }
        if {$Keys eq ""} { return "" }
        set bytes [$store module_get $accountId $::xmpp::client::omemo::MODULE session/$p/$jid/$dev]
        if {$bytes eq ""} { return "" }
        if {[catch {tacky::omemo::ratchet session from_bytes $bytes} sess]} {
            jlog warn "OMEMO $p session with $jid/$dev does not load ($sess); taken as none"
            return ""
        }
        dict set Sessions $key $sess
        return $sess
    }

    # $sess in place of the session with a device under $p, "" for none; the
    # one it replaces is let go. Saving it is the caller's (Save session).
    method SetSession {jid dev sess {p legacy}} {
        set key [list $jid $dev $p]
        if {[dict exists $Sessions $key] && [dict get $Sessions $key] ne $sess} {
            tacky::omemo::ratchet session free [dict get $Sessions $key]
        }
        if {$sess eq ""} { dict unset Sessions $key } else { dict set Sessions $key $sess }
    }

    # A session started from a device's bundle, under the bundle's profile,
    # in place of the one there is (how a heal re-keys where there is none,
    # or one under another identity) once it is built: a bundle the ratchet
    # refuses raises and leaves the old session as it was.
    method StartSession {jid dev bundle} {
        set p [dict get $bundle profile]
        set sess [tacky::omemo::ratchet session initiate $Keys {*}[BundleOpts $bundle] \
            {*}[::xmpp::client::omemo::popt $p]]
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
            key [::xmpp::client::omemo::raw [dict get $bundle signed_pre_key]] \
            signature [dict get $bundle signature]]
        set opts [list -identity [::xmpp::client::omemo::raw [dict get $bundle identity_key]] -signed_prekey $spk]
        set pks [dict get $bundle prekeys]
        if {[llength $pks]} {
            binary scan [tacky::crypto::random 4] Iu r
            set pk [lindex $pks [expr {$r % [llength $pks]}]]
            lappend opts -prekey [dict create id [dict get $pk id] key [::xmpp::client::omemo::raw [dict get $pk key]]]
        }
        return $opts
    }

    # The session with oneself under $p: this device is a recipient of every
    # message, so that a note to oneself from an account with no other
    # device is sealed like any other. Started from our own bundle as any
    # client would start one, but without a one-time pre-key: nothing here
    # reads our own messages back (OnMessage and decryptForwarded take our
    # own sid's as the echo they are), so none is spent on it.
    method SelfSession {{p legacy}} {
        set sess [$self Session $accountJid $Device $p]
        if {$sess ne ""} { return $sess }
        return [$self StartSession $accountJid $Device [dict replace [$self OwnBundle $p] prekeys {}]]
    }

    # A bundle fetched for a device: checked, its key pinned at first sight,
    # and kept for the sessions to start from (Bundles). Raises
    #   {TACKY_OMEMO CRYPTO}     the signed pre-key's signature does not
    #                           verify under the bundle's identity key; nothing
    #                           is recorded, so a forged first bundle cannot
    #                           choose the pin
    #   {TACKY_OMEMO UNTRUSTED}  the key is not the one pinned for the device,
    #                           and is recorded as its new key (KeyChanged:
    #                           an undecided device is now compromised, a
    #                           trusted or untrusted one keeps the user's
    #                           decision), or the device already was
    #                           compromised
    method SetBundle {jid dev bundle} {
        set p [dict get $bundle profile]
        set ik [::xmpp::client::omemo::raw [dict get $bundle identity_key]]
        # Under 0.3 over the key in its 0x05 form, as every OMEMO 0.3 client
        # signs (XEdDSA); under OMEMO 2 over the 32 bytes, Ed25519 under the
        # identity in its Ed25519 form.
        set spk [::xmpp::client::omemo::raw [dict get $bundle signed_pre_key]]
        if {$p ne "v2"} { set spk \x05$spk }
        if {[catch {tacky::omemo::ratchet verify $ik $spk [dict get $bundle signature] \
                {*}[::xmpp::client::omemo::popt $p]} ok] || !$ok
                || [catch {::xmpp::client::omemo::pinOf $p $ik} key]} {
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
            # A trust the user chose before the key was in (`trust`) is the
            # new row's from the start, whichever fetch brought the bundle.
            set pending [$self TakePendingTrust $jid $dev]
            set row [dict create key $key trust [expr {$pending eq "" ? "undecided" : $pending}] \
                new_key "" proven {} first_seen 0 last_active 0]
        }
        set made [expr {[$self Row $jid $dev] eq ""}]
        if {$p ni [dict get $row proven]} { dict lappend row proven $p }
        # The key as OMEMO 2 publishes it, which its labelsig is checked
        # under (DeviceLabel): a peer's Ed25519 key may have its sign bit
        # set, so the pin's own conversion is not it.
        if {$p eq "v2"} { dict set row key_v2 [binary encode hex $ik] }
        if {$row ne [$self Row $jid $dev]} { $self PutRow $jid $dev $row }
        if {$made} { $self NewRowMade $jid $dev }
        dict set Bundles [list $jid $dev $p] [dict create bundle $bundle failed 0 used 0]
        if {$pending ne ""} {
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state $pending
            $self EmitTrustList $jid
        }
    }

    # The trust the user chose for $jid/$dev before its key was in, taken
    # (so it is applied once), or "" when there is none. Never recorded as
    # verified (NoteVerified): the user chose it without seeing the
    # fingerprint of the key that then came.
    method TakePendingTrust {jid dev} {
        set k [list $jid $dev]
        if {![dict exists $PendingTrust $k]} { return "" }
        set state [dict get $PendingTrust $k]
        dict unset PendingTrust $k
        return $state
    }

    # Whom a message for $jids goes to, and under which profile each: every
    # usable device of $jids and of this account, this device among them,
    # under $ps, the profiles the chat's mode allows (best first: ModeOf).
    # Usable: listed, and trusted or undecided under blind trust (Usable).
    # Each device gets the best profile it is listed under (OMEMO 2 over
    # 0.3), so a device on both lists gets only the :2 key; and this device
    # the best profile any other got. Never partial: a usable device with no session and no
    # bundle yet holds the whole message, since one left out of the header
    # gets a message it can never read; one whose bundle could not be had
    # this connection is left out rather than hold it -- and is not written
    # under another profile instead. The downgrade rule: under a mode that
    # allows OMEMO 2, a device proven to speak it (Downgraded) whose :2 list
    # no longer names it is not written in 0.3, whatever its legacy list
    # says. Returns {status S ...}:
    #   ok              targets {{jid device profile session} ...}, and left
    #                   {{jid device why} ...}: devices left out on purpose,
    #                   why `downgrade` (the rule above) or `legacy_only` (a
    #                   device on the legacy list alone, under modern)
    #   not_ready       missing_device_lists {{jid profile} ...},
    #                   missing_bundles {{jid device profile} ...}: fetch
    #                   them and try again
    #   no_recipients   unreached {jid ...}, left: peers named none of whose
    #                   devices can be reached. Each peer is reached or
    #                   nothing is wrapped, and our own devices alone do not
    #                   make a send
    method Plan {jids ps} {
        set peers [lsearch -all -inline -not -exact $jids $accountJid]
        set targets {}
        set left {}
        set missingLists {}
        set missingBundles {}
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
            set devs {}
            foreach p $ps {
                foreach dev [dict get $Lists [list $jid $p]] {
                    if {$dev ni $devs} { lappend devs $dev }
                }
            }
            if {"legacy" ni $ps} {
                # Modern: what the legacy list alone names is not reached.
                foreach dev [dict getdef $Lists [list $jid legacy] {}] {
                    if {$dev ni $devs && !($jid eq $accountJid && $dev == $Device)} {
                        lappend left [list $jid $dev legacy_only]
                    }
                }
            }
            foreach dev $devs {
                if {$jid eq $accountJid && $dev == $Device} continue
                # The best profile it is listed under; past OMEMO 2 to 0.3
                # only for a device not proven to speak OMEMO 2 whose :2
                # bundle could not be had (a listing alone proves nothing).
                set p ""
                foreach q $ps {
                    if {$dev ni [dict get $Lists [list $jid $q]]} continue
                    set p $q
                    if {$q ne "v2" || [$self Session $jid $dev v2] ne ""
                            || ![dict getdef $Bundles [list $jid $dev v2] failed 0]} break
                }
                if {$p eq "legacy" && "v2" in $ps && [$self Downgraded $jid $dev]} {
                    lappend left [list $jid $dev downgrade]
                    continue
                }
                if {![$self Usable $jid $dev $verified]} continue
                set sess [$self Session $jid $dev $p]
                set slot [list $jid $dev $p]
                if {$sess eq ""} {
                    if {[dict getdef $Bundles $slot failed 0]} continue
                    if {[dict getdef $Bundles $slot bundle ""] eq ""} {
                        lappend missingBundles $slot
                        continue
                    }
                    dict set Bundles $slot used 1
                    if {[catch {$self StartSession $jid $dev [dict get $Bundles $slot bundle]} sess]} {
                        # A bundle that will not build a session will not on a
                        # retry either: the device is left out rather than hold
                        # every message to this peer.
                        jlog warn "OMEMO $jid/$dev ($p): no session from its bundle: $sess"
                        dict set Bundles $slot failed 1
                        continue
                    }
                    if {$p eq "legacy"} { $self LegacyStarted $jid $dev out $NoticeChat }
                }
                lappend targets [list $jid $dev $p $sess]
            }
        }
        if {[llength $missingLists] || [llength $missingBundles]} {
            return [dict create status not_ready missing_device_lists $missingLists \
                missing_bundles $missingBundles]
        }
        # This device rides in the element the others get, the best of them
        # when there are two (no element just for ourselves); alone, under
        # the best profile allowed.
        set used [lmap t $targets { lindex $t 2 }]
        set p0 [lindex $ps 0]
        foreach q $ps { if {$q in $used} { set p0 $q; break } }
        lappend targets [list $accountJid $Device $p0 [$self SelfSession $p0]]
        foreach l $left {
            lassign $l jid dev why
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

    # An OMEMO 0.3 session came into being with $jid's device $dev where it
    # had none: started by a send's plan (direction out, Plan) or by the
    # device's key exchange (in, DoDecrypt). Told to $chat as a notice
    # (omemo:<LegacySession>, message.tcl "Notices") when $chat's mode is
    # auto, so the user sees a device written in 0.3 where OMEMO 2 was
    # possible: one that speaks OMEMO 2 reached in 0.3, or a new 0.3-only
    # device. Not under legacy or modern (the user chose), not for our own
    # devices (no chat's recipient), not for a send that is no message (a
    # call's seal, a JET key: $chat ""), and never for an OMEMO 2 session.
    method LegacyStarted {jid dev direction chat} {
        if {$chat eq "" || $jid eq $accountJid} return
        if {[$self ModeOf $chat] ne "auto"} return
        $client bus publish omemo:<LegacySession> -chat $chat -jid $jid \
            -device $dev -direction $direction
    }

    # Whether a device of $jid is proven to speak OMEMO 2 (a :2 bundle that
    # verified, a :2 message that decrypted: its row's `proven`, kept for
    # good) and yet cannot be written in it now: its :2 list, as fetched,
    # no longer names it, or names it with no bundle to be had and no
    # session. Such a device is not written in 0.3 instead (Plan): a server
    # withholding its :2 keys is the attack that would choose the downgrade.
    method Downgraded {jid dev} {
        if {"v2" ni [dict getdef [$self Row $jid $dev] proven {}]} { return 0 }
        set key [list $jid v2]
        if {![dict exists $Lists $key]} { return 0 }
        if {$dev ni [dict get $Lists $key]} { return 1 }
        return [expr {[dict getdef $Bundles [list $jid $dev v2] failed 0]
            && [$self Session $jid $dev v2] eq ""}]
    }

    # Wrap $material -- a payload's key material from `payload seal`, or a
    # key transport's key -- for the targets of a Plan under profile $p:
    # the <key/> dicts of encFromNode, each session saved. A :2 key names
    # the JID it is for (its <keys/> group); a 0.3 one names none.
    method Wrap {targets p material} {
        set keys {}
        set saves {}
        foreach t $targets {
            lassign $t jid dev q sess
            if {$q ne $p} continue
            set w [tacky::omemo::ratchet session encrypt_key $sess $Keys $material]
            dict set Answered [list $jid $dev $p] 1
            lappend keys [dict create device $dev kex [dict get $w prekey] \
                jid [expr {$p eq "v2" ? $jid : ""}] data [dict get $w bytes]]
            lappend saves [list session $jid $dev $p]
        }
        if {[llength $saves]} { $self Save {*}$saves }
        return $keys
    }

    # An empty OMEMO message for one device over the session there is with
    # it under $p: what a heal, a heartbeat and the answer to a key exchange
    # all are. Under 0.3 empty key material, as the ratchet's heartbeat is,
    # and a random <iv/>, which the 0.3 element carries in its header and
    # some readers refuse one without; under OMEMO 2 the 32 zero bytes
    # XEP-0384 has an empty message encrypt, and no <iv/>, which :2 has
    # not. No <payload/> is what marks it.
    method EmptyMessage {jid dev {p legacy}} {
        set material [expr {$p eq "v2" ? $::xmpp::client::omemo::V2_EMPTY : ""}]
        set w [tacky::omemo::ratchet session encrypt_key [$self Session $jid $dev $p] $Keys $material]
        dict set Answered [list $jid $dev $p] 1
        $self Save [list session $jid $dev $p]
        dict create profile $p sender_device $Device payload "" \
            iv [expr {$p eq "v2" ? "" : [tacky::crypto::random 12]}] \
            keys [list [dict create device $dev kex [dict get $w prekey] \
                jid [expr {$p eq "v2" ? $jid : ""}] data [dict get $w bytes]]]
    }

    # A heal's re-key: the session with a device started again from a bundle
    # fetched since it broke -- the bundle that made the broken session is no
    # evidence of anything -- and the empty message that has the peer adopt
    # it. {status ok enc E}, or a status saying why not (untrusted, not_ready:
    # no fresh bundle). A bundle the ratchet refuses raises, the old session
    # left in place.
    #
    # Where there is a session it is started over in place (RestartSession),
    # its state kept as the ratchet's previous one: what sets a heal off
    # (crypto, and the GAP and PREKEY Unwrap reads as crypto) is refused
    # before anything of it is checked, so anyone can send one, and a heal
    # that threw the session away would lose every message the peer sends
    # under it until our key exchange reaches them. Kept, such a message
    # still opens, and the session it opens on is current again. A session
    # under another identity than the bundle's is replaced (StartSession):
    # the bundle is the device's word now, and trust has had its say on it.
    method Rekey {jid dev p} {
        if {$jid eq $accountJid && $dev == $Device} { return {status self} }
        if {[$self trustOf $jid $dev] in {untrusted compromised}} { return {status untrusted} }
        set slot [list $jid $dev $p]
        if {[dict getdef $Bundles $slot bundle ""] eq "" || [dict getdef $Bundles $slot used 0]} {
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

    # One <encrypted/> (encFromNode's dict) from $jid through the ratchet, and
    # what it means. $when is when it was sent as we can vouch for it (unix
    # seconds, 0 for now): the sender device's last activity. Raises for an
    # element that is not one (malformed: dropped). Returns
    #   status              ok, not_for_us (no key for this device; or ours,
    #                       which nothing here reads back), untrusted (it
    #                       came under another key than the one pinned:
    #                       key_changed), duplicate (read before),
    #                       no_session, crypto (both: heal; crypto also for
    #                       a message too far ahead of its chain or a key
    #                       exchange on a pre-key we do not hold, the
    #                       ratchet's GAP and PREKEY), payload (the key
    #                       opened, the payload did not: altered on the way,
    #                       the session is fine), unlisted (a key exchange from
    #                       a device the sender does not list, not read)
    #   sender_device sender_fingerprint sender_trust
    #   refused             with crypto, the ratchet's word when it refused
    #                       before checking anything (gap, prekey), or
    #                       internal for a fault of the ratchet's own, which
    #                       is not healed; else empty
    #   trust_changed       its row was made or changed what trust_list shows
    #   key_changed         it came under another key than the one pinned
    #   is_key_transport    no payload; `key` the material it carried
    #   plaintext           the payload's bytes
    #   session_established a key exchange built the session
    #   session_new         ... where the device had no session under the
    #                       profile before (LegacyStarted)
    #   bundle_changed      a one-time pre-key was spent and refilled: republish
    #   heartbeat_due       53 read since we last sent the device a key
    #   ack_due             a key exchange nothing sent since has answered:
    #                       until the sender reads something of ours it repeats
    #                       the exchange in everything it sends
    method Unwrap {jid enc when} {
        set dev [dict get $enc sender_device]
        set p [dict get $enc profile]
        set popt [::xmpp::client::omemo::popt $p]
        if {![string is entier -strict $dev] || $dev <= 0 || $dev > 0x7fffffff} {
            error "sender device $dev is no device id"
        }
        set d [dict create status ok sender_device $dev sender_fingerprint "" sender_trust "" \
            refused "" trust_changed 0 key_changed 0 is_key_transport 0 plaintext "" key "" \
            session_established 0 session_new 0 bundle_changed 0 heartbeat_due 0 ack_due 0]
        set mine ""
        foreach k [dict get $enc keys] {
            # A :2 key names the JID it is for, which must be ours.
            if {[dict get $k device] != $Device} continue
            set for [dict get $k jid]
            if {$p eq "v2" ? ![catch {jid norm $for} n] && $n eq [jid norm $accountJid]
                    : $for in [list "" $accountJid]} {
                set mine $k
                break
            }
        }
        if {$mine eq "" || ($jid eq $accountJid && $dev == $Device)} {
            return [dict set d status not_for_us]
        }
        if {[dict get $mine data] eq ""} { error "an empty <key/>" }
        set row [$self Row $jid $dev]
        set rowBefore $row
        set pending ""
        dict set d sender_fingerprint [dict getdef $row key ""]
        # A device's trust does not decide what is read (upstream tacky
        # e316811, as Conversations does): a message from an untrusted,
        # compromised or undecided device opens like any other under the
        # key pinned for it, and its row is flagged (senderUntrusted). What
        # comes under another key than the pin is still not read (below).
        set kex [dict get $mine kex]
        set sess [$self Session $jid $dev $p]
        if {$sess eq "" && !$kex} { return [dict set d status no_session] }
        # What a plain message moves is its session's chain: kept aside, so
        # a move the store could not take is undone (below), as a key
        # exchange's is from `kept`.
        set sessBefore [expr {$kex ? "" : [tacky::omemo::ratchet session to_bytes $sess]}]
        # A key exchange from a device we have neither a row nor a session
        # for makes both, under an id the sender chose: only a device the
        # sender's list names may. While that list is unknown (a message
        # read before it, the archive's above all) the device is provisional,
        # PROVISIONAL_MAX of them per JID, and the list forgets those it does
        # not name when it comes (ApplyDevicelist).
        set provisional 0
        if {$kex && $sess eq "" && $row eq ""} {
            set listKey [list $jid $p]
            if {[dict exists $Lists $listKey]} {
                if {$dev ni [dict get $Lists $listKey]} { return [dict set d status unlisted] }
            } elseif {[dict size [dict getdef $Provisional $jid {}]] >= $::xmpp::client::omemo::PROVISIONAL_MAX} {
                return [dict set d status unlisted]
            } else {
                set provisional 1
            }
        }
        # A key exchange may start the session over and spends a pre-key, and
        # the key it claims is checked against the pin only once the ratchet
        # has read it: what it moves is kept aside until then.
        if {$kex} {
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
                    # identity than the session's, and moved nothing. Under
                    # another key than the pin, it is the key change below;
                    # under the pin, the session was the stale one, and the
                    # exchange starts a session afresh.
                    set key [::xmpp::client::omemo::pinOf $p \
                        [tacky::omemo::ratchet session prekey_identity [dict get $mine data] {*}$popt]]
                    if {$row ne "" && [dict get $row key] ne $key} {
                        if {![$self AutoAcceptKey $jid $dev $key]} {
                            set changed [$self KeyChanged $jid $dev $key]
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
        set saves [list [list session $jid $dev $p]]
        set remote [tacky::omemo::ratchet session remote_identity $sess]
        set key [::xmpp::client::omemo::pinOf $p $remote]
        if {$row ne "" && [dict get $row key] ne $key && [$self AutoAcceptKey $jid $dev $key]} {
            # Taken under blind trust: the old key's sessions went with it,
            # and the one just read under the new key is the device's now.
            $self SetSession $jid $dev $sess $p
            set row [$self Row $jid $dev]
            dict set d trust_changed 1
        }
        if {$row ne "" && [dict get $row key] ne $key} {
            # Another identity under this device id: nothing of it stays, and
            # the key is recorded, never pinned (KeyChanged).
            lassign $kept storeBytes sessBytes
            tacky::omemo::ratchet store free $Keys
            set Keys [tacky::omemo::ratchet store from_bytes $storeBytes]
            $self SetSession $jid $dev [expr {$sessBytes eq "" ? "" : [tacky::omemo::ratchet session from_bytes $sessBytes]}] $p
            set changed [$self KeyChanged $jid $dev $key]
            return [dict replace $d status untrusted sender_trust [$self trustOf $jid $dev] \
                trust_changed $changed key_changed $changed sender_fingerprint $key]
        }
        if {$row eq ""} {
            set pending [$self TakePendingTrust $jid $dev]
            set row [dict create key $key trust [expr {$pending eq "" ? "undecided" : $pending}] \
                new_key "" proven [list $p] first_seen 0 last_active 0]
            dict set d trust_changed 1
        } elseif {$p ni [dict get $row proven]} {
            # Shown on the trust list only when no list says so already.
            dict lappend row proven $p
            if {$dev ni [dict getdef $Lists [list $jid $p] {}]} { dict set d trust_changed 1 }
        }
        if {$p eq "v2"} { dict set row key_v2 [binary encode hex [::xmpp::client::omemo::raw $remote]] }
        dict set d sender_fingerprint $key
        dict set d sender_trust [dict get $row trust]
        dict set d heartbeat_due [tacky::omemo::ratchet session wants_heartbeat $sess]
        if {$kex} {
            lappend saves ratchet
            dict set d session_established 1
            # A session where there was none under this profile (not one
            # started over: a heal, a restart).
            dict set d session_new [expr {[lindex $kept 1] eq ""}]
            # A new exchange (the session just made or started over, which
            # spends a pre-key) wants answering whatever we sent before; a
            # repeat, only when nothing has gone back since.
            if {[lindex $kept 1] eq "" || [dict get $r used_prekey]} {
                dict unset Answered [list $jid $dev $p]
            }
            dict set d ack_due [expr {![dict exists $Answered [list $jid $dev $p]]}]
            if {[dict get $r used_prekey] && [tacky::omemo::ratchet store refill_prekeys $Keys]} {
                dict set d bundle_changed 1
            }
        }
        set material [dict get $r key_material]
        if {[dict get $enc payload] eq ""} {
            dict set d is_key_transport 1
            dict set d key $material
        } elseif {[catch {tacky::omemo::ratchet payload open $material [dict get $enc iv] \
                [dict get $enc payload] {*}$popt} pt]} {
            dict set d status payload
        } else {
            dict set d plaintext $pt
        }
        if {[dict get $d status] eq "ok"} { set row [$self Active $row $when] }
        if {$row ne [$self Row $jid $dev]} {
            dict set Devs $jid $dev $row
            lappend saves [list device $jid $dev]
        }
        # The ratchet has moved in memory; if the store will not take the
        # move, memory goes back to what the store holds, or the two part
        # ways for good (every later message off a chain the next start does
        # not have). Raised as a storage failure, not a malformed message.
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
            if {$pending ne ""} { dict set PendingTrust [list $jid $dev] $pending }
            return -code error -errorcode {TACKY_OMEMO STORAGE} \
                "what the message moved could not be stored, and is undone: $err"
        }
        if {$rowBefore eq ""} { $self NewRowMade $jid $dev }
        # The device has been heard: a heal's run of resends starts over.
        dict unset HealResends [list $jid $dev $p]
        if {$provisional} {
            dict set Provisional $jid $dev $p
            $self FetchDevicelist $jid $p [list apply {args {}}]
        }
        return $d
    }

    # $row with a message read from its device at $when (0, or a time ahead
    # of now, is now): last_active moves forward only, and only by
    # ACTIVE_STEP; a row with no first sighting has it now.
    method Active {row when} {
        set now [clock seconds]
        if {$when <= 0 || $when > $now} { set when $now }
        if {![dict get $row first_seen]} { dict set row first_seen $now }
        set last [dict get $row last_active]
        if {!$last || $when - $last >= $::xmpp::client::omemo::ACTIVE_STEP} { dict set row last_active $when }
        return $row
    }

    # Forget a device of $jid: under $p its session and the bundle held for
    # it, with no profile everything, its row too, so that the next sighting
    # of the id is a first one. The heal window and the answered exchange
    # were the dropped session's, and go with it.
    method ForgetDevice {jid dev {p ""}} {
        foreach q [expr {$p eq "" ? {legacy v2} : [list $p]}] {
            dict unset Bundles [list $jid $dev $q]
            dict unset HealAt [list $jid $dev $q]
            dict unset HealResends [list $jid $dev $q]
            dict unset Answered [list $jid $dev $q]
            $self SetSession $jid $dev "" $q
            $self Save [list session $jid $dev $q]
        }
        if {$p eq ""} { $self PutRow $jid $dev "" }
    }

    # Sign $bytes as this device (XEP-0384's Sig(IK, data)): chatsync's
    # sealed items and drafts keys.
    method sign {bytes} { tacky::omemo::ratchet store sign $Keys $bytes }

    # Whether $sig is $jid/$dev's signature over $bytes, under the identity
    # key we hold for it (our own for this device): ok, bad, or unknown when
    # no key is held for it yet.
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

    # A device of $jid claims $key, which is not the one pinned for it, while
    # blind trust still decides for $jid (on, and no device of $jid
    # verified): the key is taken, as Conversations takes one under BTBV (the
    # user, 2026-10-12: "Yes for now let's use Conversations behaviour"). A
    # device the user never looked at -- undecided, trusted blind, or
    # compromised by an earlier change -- is no more to be believed under
    # its old key than a device that appears under a new id, which blind
    # trust encrypts to on sight, so stopping at the change protected
    # nothing and left every reinstall of a peer's client compromised for
    # good, with nothing in the hosts to accept it. As accept_identity does:
    # the old key's sessions and bundles go under both profiles and the
    # device starts over undecided under $key. Refused (0, nothing changed)
    # once the user has verified a device of $jid, and for a device the user
    # trusted after checking it or refused: KeyChanged keeps those decisions.
    # 1 when the key was taken.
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

    # A device of $jid claims $key, which is not the one pinned for it.
    # The key is never pinned here: it is recorded as the device's new_key,
    # for the user to accept (accept_identity), and the trust is what the
    # user decided -- an undecided device, which blind trust alone was
    # encrypting to, becomes compromised; a trusted or untrusted one keeps
    # the user's choice, still pinned to its old key, so whoever can send
    # from the peer's JID or serve its bundle cannot undo that choice with a
    # key of their own. Whether the row changed.
    method KeyChanged {jid dev key} {
        set row [$self Row $jid $dev]
        set trust [dict get $row trust]
        if {$trust eq "undecided"} { set trust compromised }
        set new [dict replace $row trust $trust new_key $key]
        if {$new eq $row} { return 0 }
        $self RetryDecisions $jid $dev
        jlog warn "OMEMO $jid/$dev: identity key changed; [expr {$trust eq [dict get $row trust]
            ? "still $trust, the new key recorded" : "now $trust"}]"
        $self PutRow $jid $dev $new
        return 1
    }

    # A device's key changed (KeyChanged): surface it. <FingerprintChanged>
    # carries the key it now claims; <TrustChanged> is told when it made the
    # device compromised, which is sticky until accept_identity.
    method OnIdentityChanged {jid dev} {
        set row [$self Row $jid $dev]
        $client emit omemo <FingerprintChanged> -jid $jid -device $dev \
            -fingerprint [dict getdef $row new_key ""]
        if {[dict getdef $row trust ""] eq "compromised"} {
            $client emit omemo <TrustChanged> -jid $jid -device $dev -state compromised
        }
        $self EmitTrustList $jid
    }

    # A peer's list, and the list of each room it reads, which holds its
    # rows too.
    method EmitTrustList {jid} {
        $client emit omemo <TrustList> -jid $jid -trustList [$self trust_list -jid $jid]
        # A trust decision or a list moves the versions a send would use.
        $self RefreshChatState $jid
        dict for {room st} $Rooms {
            if {[dict exists $st members $jid]} {
                $client emit omemo <TrustList> -jid $room -trustList [$self trust_list -jid $room]
                # The room's status counts its members' keys.
                $self EmitRoomStatus $room
            }
        }
    }

    # =====================================================================
    # Outgoing
    # =====================================================================

    # The <encrypted/> nodes of a message to $chatJid, in wire order, or
    # raise:
    #   TACKY_OMEMO_NOT_READY  a device list or bundle is being fetched; the
    #                         caller keeps the row pending and retries on
    #                         omemo:<SessionReady> / <DevicelistResolved> /
    #                         <SelfReady>.
    #   TACKY_OMEMO_TERMINAL   no fetch would help; the send has failed.
    # Each device gets one key, under the best profile it speaks that the
    # chat's mode allows (Plan): the :2 element for those on a :2 list, ours
    # this device included, and the 0.3 one for those on a legacy list
    # alone -- the double envelope (EncryptDual), the 0.3 element first,
    # each under its own payload key, when the devices are mixed; one
    # element otherwise. Under 0.3 the body text is what is encrypted: it
    # has no envelope, so `extra` -- the nodes an envelope carries beside the
    # body, a XEP-0447 share, a <replace/> -- goes nowhere, and message.tcl's
    # BuildMessageStanza puts the pointers beside the ciphertext, the 0.3
    # convention. Under OMEMO 2 the payload is a XEP-0420 envelope holding
    # the body and `extra` (SceSeal). A room's chat (room@service?join) goes
    # to PlanRoom, which chooses the members; its envelope is addressed to
    # the room.
    method encrypt_message {chatJid plaintext {extra {}}} {
        # The chat a 0.3 session the plan starts is told in (LegacyStarted).
        try {
            if {[string match {*\?join} $chatJid]} {
                set to [::xmpp::client::omemo::roomOf $chatJid]
                set NoticeChat "$to?join"
                set r [$self PlanRoom $to [$self ModeProfiles $to]]
            } else {
                set to [jid bare $chatJid]
                set NoticeChat $to
                set r [$self PlanWith $chatJid [$self ModeProfiles $chatJid]]
            }
        } finally {
            set NoticeChat ""
        }
        set out {}
        set ps [lsort -unique [lmap t [dict get $r targets] { lindex $t 2 }]]
        foreach p {legacy v2} {
            if {$p ni $ps} continue
            if {$p eq "v2"} {
                set sealed [tacky::omemo::ratchet payload seal [$self SceSeal \
                    [list [j body -ns $::xmpp::client::omemo::NS_CLIENT -body $plaintext] {*}$extra] \
                    $to] -profile v2]
            } else {
                set sealed [tacky::omemo::ratchet payload seal [encoding convertto utf-8 $plaintext]]
            }
            set keys [$self Wrap [dict get $r targets] $p [dict get $sealed key_material]]
            lappend out [::xmpp::client::omemo::encToNode [dict create profile $p \
                sender_device $Device keys $keys iv [dict getdef $sealed iv ""] \
                payload [dict get $sealed ciphertext]]]
        }
        return $out
    }

    # One <encrypted/> node under OMEMO 0.3 alone, for what has nowhere to
    # put an envelope: the DTLS fingerprint of a call (calls.tcl), opened by
    # decryptElement. Raises as encrypt_message does, and
    # {TACKY_OMEMO_TERMINAL MODE} for a chat set to OMEMO 2 alone.
    method encrypt {chatJid plaintext {extra {}}} {
        set sealed [tacky::omemo::ratchet payload seal [encoding convertto utf-8 $plaintext]]
        set r [$self LegacyPlan $chatJid]
        set keys [$self Wrap [dict get $r targets] legacy [dict get $sealed key_material]]
        return [::xmpp::client::omemo::encToNode [dict create profile legacy \
            sender_device $Device keys $keys iv [dict get $sealed iv] \
            payload [dict get $sealed ciphertext]]]
    }

    # The plan of a send that only OMEMO 0.3 can carry (encrypt,
    # keyTransport): refused when the chat's mode is modern.
    method LegacyPlan {chatJid} {
        set room [string match {*\?join} $chatJid]
        set bare [expr {$room ? [::xmpp::client::omemo::roomOf $chatJid] : [jid bare $chatJid]}]
        if {"legacy" ni [$self ModeProfiles $bare]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL MODE} \
                "$bare is set to OMEMO 2 alone, and this is sent under OMEMO 0.3"
        }
        if {$room} { return [$self PlanRoom $bare legacy] }
        return [$self PlanWith $chatJid legacy]
    }

    # The XEP-0420 envelope an OMEMO 2 payload seals, as bytes: $content
    # in <content/> (a message's body, as jabber:client, and its extras; a
    # PTE item's payload), with the affixes XEP-0384 asks for -- <rpad/>
    # (the length hidden), <from/> our bare JID, <to/> the bare JID it is
    # for ($to: the peer, or the room), <time/> -- which the ratchet then
    # vouches for (Contract B, ::tacky::xmpp::sce).
    method SceSeal {content to} {
        set env [::tacky::xmpp::sce::wrap $content -to $to -from $accountJid -time 1 -rpad 1]
        return [::tacky::xmpp::sce::serialize $env]
    }

    # The plan (Plan) for $chatJid's devices and ours under $ps, or raise as
    # encrypt_message does. A device list still to come is fetched and
    # holds the send, ours included; so are missing bundles, which jump the
    # queue. A peer reached by no device is asked for its bundles once more
    # before the send fails (RefetchForSend).
    method PlanWith {chatJid ps} {
        if {$Keys eq ""} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "OMEMO account not initialised yet"
        }
        set chatJid [jid bare $chatJid]
        # Raises while a list of the peer's is to come, or when none names
        # a device; our own lists and the plan take every profile allowed,
        # so our devices are reached whichever the peer's speak.
        $self ProfilesFor $chatJid $ps
        foreach p $ps {
            if {![dict exists $Lists [list $accountJid $p]]} {
                $self FetchDevicelist $accountJid $p [list apply {args {}}]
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
        # No one, perhaps only because a device had not published its
        # bundle when we asked: ask once more before giving up.
        if {[$self RefetchForSend $chatJid $ps]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "fetching keys for $chatJid again"
        }
        if {[llength [lsearch -all -index 2 -exact [dict get $r left] downgrade]]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL DOWNGRADE} \
                "no usable recipients for $chatJid: its OMEMO 2 keys are withheld"
        }
        return -code error -errorcode TACKY_OMEMO_TERMINAL "no usable recipients for $chatJid"
    }

    # Fetch what a Plan said is missing; bundles at the head of the queue
    # when $urgent (a send waits for them).
    method FetchMissing {r urgent} {
        foreach entry [dict get $r missing_device_lists] {
            lassign $entry jid p
            $self FetchDevicelist $jid $p [list apply {args {}}]
        }
        foreach entry [dict get $r missing_bundles] {
            lassign $entry jid dev p
            $self FetchBundle $jid $dev $p [list apply {args {}}] $urgent
        }
    }

    # A key-transport message for $peerBare's devices (XEP-0396, JET over
    # OMEMO): an <encrypted/> with no payload whose wrapped key is a fresh
    # $keyLen-byte file key, the IV in the header's <iv/>, which only OMEMO
    # 0.3's element has (LegacyPlan). Returns {enc NODE key K iv V}: the
    # node goes in the Jingle <security/>, K and V seal the file
    # (tacky::omemo::media_encrypt_with). Readiness is `encrypt`'s.
    method keyTransport {peerBare {keyLen 16}} {
        set key [tacky::crypto::random $keyLen]
        set iv [tacky::crypto::random 12]
        set r [$self LegacyPlan [jid bare $peerBare]]
        set keys [$self Wrap [dict get $r targets] legacy $key]
        return [dict create enc [::xmpp::client::omemo::encToNode [dict create profile legacy \
            sender_device $Device keys $keys iv $iv payload ""]] key $key iv $iv]
    }

    # The inverse, on a peer's <security/>: the key-transport <encrypted/> is
    # opened with the rules a message gets (DoDecrypt: same session, same
    # trust decisions, records written), and the transported key and the
    # header's IV come back with the sealing device and its trust. Returns
    # {status ok key K iv V device D trust T fingerprint F}, or {status S
    # reason R device D ...} for one that would not open: not_for_us (no key
    # for this device, a session ping for another), untrusted, duplicate,
    # no_session/crypto (which DoDecrypt does not heal for a key transport,
    # see there), not_ready, refused (malformed).
    method openKeyTransport {encNode peerJid} {
        set peer [jid bare $peerJid]
        if {$Keys eq ""} {
            return [dict create status not_ready \
                reason "OMEMO account not initialised yet" device ""]
        }
        set r [$self DoDecrypt $encNode $peer 0]
        if {$r eq ""} {
            return [dict create status refused reason "<encrypted/> refused" device ""]
        }
        lassign $r kind key fp p dev reason
        if {$kind eq "plaintext"} {
            return [dict create status refused \
                reason "a message with a body, not a key transport" device $dev fingerprint $fp]
        }
        if {$kind ne "keytransport" || $key eq ""} {
            # DoDecrypt folds every status of a payload-less element into
            # `keytransport` with an empty key (not_for_us, no_session,
            # crypto: nothing to show, nothing to heal); Unwrap's own word,
            # kept in KtStatus, is what the caller wants to know.
            set reason [expr {$KtStatus ne "" ? $KtStatus : $kind}]
            return [dict create status $reason reason $reason device $dev fingerprint $fp]
        }
        return [dict create status ok key $key iv [dict get [::xmpp::client::omemo::encFromNode $encNode] iv] \
            device $dev fingerprint $fp trust [$self trustOf $peer $dev]]
    }

    # Whether OMEMO can protect something for $peerJid right now: the
    # extension is real, the identity is loaded, and the chat has not been
    # switched off. tacky_calls asks this before it announces its device in a
    # JMI message, since announcing one promises to open what comes back.
    method usable {peerJid} {
        return [expr {$HaveExtension && $Keys ne "" && [$self IsEnabled $peerJid]}]
    }

    # Whether a call with $peerJid, whose client announced an OMEMO device in
    # its JMI message, is sealed: as `usable`, except that the default does
    # not turn it off. The announcement is the peer saying it has OMEMO, so
    # a device list the server withholds (the default's "no", IsEnabled) is
    # not taken over it: the call fails closed rather than going out in the
    # clear. Only the user's switch turns it off.
    method usableAnnounced {peerJid} {
        if {!$HaveExtension || $Keys eq ""} { return 0 }
        set v [$self ExplicitChoice $peerJid]
        if {$v ne ""} { return $v }
        return 1
    }

    # The trust in one device of a peer, or "" for one never seen (which is
    # undecided where it counts: Usable).
    method trustOf {peerJid dev} {
        if {$Keys eq ""} { return "" }
        dict getdef [$self Row [jid bare $peerJid] $dev] trust ""
    }

    # Whether the device that sent a row read under key $fp is one the user
    # does not trust now (message.tcl's Message.untrusted_sender): the device
    # holding $fp as its pin -- among $jid's when it is a bare JID we hold
    # devices of (a 1:1 peer, ourselves), else among every JID's (a room's
    # row names an occupant, not a real JID) -- is not Usable: untrusted,
    # compromised, or undecided while blind trust does not decide for its
    # JID (off, or a device of it verified). 0 for a key no device holds any
    # more (forgotten, or replaced by accept_identity): nothing to say of it.
    method senderUntrusted {jid fp} {
        if {$Keys eq "" || $fp eq ""} { return 0 }
        set jids [expr {[dict exists $Devs $jid] ? [list $jid] : [dict keys $Devs]}]
        foreach j $jids {
            dict for {dev row} [dict get $Devs $j] {
                if {[dict getdef $row key ""] ne $fp} continue
                return [expr {![$self Usable $j $dev [$self AnyVerified $j]]}]
            }
        }
        return 0
    }

    # An <encrypted/> carried by something other than a <message/> -- the
    # DTLS fingerprint of a call, in tacky_calls -- opened with the rules a
    # message gets: the same session, the same trust decisions, the same heal
    # for a session the peer could not reach. The result names the sealing
    # device and its trust, which is what a "verified" badge is made of.
    method decryptElement {encNode peerJid} {
        set peer [jid bare $peerJid]
        if {$Keys eq ""} {
            return [dict create status not_ready \
                reason "OMEMO account not initialised yet" device ""]
        }
        set r [$self DoDecrypt $encNode $peer 0]
        if {$r eq ""} {
            return [dict create status refused reason "<encrypted/> refused" device ""]
        }
        lassign $r kind body fp p dev why
        if {$kind ne "plaintext"} {
            set reason [expr {$body ne "" ? $body : $kind}]
            return [dict create status $kind reason $reason device $dev fingerprint $fp]
        }
        return [dict create status ok plaintext $body device $dev fingerprint $fp \
            trust [$self trustOf $peer $dev]]
    }

    # -- XEP-0477: OMEMO 2 as a PTE mechanism ---------------------------------
    #
    # An item of a pubsub node encrypted for someone (XEP-0477 Pubsub
    # Targeted Encryption, pte.tcl): the OMEMO 2 element a 1:1 message to
    # $targetJid would carry under mode modern -- the same devices (theirs
    # and ours), the same trust, the same fetches -- whose XEP-0420
    # envelope holds $payloadNode as its <content/> (no <body/>), <to/> the
    # target, <from/> us. Wrapped in <encrypted xmlns='urn:xmpp:pte:0'
    # by='<our bare JID>' type='urn:xmpp:omemo:2'/>. Raises as
    # encrypt_message does (TACKY_OMEMO_NOT_READY, TACKY_OMEMO_TERMINAL): an
    # item is never sent under OMEMO 0.3, which has no envelope to hold it,
    # so a target whose devices speak only 0.3 is unreachable.
    method encrypt_item {targetJid payloadNode} {
        set target [jid bare $targetJid]
        set r [$self PlanWith $target v2]
        set sealed [tacky::omemo::ratchet payload seal \
            [$self SceSeal [list $payloadNode] $target] -profile v2]
        set keys [$self Wrap [dict get $r targets] v2 [dict get $sealed key_material]]
        return [::xmpp::client::pte::wrap [jid bare $accountJid] $::xmpp::client::pte::OMEMO2 \
            [::xmpp::client::omemo::encToNode [dict create profile v2 sender_device $Device \
                keys $keys iv "" payload [dict get $sealed ciphertext]]]]
    }

    # The payload node of a PTE item under OMEMO 2 that $fromJid published
    # (the pubsub service's owner: a contact's PEP, or ours), opened with
    # the rules a message from $fromJid gets (DoDecrypt: the session, trust,
    # heal and heartbeat, records written) and its envelope's affixes
    # checked (<from/> $fromJid; <to/> us, or for an item of ours whomever
    # it names). `by` must name $fromJid. One-shot by nature: the ratchet
    # consumes the message key, so the same item opens once on each device
    # and a second open is {TACKY_PTE duplicate} -- a reader keeps what it
    # read, as XEP-0477 §4 says. Errors: {TACKY_PTE MALFORMED|TYPE|BY} for
    # the wrapper, TACKY_OMEMO_NOT_READY with no identity yet, and
    # {TACKY_PTE <reason>} when the element does not open (not_for_us,
    # crypto, untrusted, malformed, duplicate, refused, ...).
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
        if {[::xmpp::client::omemo::profileOf $enc] ne "v2"} {
            return -code error -errorcode {TACKY_PTE MALFORMED} "no OMEMO 2 <encrypted/> inside"
        }
        if {$Keys eq ""} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY "OMEMO account not initialised yet"
        }
        set r [$self DoDecrypt $enc $peer 0 0 [expr {$peer eq [jid norm $accountJid] ? "*" : ""}]]
        if {$r eq ""} {
            return -code error -errorcode {TACKY_PTE refused} "<encrypted/> refused"
        }
        lassign $r kind body fp p dev reason content
        if {$kind ne "plaintext"} {
            set why [expr {$reason ne "" ? $reason : $kind}]
            return -code error -errorcode [list TACKY_PTE $why] "the item does not open here: $why"
        }
        if {$body ne "" || [llength $content] != 1} {
            return -code error -errorcode {TACKY_PTE MALFORMED} "the envelope holds no single payload"
        }
        return [lindex $content 0]
    }

    # The profiles of $ps (best first) that $chatJid lists a device under.
    # A list still unknown is fetched and holds the send
    # (TACKY_OMEMO_NOT_READY); a peer with none is TACKY_OMEMO_TERMINAL.
    method ProfilesFor {chatJid {ps ""}} {
        if {$ps eq ""} { set ps $::xmpp::client::omemo::PROFILES }
        set unknown [list]
        set out [list]
        foreach p $ps {
            if {![dict exists $Lists [list $chatJid $p]]} {
                lappend unknown $p
                $self FetchDevicelist $chatJid $p [list apply {args {}}]
                continue
            }
            if {[llength [dict get $Lists [list $chatJid $p]]]} { lappend out $p }
        }
        if {[llength $unknown]} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "device list fetch in flight for $chatJid ($unknown)"
        }
        if {![llength $out]} {
            return -code error -errorcode TACKY_OMEMO_TERMINAL \
                "no devices on $chatJid's [join $ps { or }] device lists"
        }
        return $out
    }

    # =====================================================================
    # Incoming
    # =====================================================================

    # The <encrypted/> child of a stanza to read, or "" when it has none in
    # either OMEMO namespace. A dual-stack sender puts one of each in a
    # message, legacy first, so the first in document order is the wrong
    # rule; this is the old stack's (reports/OMEMO_issues.md §6):
    #   - two of one namespace: refused;
    #   - the :2 one when it holds a key for this device (its rid, in the
    #     <keys/> group for our bare JID), else the legacy one when that
    #     does, else the :2 one, whose "not for this device" is the answer;
    #   - a :2 one that does not parse (no header, a bad sid, bad base64) is
    #     returned as it is, to fail as malformed: stepping around it to the
    #     legacy one would let whoever broke it choose the downgrade.
    # Only the element returned is ever decrypted, so when it fails the other
    # is not tried either. A refusal still returns an element -- the message
    # is OMEMO, and message.tcl reads anything beside it as sealed -- marked
    # `refused` on the node dict, which nothing serialises, and which
    # DoDecrypt answers with the malformed-wire result.
    method FindEncrypted {stanza} {
        set byProfile [dict create]
        foreach n [xsearch $stanza encrypted] {
            set p [::xmpp::client::omemo::profileOf $n]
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
        if {[catch {::xmpp::client::omemo::encFromNode $v2} enc]
                || ![string is integer -strict [dict get $enc sender_device]]
                || [$self KeyedForUs $enc]} {
            return $v2
        }
        if {![catch {::xmpp::client::omemo::encFromNode $legacy} enc] && [$self KeyedForUs $enc]} {
            return $legacy
        }
        return $v2
    }

    # Whether a parsed <encrypted/> (encFromNode) carries a key for this
    # device: under :2 in the group for our bare JID, under legacy anywhere.
    method KeyedForUs {enc} {
        if {$Keys eq ""} { return 0 }
        set v2 [expr {[dict get $enc profile] eq "v2"}]
        foreach k [dict get $enc keys] {
            if {[dict get $k device] ne $Device} continue
            if {!$v2} { return 1 }
            if {![catch {jid norm [dict get $k jid]} to] && $to eq [jid norm $accountJid]} {
                return 1
            }
        }
        return 0
    }

    # A message encrypted with a method this client cannot read (XEP-0380):
    # {namespace name} of the method, or "". Asked of a message with no
    # <encrypted/> of ours. Either the sender says so -- an <encryption/>
    # hint naming the method -- or the message carries a payload element
    # that is one (an OpenPGP <openpgp/>, a legacy PGP <x/>, an OMEMO 1
    # <encrypted/>), or, for OTR, which has no element, a body that is an
    # OTR data message or a fragment of one ("?OTR:" or "?OTR,"; a query
    # "?OTRv3?" is a request in clear and stays text). A node this module
    # built (it carries `decrypted` or `unreadable`) is never one. The hint
    # is the sender's word and a server could add one; all it can make of a
    # cleartext message is a notice in place of its text, which is the safe
    # direction (XEP-0380, "Security Considerations").
    method ForeignEncryption {stanza} {
        if {[dict exists $stanza decrypted] || [dict exists $stanza unreadable]} { return "" }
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
            # marker) hides nothing; it gets no notice.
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

    # The message the chat gets for one it cannot read: its routing and
    # server-side children, and in place of the sender's fallback body a
    # notice naming the method. `unreadable` on the node dict (never
    # serialised, like `decrypted`) is what tacky_message stores as the
    # row's `encryption`: `unreadable:<namespace>`.
    method SynthesiseUnreadable {origStanza ns name} {
        set children [list [dict create tag body tail {} children {} ns {} attrs {} \
            body "\[$name\] This message is encrypted with $name, which this client cannot read."]]
        foreach c [dict get $origStanza children] {
            if {[::xmpp::client::omemo::inTable $::xmpp::client::omemo::SERVER_SIDE $c]
                    || [::xmpp::client::omemo::inTable $::xmpp::client::omemo::PEER_SIGNALS $c]} {
                lappend children $c
            }
        }
        return [dict create tag message body {} tail {} children $children \
            ns [dict get $origStanza ns] attrs [dict get $origStanza attrs] \
            unreadable unreadable:$ns]
    }

    # Called from client.tcl's message chain. Returns 1 if the stanza was
    # OMEMO (claimed). The decrypt path synthesises a plaintext <message/> and
    # hands it straight to tacky_message, not back into the chain.
    method OnMessage {stanza} {
        # A bounce (type='error') is our own message coming back with the
        # server's complaint: its <encrypted/> is ours, keyed for the peer
        # and for us, and read as the peer's it names a device of the peer
        # that does not exist, a broken session, and a heal against a bundle
        # that is not there. It is message.tcl's (the failed send); nothing
        # here is to be decrypted, healed or answered.
        if {[xsearch $stanza -get @type] eq "error"} { return 0 }
        set encNode [$self FindEncrypted $stanza]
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
        set peerJid [expr {$from eq "" ? $accountJid : [jid bare $from]}]
        # A room's private message is its occupant's (PmSender), never the
        # room's own JID's.
        set room [$self PmRoom $stanza]
        # The stranger rule (message.tcl StrangerBlocked, MEDIA.md §5.4)
        # before anything is read: a 1:1 <encrypted/> from a bare JID we have
        # no subscription with is not decrypted -- decrypting it would build
        # a session, write a trust row, answer the key exchange with an
        # empty message (ack_due -> Heartbeat -> SendEmpty, which goes to
        # the wire without passing message.tcl) and heal an undecryptable
        # one with a bundle fetch and a key transport, each a reply that
        # confirms the account and this device to whoever sent it, and
        # ratchet state spent per sender. It goes to message.tcl as it is,
        # sealed, where the rule drops it and tells it once as <Blocked>,
        # exactly as a plaintext stranger's. Our own copies (a sent carbon,
        # our other device's message) are never a stranger's, and a room's
        # private message is judged by the room, as message.tcl judges it.
        if {$room eq "" && $peerJid ne $accountJid && [$self StrangerBlocked $peerJid $stanza]} {
            jlog debug "OMEMO: <encrypted/> from $peerJid not read: no subscription and messages_from_strangers is off"
            $client message OnMessage $stanza
            return 1
        }
        # No <header/>, or a sid that is no device id: nothing to open it
        # with, but a message the sender meant us to see does not vanish
        # with a log line either. The chat gets the `malformed` placeholder,
        # as a room message does (decryptRoomMessage); a room's private
        # message is told under the occupant's room JID, as unknown_sender.
        if {![string is integer -strict $sid] || $sid <= 0} {
            jlog warn "OMEMO: invalid sid '$sid'; a placeholder in its place" -stanza $stanza
            lassign [Malformed $encNode] kind body fp p dev reason
            set extra [expr {$room ne "" ? [list -room $room] : {}}]
            $client emit omemo <DecryptFailed> \
                -jid [expr {$room ne "" ? $from : $peerJid}] -device $dev \
                -reason $reason -text $body {*}$extra
            $client message OnMessage [$self SynthesisePlain $stanza $body "" $p {} $reason]
            return 1
        }
        if {$Keys eq ""} {
            # No identity (a new account still reading its lists, a build
            # without the ratchet): nothing can be keyed for a device that
            # has published no keys. The chat gets the placeholder, not
            # silence.
            jlog warn "OMEMO: no identity yet; message not for this device" -stanza $stanza
            lassign [Failed not_for_us "" [::xmpp::client::omemo::profileOf $encNode] $sid] \
                kind body fp p dev reason
            $client emit omemo <DecryptFailed> -jid $peerJid -device $dev \
                -reason $reason -text $body
            $client message OnMessage [$self SynthesisePlain $stanza $body "" $p {} $reason]
            return 1
        }
        if {$room ne ""} {
            set peerJid [$self PmSender $room $stanza 0]
            if {$peerJid eq ""} {
                lassign [Failed unknown_sender "" [::xmpp::client::omemo::profileOf $encNode] $sid] \
                    kind body fp p dev reason
                $client emit omemo <DecryptFailed> -jid $from -device $dev \
                    -reason $reason -text $body -room $room
                $client message OnMessage [$self SynthesisePlain $stanza $body "" $p {} $reason]
                return 1
            }
        }
        # A server echo of our own stanza carries our own sid. Carbons from
        # our other devices have another sid and are decrypted like a peer's.
        if {$peerJid eq $accountJid && $sid == $Device} {
            jlog debug "OMEMO drop: reflected own stanza (sid=$sid)"
            return 1
        }
        $self DispatchDecrypt $stanza $encNode $peerJid
        return 1
    }

    # When a live message was sent, in unix seconds, as far as we can vouch
    # for it: its <delay/> when the party that may stamp it did (message.tcl's
    # TrustedStamp: our server in the offline flush, the room in its join
    # history, our own account), else 0, which Unwrap takes as now. A
    # peer's own stamp is never believed: it would date a device's last
    # activity wherever the peer liked (ROBOTS.md §6).
    method SentAt {chatJid stanza} {
        if {[catch {$client message TrustedStamp $chatJid $stanza} us] || ![string is wide -strict $us]} {
            return 0
        }
        return [expr {$us / 1000000}]
    }

    # The room a 1:1-shaped message comes from as a private message -- from
    # room@service/nick of a room this account knows (IsRoom) -- or "".
    method PmRoom {stanza} {
        if {[xsearch $stanza -get @type] eq "groupchat"} { return "" }
        set from [xsearch $stanza -get @from]
        if {$from eq "" || ![jid valid $from] || [jid resource $from] eq ""} { return "" }
        set room [::xmpp::client::omemo::roomOf [jid bare $from]]
        if {$room eq "" || $room eq $accountJid || ![$self IsRoom $room]} { return "" }
        return $room
    }

    # Whether message.tcl's stranger rule drops a 1:1 stanza from $peerJid
    # (its StrangerBlocked: the installation setting messages_from_strangers,
    # "0" unless set, and what mod_block_strangers admits -- a roster
    # contact, a server or component, a joined room). The rule is the
    # message module's; a client without one (the test stand-in) has none.
    method StrangerBlocked {peerJid stanza} {
        if {[catch {$client message StrangerBlocked $peerJid $stanza} blocked]} { return 0 }
        return [expr {$blocked eq "1"}]
    }

    # Who wrote a room's private message: the occupant's real bare JID as
    # the room gives it (RoomSender, the rule a room message is read by),
    # or "" when it does not. It was read as the room's own bare JID, which
    # pinned an identity, built a session and answered key exchanges under
    # the room's JID. An occupant's client encrypts a private message with
    # the sessions of its 1:1 chat with us -- the only devices it knows are
    # ours -- so this reads it with those, as a 1:1 message; the plaintext
    # still goes to the room/nick chat (message.tcl PeerChat). Sending one
    # is not supported: tacky_muc's `pm` writes in the clear.
    method PmSender {room stanza isMam} {
        return [$self RoomSender $room $stanza $isMam]
    }

    # Result shapes of DoDecrypt, as {kind body fingerprint profile device reason}:
    #   {}                       malformed wire (or two elements of one
    #                            namespace): the chat gets the `malformed`
    #                            placeholder (Malformed), not silence
    #   plaintext                a body to render
    #   decrypt_error            a user-facing placeholder body; `reason` is
    #                            its DECRYPT_FAILED word
    #   keytransport | duplicate | dropped   nothing to show
    method DispatchDecrypt {stanza encNode peerJid} {
        set result [$self DoDecrypt $encNode $peerJid 0 [$self SentAt $peerJid $stanza] \
            [$self ExpectedTo $stanza $peerJid]]
        if {$result eq ""} {
            jlog warn "OMEMO: malformed <encrypted/>; a placeholder in its place" -stanza $stanza
            set result [Malformed $encNode]
        }
        lassign $result kind body fp p dev reason content
        if {$kind in {keytransport duplicate dropped}} {
            jlog debug "OMEMO $kind from $peerJid/$dev"
            return
        }
        if {$kind eq "decrypt_error"} {
            $client emit omemo <DecryptFailed> -jid $peerJid -device $dev \
                -reason $reason -text $body
        } else {
            set reason ""
        }
        $client message OnMessage [$self SynthesisePlain $stanza $body $fp $p $content $reason]
    }

    # A decrypt_error result for a DECRYPT_FAILED word.
    proc Failed {reason fp p dev} {
        return [list decrypt_error [dict get $::xmpp::client::omemo::DECRYPT_FAILED $reason] \
            $fp $p $dev $reason {}]
    }

    # The decrypt_error a live message gets for an <encrypted/> DoDecrypt
    # refused unread: a message the sender meant us to see is not to vanish
    # with a log line. Its sid when it is a device id, else 0.
    proc Malformed {encNode} {
        set sid [xsearch $encNode header -get @sid]
        if {![string is entier -strict $sid] || $sid <= 0 || $sid > 0x7fffffff} { set sid 0 }
        return [Failed malformed "" [::xmpp::client::omemo::profileOf $encNode] $sid]
    }

    # One <encrypted/> through Unwrap, with every side effect: trust events
    # raised, republish, heartbeat and heal sent (or postponed during MAM).
    # See DispatchDecrypt for the result shapes. $when is the message's time
    # in unix seconds as we can vouch for it (SentAt), 0 for now: the sender
    # device's last activity.
    #
    # A :2 payload is a XEP-0420 envelope (Contract B, ::tacky::xmpp::sce):
    # its <from/> must be $peerJid and its <to/> $sceTo ("" is our own bare
    # JID: ExpectedTo, or the room for a room message, $sceGroup 1, where
    # the <to/> may not be left out), else the message is
    # refused as malformed -- a message written for someone else, or by
    # someone else, replayed into this chat. Its <body/> is the plaintext
    # and the rest of its <content/> comes back as the result's seventh
    # element, `content`, for SynthesisePlain.
    method DoDecrypt {encNode peerJid isMam {when 0} {sceTo ""} {sceGroup 0}} {
        set p [::xmpp::client::omemo::profileOf $encNode]
        if {[dict exists $encNode refused]} {
            jlog warn "OMEMO $p from $peerJid: [dict get $encNode refused], refused"
            return {}
        }
        set hasPayload [expr {[xsearch $encNode payload -get body] ne ""}]
        # A profile we do not speak is not read: we publish no keys under it,
        # so whatever it carries is not for this device, and it is answered
        # as one with no key for us -- a placeholder for a message, nothing
        # for a key transport -- with no heal, heartbeat or trust change.
        if {$p ni $::xmpp::client::omemo::PROFILES} {
            set dev [xsearch $encNode header -get @sid]
            jlog debug "OMEMO $p from $peerJid/$dev: not read, OMEMO $p is not spoken"
            set KtStatus not_for_us
            if {!$hasPayload} { return [list keytransport "" "" $p $dev ""] }
            return [Failed not_for_us "" $p $dev]
        }
        if {[catch {$self Unwrap $peerJid [::xmpp::client::omemo::encFromNode $encNode] $when} d opts]} {
            if {[dict get $opts -errorcode] eq {TACKY_OMEMO STORAGE}} {
                jlog error "OMEMO $p from $peerJid: not read, the store failed: $d"
            } else {
                jlog warn "OMEMO $p from $peerJid: <encrypted/> refused: $d"
            }
            return {}
        }
        set dev [dict get $d sender_device]
        set fp  [dict get $d sender_fingerprint]
        set status [dict get $d status]
        # For openKeyTransport, which needs Unwrap's word on a payload-less
        # element the outcome table below folds into one kind.
        set KtStatus $status
        if {[dict get $d key_changed]} {
            $self OnIdentityChanged $peerJid $dev
        } elseif {[dict get $d trust_changed]} {
            $self EmitTrustList $peerJid
        }
        if {$isMam} { set mamHadOmemo 1 }
        jlog debug "OMEMO $p from $peerJid/$dev: $status[expr {$isMam ? " (mam)" : ""}]"
        if {$p eq "legacy" && [dict get $d session_new] && $status in {ok payload}} {
            $self LegacyStarted $peerJid $dev in [expr {$sceGroup ? "$sceTo?join" : $peerJid}]
        }

        # XEP-0384's heartbeat: after 53 messages read from a device with
        # none sent back, an empty one. Whatever becomes of this message --
        # even refused, the ratchet has moved -- the sender's chain wants
        # answering. A key exchange wants the same answer: until the sender
        # reads something of ours, everything it sends repeats the exchange.
        # One empty message answers both.
        if {[dict get $d heartbeat_due] || [dict get $d ack_due]} {
            if {$isMam} {
                dict set PostponedBeats [list $peerJid $dev $p] 1
            } else {
                $self Heartbeat $peerJid $dev $p
            }
        }
        switch -- $status {
            ok {
                if {[dict get $d bundle_changed]} {
                    if {$isMam} { set PostponedRepublish 1 } else { $self SchedulePublishBundle }
                }
                if {[dict get $d session_established]} { $self NotifySessionReady $peerJid }
                if {[dict get $d is_key_transport]} {
                    # The body slot carries the transported key: nothing to
                    # show a user, but a JET transfer (openKeyTransport) is
                    # sealed under it. DispatchDecrypt never renders this kind.
                    return [list keytransport [dict get $d key] $fp $p $dev ""]
                }
                if {$p eq "v2"} { return [$self OpenEnvelope $d $peerJid $sceTo $sceGroup] }
                # UTF-8 on the wire; Conversations-style privacy padding is
                # trailing whitespace.
                if {[catch {encoding convertfrom -profile strict utf-8 [dict get $d plaintext]} body]} {
                    return [Failed malformed $fp $p $dev]
                }
                return [list plaintext [string trimright $body " \t"] $fp $p $dev ""]
            }
            not_for_us {
                # A key transport for our other devices carries no key for us
                # by design and has nothing to show either way. A payload
                # message without our key means the sender's copy of our list
                # is stale; that is worth a placeholder.
                if {!$hasPayload} { return [list keytransport "" $fp $p $dev ""] }
                return [Failed not_for_us $fp $p $dev]
            }
            duplicate {
                return [list duplicate "" $fp $p $dev ""]
            }
            unlisted {
                # Asked for again, so a device that has only just listed
                # itself is read from its next message on (it repeats the
                # key exchange until it is answered).
                $self FetchDevicelist $peerJid $p [list apply {args {}}]
                if {!$hasPayload} { return [list keytransport "" $fp $p $dev ""] }
                return [Failed unlisted $fp $p $dev]
            }
            payload {
                # The key opened and the ratchet moved on; only the payload
                # failed its tag, so someone altered the message on the way.
                # The session is as good as it was: a heal here would throw
                # it away and spend one of the peer's pre-keys at the say-so
                # of whoever flipped the byte. What the ratchet did still
                # counts, as for `ok`.
                if {[dict get $d bundle_changed]} {
                    if {$isMam} { set PostponedRepublish 1 } else { $self SchedulePublishBundle }
                }
                if {[dict get $d session_established]} { $self NotifySessionReady $peerJid }
                return [Failed payload $fp $p $dev]
            }
            untrusted {
                # Under another key than the pin. Just detected: say so, the
                # user can act on it. Already recorded (the same new key
                # again): silent -- nothing new to tell.
                if {[dict get $d trust_changed] && $hasPayload} {
                    return [Failed untrusted $fp $p $dev]
                }
                return [list dropped "" $fp $p $dev ""]
            }
            no_session -
            crypto {
                # An undecryptable key transport is neither a message nor proof
                # of a session worth healing: healing answers it with another
                # key transport, which our other devices cannot read either, so
                # the heal ping-pongs across the device list. Drop it.
                if {!$hasPayload} { return [list keytransport "" $fp $p $dev ""] }
                # isMam 2, a first walk's archive: the session broke before
                # this device could have had it; nothing to repair. A fault
                # of the ratchet's own (Unwrap logged it) is no broken
                # session either.
                if {[dict get $d refused] eq "internal"} {
                    jlog debug "OMEMO $p from $peerJid/$dev: the ratchet's fault, no heal"
                } elseif {$isMam == 2} {
                    jlog debug "OMEMO $p from $peerJid/$dev: first walk, no heal"
                } elseif {$isMam} {
                    dict set PostponedHeals [list $peerJid $dev $p] 1
                } else {
                    $self Heal $peerJid $dev $p
                }
                return [Failed crypto $fp $p $dev]
            }
        }
        return {}
    }

    # A :2 message Unwrap opened ($d): its payload, the XEP-0420 envelope,
    # unwrapped with its affixes checked -- <from/> the sender ($peerJid),
    # <to/> $sceTo (our bare JID when "", whatever it names when "*";
    # present, for a room's message, $group 1) -- into DoDecrypt's plaintext
    # result, its <body/> the text and the rest of its <content/> the
    # seventh element. An envelope whose affixes do not check is the `sce`
    # placeholder, one that is no envelope the `malformed` one, each logged
    # with why.
    method OpenEnvelope {d peerJid sceTo {group 0}} {
        set dev [dict get $d sender_device]
        set fp [dict get $d sender_fingerprint]
        if {$sceTo eq ""} { set sceTo $accountJid }
        if {$sceTo eq "*"} {
            # An item of our own (decrypt_item): addressed to whomever it
            # was for, which its own <to/> says.
            set sceTo $accountJid
            catch {
                set to [xsearch [::tacky::xmpp::sce::parse [dict get $d plaintext]] to -get @jid]
                if {$to ne ""} { set sceTo $to }
            }
        }
        if {[catch {::tacky::xmpp::sce::unwrap [dict get $d plaintext] \
                -from $peerJid -to $sceTo -groupchat $group} env opts]} {
            set ec [dict getdef $opts -errorcode ""]
            jlog warn "OMEMO v2 from $peerJid/$dev: envelope refused ($ec): $env"
            # Affixes that contradict the conversation are `sce`; anything
            # that is no envelope at all, `malformed`.
            if {[lindex $ec 0] eq "TACKY_SCE" && [lindex $ec 1] in {
                    NO_FROM FROM_MISMATCH NO_TO TO_MISMATCH BAD_TIME TIME_SKEW}} {
                return [Failed sce $fp v2 $dev]
            }
            return [Failed malformed $fp v2 $dev]
        }
        set body ""
        set content {}
        foreach c [dict get $env content] {
            if {[dict get $c tag] eq "body"
                    && [dict get $c ns] in [list $::xmpp::client::omemo::NS_CLIENT ""]} {
                set body [dict get $c body]
                continue
            }
            lappend content $c
        }
        return [list plaintext $body $fp v2 $dev "" $content]
    }

    # The bare JID a 1:1 message's envelope must be addressed to: ours for
    # one from someone else; for one of our own from another device (a sent
    # carbon, the archive) the bare JID it went to.
    method ExpectedTo {stanza peerJid} {
        if {$peerJid ne $accountJid} { return $accountJid }
        set to [xsearch $stanza -get @to]
        if {$to eq "" || [catch {jid bare $to} bare]} { return $accountJid }
        return $bare
    }

    # A plaintext <message/> in place of the encrypted one. Keeps @from, @to,
    # @type, @id, and the outer children XEP-0420 lets stand in the clear
    # (below) -- <stanza-id/> in particular, which messagestore needs to
    # dedup against the MAM replay of the same stanza.
    # `decrypted`, `sender_fp` and `omemo_profile` live on the node dict and
    # on nothing that is ever serialised, so a peer cannot forge them with an
    # EME marker on cleartext.
    #
    # The rule for the rest is SCE's (XEP-0420, "Elements outside the
    # envelope"): a message's children are either the server's business --
    # routing, archiving, the ids and stamps it assigns -- and travel in the
    # clear, or they are content and travel inside the envelope, where the
    # ratchet vouches for them. This node is what tacky_message reads as the
    # sender's word, so an outer child it copied would be trusting the server
    # (or anyone on the path) with exactly what the encryption exists to deny
    # them: a <replace/> pointing the authentic body at another message, an
    # <x oob/> hanging a file on a padlocked bubble, a <fallback/> cutting a
    # span out of the text. Hence the outer stanza is read against the
    # allow-list in `outsideOk` and nothing else, and what is dropped is
    # named at debug level. OMEMO 0.3 has no envelope, and its exception is
    # `LEGACY_OUTSIDE`, explained there.
    #
    # $content is the rest of an OMEMO 2 envelope's <content/> (OpenEnvelope),
    # the sender's own word that the ratchet vouched for: it is kept beside
    # the body -- but for what is the server's to say (SERVER_SIDE: an
    # <occupant-id/> or <stanza-id/> inside an envelope is the sender's claim
    # about the server, XEP-0420) and what is the encryption's own (another
    # <encrypted/>, <encryption/> or <envelope/>), which are dropped.
    #
    # $failed is the DECRYPT_FAILED word of a placeholder (Failed). The ones
    # this device can do nothing about at once -- not_for_us, crypto (which
    # heals itself), unknown_sender (a room that did not say who wrote it)
    # -- mark the node `omemo_unreadable` with it: message.tcl
    # counts such a message in its chat's run of the day rather than
    # storing it, but for one that arrives live (OnUnreadable). Every other
    # failure keeps its placeholder, unmarked.
    method SynthesisePlain {origStanza plaintext fp p {content {}} {failed ""}} {
        set out [dict create tag message body {} tail {} children {} \
            ns [dict get $origStanza ns] attrs [dict get $origStanza attrs] \
            decrypted 1 sender_fp $fp]
        # The profile that decrypted it, for the row's omemo_profiles: only
        # a message that opened has one (a placeholder has no sender_fp).
        if {$fp ne "" && $p ne ""} { dict set out omemo_profile $p }
        if {$failed in {not_for_us crypto unknown_sender}} { dict set out omemo_unreadable $failed }
        # An archive's node stays one (message.tcl NickIsOurs).
        if {[dict exists $origStanza archived]} {
            dict set out archived [dict get $origStanza archived]
        }
        set bodyChild [dict create tag body body $plaintext tail {} children {} ns {} attrs {}]
        set emeNs [expr {$p eq "" ? [::xmpp::client::omemo::ns legacy] : [::xmpp::client::omemo::ns $p]}]
        set emeChild [dict create tag encryption body {} tail {} children {} \
            ns $::xmpp::client::omemo::NS_EME attrs [dict create namespace $emeNs name OMEMO]]
        set children [list $bodyChild $emeChild]
        set droppedIn {}
        foreach c $content {
            if {[::xmpp::client::omemo::inTable $::xmpp::client::omemo::SERVER_SIDE $c]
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
        foreach c [dict get $origStanza children] {
            if {[dict get $c tag] in {encrypted body encryption}} continue
            if {[::xmpp::client::omemo::outsideOk $c $p]} {
                if {$p eq "legacy" && [dict get $c tag] in {file-sharing reference}} {
                    set c [::xmpp::client::omemo::legacyShare $c]
                }
                # Read from the clear, not the envelope: never serialised.
                if {[dict get $c tag] eq "fallback"} { dict set c outside 1 }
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

    # MAM entry point. Returns the inner stanza unchanged if not OMEMO, or a
    # synthesised plaintext stanza if it is. Every "skip this result" exit
    # returns a synthesised stanza with an *empty* body, never the original:
    # the original carries the cleartext EME fallback text, which would land
    # in the body column as a phantom message on every chat reopen.
    #
    # A message with no key for this device (not_for_us) or none its
    # session opens (crypto) comes back marked `omemo_unreadable`
    # (SynthesisePlain), for message.tcl to count in its chat's run of the
    # day. skipUnreadable: a new account's first walk (tacky_message
    # FirstWalkLive). Its archive predates this device's keys, so such a
    # message never will be read: no session repair is queued for it
    # (DoDecrypt's isMam 2). Every other failure -- a sender the room did
    # not name, an untrusted key, a tampered payload -- keeps its
    # placeholder, and what it can read is read as ever.
    method decryptForwarded {msgNode {ts ""} {skipUnreadable 0}} {
        set when [expr {[string is wide -strict $ts] && $ts > 0 ? $ts / 1000000 : 0}]
        set mam [expr {$skipUnreadable ? 2 : 1}]
        # An archived bounce is still a bounce (OnMessage): never opened.
        if {[xsearch $msgNode -get @type] eq "error"} { return $msgNode }
        set encNode [$self FindEncrypted $msgNode]
        if {$encNode eq ""} {
            set foreign [$self ForeignEncryption $msgNode]
            if {$foreign eq ""} { return $msgNode }
            return [$self SynthesiseUnreadable $msgNode {*}$foreign]
        }
        set p [::xmpp::client::omemo::profileOf $encNode]
        # A room's archive: the sender is the occupant the room vouches for
        # (RoomDecrypt), never the room's own JID in @from.
        if {[xsearch $msgNode -get @type] eq "groupchat"} {
            set room [::xmpp::client::omemo::roomOf [xsearch $msgNode -get @from]]
            if {$room eq ""} { return [$self SynthesisePlain $msgNode "" "" $p] }
            set r [$self RoomDecrypt $room $msgNode $encNode $mam $when]
            if {$r eq ""} { return [$self SynthesisePlain $msgNode "" "" $p] }
            lassign $r kind body fp p dev reason content sender
            if {$kind in {keytransport duplicate dropped own}} {
                return [$self SynthesisePlain $msgNode "" "" $p]
            }
            if {$kind ne "decrypt_error"} { set reason "" }
            return [$self SynthesisePlain $msgNode $body $fp $p $content $reason]
        }
        set sid [xsearch $encNode header -get @sid]
        if {![string is integer -strict $sid] || $sid <= 0} {
            return [$self SynthesisePlain $msgNode "" "" $p]
        }
        # No identity: the placeholder, as live (OnMessage).
        if {$Keys eq ""} {
            return [$self SynthesisePlain $msgNode \
                [dict get $::xmpp::client::omemo::DECRYPT_FAILED not_for_us] "" $p {} not_for_us]
        }
        set from [xsearch $msgNode -get @from]
        set peerJid [expr {$from eq "" ? $accountJid : [jid bare $from]}]
        # A room's private message in our archive: its occupant's, by the
        # occupant-id the room vouches for, or nobody's (PmSender).
        set room [$self PmRoom $msgNode]
        if {$room ne ""} {
            set peerJid [$self PmSender $room $msgNode 1]
            if {$peerJid eq ""} {
                return [$self SynthesisePlain $msgNode \
                    [dict get $::xmpp::client::omemo::DECRYPT_FAILED unknown_sender] "" $p {} unknown_sender]
            }
        }
        # Our own outgoing stanza echoed by the archive: we never encrypt to
        # ourselves, and the pending row already holds the plaintext.
        if {$peerJid eq $accountJid && $sid == $Device} {
            return [$self SynthesisePlain $msgNode "" "" $p]
        }
        set result [$self DoDecrypt $encNode $peerJid $mam $when [$self ExpectedTo $msgNode $peerJid]]
        if {$result eq ""} { return [$self SynthesisePlain $msgNode "" "" $p] }
        lassign $result kind body fp p dev reason content
        if {$kind in {keytransport duplicate dropped}} {
            return [$self SynthesisePlain $msgNode "" "" $p]
        }
        if {$kind ne "decrypt_error"} { set reason "" }
        return [$self SynthesisePlain $msgNode $body $fp $p $content $reason]
    }

    # =====================================================================
    # Group chats
    # =====================================================================
    #
    # What a room needs (see the header): to be eligible, a member list, and
    # the real JID of whoever wrote a message. The member list is the room's
    # affiliation lists asked at each join, kept current by what the room
    # says later -- an occupant presence with its real JID and affiliation,
    # an unavailable one taking the affiliation away (XEP-0045 status 321),
    # an affiliation change for someone not in the room -- so a member
    # removed stops being encrypted to at the next message, and only
    # someone the room gives an owner, admin or member affiliation is ever
    # added. What was sent before a member joined stays unreadable to them:
    # each message's key is wrapped for the members of that moment.

    # The room entry, created on first use.
    method RoomEntry {room} {
        if {![dict exists $Rooms $room]} {
            dict set Rooms $room [dict create members {} list none \
                profile "" unreachable {} serial 0 shown ""]
        }
        return [dict get $Rooms $room]
    }

    # Whether $jid names a room: a room chat (?join), a room this connection
    # is in or joining, a bookmarked one, or one whose eligibility we
    # remember. Through catch: a bare test double has no muc or bookmarks.
    method IsRoom {jid} {
        if {[string match {*\?join} $jid]} { return 1 }
        set room [::xmpp::client::omemo::roomOf $jid]
        if {$room eq "" || [jid resource $jid] ne ""} { return 0 }
        if {[dict exists $Rooms $room]} { return 1 }
        if {![catch {$client muc IsKnown $room} known] && $known} { return 1 }
        if {![catch {$client bookmarks Row $room} bm] && $bm ne ""} { return 1 }
        return [expr {[$self RoomMemory eligible/$room] ne ""}]
    }

    # A row of the group-chat memory, "" when there is none.
    method RoomMemory {key} {
        if {[catch {$store module_get_text $accountId $::xmpp::client::omemo::MUC_MODULE $key} v]} {
            return ""
        }
        return $v
    }

    method SetRoomMemory {key value} {
        if {[$self RoomMemory $key] eq $value} return
        $store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            $::xmpp::client::omemo::MUC_MODULE $key $value]]
    }

    # Why a room cannot use OMEMO, as a list of words ({} when it can):
    #   unknown           the room has not said what it is: not joined this
    #                     connection and never seen, or its disco#info
    #                     unanswered
    #   not_members_only  anyone may join, so the readers are not known
    #   anonymous         the room does not give us its occupants' real JIDs
    # From the room's disco#info this connection, else from what it last
    # said (kept, so a message written to a private room before the join
    # is written encrypted, and waits for the join like any other).
    method RoomReasons {room} {
        if {![catch {$client muc room_info -jid $room} info] && [dict getdef $info fetched 0]} {
            return [::xmpp::client::omemo::roomReasons $info]
        }
        set kept [$self RoomMemory eligible/$room]
        if {$kept eq "ok"} { return {} }
        if {$kept ne ""} { return $kept }
        return {unknown}
    }

    # Whether OMEMO is on for a room: eligible, and not switched off. On by
    # default, as a 1:1 chat is (IsEnabled) and as Conversations has it for
    # a private group: a members-only room whose members are all known is
    # exactly the conversation its members expect to be private, and the
    # rule that makes it eligible is what makes encrypting it possible.
    method IsRoomEnabled {room} {
        if {!$HaveExtension} { return 0 }
        if {[llength [$self RoomReasons $room]]} { return 0 }
        set v ""
        catch {set v [$client setting get -key omemo.enabled.$room]}
        if {$v eq ""} { return 1 }
        return [expr {!![string is true -strict $v]}]
    }

    # The members a message to $room is encrypted to: every bare JID with an
    # affiliation that reads it, less our own (whose devices every message
    # carries anyway).
    method RoomMembers {room} {
        if {![dict exists $Rooms $room]} { return {} }
        set out {}
        dict for {m affil} [dict get $Rooms $room members] {
            if {$m ne $accountJid && $m ne $room} { lappend out $m }
        }
        return [lsort $out]
    }

    # Add or drop one member on the room's word; a new one's device lists are
    # fetched at once. 1 when something changed.
    method SetMember {room jid affil} {
        $self RoomEntry $room
        set members [dict get $Rooms $room members]
        if {$affil in $::xmpp::client::omemo::MEMBER_AFFILIATIONS} {
            if {[dict getdef $members $jid ""] eq $affil} { return 0 }
            set new [expr {![dict exists $members $jid]}]
            dict set Rooms $room members $jid $affil
            if {$new && $Keys ne "" && $jid ne $accountJid} { $self WarmMember $jid }
            return 1
        }
        if {![dict exists $members $jid]} { return 0 }
        dict unset members $jid
        dict set Rooms $room members $members
        jlog debug "OMEMO $room: $jid is no longer a member ($affil); not encrypted to from now"
        return 1
    }

    # Both device lists of a member (and through ApplyDevicelist the bundles
    # of its devices), unless already known.
    method WarmMember {jid} {
        foreach p $::xmpp::client::omemo::PROFILES {
            if {![dict exists $Lists [list $jid $p]]} {
                $self FetchDevicelist $jid $p [list apply {args {}}]
            }
        }
    }

    method OnMucJoining {args} {
        set room [::xmpp::client::omemo::roomOf [dict get $args -jid]]
        if {$room eq ""} return
        dict unset Rooms $room
        $self RoomEntry $room
    }

    # Joined: the member list, when the room can do OMEMO at all.
    method OnMucJoined {args} {
        set room [::xmpp::client::omemo::roomOf [dict get $args -jid]]
        if {$room eq ""} return
        $self RoomEntry $room
        if {![llength [$self RoomReasons $room]]} { $self FetchMembers $room }
        $self EmitRoomStatus $room
    }

    method OnMucLeft {args} {
        set room [::xmpp::client::omemo::roomOf [dict get $args -jid]]
        if {$room eq ""} return
        dict unset Rooms $room
        # Left on purpose: what the room vouched for of its occupants is of
        # no more use, and goes (a room put us out is rejoined, and keeps it).
        if {![string is true -strict [dict getdef $args -involuntary 0]]} {
            $self ForgetOccupants $room
        }
    }

    # Every occupant-id kept for $room, from the store and the cache.
    method ForgetOccupants {room} {
        set ops {}
        catch {
            foreach {key -} [$store module_prefix $accountId \
                    $::xmpp::client::omemo::MUC_MODULE occ/$room/] {
                lappend ops [::tacky::core::storage::op_module_delete $accountId \
                    $::xmpp::client::omemo::MUC_MODULE $key]
            }
        }
        if {[llength $ops]} { catch {$store commit $ops} }
        dict for {key -} $OccupantJids {
            if {[lindex $key 0] eq $room} { dict unset OccupantJids $key }
        }
        dict unset OccupantCount $room
    }

    # The room's disco#info: whether it is eligible, remembered for the next
    # connection; a room that just became eligible has its members asked.
    method OnMucRoomInfo {args} {
        set room [::xmpp::client::omemo::roomOf [dict get $args -jid]]
        set info [dict get $args -info]
        if {$room eq "" || ![dict getdef $info fetched 0]} return
        set reasons [::xmpp::client::omemo::roomReasons $info]
        set before [$self RoomMemory eligible/$room]
        $self SetRoomMemory eligible/$room [expr {[llength $reasons] ? $reasons : "ok"}]
        if {![llength $reasons] && [dict exists $Rooms $room]
                && [dict get $Rooms $room list] eq "none"
                && ![catch {$client muc is_joined -jid $room} joined] && $joined} {
            $self FetchMembers $room
        }
        if {![llength $reasons] && $before ne "ok"} {
            # Eligible now: the occupants whose presences came while it was
            # not known to be are taken in (OnMucPresence skipped them).
            if {![catch {$client muc occupants -jid $room} occs]} {
                foreach occ $occs {
                    catch {$self TakeOccupant $room [$client muc Shown $room $occ]}
                }
            }
        } elseif {[llength $reasons] && [dict exists $Rooms $room]} {
            # A room that cannot use OMEMO has no members to encrypt to.
            dict set Rooms $room members {}
        }
        if {($before eq "ok") != ![llength $reasons]} {
            $client emit omemo <Enabled> -jid $room -value [$self IsRoomEnabled $room]
            # Parked sends to a room that is no longer eligible fail now.
            $self WakeRoom $room
        }
        $self EmitRoomStatus $room
    }

    # The owner, admin and member lists (muc members).
    method FetchMembers {room} {
        $self RoomEntry $room
        if {[dict get $Rooms $room list] eq "pending"} return
        dict set Rooms $room list pending
        set serial [expr {[dict get $Rooms $room serial] + 1}]
        dict set Rooms $room serial $serial
        if {[catch {
            $client muc members -jid $room -withrefused 1 \
                -command [mymethod OnMembers $room $serial] \
                -onerror [mymethod OnMembersRefused $room $serial]
        } err]} {
            jlog warn "OMEMO $room: the member list could not be asked: $err"
            dict set Rooms $room list presence
        }
    }

    method OnMembers {room serial items {refused 0}} {
        if {![dict exists $Rooms $room] || [dict get $Rooms $room serial] != $serial} return
        foreach it $items {
            set m [jid norm [jid bare [dict get $it jid]]]
            $self SetMember $room $m [dict get $it affiliation]
        }
        dict set Rooms $room list [expr {$refused ? "partial" : "complete"}]
        jlog debug "OMEMO $room: [llength [$self RoomMembers $room]] member(s),\
            list [dict get $Rooms $room list]"
        $self EmitRoomStatus $room
        $self WakeRoom $room
    }

    # All three lists refused (a member may not see them in every room):
    # the members are those the room shows us in it, as Conversations does.
    method OnMembersRefused {room serial text} {
        if {![dict exists $Rooms $room] || [dict get $Rooms $room serial] != $serial} return
        jlog inform "OMEMO $room: the member list was refused ($text); encrypting to\
            the members seen in the room"
        dict set Rooms $room list presence
        $self EmitRoomStatus $room
        $self WakeRoom $room
    }

    # An occupant as the room describes it: its real JID when the room says,
    # its affiliation, and the occupant-id where the room vouches for them.
    # The affiliation is the room's word, so it makes and unmakes members;
    # an occupant with no real JID (the room not telling) is no one we can
    # encrypt to.
    #
    # Only in a room that can use OMEMO (RoomReasons empty): any other room
    # -- a big public one, or one cycling fresh real JIDs and occupant-ids --
    # would otherwise have us fetch device lists and bundles of whoever it
    # names and keep their occupant-ids for good, for a room that can never
    # be encrypted to. A room whose kind is not known yet is caught up when
    # its disco#info says it is eligible (OnMucRoomInfo).
    method OnMucPresence {args} {
        set room [::xmpp::client::omemo::roomOf [dict get $args -jid]]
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
        if {$real eq $accountJid} return
        if {[$self SetMember $room $real [dict getdef $occ affiliation none]]} {
            $self EmitRoomStatus $room
            $self EmitTrustList $real
        }
    }

    method OnMucUnavailable {args} {
        set room [::xmpp::client::omemo::roomOf [dict get $args -jid]]
        if {$room eq "" || ![dict exists $Rooms $room]} return
        set occ [dict get $args -occupant]
        # Gone is not removed: a member out of the room still reads it (from
        # the archive). Only an affiliation taken away (321, a ban) is.
        set affil [dict getdef $occ affiliation ""]
        if {$affil in {none outcast} && [dict getdef $occ jid ""] ne ""
                && ![catch {jid norm [jid bare [dict get $occ jid]]} real]
                && [$self SetMember $room $real $affil]} {
            $self EmitRoomStatus $room
        }
    }

    # An affiliation changed for someone not in the room (the room's own
    # message, muc.tcl).
    method OnMucAffiliation {args} {
        set room [::xmpp::client::omemo::roomOf [dict get $args -jid]]
        if {$room eq "" || ![dict exists $Rooms $room]} return
        set target [dict getdef $args -target ""]
        if {$target eq "" || [catch {jid norm [jid bare $target]} real]} return
        if {$real eq $accountJid} return
        if {[$self SetMember $room $real [dict getdef $args -affiliation none]]} {
            $self EmitRoomStatus $room
        }
    }

    # An occupant-id the room vouched for, and the real JID its presence
    # carried. Kept: an archived message is attributed by it (RoomSender).
    # The first JID stays: XEP-0421 gives each real bare JID its own id, so
    # another JID under the same id is the room contradicting itself.
    method LearnOccupant {room occId real} {
        if {[string length $occId] > 128} return
        set key [list $room $occId]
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
        dict set OccupantJids $key $real
        if {![catch {$self SetRoomMemory occ/$room/$occId $real}]} {
            dict incr OccupantCount $room
        }
    }

    method OccupantJid {room occId} {
        set key [list $room $occId]
        if {![dict exists $OccupantJids $key]} {
            set v [$self RoomMemory occ/$room/$occId]
            if {$v eq ""} { return "" }
            dict set OccupantJids $key $v
        }
        return [dict get $OccupantJids $key]
    }

    # Who wrote a room message: the real bare JID the room gives for its
    # occupant, or "" when the room has not said. Live, from the occupant's
    # presence under that nick -- and where the room vouches for
    # occupant-ids, only if the message's id is the one that presence
    # carried: another is someone who held the nick before (a message of
    # the room's history) or a nick changing hands. Then, and for the
    # archive (whose messages' nicks may have changed hands since), by the
    # occupant-id alone. Never by the nick of an archived message, nor by
    # anything the occupant wrote itself (a muc#user <item jid=.../> in its
    # message, the envelope's <from/>, which is checked against this).
    method RoomSender {room stanza isMam} {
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
        if {$occId eq ""} { return "" }
        if {![catch {$client muc my_occupant_id -jid $room} mine] && $mine ne "" && $mine eq $occId} {
            return $accountJid
        }
        return [$self OccupantJid $room $occId]
    }

    # One room message's <encrypted/> through DoDecrypt, as its sender:
    # {kind body fingerprint profile device reason sender}, kind one of
    # DoDecrypt's or `own` (this device's own message, reflected: its row
    # already holds the text, as for our own 1:1 echo), or "" for a
    # malformed element. A sender the room has not named is `unknown_sender`.
    method RoomDecrypt {room stanza encNode isMam {when 0}} {
        set p [::xmpp::client::omemo::profileOf $encNode]
        set sid [xsearch $encNode header -get @sid]
        if {![string is integer -strict $sid] || $sid <= 0} { return "" }
        # No identity (a new account still reading its lists, a build without
        # the ratchet): nothing is keyed for this device, and the room gets
        # the placeholder rather than losing the message as malformed.
        if {$Keys eq ""} { return [list {*}[Failed not_for_us "" $p $sid] ""] }
        set sender [$self RoomSender $room $stanza $isMam]
        if {$sender eq ""} {
            jlog debug "OMEMO $room: [xsearch $stanza -get @from] is no occupant whose\
                real JID the room gave; not decrypted"
            return [list {*}[Failed unknown_sender "" $p $sid] ""]
        }
        if {$sender eq $accountJid && $sid == $Device} {
            return [list own "" "" $p $sid "" {} $sender]
        }
        set r [$self DoDecrypt $encNode $sender $isMam $when $room 1]
        if {$r eq ""} { return "" }
        return [list {*}[lrange [list {*}$r {} {} {} {} {} {} {}] 0 6] $sender]
    }

    # A live groupchat message, from tacky_muc: the stanza to take in -- the
    # message itself when it carries no OMEMO element, else the plaintext
    # one made from it (SynthesisePlain) -- or "" when there is nothing to
    # show (a key transport, a redelivery, a refusal already told). A
    # failure is told as <DecryptFailed>, with the room, and the chat gets
    # its placeholder, as in 1:1.
    method decryptRoomMessage {room stanza} {
        set encNode [$self FindEncrypted $stanza]
        if {$encNode eq ""} { return $stanza }
        set room [::xmpp::client::omemo::roomOf $room]
        set r [$self RoomDecrypt $room $stanza $encNode 0 [$self SentAt ${room}?join $stanza]]
        if {$r eq ""} {
            jlog warn "OMEMO: malformed <encrypted/> in $room; a placeholder in its place" -stanza $stanza
            set r [list {*}[Malformed $encNode] ""]
        }
        lassign $r kind body fp p dev reason content sender
        switch -- $kind {
            keytransport - duplicate - dropped {
                jlog debug "OMEMO $kind from $room ($sender/$dev)"
                return ""
            }
            own { return [$self SynthesisePlain $stanza "" "" $p] }
            decrypt_error {
                set who [expr {$sender ne "" ? $sender : [xsearch $stanza -get @from]}]
                $client emit omemo <DecryptFailed> -jid $who -device $dev \
                    -reason $reason -text $body -room $room
            }
            default { set reason "" }
        }
        return [$self SynthesisePlain $stanza $body $fp $p $content $reason]
    }

    # Nothing in flight that the room's next send waits on.
    method RoomSettled {room} {
        set jids [list $accountJid {*}[$self RoomMembers $room]]
        foreach waiters [list $ListWaiters $BundleWaiters] {
            dict for {key cbs} $waiters {
                if {[lindex $key 0] in $jids} { return 0 }
            }
        }
        return 1
    }

    # Retry the room's parked sends (message.tcl, OnOmemoSessionReady, which
    # takes the room's chat as the peer).
    method WakeRoom {room} {
        $client bus publish omemo:<SessionReady> -jid ${room}?join
    }

    # A member's (or our own) keys moved: wake each settled room it reads.
    method WakeRoomsOf {jid} {
        dict for {room st} $Rooms {
            if {$jid ne $accountJid && ![dict exists $st members $jid]} continue
            if {[dict get $st list] in {none pending}} continue
            if {![$self RoomSettled $room]} continue
            $self WakeRoom $room
        }
    }

    # The plan of a room message (Plan) under $ps, as PlanWith makes one for
    # a chat, or raise:
    #   TACKY_OMEMO_NOT_READY           the member list, a device list or a
    #                                  bundle is being fetched
    #   {TACKY_OMEMO_TERMINAL ROOM}     the room is not eligible
    #   {TACKY_OMEMO_TERMINAL MEMBERS}  some member cannot be encrypted to;
    #                                  omemo <MembersUnreachable> says who
    # The member list is the room's (see "Group chats"); a member with no
    # device listed under $ps, or none that can be encrypted to (Plan's
    # unreached: a member whose devices speak only 0.3 in a room set to
    # OMEMO 2, or are withheld by the downgrade rule), stops the send, and
    # nothing is wrapped for anyone. Each member's devices get their own
    # best profile, so a room with an OMEMO 2-only member and a 0.3-only one
    # gets the double envelope.
    method PlanRoom {room ps} {
        if {$Keys eq ""} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "OMEMO account not initialised yet"
        }
        set reasons [$self RoomReasons $room]
        if {[llength $reasons]} {
            return -code error -errorcode {TACKY_OMEMO_TERMINAL ROOM} \
                "$room cannot use OMEMO ([join $reasons {, }])"
        }
        $self RoomEntry $room
        if {[dict get $Rooms $room list] in {none pending}} {
            if {[dict get $Rooms $room list] eq "none"
                    && ![catch {$client muc is_joined -jid $room} joined] && $joined} {
                $self FetchMembers $room
            }
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "the member list of $room is not in yet"
        }
        set members [$self RoomMembers $room]
        set unknown 0
        foreach jid [list $accountJid {*}$members] {
            foreach p $ps {
                if {![dict exists $Lists [list $jid $p]]} {
                    $self FetchDevicelist $jid $p [list apply {args {}}]
                    set unknown 1
                }
            }
        }
        if {$unknown} {
            return -code error -errorcode TACKY_OMEMO_NOT_READY \
                "device lists of $room's members are being fetched"
        }
        # member -> why it cannot be reached.
        set left [dict create]
        foreach m $members {
            set any 0
            foreach p $ps {
                if {[llength [dict getdef $Lists [list $m $p] {}]]} { set any 1 }
            }
            if {!$any} { dict set left $m no_devices }
        }
        if {![dict size $left]} {
            set r [$self Plan $members $ps]
            switch -- [dict get $r status] {
                not_ready {
                    $self FetchMissing $r 0
                    jlog debug "OMEMO encrypt -> $room: not ready\
                        ([llength [dict get $r missing_bundles]] bundle(s) to fetch)"
                    return -code error -errorcode TACKY_OMEMO_NOT_READY \
                        "fetching keys for $room's members"
                }
                ok {
                    set used [lmap t [dict get $r targets] { lindex $t 2 }]
                    jlog debug "OMEMO encrypt -> $room: [llength $members] member(s),\
                        [llength [dict get $r targets]] device(s) ([join $used { }])"
                    $self RoomSent $room [expr {"v2" in $used ? "v2" : "legacy"}]
                    return $r
                }
            }
            # As for a chat (PlanWith): a member reached by no device,
            # perhaps only because one had not published its bundle when we
            # asked, is asked once more before the send fails.
            set wait 0
            foreach m [dict get $r unreached] {
                if {[$self RefetchForSend $m $ps]} { set wait 1 }
                dict set left $m no_usable_device
            }
            if {$wait} {
                return -code error -errorcode TACKY_OMEMO_NOT_READY \
                    "fetching keys for $room's members again"
            }
        }
        $self RoomLeftOut $room $left
        return -code error -errorcode {TACKY_OMEMO_TERMINAL MEMBERS} \
            "not sent to $room: no usable OMEMO device for [join [dict keys $left] {, }]"
    }

    method RoomSent {room p} {
        dict set Rooms $room profile $p
        dict set Rooms $room unreachable {}
        $self EmitRoomStatus $room
    }

    # A send that failed closed: who stopped it, told once per send.
    method RoomLeftOut {room left} {
        set list [$self UnreachableList $left]
        dict set Rooms $room unreachable $left
        jlog warn "OMEMO $room: not sent; no usable device for\
            [join [lmap e $list {format %s:%s [dict get $e jid] [dict get $e reason]}] {, }]"
        $client emit omemo <MembersUnreachable> -jid $room -members $list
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
    # profile unreachable}. offered: whether there is a switch to show (the
    # room qualifies, or it is on and so can be switched off). members:
    # each member's MemberKeys, those needing attention first, then by
    # JID; attention: how many need it.
    method RoomStatus {room} {
        set reasons [$self RoomReasons $room]
        set st [expr {[dict exists $Rooms $room] ? [dict get $Rooms $room] : {}}]
        set enabled [$self IsRoomEnabled $room]
        set members [lmap m [$self RoomMembers $room] { $self MemberKeys $room $m }]
        set members [lsort -command [list apply {{a b} {
            set c [expr {[dict get $b attention] - [dict get $a attention]}]
            if {$c} { return $c }
            string compare [dict get $a jid] [dict get $b jid]
        }}] $members]
        set attention 0
        foreach k $members { incr attention [dict get $k attention] }
        return [dict create \
            jid         $room \
            eligible    [expr {![llength $reasons]}] \
            reasons     $reasons \
            enabled     $enabled \
            offered     [expr {$enabled || ![llength $reasons]}] \
            member_list [dict getdef $st list none] \
            members     $members \
            attention   $attention \
            profile     [dict getdef $st profile ""] \
            unreachable [$self UnreachableList [dict getdef $st unreachable {}]]]
    }

    # One member's keys as a room message sees them: {jid keys trusted
    # undecided untrusted compromised attention reason}. The counts are of
    # the keys of devices still on their list. reason: why they stopped the
    # last send that failed closed (UnreachableList), "" if they did not.
    # attention: they stopped it, or none of their devices would be
    # encrypted to (none known, all distrusted, or undecided ones that blind
    # trust does not cover: Usable), or one would hold a send up (undecided
    # and not Usable), or a key of theirs is compromised.
    method MemberKeys {room member} {
        set k [dict create jid $member keys 0 trusted 0 undecided 0 \
            untrusted 0 compromised 0]
        set usable 0
        set held 0
        if {$Keys ne ""} {
            set verified [$self AnyVerified $member]
            foreach row [$self Devices $member] {
                if {![dict get $row active] || [dict get $row fingerprint] eq ""} continue
                set trust [dict get $row trust]
                dict incr k keys
                dict incr k $trust
                if {[$self Usable $member [dict get $row device] $verified]} {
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

    # muc's member source (SetMemberSource): the room's members as this
    # module knows them, {list L members {bareJid affiliation ...}}.
    method PeopleMembers {room} {
        set room [jid norm $room]
        if {![dict exists $Rooms $room]} {
            return [dict create list none members {}]
        }
        dict create list [dict get $Rooms $room list] \
            members [dict get $Rooms $room members]
    }

    # The `keys` of a person of muc people: a member's MemberKeys where the
    # room can use OMEMO, {} for anyone else and for us.
    method PersonKeys {room real} {
        set room [jid norm $room]
        if {$real eq "" || $real eq $accountJid || $Keys eq ""} { return {} }
        if {![dict exists $Rooms $room members $real]} { return {} }
        if {[llength [$self RoomReasons $room]]} { return {} }
        return [$self MemberKeys $room $real]
    }

    # <RoomStatus>, when it says something new; the room's people then
    # carry new keys, or new members, too.
    method EmitRoomStatus {room} {
        # Its members, their lists and their trust are its versions too.
        $self RefreshChatState $room
        set status [$self RoomStatus $room]
        if {[dict exists $Rooms $room]} {
            if {[dict get $Rooms $room shown] eq $status} return
            dict set Rooms $room shown $status
        }
        $client emit omemo <RoomStatus> -jid $room -status $status
        catch {$client muc PeopleChanged $room}
    }

    # room_status -jid $room: whether the room can use OMEMO and why not,
    # whether it is on, who it is encrypted to, under which profile the
    # last message went and who stopped the last one that failed.
    tackymethod room_status {args} {
        set room [::xmpp::client::omemo::roomOf [dict get $args -jid]]
        if {$room eq ""} { return -code error "not a room JID: [dict get $args -jid]" }
        return [$self RoomStatus $room]
    }

    # =====================================================================
    # Healing
    # =====================================================================

    # Rebuild a broken session: fetch the peer's bundle afresh (the one that
    # made the broken session is no evidence of anything) and send the empty
    # message of the session built from it, so the peer adopts a session we
    # share. Rate-limited per device and profile (HEAL_WINDOW_MS), so two
    # confused clients cannot re-key in a loop; `force` is the user's reset
    # (reset_sessions), which goes past the window.
    #
    # Only a device the peer lists is healed, its list read first when it is
    # not known: the sid is the sender's to choose, and each heal fetches a
    # bundle and keeps a deadline (HealAt). The deadlines are kept small:
    # one that has passed is forgotten at the next heal, and so is one
    # further ahead than a window, which only a clock set back since can
    # have made (it would otherwise block the device's heals for the whole
    # step back); past HEAL_MAX of them a heal is not run.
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
        set now [clock milliseconds]
        set window $::xmpp::client::omemo::HEAL_WINDOW_MS
        set HealAt [dict filter $HealAt script {k at} {
            expr {$at > $now && $at - $now <= $window}
        }]
        if {!$force && [dict exists $HealAt $key]} {
            jlog debug "OMEMO heal $jid/$dev: inside the window, skipped"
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

    # The list a heal waited for (Heal): the heal goes ahead when it names
    # the device.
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
        # A bundle the ratchet refuses (a pre-key that does not decode) is a
        # raised error, not a status: logged here rather than left to the
        # background error handler. The session the heal meant to replace
        # is still in place.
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
        $self NotifySessionReady $jid
    }

    # An empty OMEMO message to one device over the session there is --
    # nothing fetched or rebuilt -- so its sending chain gets the reply its
    # forward secrecy waits for (XEP-0384: after 53 messages read from it
    # with none sent back), or its key exchange the answer it repeats itself
    # until it has.
    method Heartbeat {jid dev p} {
        if {$Keys eq "" || $p ni $::xmpp::client::omemo::PROFILES} return
        if {[$self Session $jid $dev $p] eq ""} {
            jlog debug "OMEMO heartbeat $jid/$dev ($p): no session"
            return
        }
        $self SendEmpty $jid $p [$self EmptyMessage $jid $dev $p]
        jlog debug "OMEMO heartbeat $jid/$dev ($p): sent"
    }

    # The message around a payload-less <encrypted/> (a heal's key transport,
    # a heartbeat), as the old stack wrote it: a store hint, so it reaches a
    # device that is offline, and no body: there is nothing for a client
    # without OMEMO to be told. Under OMEMO 2 an EME hint names it, as the
    # old stack's did; under 0.3 none does.
    method SendEmpty {jid p enc} {
        $client write [j message -to $jid -type chat {
            j #as-is [::xmpp::client::omemo::encToNode $enc]
            if {$p eq "v2"} {
                j encryption -ns $::xmpp::client::omemo::NS_EME -name OMEMO \
                    -namespace [::xmpp::client::omemo::ns v2]
            }
            j store -ns $::xmpp::client::omemo::NS_HINTS
        }]
    }

    # =====================================================================
    # Our own identities, listed and wiped by hand
    # =====================================================================
    #
    # An account collects identities: every install publishes a device id on
    # our lists and a bundle beside it, under both profiles. What the module
    # prunes on its own (OwnBundleGone, PruneIdleOwn) is conservative by
    # design. The user's ruling of 2026-10-01: no more automatic cleanup
    # than that, but a manual call to wipe them -- all, or one by one, under
    # either profile. Everything here reads and writes both profiles, and
    # none of it goes through what PROFILES drives (FetchDevicelist,
    # ApplyDevicelist): a listing changes nothing, and a wipe changes only
    # what it was asked to.
    #
    #   own_devices                                         -> list of OmemoOwnDevice
    #   wipe_own_device  -device D ?-profile P?             -> OmemoWipe
    #   wipe_own_devices ?-profile P? ?-include_self 0|1?   -> OmemoWipe
    #
    # P is legacy, v2 or both (the default). All three read the server
    # first, so they answer through -command once it has; a refusal before
    # anything was changed goes to -onerror (another wipe running, no
    # identity yet, no such device, our publications unreadable), and what
    # went wrong once a change was under way is in the reply, per device and
    # profile.
    #
    # This device, under a profile this build speaks, is the one thing a
    # wipe cannot simply take away: it would go on running unlisted, and so
    # unreachable, until its next connect put it back. Wiping it all the
    # same (wipe_own_device with its id, or -include_self 1) is taken for
    # what it amounts to, a reinstall: its publications go, and so does the
    # identity behind them -- keys and sessions -- and a fresh one is made,
    # drawn against our lists as a new account's is, and published
    # (RenewIdentity); the account is consistent at once, and the host hears
    # <IdentityReady> with the new device id; the old id leaves both of our
    # lists, whichever profile was wiped. (A profile this build did not
    # speak would make this device's publication under it a leftover like
    # any other device's: PROFILES decides, and both are spoken.)
    #
    # What could put a wiped device back. Our own list's +notify
    # (ApplyDevicelist) republishes only when this device is missing from it,
    # and adds only this device's id. A publish built from the list as it was
    # before the wipe (FlushOwnPrunes, retireDevice) goes through
    # PublishDevicelist, which leaves out what a wipe in flight is taking
    # off (Wiped), under either profile. Another client still running under a wiped id puts
    # itself back when it next connects, as every client does: wiping a
    # device in use is a choice the listing lets the user see before making.
    #
    # Local state goes with a wiped device of ours: its session under the
    # profile wiped, and, once no list of ours names it any more, its key and
    # row too (ForgetDevice), so it leaves trust_list.

    # own_devices: our account's published identities under both profiles,
    # read from the server now. One OmemoOwnDevice per device id that a list
    # of ours names or that has a bundle, and this device whatever the server
    # holds of it.
    method own_devices {args} {
        array set opts {-command "" -onerror ""}
        array set opts $args
        $self TakeInventory [mymethod OnOwnDevicesInventory $opts(-command) $opts(-onerror)]
    }

    method OnOwnDevicesInventory {cb onerr inv err} {
        if {$err ne ""} {
            ::xmpp::client::omemo::answerError $onerr {OMEMO OWN_UNREADABLE} $err
            return
        }
        ::xmpp::client::omemo::answer $cb [$self OwnDeviceRows $inv]
    }

    method OwnDeviceRows {inv} {
        set own [expr {$Keys eq "" ? 0 : $Device}]
        # What this device knows of each of our other devices: its trust and
        # when a message of its last decrypted here (trust_list's rows).
        set known [dict getdef $Devs $accountJid {}]
        set rows [list]
        foreach dev [::xmpp::client::omemo::inventoryDevices $inv $own] {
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
                last_active [dict getdef $known $dev last_active 0]]
        }
        return $rows
    }

    # The fingerprint the user knows a device of ours by: this device's own,
    # the one its legacy bundle carries, else the one on record for it, ""
    # when there is none (a :2 bundle's key is the Ed25519 form, whose
    # fingerprint is not this one's).
    method OwnDeviceFingerprint {inv dev own} {
        if {$Keys ne "" && $dev == $own} { return [$self own_fingerprint] }
        set key [::xmpp::client::omemo::raw [dict getdef [dict get $inv keys] $dev ""]]
        if {[string length $key] == 32} { return [binary encode hex $key] }
        if {$Keys eq ""} { return "" }
        return [$self Fingerprint $accountJid $dev]
    }

    # wipe_own_device -device D ?-profile legacy|v2|both?: take D off our
    # device list under each profile named and delete its bundle there.
    # Refused (NO_DEVICE) when no list names it and it has no bundle under
    # any of them.
    method wipe_own_device {args} {
        array set opts {-command "" -onerror "" -profile both}
        array set opts $args
        if {![info exists opts(-device)] || ![string is entier -strict $opts(-device)]
                || $opts(-device) <= 0 || $opts(-device) > 0x7fffffff} {
            return -code error -errorcode {OMEMO BAD_ARGS} \
                "wipe_own_device: -device must be a device id"
        }
        $self WipeOwn [expr {$opts(-device) + 0}] $opts(-profile) 1 \
            $opts(-command) $opts(-onerror)
    }

    # wipe_own_devices ?-profile P? ?-include_self 0|1?: the same for every
    # device of ours published under the profiles named -- on a list or with
    # a bundle -- but this device under a profile it speaks unless
    # -include_self.
    method wipe_own_devices {args} {
        array set opts {-command "" -onerror "" -profile both -include_self 0}
        array set opts $args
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

    # What the server holds is read; now each profile's targets, and one
    # request per change: the list republished without them (or its node
    # deleted when nothing is left on it), and each bundle deleted -- the
    # legacy node of the device, or its item on the :2 node (the whole node
    # when every item on it goes).
    method WipeWithInventory {which profiles includeSelf cb onerr inv err} {
        if {$err ne ""} {
            set Wiping 0
            ::xmpp::client::omemo::answerError $onerr {OMEMO OWN_UNREADABLE} $err
            return
        }
        if {$Keys eq ""} {
            set Wiping 0
            ::xmpp::client::omemo::answerError $onerr {OMEMO NOT_READY} "OMEMO is not ready"
            return
        }
        set own $Device
        # pending starts at 1, for this setup itself, so that no answer can
        # finish the wipe before every request is out.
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
                ::xmpp::client::omemo::answer $cb [dict create ok 1 renewed 0 device $own results {}]
            } else {
                ::xmpp::client::omemo::answerError $onerr {OMEMO NO_DEVICE} \
                    "device $which is on none of our [join $profiles { or }] lists\
                     and has no bundle there"
            }
            return
        }
        $self WipeOpDone
    }
    # The wipe in flight (WipeWithInventory): its callbacks, what it read,
    # and results {device profile} -> {list S bundle S}, S being pending,
    # removed, absent (nothing there to remove: not listed, no bundle, or
    # item-not-found) or the error condition the server answered.
    variable Wipe {}

    method WipeOwnList {p left off labels} {
        dict incr Wipe pending
        set node [::xmpp::client::omemo::devicesNode $p]
        if {![llength $left]} {
            $client iq request -type set -payload \
                [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB_OWNER { j delete -node $node }] \
                -command [mymethod OnWipeOwnList $p $left $off]
            return
        }
        # Every other entry and label as published: only the wiped go.
        set labels [dict filter $labels script {dev entry} { expr {$dev in $left} }]
        $self Publish $node current [::xmpp::client::omemo::deviceListToNode $p $left $labels] 1 0 \
            [mymethod OnWipeOwnListPublished $p $left $off $labels]
    }

    method OnWipeOwnListPublished {p left off labels withOptions stanza} {
        if {$withOptions && [xsearch $stanza -get @type] eq "error"} {
            # As PublishDevicelist does: a server that refuses the options
            # gets the list bare, and then its node opened.
            jlog warn "OMEMO $p device list publish (wipe) rejected with options\
                ([xsearch $stanza error * -gather tag]); publishing bare"
            $self Publish [::xmpp::client::omemo::devicesNode $p] current \
                [::xmpp::client::omemo::deviceListToNode $p $left $labels] 0 0 \
                [mymethod OnWipeOwnListPublished $p $left $off $labels]
            return
        }
        if {!$withOptions && [xsearch $stanza -get @type] ne "error"} {
            $self MakeNodeOpen [::xmpp::client::omemo::devicesNode $p]
        }
        $self OnWipeOwnList $p $left $off $stanza
    }

    method OnWipeOwnList {p left off stanza} {
        set cond [::xmpp::client::omemo::errorCondition $stanza]
        # A list node already gone has nothing left to take anyone off.
        set outcome [expr {$cond eq "" ? "removed"
            : $cond eq "item-not-found" ? "absent" : $cond}]
        if {$outcome ne $cond && $p in $::xmpp::client::omemo::PROFILES && $Keys ne ""} {
            # What the server now holds, as OnDevicelistPublished records it.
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
                    [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB_OWNER {
                        j delete -node [::xmpp::client::omemo::bundlesNode legacy $d]
                    }] -command [mymethod OnWipeOwnBundle $p [list $d]]
            }
            return
        }
        set node [::xmpp::client::omemo::bundlesNode v2]
        if {[llength [lmap id $v2items { if {$id in $devices} continue; set id }]] == 0} {
            # Nothing would be left on the :2 bundles node: delete it.
            dict incr Wipe pending
            $client iq request -type set -payload \
                [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB_OWNER { j delete -node $node }] \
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
        set cond [::xmpp::client::omemo::errorCondition $stanza]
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

    # Every request answered: forget locally what went, renew this device's
    # identity when it was wiped under a profile it speaks, and answer.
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
        # A device's publications under a profile are gone when neither of
        # its two came back with an error.
        set gone [dict create]
        dict for {key r} $results {
            lassign $key d p
            set clean [expr {[dict get $r list] in {removed absent}
                && [dict get $r bundle] in {removed absent}}]
            if {!$clean} { set ok 0; continue }
            dict lappend gone $d $p
        }
        if {$Keys ne ""} {
            dict for {d ps} $gone {
                if {$d == $own} {
                    foreach p $ps { if {$p in $::xmpp::client::omemo::PROFILES} { set renew 1 } }
                    continue
                }
                # Still named by a list of ours (the other profile's, not
                # wiped): only what was this profile's goes. Named by none:
                # the device is forgotten.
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
                foreach p $ps {
                    if {[dict exists $OwnGone [list $d $p]]} {
                        catch {after cancel [dict get $OwnGone [list $d $p]]}
                        dict unset OwnGone [list $d $p]
                    }
                }
            }
        }
        if {$renew} {
            # Our lists as they now stand, and the ids the old device and
            # every other published identity hold, none of which the new
            # device may take.
            set taken [list $own]
            foreach q {legacy v2} {
                lappend taken {*}[dict get $inv lists $q] {*}[dict get $inv bundles $q]
            }
            $self RenewIdentity [lsort -unique -integer $taken] [dict get $w remaining]
        }
        if {$Keys ne ""} { $self EmitTrustList $accountJid }
        set rows [list]
        foreach key [lsort -index 0 -integer [dict keys $results]] {
            lassign $key d p
            lappend rows [dict create device $d profile $p this [expr {$d == $own}] \
                {*}[dict get $results $key]]
        }
        ::xmpp::client::omemo::answer [dict get $w cb] [dict create ok $ok renewed $renew \
            device [expr {$Keys eq "" ? 0 : $Device}] results $rows]
    }

    # A fresh identity in place of this device's, which a wipe took off a
    # list it speaks: what a reinstall does, without the reinstall. The
    # identity, its keys and its sessions go; what we know of peers (their
    # keys, our trust in them) stays, as for a backup import (EnsureAccount).
    # The new device id is drawn clear of $taken, the new device goes onto
    # our lists as they now stand ($remaining, profile -> devices) and its
    # bundle is published, all as for a new account's first connect.
    method RenewIdentity {taken remaining} {
        set old $Device
        $self CloseKeys
        set Answered {}
        $store commit [list [::tacky::core::storage::op_module_delete $accountId $::xmpp::client::omemo::MODULE ratchet]]
        jlog inform "OMEMO this device ($old) was wiped from our lists; making a new identity"
        $self EnsureAccount $taken
        foreach p $::xmpp::client::omemo::PROFILES {
            # The old identity is gone under every profile, not only the
            # one wiped: its id leaves each list the new device goes on.
            set devices [lsearch -all -inline -not -exact [dict getdef $remaining $p \
                [dict getdef $Lists [list $accountJid $p] {}]] $old]
            dict unset Lists [list $accountJid $p]
            $self PublishBundle $p 1
            $self ApplyDevicelist $accountJid $p $devices
        }
    }

    # ---- reading what we have published (TakeInventory) ----

    # Read everything our account has published under both profiles -- the
    # two device lists, the :2 bundles node, and each legacy bundle node
    # (those disco#items on our JID shows, or, where a server does not say,
    # every device the rest names) -- and run
    #   {*}$cb $inventory $error
    # $error is "" or what could not be read: anything but item-not-found,
    # which is an answer (nothing there). $inventory:
    #   lists    profile -> devices on that list (empty for no node)
    #   labels   device -> {label L labelsig S}, the :2 list's, as published
    #   bundles  profile -> devices with a bundle under it
    #   v2items  the item ids on the :2 bundles node
    #   keys     device -> its legacy bundle's identity key
    method TakeInventory {cb} {
        set n [incr InventorySerial]
        dict set Inventories $n [dict create cb $cb pending 0 phase 1 error "" \
            lists {legacy {} v2 {}} labels {} bundles {legacy {} v2 {}} \
            v2items {} keys {} nodes "unknown"]
        foreach p {legacy v2} {
            $self InventoryAsk $n [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
                j items -node [::xmpp::client::omemo::devicesNode $p]
            }] [list InventoryList $p]
        }
        $self InventoryAsk $n [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
            j items -node [::xmpp::client::omemo::bundlesNode v2]
        }] InventoryV2Bundles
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

    # Records what could not be read; the first such is what the caller hears.
    method InventoryFailed {n what stanza} {
        set cond [::xmpp::client::omemo::errorCondition $stanza]
        jlog warn "OMEMO reading our $what: $cond"
        if {[dict get $Inventories $n error] eq ""} {
            dict set Inventories $n error "our $what could not be read: $cond"
        }
    }

    method InventoryList {p n stanza} {
        set cond [::xmpp::client::omemo::errorCondition $stanza]
        if {$cond eq "item-not-found"} return
        if {$cond ne ""} { $self InventoryFailed $n "$p device list" $stanza; return }
        set node [::xmpp::client::omemo::listElementOf $stanza $p]
        if {$node eq ""} return
        set labels {}
        if {[catch {::xmpp::client::omemo::deviceListFromNode $node skipped labels} devices]} {
            jlog warn "OMEMO our $p device list unreadable: $devices"
            set devices {}
        }
        dict set Inventories $n lists $p $devices
        if {$p eq "v2"} { dict set Inventories $n labels $labels }
    }

    method InventoryV2Bundles {n stanza} {
        set cond [::xmpp::client::omemo::errorCondition $stanza]
        if {$cond eq "item-not-found"} return
        if {$cond ne ""} { $self InventoryFailed $n "OMEMO 2 bundles" $stanza; return }
        set ids {}
        set with {}
        foreach item [xsearch $stanza pubsub items item] {
            set id [xsearch $item -get @id]
            if {![string is entier -strict $id]} continue
            lappend ids $id
            if {[llength [xsearch $item bundle -ns [::xmpp::client::omemo::ns v2]]]} { lappend with $id }
        }
        dict set Inventories $n v2items $ids
        dict set Inventories $n bundles v2 $with
    }

    # disco#items on our JID: the PEP nodes we own, of which the legacy
    # bundle nodes are what we want. A server that does not answer it only
    # costs a fetch per device.
    method InventoryNodes {n stanza} {
        if {[::xmpp::client::omemo::errorCondition $stanza] ne ""} return
        set prefix [string range [::xmpp::client::omemo::bundlesNode legacy 1] 0 end-1]
        set devs {}
        foreach item [xsearch $stanza query item] {
            set node [xsearch $item -get @node]
            if {![string match $prefix* $node]} continue
            set id [string range $node [string length $prefix] end]
            if {[string is entier -strict $id] && $id > 0} { lappend devs $id }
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
            $self InventoryAsk $n [j pubsub -ns $::xmpp::client::omemo::NS_PUBSUB {
                j items -node [::xmpp::client::omemo::bundlesNode legacy $dev]
            }] [list InventoryLegacyBundle $dev]
        }
    }

    method InventoryLegacyBundle {dev n stanza} {
        set cond [::xmpp::client::omemo::errorCondition $stanza]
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

    # 0 is no device id (XEP-0384's are 1 to 2^31-1): the identity does not
    # exist yet.
    tackymethod device_id {args} {
        if {$Keys eq ""} { return 0 }
        return $Device
    }

    # Our device id once a device list of ours on the server names it, as
    # this connection has read or published it; 0 before. A device a peer
    # is told about (a call's JMI <device/>) must be one the peer can find:
    # a fresh identity exists some round trips before its list goes out
    # (the bundle first, ListHeld), and a peer that fetched the list in
    # between reads no device and cannot seal anything for us.
    #
    # Our legacy list, as a call's sealed elements are 0.3 ones (encrypt).
    method listed_device_id {} {
        if {$Keys eq "" || "legacy" ni [$self ListedProfiles $accountJid $Device]} {
            return 0
        }
        return $Device
    }

    tackymethod account_jid {args} { return $accountJid }

    # device_list -jid $peerJid -> the peer's devices under either profile,
    # as known this connection (empty when nothing has been fetched).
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

    # Warm a peer: fetch both device lists (and, through ApplyDevicelist, the
    # bundles of their devices) so a later encrypt is a cache hit. -command
    # fires once both lists have answered, with the peer's devices: one
    # argument, as a host's request is answered.
    method prepare_chat {args} {
        array set opts {-command {apply {args {}}}}
        array set opts $args
        set peerJid $opts(-jid)
        # A second call for a peer already being prepared waits for the
        # same fetches, and is answered with the first.
        if {[dict exists $PrepareState $peerJid]} {
            dict with PrepareState $peerJid { lappend cbs $opts(-command) }
            return
        }
        dict set PrepareState $peerJid \
            [dict create pending [llength $::xmpp::client::omemo::PROFILES] cbs [list $opts(-command)]]
        foreach p $::xmpp::client::omemo::PROFILES {
            $self FetchDevicelist $peerJid $p [mymethod AfterPrepareChat]
        }
    }
    # peerJid -> {pending N cbs {C ...}} for prepare_chat calls still
    # waiting: every caller of one peer's, in order.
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

    # Every waiting prepare_chat for $peerJid answered with its devices as
    # known now. The link dropping answers them too (OnDisconnect), before
    # the lists are forgotten: a fetch it cut short is never answered, and
    # a host's request must be.
    method AnswerPrepared {peerJid} {
        if {![dict exists $PrepareState $peerJid]} return
        set cbs [dict get $PrepareState $peerJid cbs]
        dict unset PrepareState $peerJid
        set devices [$self device_list -jid $peerJid]
        foreach cb $cbs {
            if {[catch {{*}$cb $devices} err]} {
                jlog warn "OMEMO prepare_chat $peerJid: the answer failed: $err"
            }
        }
    }

    # trust_list -jid $peerJid -> an OmemoTrust per device the account knows
    # for that peer (Devices): {jid device trust active fingerprint
    # new_fingerprint label profiles downgrade last_active verified},
    # new_fingerprint being the key a device now claims when its key changed
    # (a compromised one, or a trusted or untrusted one that kept its trust:
    # KeyChanged), "" otherwise,
    # profiles the generations it speaks that we speak too (listed now, or
    # proven before), last_active when its latest message that decrypted was
    # sent (unix seconds, 0 for none; DoDecrypt's $when), label its :2
    # list's when the signature verifies (DeviceLabel), downgrade whether
    # the downgrade rule holds it back (a device on a legacy list that is
    # proven to speak OMEMO 2 and cannot be written in it: Downgraded).
    # For a room, the rows of every member's devices (not our own: those are
    # our account's list), each naming its member in `jid`.
    tackymethod trust_list {args} {
        if {$Keys eq ""} { return [list] }
        set jid [dict get $args -jid]
        if {[$self IsRoom $jid]} {
            set out [list]
            foreach m [$self RoomMembers [::xmpp::client::omemo::roomOf $jid]] {
                lappend out {*}[$self trust_list -jid $m]
            }
            return $out
        }
        lmap row [$self Devices $jid] {
            dict create jid $jid \
                device          [dict get $row device] \
                trust           [dict get $row trust] \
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
                last_active     [dict get $row last_active] \
                verified        [expr {[dict get $row trust] eq "trusted"
                    && [$self Verified $jid [dict get $row device] [dict get $row fingerprint]]}]
        }
    }

    # Blind Trust Before Verification: the account setting omemo.blind_trust,
    # on unless switched off.
    tackymethod blind_trust {args} {
        set v ""
        catch {set v [$client setting get -key omemo.blind_trust]}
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

    # Per-chat OMEMO toggle -- the user's choice, in this account's settings
    # under omemo.enabled.<jid>. Read at send time by tacky_message.
    # Whether a 1:1 message to this peer should be encrypted.
    #
    # With no choice of the user's the chat follows the peer (PeerSupport):
    # on when it announces an OMEMO device, or has ever had one on record
    # here, and while its lists are still to come (the send waits for them,
    # NOT_READY); off when every list we speak is known and empty -- a
    # contact whose client has no OMEMO, a gateway's transport JID -- so a
    # message to it goes out in the clear instead of failing TERMINAL "no
    # usable recipients" for good. The user's choice always wins: switched
    # on by hand, a chat with a peer that has no device keeps failing
    # closed, and never goes out in the clear on its own.
    #
    # Not when there is no ratchet. A stub build cannot
    # encrypt, and the default said it should: `OutgoingEncMode` asked for
    # `omemo`, `BuildMessageStanza` threw TACKY_OMEMO_NOT_READY, and the message
    # parked as pending waiting for a warming that can never run. Every 1:1
    # message in such a build vanished into that queue, silently, for ever.
    #
    # Answering 0 is the same rule the constructor already follows for the
    # `+notify` feature: a build without the extension does not claim OMEMO, so
    # nothing encrypts to it and it encrypts to nobody. That makes those chats
    # plaintext, which is a real loss and has to be visible rather than
    # inferred -- `is_enabled` is what the lock in the UI reads, and it now says
    # off. Restoring the extension restores the default with it; the stored
    # per-chat setting is left alone either way, so a chat turned off by hand
    # stays off and one never touched comes back on.
    method IsEnabled {peerJid} {
        if {!$HaveExtension} { return 0 }
        # A room is a room's question (IsRoomEnabled): eligible, then on
        # unless switched off.
        if {[$self IsRoom $peerJid]} {
            return [$self IsRoomEnabled [::xmpp::client::omemo::roomOf $peerJid]]
        }
        # A room's private message (room@muc/nick) goes in the clear: its
        # occupant is nobody whose devices this client can look up by that
        # address, and sending one encrypted is not supported (PmSender).
        # A contact's full JID (a call's JMI) is not a room's and stays as
        # below.
        if {[jid resource $peerJid] ne "" && [$self IsRoom [jid bare $peerJid]]} { return 0 }
        set v [$self ExplicitChoice $peerJid]
        if {$v ne ""} { return $v }
        return [expr {[$self PeerSupport $peerJid] ne "no"}]
    }

    # The user's own choice for a chat (or a room, by its bare JID): 1 or 0,
    # or "" when none was made.
    method ExplicitChoice {jid} {
        set v ""
        catch {set v [$client setting get -key omemo.enabled.$jid]}
        if {$v eq ""} { return "" }
        return [expr {!![string is true -strict $v]}]
    }

    # What a 1:1 chat's peer has shown of OMEMO:
    #   yes      it lists a device this connection, or has a device on record
    #            here (a trust row: once a peer has been seen with OMEMO the
    #            default stays on, so a server that later withholds its list
    #            cannot turn the chat to plaintext; the send fails closed);
    #   no       every list we speak is known (fetched, or a settled error
    #            such as item-not-found) and empty, and nothing is on record;
    #   unknown  a list is still to come (or the identity is not loaded).
    # Our own account always speaks it (the chat with oneself).
    method PeerSupport {peerJid} {
        if {$Keys eq ""} { return unknown }
        if {$peerJid eq $accountJid} { return yes }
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

    # Whether a message stamped `omemo` by the default alone may go out in
    # the clear: no choice of the user's for the chat, and its peer has
    # shown it has no OMEMO at all (PeerSupport `no`). tacky_message asks it
    # for a send that was held while the peer's lists were still to come.
    method DefaultPlaintext {chatJid} {
        if {!$HaveExtension || [$self IsRoom $chatJid]} { return 0 }
        if {[$self ExplicitChoice $chatJid] ne ""} { return 0 }
        return [expr {[$self PeerSupport $chatJid] eq "no"}]
    }

    # chat_state -jid J -> OmemoChatState: what is_enabled answers, whether
    # it is the user's choice, what the peer (or the room) allows, and why,
    # as one word:
    #   explicit           on, switched on by the user
    #   default            on, by default (the peer has OMEMO, or its lists
    #                      are still to come)
    #   off_by_user        off, switched off by the user
    #   peer_unsupported   off by default: the peer announces no OMEMO device
    #   room_not_eligible  a room that is not members-only and non-anonymous
    #   unavailable        this build has no OMEMO
    # and the OMEMO versions of its recipients (ChatProfiles): `profiles`,
    # what a send would be written in now, and `legacy_jids`, who still has
    # a device that speaks 0.3 alone.
    method ChatState {jid} {
        set v [$self ExplicitChoice [expr {[$self IsRoom $jid]
            ? [::xmpp::client::omemo::roomOf $jid] : $jid}]]
        set explicit [expr {$v ne ""}]
        if {[$self IsRoom $jid]} {
            set room [::xmpp::client::omemo::roomOf $jid]
            set reasons [$self RoomReasons $room]
            set supports [expr {$reasons eq "unknown" ? "unknown"
                : [llength $reasons] ? "no" : "yes"}]
            set enabled [$self IsEnabled $room]
            set out [dict create jid $room]
        } else {
            set supports [$self PeerSupport $jid]
            set enabled [$self IsEnabled $jid]
            set out [dict create jid $jid]
        }
        if {!$HaveExtension} {
            set reason unavailable
        } elseif {$enabled} {
            set reason [expr {$explicit ? "explicit" : "default"}]
        } elseif {[$self IsRoom $jid] && $supports ne "yes"} {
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
        return [dict merge $out [$self ChatProfiles $jid]]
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

    # <ChatState> again for a chat the host was told about, when what it
    # answers is no longer what it was told.
    method RefreshChatState {jid} {
        if {![dict exists $ChatShown $jid]} return
        if {[$self ChatState $jid] ne [dict get $ChatShown $jid]} {
            $self EmitChatState $jid
        }
    }

    # The OMEMO versions of a chat's recipients -- the peer's devices, or
    # every member's of a room; ours are not counted, the indicator being
    # about the others -- as {profiles L legacy_jids L}:
    #   profiles     what a message to the chat would be written in now,
    #                best first: `v2`, `legacy`, both (the double envelope),
    #                or none while no device of theirs can be written to.
    #                Each device usable for a send (Usable) under the best
    #                profile its lists name that the chat's mode allows, as
    #                Plan chooses it (DeviceProfile).
    #   legacy_jids  the recipients with a usable device on a 0.3 list and
    #                not on their :2 one, whatever the mode: who keeps a
    #                chat in 0.3 (auto), or is not reached in it (modern).
    # From the lists as known; nothing is fetched.
    method ChatProfiles {jid} {
        set out [dict create profiles {} legacy_jids {}]
        if {!$HaveExtension || $Keys eq ""} { return $out }
        if {[$self IsRoom $jid]} {
            set chat [::xmpp::client::omemo::roomOf $jid]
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
            set v2 [dict getdef $Lists [list $peer v2] {}]
            set devs [lsort -unique [concat $v2 [dict getdef $Lists [list $peer legacy] {}]]]
            foreach dev $devs {
                if {![$self Usable $peer $dev $verified]} continue
                if {$dev ni $v2 && $peer ni $legacyJids} { lappend legacyJids $peer }
                set p [$self DeviceProfile $peer $dev $ps]
                if {$p ne "" && $p ni $used} { lappend used $p }
            }
        }
        dict set out profiles [lmap p $::xmpp::client::omemo::PROFILES {
            if {$p ni $used} continue; set p }]
        dict set out legacy_jids [lsort $legacyJids]
        return $out
    }

    # The profile Plan would write device $dev of $jid in under $ps, or ""
    # when it would not write to it: the best one it is listed under, past
    # OMEMO 2 to 0.3 only when its :2 bundle could not be had and there is
    # no :2 session; never 0.3 for a device the downgrade rule holds back,
    # nor a profile with no session whose bundle failed. Reads only.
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

    # A room's switch is kept under its bare JID; switching one on that is
    # not eligible is refused, with the reasons (RoomReasons), and changes
    # nothing. Switching one off is always taken.
    tackymethod set_enabled {args} {
        set peerJid [dict get $args -jid]
        set v [expr {!![string is true -strict [dict get $args -value]]}]
        if {[$self IsRoom $peerJid]} {
            set room [::xmpp::client::omemo::roomOf $peerJid]
            set reasons [$self RoomReasons $room]
            if {$v && [llength $reasons]} {
                return -code error -errorcode [list OMEMO ROOM_NOT_ELIGIBLE {*}$reasons] \
                    "OMEMO needs a members-only, non-anonymous room; $room is not\
                     ([join $reasons {, }])"
            }
            $client setting set -key omemo.enabled.$room -value $v
            $client emit omemo <Enabled> -jid $room -value [$self IsRoomEnabled $room]
            $self EmitRoomStatus $room
            $self EmitChatState $room
            $self ChatChoiceChanged
            return $v
        }
        $client setting set -key omemo.enabled.$peerJid -value $v
        $client emit omemo <Enabled> -jid $peerJid -value [$self IsEnabled $peerJid]
        $self EmitChatState $peerJid
        $self ChatChoiceChanged
        return $v
    }

    tackymethod is_enabled {args} {
        return [$self IsEnabled [dict get $args -jid]]
    }

    # pull -event <Ev> ?-jid X? re-emits a pullable event with current state.
    tackymethod pull {args} {
        array set opts $args
        switch -- $opts(-event) {
            <TrustList>  { $self EmitTrustList $opts(-jid) }
            <BlindTrust> { $client emit omemo <BlindTrust> -value [$self blind_trust] }
            <NewDevice>  { $self PromptWaiting [expr {[info exists opts(-jid)] ? $opts(-jid) : ""}] }
            <Enabled>    {
                $client emit omemo <Enabled> -jid $opts(-jid) -value [$self IsEnabled $opts(-jid)]
            }
            <ChatState>  { $self EmitChatState $opts(-jid) }
            <RoomStatus> {
                set room [::xmpp::client::omemo::roomOf $opts(-jid)]
                $client emit omemo <RoomStatus> -jid $room -status [$self RoomStatus $room]
            }
            default {
                return -code error "omemo pull: event $opts(-event) is not pullable"
            }
        }
    }

    # trust -jid $peerJid -device $peerDev -state $newState
    # Free movement among {undecided, trusted, untrusted}. compromised is
    # system-set and sticky: it can only be left through accept_identity.
    # Throws {OMEMO TRUST_TRANSITION} on a disallowed transition and
    # {OMEMO TRUST_NO_DEVICE} for a device whose key has never been seen.
    # This device itself is no one's to judge: it is listed among our own
    # devices, with the fingerprint of the session every send keeps with it,
    # and a trust change for it is TRUST_TRANSITION.
    # -blind 1 (with trusted alone) is the new-device prompt's "Blind trust":
    # the device is trusted, but not verified (the row's `blind`, no key
    # kept in omemo_verified), and does not end blind trust for the JID's
    # other devices (AnyVerified). trusted without it is the user's own
    # verification, as before, and clears `blind`.
    tackymethod trust {args} {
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
        set row [$self Row $peerJid $peerDev]
        if {$row eq ""} {
            # Listed, but its key is not in yet -- a device that has only
            # just logged in: its bundle is fetched now and the choice
            # applied when it lands (ApplyPendingTrust), rather than refused
            # until a message has gone both ways.
            set ps [$self ListedProfiles $peerJid $peerDev]
            if {![llength $ps]} {
                return -code error -errorcode {OMEMO TRUST_NO_DEVICE} \
                    "no trust row for $peerJid/$peerDev"
            }
            dict set PendingTrust [list $peerJid $peerDev] $newState
            if {$blind} {
                dict set PendingBlind [list $peerJid $peerDev] 1
            } else {
                dict unset PendingBlind [list $peerJid $peerDev]
            }
            foreach p $ps {
                $self FetchBundle $peerJid $peerDev $p [mymethod ApplyPendingTrust] 1
            }
            return
        }
        set current [dict get $row trust]
        if {$current eq "compromised"} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} "compromised is sticky"
        }
        set new [dict replace $row trust $newState]
        if {$blind} { dict set new blind 1 } else { dict unset new blind }
        $self PutRow $peerJid $peerDev $new
        $self NoteVerified $peerJid $peerDev [expr {$blind ? "blind" : $newState}]
        # The user's word goes to our other devices (omemotrustsync.tcl);
        # a blind one is this device's alone.
        if {!$blind} { $self RecordDecision $peerJid $peerDev $newState }
        if {$current eq $newState} {
            if {$new ne $row} { $self EmitTrustList $peerJid }
            return
        }
        $client emit omemo <TrustChanged> -jid $peerJid -device $peerDev -state $newState
        $self EmitTrustList $peerJid
    }

    # forget_inactive -jid $jid -> how many devices it forgot
    # The user's "Clear inactive devices": every device of $jid that no list
    # names any more -- an old install, a reinstalled phone -- has its key,
    # session and row deleted here (ForgetDevice), so it leaves trust_list. Nothing goes to the server: the lists already
    # leave it out. This device is never one; a device listed again later
    # is fetched afresh, as any new one.
    tackymethod forget_inactive {args} {
        set jid [dict get $args -jid]
        if {$Keys eq ""} { return 0 }
        set n 0
        foreach row [$self Devices $jid] {
            set dev [dict get $row device]
            if {[dict get $row active]} continue
            if {$jid eq $accountJid && $dev == $Device} continue
            $self ForgetDevice $jid $dev
            dict unset PendingTrust [list $jid $dev]
            catch {$store commit [list [::tacky::core::storage::op_module_put_text $accountId \
                $::xmpp::client::omemo::VERIFIED_MODULE "$jid $dev" ""]]}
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

    # A bundle fetched for a trust the user chose before the key was in
    # (trust). The choice is applied where the key's row is made (SetBundle,
    # or Unwrap when a message brings the key first), on whichever fetch or
    # connection that happens, so a fetch that fails or a link that drops
    # meanwhile does not lose it; here only a row that something else made
    # meanwhile is caught up. A choice made blind is never recorded as
    # verified (TakePendingTrust).
    method ApplyPendingTrust {jid dev p ok} {
        if {!$ok || $Keys eq ""} return
        set row [$self Row $jid $dev]
        if {$row eq ""} return
        set state [$self TakePendingTrust $jid $dev]
        if {$state eq ""} return
        if {[dict get $row trust] eq "compromised"} {
            jlog debug "OMEMO $jid/$dev: the trust chosen before its key arrived not applied"
            return
        }
        set row [dict replace $row trust $state]
        set blind 0
        if {[dict exists $PendingBlind [list $jid $dev]]} {
            dict unset PendingBlind [list $jid $dev]
            if {$state eq "trusted"} { dict set row blind 1; set blind 1 }
        }
        $self PutRow $jid $dev $row
        if {!$blind} { $self RecordDecision $jid $dev $state }
        $client emit omemo <TrustChanged> -jid $jid -device $dev -state $state
        $self EmitTrustList $jid
    }

    # Whether the user trusted this key themselves (the trust picker, Set
    # all, a scanned code), as against blind trust: the fingerprint they
    # trusted is kept, so a key that changed since is not "verified".
    method Verified {jid dev fp} {
        if {$fp eq ""} { return 0 }
        if {[catch {$store module_get_text $accountId $::xmpp::client::omemo::VERIFIED_MODULE "$jid $dev"} v]} {
            return 0
        }
        return [expr {$v eq $fp}]
    }

    # The user's own choice for a device: trusted keeps its key as verified,
    # anything else forgets it.
    method NoteVerified {jid dev state} {
        set fp [expr {$state eq "trusted" ? [$self Fingerprint $jid $dev] : ""}]
        catch {$store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            $::xmpp::client::omemo::VERIFIED_MODULE "$jid $dev" $fp]]}
    }

    # reset_sessions -jid $peerJid -> how many devices it re-keys
    # The user's "Reset sessions" (the FFI app's reset_peer): every device of
    # the peer known this connection gets a fresh bundle and a key transport,
    # exactly the heal a broken session gets, but now and past the heal
    # window. Trust is untouched. Refused while no device is known -- the
    # lists arrive once the chat has been prepared or a message has come.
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

    # accept_identity -jid $peerJid -device $peerDev ?-fingerprint F?
    # The user has checked the new fingerprint: the old key, session and the
    # bundle held for it go, and the device starts over pinned to the key it
    # now claims -- at once, rather than at its next bundle, so no third key
    # can slip in between. F is the fingerprint the user was shown (hex, as
    # trust_list's new_fingerprint): when the device has claimed another key
    # since, the call is refused ({OMEMO FINGERPRINT_MISMATCH}) and nothing
    # changes, so what is pinned is what the user saw; without it the key
    # last claimed is pinned. A device with a new key is one whose key
    # changed (KeyChanged): compromised, or trusted or untrusted with the
    # change recorded. It starts over undecided, or untrusted if the user
    # had said so: a new key does not undo a refusal. What it was proven to
    # speak and when it was active are the device's, and stay.
    tackymethod accept_identity {args} {
        set peerJid [dict get $args -jid]
        set peerDev [dict get $args -device]
        set row [$self Row $peerJid $peerDev]
        if {$row eq "" || [dict getdef $row new_key ""] eq ""} {
            return -code error -errorcode {OMEMO TRUST_TRANSITION} \
                "$peerJid/$peerDev has no new key to accept"
        }
        set newKey [dict get $row new_key]
        set shown [string tolower [regsub -all {[\s:]} [dict getdef $args -fingerprint ""] ""]]
        if {$shown ne "" && $shown ne $newKey} {
            return -code error -errorcode {OMEMO FINGERPRINT_MISMATCH} \
                "$peerJid/$peerDev now claims another key than the one shown"
        }
        $self AcceptKey $peerJid $peerDev $newKey
        $self RecordDecision $peerJid $peerDev accepted
    }

    # accept_identity's change, once the key is the one the device claims
    # (new_key): the old key's sessions and bundles go under both profiles
    # (the key is the device's, whichever profile it speaks), and the device
    # starts over pinned to $newKey, undecided, or untrusted if it was.
    method AcceptKey {peerJid peerDev newKey} {
        set row [$self Row $peerJid $peerDev]
        set before [dict get $row trust]
        set trust [expr {$before eq "untrusted" ? "untrusted" : "undecided"}]
        foreach q {legacy v2} { $self ForgetDevice $peerJid $peerDev $q }
        $self PutRow $peerJid $peerDev [dict remove [dict replace $row key $newKey trust $trust new_key ""] key_v2]
        $self NoteVerified $peerJid $peerDev $trust
        if {$trust ne $before} {
            $client emit omemo <TrustChanged> -jid $peerJid -device $peerDev -state $trust
        }
        $self EmitTrustList $peerJid
    }

    # -- Synced with our other devices: the chats' choices -------------------
    #
    # The per-chat switch and mode (omemo.enabled.<jid>, omemo.mode.<jid>)
    # go to the account's other devices through omemochatsync.tcl, as one
    # list stamped omemo.chats_ts (microseconds), the list's own stamp: moved
    # past the clock and past the last stamp at every change here
    # (ChatChoiceChanged), taken from a newer list applied from elsewhere
    # (applyRemoteChats). Only chats with an explicit choice are listed.

    method ChatChoiceChanged {} {
        set old [$self chatsTs]
        set now [clock microseconds]
        $client setting set -key omemo.chats_ts -value [expr {$now > $old ? $now : $old + 1}]
        catch {$client omemochatsync publish}
    }

    method chatsTs {} {
        set v ""
        catch {set v [$client setting get -key omemo.chats_ts]}
        expr {[string is entier -strict $v] ? $v : 0}
    }

    # {ts entries}: every chat with an explicit choice, sorted by JID, each
    # {jid J enabled 0|1|"" mode auto|legacy|modern} ("" for no switch of
    # the user's, the default deciding).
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

    # A newer list from another device of ours ($ts past chatsTs; checked
    # by omemochatsync): it replaces the choices here whole, a chat it does
    # not list going back to the default, and is not published back. The
    # hosts are told what moved as the user's own switch would tell them:
    # <Enabled> and <ChatState>, a room's <RoomStatus>.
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
        foreach jid $touched {
            if {[$self IsRoom $jid]} {
                $client emit omemo <Enabled> -jid $jid -value [$self IsRoomEnabled $jid]
                $self EmitRoomStatus $jid
            } else {
                $client emit omemo <Enabled> -jid $jid -value [$self IsEnabled $jid]
            }
            $self EmitChatState $jid
        }
        return $touched
    }

    # -- Synced with our other devices: trust decisions ----------------------
    #
    # What the user decided about a device -- trusted after checking it
    # (`trusted`, never a blind trust), `untrusted`, back to `undecided`, or
    # a new key accepted (`accepted`, accept_identity) -- goes to the
    # account's other devices through omemotrustsync.tcl, bound to the key
    # it was about: {jid device} -> {fp F state S ts T done D}, F the key's
    # fingerprint (the key pinned when the decision was made; for accepted
    # the key accepted), T when (microseconds), D whether it is in force
    # here (local only). Kept as rows of module omemo_decision ("jid dev").
    # Per device the newest stamp wins. One from another device is applied
    # here only to the same key, and only to a key this device has itself
    # pinned (its row's key, for trusted, untrusted and undecided) or seen
    # claimed (its row's new_key, for accepted) -- each vouched for here by
    # a bundle's signature or the ratchet (invariant 3) -- so a synced entry
    # never pins anything; until then it waits (RetryDecisions, whenever a
    # device's row is made or its key changes). A synced `trusted` is a
    # verification here too: it ends blind trust for the JID (AnyVerified).
    # A compromised device is left as it is (only accept_identity, or an
    # `accepted` for the key it claims, moves it). This device is never in
    # it.
    variable Decisions {}
    variable DecisionsLoaded 0
    # {jid dev} -> 1 for the waiting decisions to try again, at idle.
    variable DecisionRetry {}
    variable DecisionRetryToken ""

    method LoadDecisions {} {
        if {$DecisionsLoaded} return
        set DecisionsLoaded 1
        set Decisions {}
        if {[catch {$store module_prefix $accountId $::xmpp::client::omemo::DECISION_MODULE ""} rows]} return
        foreach {key value} $rows {
            set d [encoding convertfrom utf-8 $value]
            if {[catch {dict get $d ts}] || [llength $key] != 2} continue
            dict set Decisions $key $d
        }
    }

    method PutDecision {jid dev d} {
        dict set Decisions [list $jid $dev] $d
        catch {$store commit [list [::tacky::core::storage::op_module_put_text $accountId \
            $::xmpp::client::omemo::DECISION_MODULE [list $jid $dev] $d]]}
    }

    # The user decided $state about $jid's device $dev here: kept, in
    # force, stamped past the clock and the last decision about it, and
    # published.
    method RecordDecision {jid dev state} {
        if {$Keys eq "" || ($jid eq $accountJid && $dev == $Device)} return
        set fp [dict getdef [$self Row $jid $dev] key ""]
        if {$fp eq ""} return
        $self LoadDecisions
        set kept [dict getdef $Decisions [list $jid $dev] {}]
        if {$kept ne "" && [dict get $kept fp] eq $fp && [dict get $kept state] eq $state
                && [dict get $kept done]} return
        # Past the clock, the last decision about the device and the last
        # list applied or published (omemotrustsync LastTs), so the sync
        # tells a decision not yet up by its stamp.
        set ts [clock microseconds]
        set last 0
        catch {set last [$client setting get -key omemo.trust_sync_ts]}
        if {![string is entier -strict $last]} { set last 0 }
        foreach floor [list [dict getdef $kept ts 0] $last] {
            if {$ts <= $floor} { set ts [expr {$floor + 1}] }
        }
        $self PutDecision $jid $dev [dict create fp $fp state $state ts $ts done 1]
        catch {$client omemotrustsync publish}
    }

    # Every decision kept, {jid J device D fingerprint F state S ts T}, in
    # force here or waiting: what omemotrustsync publishes.
    method decisionsSnapshot {} {
        if {$Keys eq ""} { return {} }
        $self LoadDecisions
        set out {}
        foreach k [lsort [dict keys $Decisions]] {
            lassign $k jid dev
            set d [dict get $Decisions $k]
            lappend out [dict create jid $jid device $dev fingerprint [dict get $d fp] \
                state [dict get $d state] ts [dict get $d ts]]
        }
        return $out
    }

    # Decisions from another device of ours (omemotrustsync, the list
    # checked): each newer than the one kept for its device replaces it and
    # is tried here (TryDecision); an older or equal one is ignored. 1 when
    # what is kept here has something the list lacks or holds older, so the
    # list should go up again.
    method applyRemoteDecisions {entries} {
        if {$Keys eq ""} { return 0 }
        $self LoadDecisions
        set seen {}
        foreach e $entries {
            set jid [dict get $e jid]
            set dev [dict get $e device]
            set k [list $jid $dev]
            dict set seen $k [dict get $e ts]
            if {$jid eq $accountJid && $dev == $Device} continue
            if {[dict exists $Decisions $k] && [dict get $Decisions $k ts] >= [dict get $e ts]} continue
            $self PutDecision $jid $dev [dict create fp [dict get $e fingerprint] \
                state [dict get $e state] ts [dict get $e ts] done 0]
            $self TryDecision $jid $dev
        }
        dict for {k d} $Decisions {
            if {![dict exists $seen $k] || [dict get $seen $k] < [dict get $d ts]} { return 1 }
        }
        return 0
    }

    # The decisions about $jid ($dev, or all of the JID's) still waiting,
    # tried again at idle: a row made or a key changed mid-message is left
    # to finish first.
    method RetryDecisions {jid {dev ""}} {
        $self LoadDecisions
        dict for {k d} $Decisions {
            if {[dict get $d done]} continue
            lassign $k j v
            if {$j ne $jid || ($dev ne "" && $v != $dev)} continue
            dict set DecisionRetry $k 1
        }
        if {[dict size $DecisionRetry] && $DecisionRetryToken eq ""} {
            set DecisionRetryToken [after idle [mymethod RunDecisionRetry]]
        }
    }

    method RunDecisionRetry {} {
        set DecisionRetryToken ""
        set due $DecisionRetry
        set DecisionRetry {}
        dict for {k _} $due { $self TryDecision {*}$k }
    }

    # A decision from elsewhere put in force when its key is the one this
    # device holds for the device (see above); left waiting otherwise.
    method TryDecision {jid dev} {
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
            set new [dict remove [dict replace $row trust $state] blind]
            if {$new ne $row || ($state eq "trusted" && ![$self Verified $jid $dev $fp])} {
                $self PutRow $jid $dev $new
                $self NoteVerified $jid $dev $state
                jlog inform "OMEMO $jid/$dev: $state on another device of ours, here too"
                if {$before ne $state} {
                    $client emit omemo <TrustChanged> -jid $jid -device $dev -state $state
                }
                $self EmitTrustList $jid
            }
        }
        $self PutDecision $jid $dev [dict replace $d done 1]
    }

    # The per-chat OMEMO mode: which profiles a chat speaks --
    #   auto    both, each device under the best it speaks (OMEMO 2 over
    #           0.3; the double envelope when they are mixed), the default
    #   legacy  OMEMO 0.3 alone: every device on a legacy list, whatever
    #           else it speaks; one on the :2 list alone is not reached
    #   modern  OMEMO 2 with XEP-0420 alone: a device on the legacy list
    #           alone is not reached (left out and logged; a peer or member
    #           with nothing else is unreachable, and the send fails)
    # kept per chat in the account's settings (omemo.mode.<jid>, a room
    # under its bare JID). What is read is never limited by it: a message
    # under either profile is read in every mode.
    #   omemo set_mode -acc A -jid J -mode legacy|modern|auto -> ""
    #   omemo mode     -acc A -jid J                          -> the mode
    tackymethod set_mode {args} {
        set mode [dict get $args -mode]
        if {![dict exists $::xmpp::client::omemo::MODES $mode]} {
            return -code error -errorcode {OMEMO BAD_ARGS} \
                "-mode must be legacy, modern or auto, not \"$mode\""
        }
        set key [$self ModeKey [dict get $args -jid]]
        $client setting set -key omemo.mode.$key \
            -value [expr {$mode eq "auto" ? "" : $mode}]
        # The versions a send would use follow the mode.
        $self RefreshChatState $key
        $self ChatChoiceChanged
        return ""
    }
    tackymethod mode {args} {
        return [$self ModeOf [dict get $args -jid]]
    }

    # The chat a mode is kept for: a room's bare JID (room@service?join
    # included), else the bare JID.
    method ModeKey {jid} {
        if {[string match {*\?join} $jid]} { return [::xmpp::client::omemo::roomOf $jid] }
        if {[catch {jid norm [jid bare $jid]} bare]} { return $jid }
        return $bare
    }

    method ModeOf {jid} {
        set v ""
        catch {set v [$client setting get -key omemo.mode.[$self ModeKey $jid]]}
        if {![dict exists $::xmpp::client::omemo::MODES $v]} { return auto }
        return $v
    }

    # The profiles a message to $jid may go out under, best first.
    method ModeProfiles {jid} {
        dict get $::xmpp::client::omemo::MODES [$self ModeOf $jid]
    }

    # Automatic trust management (XEP-0450 over XEP-0434 trust messages,
    # RESERVED at 0.9.9-alpha6, until 2026-10-07 the module `autotrust`):
    # when the user authenticates a device by hand, the decision goes,
    # OMEMO-encrypted, to their other devices and to the device's owner,
    # and trust messages from an authenticated sender are applied here.
    # Nothing is sent and no feature advertised yet; manual trust is as it
    # is. omemo <TrustSynced> -jid J -device_ids L is reserved with them.
    #   omemo set_auto_trust -acc A -enabled 0|1 -> ""
    #   omemo auto_trust     -acc A              -> bool
    tackymethod set_auto_trust {args} {
        tacky_not_implemented "omemo set_auto_trust" XEP-0450
    }
    tackymethod auto_trust {args} {
        tacky_not_implemented "omemo auto_trust" XEP-0450
    }
}
