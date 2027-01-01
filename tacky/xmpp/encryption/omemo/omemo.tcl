# tacky_omemo - OMEMO (XEP-0384) for one account.
#
# The ratchet is tacky-omemo, reached through `tacky::omemo` (ext/omemo):
# X3DH, the Double Ratchet, XEdDSA/Ed25519 and both profiles' payload ciphers,
# with nothing of XMPP. OMEMO 2's payload is a XEP-0420 envelope
# (tacky::xmpp::sce). The rest is here: device lists and bundles, trust, which
# device a message goes to under which profile, what is kept on disk, and the
# stanzas.
#
# This file is the module's face: its wire methods and events, the names other
# modules call, and the orders that run across its parts (what follows from a
# list, a new row, the user's word on a device; the connection's end, a
# rollback, the keys let go). Each part (README.md) is a type of its own that
# asks everything else of this one ($omemo), and says in its head which checks
# it keeps. A name delegated here is a part's: called by another module, or
# asked by another part.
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
#   encrypt, encryptFor, decryptElement a sealed DTLS fingerprint (0.3;
#                     decryptElement opens an OMEMO 2 one too); encryptFor
#                     for one device alone, a call's
#   prepareDevice     a peer's lists and that device's key, asked for ahead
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
#   omemo:<ListsOut>                      a device made on this connection is on
#                                         its way onto our lists, behind its
#                                         bundles (or FIRST_LIST_HOLD_MS are
#                                         over): what waited for it
#                                         (FirstListing) goes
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
#                            not the user's word; early P (since 1.5-rc7)
#                            while no list has named the device, made known
#                            by a key exchange or a bundle under P; marks
#                            {T P LEFT} while lines it wrote, since T, are marked
#                            as of no listed device (strays.tcl)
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
#   unlisted/<jid>/<dev>     {key K key_v2 K2 profile P first_seen S
#                            last_active S}: a device its owner's list does
#                            not name, read from under P and marked
#                            (strays.tcl), no device of any other kind;
#                            unlisted_session/<jid>/<dev> its session
#                            (since 1.5-rc7, unknown to a version before)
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
#      Kept by devices.tcl, trust.tcl and decisions.tcl.
#   2. encrypt never falls back to cleartext: it returns <encrypted/> or
#      raises. Kept by sealer.tcl and plan.tcl; whether a chat goes in the
#      clear at all, by host.tcl and room.tcl.
#   3. A key is pinned only once a signature (a bundle) or the ratchet (a
#      message) vouched for it, so a forged first sighting chooses nothing.
#      Kept by bundles.tcl (SetBundle) and unwrap.tcl.
#   4. A device id is the sender's to choose: a key exchange makes a device
#      known only when the sender's list names it (or, read before the list,
#      provisionally, until it comes), and only a listed device is healed.
#      What a device the list does not name wrote one-to-one is read all the
#      same once the list was read again, and marked, and that device is
#      kept apart: never trusted, encrypted to, answered or healed, nothing
#      it says acts, and it is no sign of OMEMO (strays.tcl).
#      Kept by unwrap.tcl, incoming.tcl and heal.tcl; whose list counts, by
#      lists.tcl (DevicelistFrom).
#   5. Trust decides what is sent, not what is read, as in Conversations: a
#      message from an untrusted, compromised or undecided device opens under
#      its pinned key and its row is flagged (senderUntrusted); one under
#      another key is not read (1). A call or a JET file sealed by an
#      untrusted or compromised device is still refused. Kept by devices.tcl
#      (Usable) and plan.tcl, unwrap.tcl and read.tcl.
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
#      Kept by roomsender.tcl and unwrap.tcl.
#   7. A device of our own account becomes trusted only through a
#      comparison (since 1.4.0): the host's trust and accept_identity
#      refuse one ({OMEMO OWN_VERIFY}); SetTrust, which the wire cannot
#      reach, serves verify/0, a scanned trust URI, the device link and the
#      Matrix SAS; a synced verification or a trust message from a device
#      of ours that counts writes it too, a synced blind trust of one never.
#      Kept by trust.tcl, decisions.tcl and trustsending.tcl.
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

source [file join [file dirname [info script]] .. mediaseal.tcl]

namespace eval ::xmpp::client::omemo {
    variable NS_PUBSUB       http://jabber.org/protocol/pubsub
    variable NS_PUBSUB_OWNER http://jabber.org/protocol/pubsub#owner
    variable CONFIG_NODE_MAX http://jabber.org/protocol/pubsub#config-node-max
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
    # through (seal.tcl).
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
    # Those of calls past them, one of a JID (FetchBundle `now`).
    variable MAX_NOW_FETCHES 2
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
    # The one-time pre-keys in the first bundles of an identity just made
    # (PublishFirstBundles; XEP-0384 asks for 25 at least), when the rest go
    # up, once a server's burst allowance is whole again, and how long other
    # modules' publishes wait for our lists meanwhile (FirstListing).
    variable FIRST_PREKEYS 25
    variable FIRST_FILL_MS 30000
    variable FIRST_LIST_HOLD_MS 10000
    # How long the first :2 bundle waits for our server's features
    # (AwaitFeatures), and the max_items it asks without them.
    variable FEATURES_WAIT_MS 5000
    variable MAX_ITEMS_NUMBER 1000
    # How long the publish of a bundle our lists wait for may go unanswered
    # before the server is asked whether it has it (BundleUnanswered).
    variable BUNDLE_ANSWER_MS 5000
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
    # JID's list is (rows with `early`, Unwrap).
    variable PROVISIONAL_MAX 8
    # How many devices of one JID that its list does not name are read from
    # (strays.tcl), live and archived together, one of our pre-keys each.
    variable UNLISTED_MAX 8
    # How long a live message from a device its sender's list does not name
    # waits for that list read again (DispatchDecrypt HoldUnlisted) before
    # it is read against the list as held: a read nobody answers does not
    # keep it from the chat.
    variable UNLISTED_HOLD_MS 10000
    # The device ids one list may name; the rest are ignored. A real list
    # holds a handful (XEP-0384 names no limit); each id is a bundle fetch
    # and a stored row.
    variable MAX_LIST_DEVICES 128
    # Our own list is read further: cut short it would not show this device,
    # which puts itself on a list it is missing from, at every +notify again.
    # One that is full by this bound is left as it is (OwnListRight).
    variable MAX_OWN_LIST_DEVICES 512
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
    # A message to a peer whose list is being read again waits for that read
    # this long, then goes to the devices of the list held.
    variable LIST_SEND_WAIT_MS 5000
    # Before a chat's first line of ours goes in the clear because its
    # contact's list was read as absent, the list is read once more
    # (AskBeforeClear), this long after the line was written: he may have
    # signed in for the first time that moment, and a new account's device is
    # listed a second or so later. The line waits LIST_SEND_WAIT_MS at most.
    variable FIRST_ASK_GAP_MS 2000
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
}

# The elements read and written, and what is taken from beside them.
source [file join [file dirname [info script]] codec.tcl]
source [file join [file dirname [info script]] outside.tcl]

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

    # This module once there is an identity, "" before: what chatsync signs
    # and checks with as this device.
    method handle {} { expr {![$self IdentityLoaded] ? "" : $self} }
    # Whether this device's identity is still being made (its own lists
    # awaited, AwaitOwnListsForNewDevice): no handle yet, one soon.
    method identity_pending {} { expr {![$self IdentityLoaded] && $HaveExtension && [$self AwaitingDevice]} }

    # Whether the account's own archive walk runs (message:<CatchupStarted>
    # to <CatchupDone> with no -jid).
    variable AccountWalk 0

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

    # XEP-0450: trust messages sent and read (trustsending.tcl); the names others call stay here.
    component trustsending
    delegate method AtmAdvertise to trustsending
    delegate method AtmDecided to trustsending
    delegate method AtmFind to trustsending
    delegate method AtmWhen to trustsending
    delegate method AtmWhenArchived to trustsending
    delegate method AtmOnce to trustsending
    delegate method AtmReceived to trustsending
    delegate method AtmNewRow to trustsending
    delegate method TrustUriPins to trustsending
    tackymethod set_auto_trust {args} { $trustsending set_auto_trust {*}$args }
    tackymethod auto_trust {args} { $trustsending auto_trust {*}$args }
    tackymethod trust_uri {args} { $trustsending trust_uri {*}$args }
    tackymethod apply_trust_uri {args} { $trustsending apply_trust_uri {*}$args }

    # Trust decisions, synced with our other devices (decisions.tcl); the names others call stay here.
    component decisions
    delegate method DecisionOf to decisions
    delegate method LoadDecisions to decisions
    delegate method LowerTrustEntries to decisions
    delegate method PutDecision to decisions
    delegate method DecidedTrusted to decisions
    delegate method OwnCompared to decisions
    delegate method DecidedTakeBack to decisions
    delegate method RecordDecision to decisions
    delegate method SyncDecision to decisions
    delegate method TrustEntryChanged to decisions
    delegate method applyRemoteDecisions to decisions
    delegate method CompactDecisions to decisions
    delegate method CompactDecisionsOnce to decisions
    delegate method RetryDecisions to decisions
    delegate method TryDecision to decisions
    delegate method AllDecisions to decisions

    # The chats' switches and modes, synced with our other devices (chatchoice.tcl); the names others call stay here.
    component chatchoice
    delegate method ChatChoiceChanged to chatchoice
    delegate method ApplyChatEntry to chatchoice
    delegate method ChatChoiceTold to chatchoice
    delegate method ChatEntryChanged to chatchoice

    # What an account from before 1.4.0 needs once (migrate.tcl); the names others call stay here.
    component migrate
    delegate method MergedRow to migrate
    delegate method MigrateSpellings to migrate
    delegate method HandOverRoomMemory to migrate
    delegate method LegacyTrust to migrate
    delegate method KeepBlindTrusted to migrate
    delegate method MoveStart to migrate
    delegate method TrustSyncTs to migrate

    # What our account published, read from the server (inventory.tcl); the names others call stay here.
    component inventory
    delegate method own_devices to inventory
    delegate method TakeInventory to inventory

    # Our published identities wiped by hand (wipe.tcl); the names others call stay here.
    component wiping
    delegate method wipe_own_device to wiping
    delegate method wipe_own_devices to wiping

    # This device signed out (retire.tcl); the names others call stay here.
    component retiring
    delegate method retire to retiring
    delegate method RetireLook to retiring
    delegate method OwnBundleRemoval to retiring

    # Opened messages with no row of their own, known again (signals.tcl); the names others call stay here.
    component signals
    delegate method Opened to signals
    delegate method SignalKeys to signals
    delegate method NoteSignal to signals
    delegate method NoteOpened to signals
    delegate method SignalSeen to signals

    # What others bind to this identity (bindings.tcl); the names others call stay here.
    component bindings
    delegate method sign to bindings
    delegate method verify to bindings
    delegate method MegolmIdentity to bindings
    delegate method MegolmIdentityOf to bindings
    delegate method MegolmVerified to bindings
    delegate method MegolmBlocked to bindings
    delegate method MegolmUndecided to bindings
    delegate method MegolmTookOver to bindings
    delegate method VoiceDevice to bindings
    delegate method VoiceSign to bindings
    delegate method VoiceVouch to bindings

    # Which devices are still written to (alive.tcl). The names others call
    # stay here.
    component alive
    delegate method CheckOwnBundles to alive
    delegate method OwnBundleGone to alive
    delegate method emptied to alive
    delegate method NoteOwnKex to alive
    delegate method OwnKexSilent to alive
    delegate method NoteWritten to alive
    delegate method NoteHeard to alive
    delegate method UnheardOf to alive
    delegate method KexBudget to alive
    delegate method KexUncounted to alive
    delegate method PruneIdleOwn to alive
    delegate method NoteWatching to alive
    delegate method StoreWatched to alive
    delegate method OwnGoneDone to alive
    delegate method CancelOwnGone to alive

    # Spent pre-keys and their deadlines, and what waits for the end of an
    # archive walk (spent.tcl). The names others call stay here.
    component spent
    delegate method SpentClosed to spent
    delegate method HoldSpentPrekeys to spent
    delegate method SpentGrace to spent
    delegate method SpentRoom to spent
    delegate method SpentLost to spent
    delegate method SpentPublished to spent
    delegate method ExpireSpent to spent
    delegate method unpublished to spent
    delegate method archived to spent
    delegate method republishLater to spent
    delegate method OnMamQueryEnd to spent
    delegate method Postpone to spent
    delegate method LoadHeld to spent
    delegate method FlushPostponed to spent

    # What the user trusts, and is asked and told of it (trust.tcl). The
    # names others call stay here.
    component trusts
    delegate method PromptListed to trusts
    delegate method DeviceWaits to trusts
    delegate method EmitNewDevice to trusts
    delegate method PullNewDevice to trusts
    delegate method ReleasePulls to trusts
    delegate method SetTrust to trusts
    delegate method Verified to trusts
    delegate method TrustsOf to trusts
    delegate method HasVerified to trusts
    delegate method NoteVerified to trusts
    delegate method AcceptKey to trusts
    delegate method AcceptOwnKey to trusts
    tackymethod trust_list {args} { $trusts trust_list {*}$args }
    tackymethod find_key {args} { $trusts find_key {*}$args }
    tackymethod blind_trust {args} { $trusts blind_trust {*}$args }
    tackymethod set_blind_trust {args} { $trusts set_blind_trust {*}$args }
    tackymethod trust {args} { $trusts trust {*}$args }
    tackymethod accept_identity {args} { $trusts accept_identity {*}$args }

    # What a host asks and sets for a chat (host.tcl). The names others call
    # stay here.
    component host
    delegate method TellChatChange to host
    delegate method prepare_chat to host
    delegate method IsEnabled to host
    delegate method ExplicitChoice to host
    delegate method PeerSupport to host
    delegate method DefaultPlaintext to host
    delegate method ChatState to host
    delegate method shown to host
    delegate method WatchChatState to host
    delegate method EmitChatState to host
    delegate method RefreshChatState to host
    delegate method ChatProfiles to host
    delegate method CarriesContent to host
    delegate method EnvelopeAlone to host
    delegate method ModeOf to host
    delegate method ModeProfiles to host
    tackymethod chat_state {args} { $host chat_state {*}$args }
    tackymethod set_enabled {args} { $host set_enabled {*}$args }
    tackymethod is_enabled {args} { $host is_enabled {*}$args }
    tackymethod pull {args} { $host pull {*}$args }
    tackymethod set_mode {args} { $host set_mode {*}$args }
    tackymethod mode {args} { $host mode {*}$args }

    # The devices we know, their keys and our sessions with them
    # (devices.tcl). The names others call stay here.
    component deviceRows
    delegate method FreeSessions to deviceRows
    delegate method SessionOps to deviceRows
    delegate method RowOps to deviceRows
    delegate method RowsCommitted to deviceRows
    delegate method PendingChoice to deviceRows
    delegate method ChoosePending to deviceRows
    delegate method ReadDevices to deviceRows
    delegate method Row to deviceRows
    delegate method PutRow to deviceRows
    delegate method SetRow to deviceRows
    delegate method JidsOfKey to deviceRows
    delegate method RowsOf to deviceRows
    delegate method KnownJids to deviceRows
    delegate method AllRows to deviceRows
    delegate method Fingerprint to deviceRows
    delegate method Devices to deviceRows
    delegate method NoteSeen to deviceRows
    delegate method Usable to deviceRows
    delegate method IsGuestIn to deviceRows
    delegate method QuietGuest to deviceRows
    delegate method AnyVerified to deviceRows
    delegate method Session to deviceRows
    delegate method SetSession to deviceRows
    delegate method StartSession to deviceRows
    delegate method RestartSession to deviceRows
    delegate method SelfSession to deviceRows
    delegate method NewRowTrust to deviceRows
    delegate method KeyPinnedElsewhere to deviceRows
    delegate method DropResource to deviceRows
    delegate method NoteResource to deviceRows
    delegate method deviceAt to deviceRows
    delegate method ResourceOf to deviceRows
    delegate method MayAutoAccept to deviceRows
    delegate method AutoAcceptKey to deviceRows
    delegate method KeyChanged to deviceRows
    delegate method ClaimedKey to deviceRows
    delegate method OnIdentityChanged to deviceRows
    delegate method trustOf to deviceRows
    delegate method senderUntrusted to deviceRows
    delegate method onV2 to deviceRows
    tackymethod forget_inactive {args} { $deviceRows forget_inactive {*}$args }

    # Bundles: asked for, checked and pinned (bundles.tcl). The names others
    # call stay here.
    component bundling
    delegate method CancelBundleTimers to bundling
    delegate method LoadRefusals to bundling
    delegate method WarmBundles to bundling
    delegate method ReleaseWarm to bundling
    delegate method WarmKey to bundling
    delegate method WarmingOwn to bundling
    delegate method DropUnlistedRefusals to bundling
    delegate method FetchBundle to bundling
    delegate method OwnKeys to bundling
    delegate method BundleStale to bundling
    delegate method RefetchForSend to bundling
    delegate method RefetchForCall to bundling
    delegate method prepareDevice to bundling
    delegate method FindBundle to bundling
    delegate method ResolvedBundleFetch to bundling
    delegate method BundleOf to bundling
    delegate method BundleFailed to bundling
    delegate method BundleUsed to bundling
    delegate method DropBundle to bundling
    delegate method BundlesComing to bundling

    # Our own device list and bundles put up (publish.tcl). The names others
    # call stay here.
    component publishing
    delegate method CancelPrunes to publishing
    delegate method RepublishNow to publishing
    delegate method OwnListRight to publishing
    delegate method retireDevice to publishing
    delegate method PublishDevicelist to publishing
    delegate method OwnLabel to publishing
    delegate method Publish to publishing
    delegate method PublishBundle to publishing
    delegate method OwnBundle to publishing
    delegate method SchedulePublishBundle to publishing
    delegate method PruneOwnDevice to publishing
    delegate method RequireOwnListed to publishing
    delegate method TellListed to publishing
    delegate method PublishFirstBundles to publishing
    delegate method ListsBehindBundles to publishing
    delegate method FirstListing to publishing
    delegate method ByHand to publishing
    delegate method OffByHand to publishing
    delegate method Retired to publishing
    tackymethod set_device_label {args} { $publishing set_device_label {*}$args }

    # Device lists: read, heard and kept (lists.tcl). The names others call
    # stay here.
    component listing
    delegate method AwaitOwnListsForNewDevice to listing
    delegate method StopAwaitingNewDevice to listing
    delegate method FetchDevicelist to listing
    delegate method OnDevicelistEvent to listing
    delegate method DevicelistFrom to listing
    delegate method ApplyDevicelist to listing
    delegate method Known to listing
    delegate method ListLabels to listing
    delegate method AskIfUnlisted to listing
    delegate method InboundListFetch to listing
    delegate method ListKnown to listing
    delegate method ListOf to listing
    # Our $p list as the server holds it: the host is told of this device's
    # place on it.
    method OwnListIs {p devices} {
        $listing OwnListIs $p $devices
        $publishing NoteListed
    }
    delegate method OwnListUnknown to listing
    delegate method OwnListCount to listing
    delegate method OwnFlight to listing
    delegate method OwnFlying to listing
    delegate method OwnLanded to listing
    delegate method LabelsOf to listing
    delegate method OwnLabelsAre to listing
    delegate method RequireLists to listing
    delegate method RequirePeerDevices to listing
    delegate method AwaitListRead to listing
    delegate method AskBeforeClear to listing
    delegate method AskingFirst to listing
    delegate method FirstAskOver to listing
    delegate method OnPresenceForAbsent to listing
    delegate method OnCapsForAbsent to listing
    delegate method OnRosterForAbsent to listing
    delegate method UnknownLists to listing
    delegate method ListedProfiles to listing
    delegate method mayBeOwn to listing
    delegate method AwaitingDevice to listing
    delegate method ListReadsOf to listing
    delegate method ListComing to listing
    delegate method ListReadLater to listing
    delegate method ListWhole to listing
    delegate method ListsComing to listing
    tackymethod device_label {args} { $listing device_label {*}$args }

    # This device's identity: its keys, its id, and the one commit
    # (identity.tcl). The names others call stay here.
    component identity
    delegate method Commit to identity
    delegate method StoreOp to identity
    delegate method KeyOps to identity
    delegate method LoadAccount to identity
    delegate method reloadIdentity to identity
    delegate method EnsureAccount to identity
    delegate method AnnounceIdentity to identity
    delegate method Maintain to identity
    delegate method DeviceId to identity
    delegate method RatchetStore to identity
    delegate method IdentityKey to identity
    delegate method IdentityLoaded to identity
    delegate method listed_device_id to identity
    delegate method RestoreStore to identity
    tackymethod own_fingerprint {args} { $identity own_fingerprint {*}$args }
    tackymethod device_id {args} { $identity device_id {*}$args }

    # Who wrote a room's message (roomsender.tcl). The names others call stay
    # here.
    component roomsender
    delegate method ForgetOccupants to roomsender
    delegate method OnMucPresence to roomsender
    delegate method TakeOccupant to roomsender
    delegate method OccupantRooms to roomsender
    delegate method OccupantJid to roomsender
    delegate method RoomSender to roomsender
    delegate method AskSender to roomsender

    # The trust lists and the rooms' status told (roomstatus.tcl). The names
    # others call stay here.
    component telling
    delegate method EmitTrustList to telling
    delegate method RoomChanged to telling
    delegate method TellLater to telling
    delegate method TellNowWhatWaits to telling
    delegate method FlushRoom to telling
    delegate method Changed to telling
    delegate method FactsNow to telling
    delegate method RoomFacts to telling
    delegate method RoomStatus to telling
    delegate method PersonKeys to telling
    delegate method EmitRoomStatus to telling
    tackymethod room_status {args} { $telling room_status {*}$args }

    # The rooms we are in: their members, the plan of a send, and what it
    # waits for (roomplan.tcl). The names others call stay here.
    component roomplan
    delegate method OurRooms to roomplan
    delegate method InRoom to roomplan
    delegate method RoomHas to roomplan
    delegate method RoomNotes to roomplan
    delegate method RoomEntry to roomplan
    delegate method AskWhatItIs to roomplan
    delegate method OnMuxChannel to roomplan
    delegate method RoomsOf to roomplan
    delegate method RoomPeer to roomplan
    delegate method MemberList to roomplan
    delegate method RoomMemberList to roomplan
    delegate method RoomMembers to roomplan
    delegate method WarmMember to roomplan
    delegate method OnMucJoining to roomplan
    delegate method OnMucJoined to roomplan
    delegate method RoomOthers to roomplan
    delegate method OnMucMembers to roomplan
    delegate method RoomSettled to roomplan
    delegate method WakeRoom to roomplan
    delegate method WakeRoomsOf to roomplan
    delegate method PlanRoom to roomplan
    delegate method ChannelWait to roomplan
    delegate method UnreachableList to roomplan

    # What a room is: whether it is one, and may be encrypted (room.tcl). The
    # names others call stay here.
    component roomrule
    delegate method RoomRowsRolledBack to roomrule
    delegate method RoomMemo to roomrule
    delegate method PmRoomIs to roomrule
    delegate method IsRoom to roomrule
    delegate method RoomMemory to roomrule
    delegate method SetRoomMemory to roomrule
    delegate method GatewayMemory to roomrule
    delegate method RoomReasons to roomrule
    delegate method IsChannel to roomrule
    delegate method KnownChannel to roomrule
    delegate method IsClear to roomrule
    delegate method ModePending to roomrule
    delegate method RoomUnheard to roomrule
    delegate method OnlyUnheard to roomrule
    delegate method TellHeard to roomrule
    delegate method OnModeSettled to roomrule
    delegate method TellRoomNow to roomrule
    delegate method ModeWait to roomrule
    delegate method IsGatewayRoom to roomrule
    delegate method IsRoomEnabled to roomrule
    delegate method RoomRule to roomrule
    delegate method WasEncrypted to roomrule
    delegate method HeldEncrypted to roomrule
    delegate method NoteEncrypted to roomrule
    delegate method OnMucRoomInfo to roomrule
    delegate method OnMucPrivacy to roomrule

    # Whom a message goes to, and under which profile (plan.tcl). The names
    # others call stay here.
    component planner
    delegate method Plan to planner
    delegate method LegacyStarted to planner
    delegate method Downgraded to planner
    delegate method PlanWith to planner
    delegate method PlanDevice to planner
    delegate method FetchMissing to planner
    delegate method DeviceProfile to planner
    delegate method LegacyIsNew to planner

    # The sealer: what is encrypted, for a chat, an item, a file, a call
    # (sealer.tcl). The names others call stay here.
    component sealer
    delegate method EmptyMessage to sealer
    delegate method Rekey to sealer
    delegate method encrypt_message to sealer
    delegate method encrypt_bodiless to sealer
    delegate method last_left_out to sealer
    delegate method last_bodiless_legacy to sealer
    delegate method Envelope to sealer
    delegate method RequireV2 to sealer
    delegate method encrypt to sealer
    delegate method encryptFor to sealer
    delegate method keyTransport to sealer
    delegate method encrypt_content to sealer
    delegate method encrypt_envelope to sealer
    delegate method envelope_check to sealer
    delegate method encrypt_item to sealer
    delegate method HasAnswered to sealer
    delegate method NotAnswered to sealer

    # One key read through the ratchet (unwrap.tcl). The names others call
    # stay here.
    component unwrapper
    delegate method Unwrap to unwrapper
    delegate method PeekRefuses to unwrapper
    delegate method Active to unwrapper

    # What a device wrote that its owner's list does not name (strays.tcl).
    # The names others call stay here.
    component strays
    delegate method UnlistedOf to strays as of
    delegate method UnlistedOpen to strays as open
    delegate method UnlistedSays to strays as says
    delegate method UnlistedEarly to strays as early
    delegate method UnlistedNoted to strays as noted
    delegate method UnlistedLeft to strays as left
    delegate method UnlistedSeen to strays as seen
    delegate method UnlistedForget to strays as forget
    delegate method UnlistedWords to strays as onlyWords
    delegate method unlistedSender to strays as untrusted

    # Broken sessions healed, and heartbeats (heal.tcl). The names others
    # call stay here.
    component healing
    delegate method Heal to healing
    delegate method Heartbeat to healing
    delegate method HealsAnswered to healing
    delegate method HealForgotten to healing
    tackymethod reset_sessions {args} { $healing reset_sessions {*}$args }

    # Which <encrypted/> of a stanza is read, and what we cannot read
    # (find.tcl). The names others call stay here.
    component finder
    delegate method KeyedForUs to finder
    delegate method FindEncrypted to finder
    delegate method OurKey to finder
    delegate method ForeignEncryption to finder
    delegate method SealedForUsAlone to finder

    # A live message's gates, and what waits to be read (incoming.tcl). The
    # names others call stay here.
    component incoming
    delegate method OnMessage to incoming
    delegate method SentAt to incoming
    delegate method PmRoom to incoming
    delegate method KeyWait to incoming
    delegate method Waiting to incoming
    delegate method KeyWaitsOver to incoming
    delegate method KeyWaitOver to incoming
    delegate method ReplayAllUnlisted to incoming
    delegate method LoadHeldUnlisted to incoming
    delegate method ReplayingHeld to incoming
    delegate method UnlistedMay to incoming
    delegate method holdsUnlisted to incoming

    # From an <encrypted/> to what is shown (read.tcl). The names others call
    # stay here.
    component reader
    delegate method NoticeChatOf to reader
    delegate method openKeyTransport to reader
    delegate method decryptElement to reader
    delegate method decrypt_content to reader
    delegate method decrypt_item to reader
    delegate method SynthesiseUnreadable to reader
    delegate method Unshown to reader
    delegate method TellFailed to reader
    delegate method PlainOf to reader
    delegate method DoDecrypt to reader
    delegate method ExpectedTo to reader
    delegate method SynthesisePlain to reader
    delegate method decryptForwarded to reader
    delegate method decryptRoomMessage to reader

    constructor args {
        $self configurelist $args
        set client $options(-client)
        set store [$client store]
        set accountId [$client account_id]
        install reader using tacky_omemo_read $self.reader -client $client -omemo $self
        install incoming using tacky_omemo_incoming $self.incoming -client $client -omemo $self
        install finder using tacky_omemo_find $self.finder -client $client -omemo $self
        install healing using tacky_omemo_heal $self.healing -client $client -omemo $self
        install strays using tacky_omemo_strays $self.strays -client $client -omemo $self
        install unwrapper using tacky_omemo_unwrap $self.unwrapper -client $client -omemo $self
        install sealer using tacky_omemo_sealer $self.sealer -client $client -omemo $self
        install planner using tacky_omemo_plan $self.planner -client $client -omemo $self
        install roomrule using tacky_omemo_room $self.roomrule -client $client -omemo $self
        install roomplan using tacky_omemo_roomplan $self.roomplan -client $client -omemo $self
        install telling using tacky_omemo_roomstatus $self.telling -client $client -omemo $self
        install roomsender using tacky_omemo_roomsender $self.roomsender -client $client -omemo $self
        install identity using tacky_omemo_identity $self.identity -client $client -omemo $self
        install listing using tacky_omemo_lists $self.listing -client $client -omemo $self
        install publishing using tacky_omemo_publish $self.publishing -client $client -omemo $self
        install bundling using tacky_omemo_bundles $self.bundling -client $client -omemo $self
        install deviceRows using tacky_omemo_devices $self.deviceRows -client $client -omemo $self
        install host using tacky_omemo_host $self.host -client $client -omemo $self
        install trusts using tacky_omemo_trust $self.trusts -client $client -omemo $self
        install spent using tacky_omemo_spent $self.spent -client $client -omemo $self
        install alive using tacky_omemo_alive $self.alive -client $client -omemo $self
        install bindings using tacky_omemo_bindings $self.bindings -client $client -omemo $self
        install signals using tacky_omemo_signals $self.signals -client $client -omemo $self
        install retiring using tacky_omemo_retire $self.retiring -client $client -omemo $self
        install wiping using tacky_omemo_wipe $self.wiping -client $client -omemo $self
        install inventory using tacky_omemo_inventory $self.inventory -client $client -omemo $self
        install migrate using tacky_omemo_migrate $self.migrate -client $client -omemo $self
        install chatchoice using tacky_omemo_chatchoice $self.chatchoice -client $client -omemo $self
        install decisions using tacky_omemo_decisions $self.decisions -client $client -omemo $self
        install trustsending using tacky_omemo_trustsending $self.trustsending -client $client -omemo $self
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
        $client bus subscribe $self pubsub:<OwnInfo> [list $publishing FeaturesTold]
        $migrate declare
    }

    destructor {
        catch {$client bus unsubscribe $self}
        catch {$bindings destroy}
        catch {$signals destroy}
        catch {$retiring destroy}
        catch {$wiping destroy}
        catch {$inventory destroy}
        catch {$migrate destroy}
        catch {$chatchoice destroy}
        catch {$decisions destroy}
        catch {$trustsending destroy}
        foreach p $::xmpp::client::omemo::PROFILES {
            catch {$client pubsub unhandler [devicesNode $p]}
        }
        catch {$alive keep}
        $self DropRetries ListRetries
        $self CancelOwnGone
        $self CancelPrunes
        $self CancelBundleTimers
        $self CloseKeys
        # The parts the steps above still ask, last.
        catch {$reader destroy}
        catch {$incoming destroy}
        catch {$finder destroy}
        catch {$healing destroy}
        catch {$unwrapper destroy}
        catch {$strays destroy}
        catch {$sealer destroy}
        catch {$planner destroy}
        catch {$roomrule destroy}
        catch {$roomplan destroy}
        catch {$telling destroy}
        catch {$roomsender destroy}
        catch {$identity destroy}
        catch {$listing destroy}
        catch {$publishing destroy}
        catch {$bundling destroy}
        catch {$host destroy}
        catch {$deviceRows destroy}
        catch {$trusts destroy}
        catch {$alive destroy}
        catch {$spent destroy}
    }

    # Let go of the ratchet store and the sessions read from it.
    # The ORDER of letting go: the sessions before the store they were made
    # with, then what was noted of its pre-keys.
    method CloseKeys {} {
        $self FreeSessions
        # What waits for idle was of these keys (FlushRooms).
        $telling forget
        $identity closed
        $self SpentClosed
        $strays closed
        $publishing closed
    }

    # kind -> key -> {token T tries N} of Retry, T the timer while one waits,
    # "" once it fired. The kinds: ListRetries, {jid profile}, a list asked
    # for again after a passing failure; OwnNew, {device profile}, the quick
    # rechecks of a just-listed device of ours; PeerGone, {jid device
    # profile}, the rechecks of a peer's bundle the server said is not there.
    variable Retries {}

    # Retries that back off, each KIND with its keys. Retry arms $command
    # after $base ms, doubling, at most $cap when given, unless one waits or
    # $limit tries were made, and says whether it armed one.
    method Retry {kind key base limit cap command} {
        set tries [dict getdef $Retries $kind $key tries 0]
        if {[dict getdef $Retries $kind $key token ""] ne "" || ($limit ne "" && $tries >= $limit)} {
            return 0
        }
        set delay [expr {$base << min($tries, 16)}]
        if {$cap ne ""} { set delay [expr {min($delay, $cap)}] }
        dict set Retries $kind $key [dict create token [tacky::clock after $delay $command] tries [incr tries]]
        return 1
    }
    # A retry's timer fired: whether it is still wanted.
    method RetryFired {kind key} {
        if {![dict exists $Retries $kind $key]} { return 0 }
        dict set Retries $kind $key token ""
        return 1
    }
    # What a waiting retry would ask is asked now; its tries still count.
    method RetryNow {kind key} {
        if {![dict exists $Retries $kind $key]} return
        tacky::clock after cancel [dict get $Retries $kind $key token]
        dict set Retries $kind $key token ""
    }
    method RetryTries {kind key} { dict getdef $Retries $kind $key tries 0 }
    # A retry no longer wanted, with its timer.
    method RetryDone {kind key} {
        if {![dict exists $Retries $kind $key]} return
        tacky::clock after cancel [dict get $Retries $kind $key token]
        dict unset Retries $kind $key
    }
    method DropRetries {kind} {
        dict for {key retry} [dict getdef $Retries $kind {}] { tacky::clock after cancel [dict get $retry token] }
        dict unset Retries $kind
    }

    # =====================================================================
    # Records
    # =====================================================================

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

    # A burst's commit failed and rolled back what it wrote (client.tcl
    # RolledBack): the sessions in memory are past the rows the store
    # holds, and a message the server delivers again would meet a chain
    # that already spent its key, fail, heal and be lost. The cache goes,
    # the sessions load again from their
    # rows as they are used, and the identity (a pre-key a message used
    # up) and the device rows are read again; an identity the store does
    # not hold yet (made in the burst) is kept as it is.
    method OnRolledBack {} {
        $self FreeSessions
        $self RoomRowsRolledBack
        # And what it noted as opened: it comes again, unapplied.
        $signals rolledBack
        # A held message of the burst goes, one read in it is held again.
        $self LoadHeldUnlisted
        if {![$self IdentityLoaded] || $accountJid eq ""} return
        if {[catch {
            $identity rolledBack
            $self LoadDevices
        } err]} {
            jlog error "OMEMO: the identity could not be read again after a rollback: $err"
        }
    }

    # What the store holds of devices, read with the identity and after a
    # rollback.
    method LoadDevices {} {
        $self ReadDevices
        $strays read
        $self LoadRefusals
    }

    # =====================================================================
    # Lifecycle
    # =====================================================================

    method OnReady {args} {
        if {$Connected} { $self OnDisconnect }
        set Connected 1
        $self Retired 0
        $retiring ready
        # A new session: the store's read comes, and a move's old-node read
        # of the last session, if any, was dropped with it.
        $migrate ready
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
            $publishing FirstListingBegins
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

    # A fresh session is up and nothing was asked on it yet (client.tcl
    # OnReady, before <Ready>): with no identity here our lists are read
    # now, for OnReady's AwaitOwnListsForNewDevice to join, and before them
    # the :2 bundles node is looked at (AskBundlesNode), whose answer is to
    # be in when theirs are.
    method AskAhead {} {
        if {!$HaveExtension || [$self IdentityLoaded]
                || [$store module_get $accountId $::xmpp::client::omemo::MODULE ratchet] ne ""} return
        # A <Ready> with no <Disconnect> before it: the drop comes first,
        # or OnReady's would abandon what is asked here.
        if {$Connected} { $self OnDisconnect }
        set accountJid [$client bare]
        $publishing AskBundlesNode
        foreach p $::xmpp::client::omemo::PROFILES { $self FetchDevicelist $accountJid $p }
    }

    # The connection is gone. The ORDER is written here alone, and no part
    # drops its state by itself: what waits is read, answered and told of
    # the lists as they were, and only then do they go.
    method OnDisconnect {args} {
        # What was asked and not answered is abandoned: its reply is ignored
        # (Generation), and a send parked on it is driven again at the next
        # <Ready>.
        incr Generation
        set Connected 0
        $roomplan down
        # A retire is answered with what is known.
        $retiring down
        $alive down
        $host down
        $self StoreWatched
        $telling down
        $alive keep
        $self TimersDown
        # Held messages whose list read the disconnect abandons are read
        # now, against the list as held: refused as unlisted, or opened.
        $self ReplayAllUnlisted
        $self ServerWordDown
        $spent down
    }

    # Every timer that asks or publishes on the connection that is gone.
    method TimersDown {} {
        $self CancelPrunes
        $self CancelBundleTimers
        $publishing still
        $identity still
        $self StopAwaitingNewDevice
        $self DropRetries ListRetries
        $self CancelOwnGone
    }

    # What the server said this connection, dropped. HealAt and HealResends,
    # KexSpent and KexTold, InboundListAt, Answered,
    # LegacyPending, Unannounced, KeyWaits, ListReads (which rows of
    # message.tcl are compared with) and the postponed heals and beats live
    # on.
    method ServerWordDown {} {
        $listing down
        $roomplan forget
        $planner down
        $self Changed
        $telling forget
        $bundling down
        $publishing down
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
        if {!$Connected || ![$self IdentityLoaded] || [$self AwaitingDevice]} return
        foreach p $::xmpp::client::omemo::PROFILES {
            $self FetchDevicelist $accountJid $p
        }
        if {!$AccountWalk && [$bundling waits]} { $self ReleaseWarm }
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
        $bundling hold
        $self HoldSpentPrekeys 1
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
        # or during it keeps its own deadline (SpentGrace).
        $self ExpireSpent
        $self FlushPostponed
    }

    # =====================================================================
    # Device lists
    # =====================================================================

    # The bare JID a stanza is from, prepared (jid norm): our account's when
    # it has no `from`. Devs, Lists, Sessions and the device/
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

    # What follows from $jid's $p list, stored now: the ORDER, written here
    # alone. $changed: it is not the list held before; $before: the chat's
    # state then (ChatState), "" for our own.
    method ListApplied {jid p devices changed before} {
        # What waits for a key of the JID's may be read again, at idle.
        $self KeyWaitsOver $jid
        # The devices no list had named are settled before any is told: one
        # it leaves out is not asked about.
        $strays listIn $jid
        $self PromptListed $jid $devices
        if {$changed} {
            # What was kept about devices off the list now.
            $self DropUnlistedRefusals $jid $p $devices
            $self CompactDecisions $jid
        }
        if {$jid eq $accountJid} {
            # Ours put right first; the bundles; what leaves it again; and
            # the host, then the sends, which our devices are recipients of.
            $self OwnListRight $p $devices
            $self WarmBundles $jid $p $devices
            $self PruneIdleOwn $p $devices
            # The host's list of our devices follows ours: a device another
            # of ours added or removed, or one our prune took off, is every
            # send's recipient or no longer one.
            if {$changed} { $self EmitTrustList $jid 1 }
            $publishing NoteListed
            $client bus publish omemo:<SelfReady>
            return
        }
        if {$changed} {
            $client bus publish omemo:<Devicelist> -jid $jid -devices $devices
            $self EmitTrustList $jid 1
        }
        $self TellChatChange $jid $before
        # Unconditional: a never-seen peer resolving to an empty list is a
        # no-change, and exactly the case where a parked send must be told.
        $client bus publish omemo:<DevicelistResolved> -jid $jid
        $self WarmBundles $jid $p $devices
        # The rooms last: their sends ask for the bundles just queued.
        $self WakeRoomsOf $jid
    }

    # =====================================================================
    # Publishing, and opening a node
    # =====================================================================

    # =====================================================================
    # Bundles
    # =====================================================================

    # ---- devices that never answer (UNHEARD_MESSAGES, UNHEARD_DAYS) ----

    # =====================================================================
    # The account: devices, trust, sessions
    # =====================================================================
    #
    # Whose key a device is pinned to, whom a message goes to, and what one
    # that came in means. Trust is Blind Trust Before Verification (see the
    # header): a device is undecided until the user decides, and an undecided
    # one is encrypted to while blind trust is on and no device of the peer is
    # verified.

    # What a part asks of the module's own: who we are here, whose rows there
    # are, and what was decided about a device.
    method AccountJid {} { return $accountJid }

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
            $trusts unannounced $jid $dev
        }
    }

    # Forget a device of $jid: under $p its session, bundle, heal window and
    # answered exchange; with no profile all of them and its row, so the id's
    # next sighting is a first one.
    method ForgetDevice {jid dev {p ""}} {
        foreach q [expr {$p eq "" ? {legacy v2} : [list $p]}] {
            $self DropBundle $jid $dev $q
            $self Changed
            $self HealForgotten $jid $dev $q
            $self NotAnswered $jid $dev $q
            $self SetSession $jid $dev "" $q
            $self Commit [$self SessionOps $jid $dev $q]
        }
        if {$p in {"" legacy}} { $planner forgot $jid $dev }
        if {$p eq ""} {
            $self PutRow $jid $dev ""
            $self NoteHeard $jid $dev
            $self DropResource $jid $dev
        }
    }

    # =====================================================================
    # Outgoing
    # =====================================================================

    # Whether OMEMO can protect something for $peerJid now: the ratchet is
    # there, the identity loaded, the chat not switched off. tacky_calls asks
    # before it announces its device in a JMI message, which promises to open
    # what comes.
    method usable {peerJid} {
        return [expr {$HaveExtension && [$self IdentityLoaded] && [$self IsEnabled $peerJid]}]
    }

    # Whether a call with $peerJid, whose client announced an OMEMO device in
    # its JMI message, is sealed: as `usable`, but the default does not turn
    # it off, since the announcement outweighs a device list the server
    # withholds; only the user's switch does.
    method usableAnnounced {peerJid} {
        if {!$HaveExtension || ![$self IdentityLoaded]} { return 0 }
        set v [$self ExplicitChoice $peerJid]
        if {$v ne ""} { return $v }
        return 1
    }

    # Of our own lists what the retiring waits for (retire.tcl): a publish
    # with this device on it came back; another device's list came.
    method RetireLanded {p} { $retiring landed $p }
    method RetireCame {p devices} { $retiring came $p $devices }
    # Whether the native ratchet is here; which connection this is, so an
    # answer to another's question is known (Stale); whether the account's
    # archive walk runs; and a change of what a room's status is made of
    # (Facts).
    method HaveExtension {} { return $HaveExtension }
    method Generation {} { return $Generation }
    method Walking {} { return $AccountWalk }
    # Whether a session is up.
    method Online {} { return $Connected }

    # =====================================================================
    # Incoming
    # =====================================================================

    # A live message that does not open: told, and its placeholder to the
    # chat.
    method Failure {stanza r jid {room ""}} {
        set r [$self Unshown $stanza $r $jid]
        if {[dict get $r kind] ne "decrypt_error"} return
        $self TellFailed $r $jid $room
        $client message OnMessage [$self PlainOf $stanza $r]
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

    method OnMucLeft {args} {
        set room [roomOf [dict get $args -jid]]
        if {$room eq ""} return
        $roomplan left $room
        $telling left $room
        $host left $room
        # Left on purpose: the occupant-ids it vouched for are of no more use
        # (a room that put us out is rejoined, and keeps them).
        if {![string is true -strict [dict getdef $args -involuntary 0]]} {
            $self ForgetOccupants $room
        }
    }

    # In the words of a send that failed because a room whose switch is on
    # did not say what it is: message.tcl lobby stamped knows such a row of an
    # earlier version by it.
    typevariable HELD_ON "switched on"

    # =====================================================================
    # Healing
    # =====================================================================

    # A fresh identity in place of this device's, which a wipe took off a list
    # it speaks: a reinstall without the reinstall. Keys and sessions go; what
    # we know of peers stays (EnsureAccount). The new id is clear of $taken;
    # it goes onto our lists as they now stand ($remaining, profile ->
    # devices) and its bundle is published, as at a new account's first
    # connect.
    method RenewIdentity {taken remaining} {
        set old [$self DeviceId]
        $self CloseKeys
        $self Retired 0
        $self NotAnswered
        $self DeleteRows $::xmpp::client::omemo::MODULE ratchet
        jlog inform "OMEMO this device ($old) was wiped from our lists; making a new identity"
        $self EnsureAccount $taken
        foreach p $::xmpp::client::omemo::PROFILES {
            # The old id leaves every list, not only the one wiped.
            set devices [lsearch -all -inline -not -exact [dict getdef $remaining $p \
                [$self ListOf $accountJid $p]] $old]
            $self OwnListUnknown $p
            dict set lists $p $devices
        }
        $self PublishFirstBundles
        $self AnnounceIdentity
        dict for {p devices} $lists { $self ApplyDevicelist $accountJid $p $devices }
    }

    # =====================================================================
    # Public introspection / control
    # =====================================================================

    # Whether listed_device_id is still to come on this stream: our own 0.3
    # list is not read yet, or it is and our device is on its way onto it (a
    # first sign-in). A retired device is on none.
    method awaitsListing {} {
        expr {$Connected && [$identity device_id] != 0 && ![$publishing Retired] && [$self listed_device_id] == 0}
    }

    tackymethod account_jid {args} { return $accountJid }

    # device_list -jid J: the peer's devices under either profile, as known
    # this connection.
    tackymethod device_list {args} {
        set peerJid [dict get $args -jid]
        set out [list]
        foreach p $::xmpp::client::omemo::PROFILES {
            foreach d [$self ListOf $peerJid $p] {
                if {$d ni $out} { lappend out $d }
            }
        }
        return $out
    }

    proc ChatJson {en mode} {
        if {$en eq "" && $mode eq "auto"} { return "" }
        set m [list mode [::tacky::core::json::string $mode]]
        if {$en ne ""} { set m [list enabled [expr {$en ? "true" : "false"}] {*}$m] }
        ::tacky::core::json::object {*}$m
    }

    variable SyncWatched 0

    proc MovedHere {client type} {
        expr {![catch {$client setting get -key sync_moved:$type} v] && $v eq "1"}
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
        if {![$migrate moving omemo-trust]} { $self ReleasePulls }
    }

    # Whether a session is up or coming up whose read of the decisions our
    # other devices took is not in yet: the tier's read, and on a device not
    # moved yet the old node's (PullNewDevice).
    method TrustSettling {} {
        if {[$migrate moving omemo-trust]} { return 1 }
        if {[catch {$client sync tier verified} T] || [$T ready]} { return 0 }
        expr {[$client conn state] in {connecting authenticating binding connected}}
    }

    # What a row shows the user: verified (trusted, not blind), blind
    # (trusted blind: "Accepted"), or its trust state.
    proc TrustLevel {row} {
        set t [dict get $row trust]
        if {$t ne "trusted"} { return $t }
        expr {[dict getdef $row blind 0] ? "blind" : "verified"}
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

    method DecisionPeer {jid} {
        if {![catch {$client roster subscription -jid $jid} sub] && $sub in {to from both}} { return 1 }
        if {![catch {$client roster transportUser $jid} tu] && $tu eq "1"} { return 1 }
        $self RoomPeer $jid
    }

}
namespace eval ::tacky_omemo { namespace path [list ::xmpp::client::omemo {*}[namespace path]] }

# The parts, once the type and its namespace path are there.
source [file join [file dirname [info script]] trustsending.tcl]
source [file join [file dirname [info script]] decisions.tcl]
source [file join [file dirname [info script]] chatchoice.tcl]
source [file join [file dirname [info script]] migrate.tcl]
source [file join [file dirname [info script]] inventory.tcl]
source [file join [file dirname [info script]] wipe.tcl]
source [file join [file dirname [info script]] retire.tcl]
source [file join [file dirname [info script]] signals.tcl]
source [file join [file dirname [info script]] bindings.tcl]
source [file join [file dirname [info script]] alive.tcl]
source [file join [file dirname [info script]] spent.tcl]
source [file join [file dirname [info script]] trust.tcl]
source [file join [file dirname [info script]] host.tcl]
source [file join [file dirname [info script]] devices.tcl]
source [file join [file dirname [info script]] bundles.tcl]
source [file join [file dirname [info script]] publish.tcl]
source [file join [file dirname [info script]] lists.tcl]
source [file join [file dirname [info script]] identity.tcl]
source [file join [file dirname [info script]] roomsender.tcl]
source [file join [file dirname [info script]] roomstatus.tcl]
source [file join [file dirname [info script]] roomplan.tcl]
source [file join [file dirname [info script]] room.tcl]
source [file join [file dirname [info script]] plan.tcl]
source [file join [file dirname [info script]] sealer.tcl]
source [file join [file dirname [info script]] unwrap.tcl]
source [file join [file dirname [info script]] strays.tcl]
source [file join [file dirname [info script]] heal.tcl]
source [file join [file dirname [info script]] find.tcl]
source [file join [file dirname [info script]] incoming.tcl]
source [file join [file dirname [info script]] read.tcl]
