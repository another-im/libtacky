# tacky_matrix - Olm and Megolm for one account's chats: the client's module
# `matrix`, the device side of https://ns.another.im/megolm/0
# (docs/protocol/megolm-0.md, whose sections the numbers here are).
#
# It encrypts between XMPP accounts and needs no gateway for it: a 1:1 chat
# or a members-only, non-anonymous room turned to Megolm, a MUX channel in
# Megolm mode. It knows no other network. The chats of Matrix users and rooms
# are Megolm's too, and what a Matrix gateway is, has and is asked is all in
# ../../networks/matrix/matrixgateway.tcl, which joins here as the bridge
# (bridge.tcl).
#
# The courier model. Every private key -- the Olm account, the Olm sessions,
# the Megolm sessions, the cross-signing seeds -- lives on the account's
# devices only, in its store (rows.tcl). The device's public keys are items of
# the account's PEP node (2); its one-time keys are claimed through the server,
# a claim service the server lists, or of the device itself (4). Servers and
# gateways carry and translate, and hold no key that opens anything. One
# device per installation, its id computed from the account, the resource and
# the identity key (1.2).
#
# Never on a wire:
#   - a private key of the device, in any form;
#   - a room key, or a call's media key, but inside an Olm message to one
#     device; one that comes in the clear is not taken;
#   - the cross-signing seeds, with the key backup's key, but sealed to the
#     account's own devices (the sync store's secret tier, secrets.tcl);
#   - a session in the key backup but encrypted to the backup's key, and none
#     of a chat between XMPP accounts there at all (matrixbackup.tcl);
#   - in the clear, a line of a chat that is, or was, encrypted, or of which
#     that cannot be told (sendqueue.tcl, the one gate).
#
# Megolm chats are ordinary chats: archived, synced, searched and backed up as
# any; their rows carry `encryption matrix` and `sender_fp` the sending
# device's Ed25519 key. A room event rides on <message> both ways (<event/>,
# 6), so carbons give our other devices our sends and the account's archive
# keeps the ciphertext; what is for one device rides on <message> too
# (<to-device/> to the account's bare JID, 3).
#
# The parts, a file each beside this one; each file's head has its face, what
# it holds to and its rows. The constructor makes them. They ask one another
# directly: what its `install` lines hand to whom is the whole of it.
#   rows            the module's rows in the account's store, all of them
#   device          this device: the Olm account, its item in our node
#   pool            our one-time keys on our node
#   claims          one-time keys asked of others, and given to them live
#   olmsessions     Olm sessions with single devices
#   todevice        messages for one device, out and in: the inbox
#   users           the users we know and their devices, by their nodes
#   devicetrust     which device is trusted
#   verification    verifying by comparing emoji
#   crosssign       the account's own three signing keys
#   secrets         the seeds, and whom we verified, kept in step between our
#                   devices
#   chatrooms       which room a chat is, its facts, whether it is encrypted
#   roomsession     our Megolm session of a room, and whom its key goes to
#   sendqueue       the way out of a line
#   ownevents       what we write: lines, corrections, reactions, retractions
#   eventfiles      files, stickers and their pictures
#   eventsin        what comes into a chat, opened, checked and read
#   keysin          the keys of others' lines, and the lines that wait for one
#   bridge          the one place that asks whoever joins another network
# and, no parts: olm-protocol.tcl (the package tacky::xmpp::matrix: Matrix's
# formats and SAS over tacky::olm), megolm-rules.tcl (tacky::xmpp::megolm: the
# rules of megolm/0 that need no XMPP), matrix-answers.tcl (what the core asks
# of whatever encrypts a chat, client/ask.tcl).
#
# This file keeps the host's methods, the names other modules and parts call
# (the `delegate` lines), the stream's coming and going, what an Olm message
# says (OlmSays: to which part it goes), and small things they share: Later,
# LaterDo and AfterDo (callbacks that end with the module), Hold, Take and
# ViaTo (a secret kept out of a callback's arguments, which a trace writes
# out), Iq and ErrorOf.
#
# The host's methods (schema module `matrix`):
#   state -jid            -> MatrixChatState
#   set_encrypted -jid    Megolm on, for good
#   members -jid          -> list of MatrixMember
#   devices -mxid         -> list of MatrixDevice
#   trust -mxid -device -trust verified|unverified|blocked   (notify)
#   accept_identity -mxid -master_key   a changed identity taken as it is
#   verify_user -mxid ?-device?  -> MatrixSas (to-device, or in the DM)
#   sas_accept|sas_match|sas_mismatch|sas_cancel -txn
#   own_keys              -> MatrixOwnKeys
#   reset_cross_signing   new master, self and user keys, published and sealed
#   request_keys -jid     the keys the chat's lines wait for, asked again
#   pull -event State|Sas|Members ?-jid?   the event said again
#   backup_status|backup_enable|backup_disable|backup_recovery_key|backup_restore
#                         the key backup's, through the bridge: matrixbackup.tcl
# Events: matrix <State> -jid -encrypted -attention, <Members> -jid,
# <DecryptFailed> -jid -reason -code ?-withheld? -text, <KeyWithheld> -jid
# -mxid -devices (unverified devices of a verified user), <MegolmOffer> -jid
# -sender (a Megolm message in a chat whose OMEMO is on), <DeviceTrust> -mxid
# -device -trust, <NewDevice> and <KeyChanged> -mxid -device, <Sas> -txn -mxid
# -device -stage -emoji -decimal -reason, <OwnKeysReady>, <CrossSigning>
# -state, <BackupChanged> (matrixbackup.tcl).
# Setting: olm_enabled, 1 when unset (since 1.3.0). With 0 megolm/0 is
# not in our caps and a claim asked of this device is answered
# service-unavailable.
#
# The rules that cross the parts (the comments name them by number):
#   1. A row is never deleted: a redaction retracts it with its content kept
#      as a revision (messagestore applyRetractAt), ours sends <redact/>. One
#      that comes is applied only from the row's sender, or from a member the
#      room's facts let take another's back (asked again when old).
#   2. A placeholder (Message.unreadable matrix_key) waits for its key and is
#      decrypted in place (<Edited>) when the key comes: from its sender, an
#      own verified device, or the key backup.
#   3. The sender of a Megolm event is the device whose Olm session brought
#      the room key; the event's own sender_key and device_id are not trusted
#      (sender_key only picks among the bindings of one session id, never
#      re-bound).
#   4. Room keys go to every device of every member, ours included, except
#      blocked ones (withheld m.blacklisted) and, once the user verified a
#      member (a master key, or any device of theirs), that member's devices
#      not verified (withheld m.unverified, told <KeyWithheld>), as OMEMO
#      trusts nobody blind after a verification. A member whose master key is
#      no more the one verified has none verified, but what was since; a line
#      that only such a one could read fails (fail_reason identity_changed). A forwarded key is taken only
#      from an own verified device, and a key request answered only to one.
#   5. A to-device message is stored in the inbox before it is processed, and
#      what it brings is stored with the ratchet that opened it (rows.tcl, the
#      bracket); a digest of its sender, type, txn, device and body tells a
#      redelivery (tdseen).

namespace eval ::tacky::xmpp::client::matrix {
    # megolm/0 (docs/protocol/megolm-0.md). The protocol before it,
    # matrix-e2e/0, is neither spoken nor read (megolm-0 §11).
    variable NS https://ns.another.im/megolm/0
    # The node of an account's keys and the namespace of everything else:
    # the same name (kept apart where the code means the node).
    variable NSM https://ns.another.im/megolm/0
    # A call's event that came live and waited for its key no longer than
    # this still rings (a Matrix invite's life).
    variable LATE_CALL_MS 60000
    # The fallback key is replaced at least this often (megolm-0 §2.1).
    variable FALLBACK_ROTATE_MS 604800000
    # How long a device whose account has cross-signing keys waits for the
    # seeds from another device of the account before it says they are
    # not to be had (own_keys cross_signing `unavailable`).
    variable XSIGN_WAIT_MS 30000
    # A read of our own node that failed is asked again this much later
    # (OnOwnQueried); nothing is bootstrapped meanwhile.
    variable OWN_RETRY_MS 30000
    # To-device messages whose sender's keys cannot be read (AsideTrim): how
    # long one waits, how many of one sender's do, and of all.
    variable ASIDE_KEEP_MS 1209600000
    variable ASIDE_USER 64
    variable ASIDE_MAX 1000
    # How many to-device marks are kept against a second copy (a carbon,
    # the archive's).
    variable TDSEEN_MAX 4096
    # Live claims answered with a fresh key, a minute per asking account,
    # and a minute in all (each is a store commit; askers are free to make).
    variable CLAIM_PER_MIN 10
    variable CLAIM_ALL_PER_MIN 60
    # Keys handed out to live claims that no message has used yet, of the last
    # 24 hours (row `live`, over restarts too): in all, and to one account.
    # The Olm account keeps its newest five thousand one-time keys, so without
    # a bound a claimer who never writes pushes out keys others hold.
    variable CLAIM_OPEN 200
    variable CLAIM_OPEN_EACH 20
    variable MODULE matrix
    # A content's mentions with their places in the body (megolm-0 §6).
    variable F_MENTIONS https://ns.another.im/megolm/0#mentions
    variable NS_EME urn:xmpp:eme:0
    variable NS_DISCO_INFO http://jabber.org/protocol/disco#info
    variable NS_STANZAS urn:ietf:params:xml:ns:xmpp-stanzas
    # The 1.3.10 lists of the cross-signing seeds and of the master keys we
    # verified, read once to move them into the sync store (MoveIn).
    variable NS_SECRETS https://ns.another.im/matrix-secrets/0
    variable NS_VERIFIED https://ns.another.im/matrix-verified/0
    # One-time keys kept on the gateway: topped up to OTK_TARGET when the
    # count falls under OTK_LOW.
    variable OTK_TARGET 50
    variable OTK_LOW 25
    # The pool is filled a few keys at a time with a pause between: fifty
    # at once are a hundred kilobytes written at sign-in, and a server
    # that shapes a client's stream (3000 bytes a second is common) kept
    # everything behind them waiting, the first service discovery
    # eighteen seconds (2026-11-30).
    variable POOL_BATCH 5
    variable POOL_PAUSE_MS 3000
    # New pool keys in any 24 hours, whatever a claim service takes; and
    # the most keys one <claimed/> is read for (used keys remembered, too).
    variable POOL_PER_DAY 200
    variable POOL_NAMED_MAX 200
    # A listed claim service new to us that did not answer our question is
    # asked again this much later, a pool to be replaced (PoolReplace) that
    # was not retracted whole tried again.
    variable CLAIMED_RETRY_MS 600000
    # How long after the start of a session the pool nobody takes from any
    # more is looked at (PoolLeave): behind what the user waits for.
    variable POOL_LEAVE_MS 20000
    # The claim service another domain lists: remembered a day, an hour
    # when there is none; a claim waits this long for the lookup, which
    # asks LISTED_ASKS entities at a time and the LISTED_MAX lowest at most.
    variable LISTED_KEEP_MS 86400000
    variable LISTED_RETRY_MS 3600000
    variable LISTED_WAIT_MS 10000
    variable LISTED_ASKS 8
    variable LISTED_MAX 64
    # How long a device that shows as online has to answer a live claim: one
    # whose link died shows so for minutes, and the message waits meanwhile.
    variable LIVE_WAIT_MS 5000
    # A replaced fallback key is kept this long for late pre-key messages.
    variable FALLBACK_KEEP_MS 86400000
    # A key request per session at most this often.
    variable KEYREQ_MS 600000
    # Device lists older than this are asked again before a send.
    variable QUERY_MAX_AGE_MS 3600000
    variable QUERY_PAGE 50
    # How long a line waits for the devices of those nothing was verified of.
    variable READ_WAIT_MS 5000
    variable MEGOLM m.megolm.v1.aes-sha2
    variable FALLBACK_BODY "Encrypted message"
    variable PLACEHOLDER "Waiting for the key to this message."
    # Megolm rotation defaults (the m.room.encryption defaults).
    variable ROTATION_MS 604800000
    variable ROTATION_MSGS 100
    # A new Olm session for a device whose message did not decrypt at most
    # this often.
    variable UNWEDGE_MS 3600000
    # How many (index -> event) a session remembers against replays.
    variable SEEN_MAX 4096
    # Bindings of one Megolm session id kept beside the first (OnRoomKey).
    variable ALTS_MAX 4
    # A <to-device/> iq's JSON is kept under this many bytes (the gateway
    # takes 64 KiB).
    variable TODEVICE_MAX 40000
    # Sessions waiting for their key per sender key and room; key requests
    # a minute.
    variable PENDING_MAX 64
    variable KEYREQ_PER_MIN 20
    # A request not answered is made again after KEYREQ_MS, then twice as
    # long each time, KEYREQ_TRIES times; after that only when a device of
    # ours becomes verified, at request_keys, or for another line.
    variable KEYREQ_TRIES 8
    # Requests of our own devices kept until the device is verified: how many
    # in all and of one, how long; and how many are answered at a time, how far apart.
    variable ASKED_MAX 1000
    variable ASKED_DEV 500
    variable ASKED_KEEP_MS 604800000
    variable ANSWER_BATCH 5
    variable ANSWER_PAUSE_MS 1000
    # How long after the start of a session the lines of an older version are
    # looked for (Refile), and how many are read in a turn of the loop.
    variable REFILE_MS 20000
    variable REFILE_BATCH 25
    variable REFILE_AGAIN_MS 3600000
    # A send to a room between XMPP accounts whose member list or disco#info
    # is not in yet (asked at the join) waits for it this long at most from
    # the first send that waited, looking again every NATIVE_RETRY_MS
    # beside the muc module's word (NativeWait).
    variable NATIVE_WAIT_MS 30000
    variable NATIVE_OUT_WAIT_MS 1800000
    variable NATIVE_RETRY_MS 1000
    # Incoming verification requests open at once, per user and in all; an
    # ended verification is forgotten this long after.
    variable SAS_OPEN_USER 3
    variable SAS_OPEN_MAX 20
    variable SAS_KEEP_MS 600000
    # How many devices are claimed for, given a session or written to in one
    # turn of the event loop.
    variable OLM_SLICE 20
    # At most this many Olm sessions are kept with one device.
    variable OLM_MAX 5
    # A thumbnail up to this many bytes goes with a file (thumbnail_file).
    variable THUMB_MAX 65536
    # A received event's thumbnail up to this many bytes is fetched and
    # shown (FetchThumb): more than we attach, since other Matrix clients'
    # thumbnails run larger.
    variable THUMB_FETCH_MAX 262144
    # Our events' ids other devices sent, remembered for a carbon still to
    # come (OwnEventId).
    variable EVOF_MAX 512
}

tacky::type tacky_matrix {
    option -client -readonly yes

    variable client
    variable store
    # 1 when tacky::olm loaded: without it the module is inert.
    variable Crypto 0
    # 1 between <Ready> and <Disconnect>
    variable Live 0
    # The stream's number, which an answer from the last one lacks.
    variable PoolGen 0
    variable TickTimer ""
    # The `after` ids still to run (Later), cancelled with the module.
    variable Afters {}
    # token -> a value a callback needs that holds a secret (a room key,
    # a message's job, a file's key): callbacks carry the token, as their
    # arguments are written into a trace whole (Hold, Take, Via).
    variable Held {}
    variable HeldSeq 0

    # The module's rows (rows.tcl), by the names other modules and parts call.
    component olmrows
    delegate method Get to olmrows
    delegate method Has to olmrows
    delegate method Put to olmrows
    delegate method Del to olmrows
    delegate method PutOp to olmrows
    delegate method DelOp to olmrows
    delegate method Keys to olmrows
    delegate method KeyCount to olmrows
    delegate method A to olmrows
    delegate method OwnMxid to olmrows
    delegate method OwnDevice to olmrows
    delegate method SetA to olmrows

    # Our one-time keys on our node (pool.tcl).
    component keypool
    delegate method PoolCheck to keypool

    # Our Olm sessions with single devices (olmsessions.tcl).
    component olmsessions
    delegate method SendOlm to olmsessions

    # Messages for one device, out and in (todevice.tcl).
    component todevices
    delegate method OnNativeToDevice to todevices
    delegate method TakesArchived to todevices
    delegate method Work to todevices

    # One-time keys asked of others and given to them (claims.tcl).
    component keyclaims
    delegate method Claim to keyclaims
    delegate method OnClaim to keyclaims
    delegate method OnClaimLive to keyclaims

    # This device: its Olm account and its item in our node (device.tcl).
    component olmdevice
    delegate method Acc to olmdevice
    delegate method FallbackText to olmdevice
    delegate method PublishDevice to olmdevice

    # Verifying by comparing emoji (verification.tcl).
    component verifications
    delegate method SasView to verifications
    tackymethod verify_user {args} { $verifications verify_user {*}$args }
    tackymethod sas_accept {args} { $verifications sas_accept {*}$args }
    tackymethod sas_match {args} { $verifications sas_match {*}$args }
    tackymethod sas_mismatch {args} { $verifications sas_mismatch {*}$args }
    tackymethod sas_cancel {args} { $verifications sas_cancel {*}$args }

    # What our devices tell one another of the account's keys (secrets.tcl).
    component syncedkeys
    delegate method HealStamps to syncedkeys
    delegate method SecretsChanged to syncedkeys
    delegate method SecretsSettled to syncedkeys
    delegate method SecretsWereRead to syncedkeys
    delegate method VerifiedChanged to syncedkeys
    delegate method WantLists to syncedkeys

    # The account's own signing keys (crosssign.tcl).
    component crosssigning
    delegate method MasterSigns to crosssigning
    delegate method XsignPublic to crosssigning
    tackymethod reset_cross_signing {args} { $crosssigning reset_cross_signing {*}$args }

    # The users we know, by their nodes (users.tcl).
    component olmusers
    delegate method DeviceByCurve to olmusers
    delegate method DevicesOf to olmusers
    delegate method Fellow to olmusers
    delegate method InRoster to olmusers
    delegate method JidOf to olmusers
    delegate method MxidOfJid to olmusers
    delegate method NodeRefresh to olmusers
    delegate method NoteJid to olmusers
    delegate method OnNativeItems to olmusers
    delegate method OwnRead to olmusers
    delegate method Query to olmusers
    delegate method QueryNative to olmusers
    delegate method QueryOwn to olmusers
    delegate method ResolveDevice to olmusers
    delegate method RoomsOf to olmusers
    delegate method UsersByCurve to olmusers

    # Which device is trusted (devicetrust.tcl).
    component devicetrust
    delegate method Attention to devicetrust
    delegate method BindingOf to devicetrust
    delegate method BoundMegolm to devicetrust
    delegate method BindingsOf to devicetrust
    delegate method ChatTrust to devicetrust
    delegate method DeviceVerified to devicetrust
    delegate method CallKeyGoes to devicetrust
    delegate method MayBind to devicetrust
    delegate method MemberView to devicetrust
    delegate method OnOmemoTrust to devicetrust
    delegate method senderUntrusted to devicetrust
    # A notify: no reply (the schema's kind notify).
    method trust {args} { $devicetrust trust {*}$args }
    tackymethod devices {args} { $devicetrust devices {*}$args }
    tackymethod accept_identity {args} { $devicetrust accept_identity {*}$args }

    # Our Megolm session of a room (roomsession.tcl).
    component roomsession
    delegate method Outbound to roomsession

    # The keys of others' lines, and the lines that wait for one (keysin.tcl).
    component keysin
    delegate method AddPending to keysin
    delegate method AskDue to keysin
    delegate method KeepAsked to keysin
    delegate method KnownRooms to keysin
    delegate method MaybeRequest to keysin
    delegate method OnForwardedKey to keysin
    delegate method OnKeyRequest to keysin
    delegate method OnRoomKey to keysin
    delegate method OnWithheld to keysin
    delegate method OwnVerified to keysin
    delegate method SessionNames to keysin
    delegate method SessionOf to keysin

    # Files, stickers and their pictures in lines of Megolm (eventfiles.tcl).
    component eventfiles
    delegate method FetchFile to eventfiles
    delegate method Forward to eventfiles
    delegate method OpenFile to eventfiles
    delegate method RetryUpload to eventfiles
    delegate method SendFile to eventfiles
    delegate method TakeThumbs to eventfiles

    # What we write into a chat, and the events it is known by (ownevents.tcl).
    component ownevents
    delegate method Edit to ownevents
    delegate method MentionKids to ownevents
    delegate method NativeRedact to ownevents
    delegate method OwnRow to ownevents
    delegate method React to ownevents
    delegate method ReactsSealed to ownevents
    delegate method RefuseWrite to ownevents
    delegate method RekeyReaction to ownevents
    delegate method Resend to ownevents
    delegate method Retract to ownevents
    delegate method Send to ownevents
    delegate method Takes to ownevents

    # Which room a chat is, what is known of it (chatrooms.tcl).
    component chatrooms
    delegate method AskedAt to chatrooms
    delegate method BackupSessions to chatrooms
    delegate method ChatEncrypts to chatrooms
    delegate method ChatWasEncrypted to chatrooms
    delegate method GatewaySealed to chatrooms
    delegate method IsMegolm to chatrooms
    delegate method IsNative to chatrooms
    delegate method KeptSealed to chatrooms
    delegate method LinesSealed to chatrooms
    delegate method MemberIs to chatrooms
    delegate method NativeFacts to chatrooms
    delegate method Rebind to chatrooms
    delegate method RoomEncrypts to chatrooms
    delegate method RoomIdOf to chatrooms
    delegate method RoomInfo to chatrooms
    delegate method RoomJids to chatrooms
    delegate method RoomOf to chatrooms
    delegate method RoomSaysSealed to chatrooms
    delegate method RoomTaken to chatrooms
    delegate method Stale to chatrooms
    delegate method TakeNative to chatrooms
    delegate method Unbind to chatrooms
    delegate method XmppRoom to chatrooms

    # The way out of a line (sendqueue.tcl).
    component sendqueue
    delegate method Addressing to sendqueue
    delegate method Enqueue to sendqueue
    delegate method sealedEdit to sendqueue
    delegate method FailFile to sendqueue
    delegate method Plan to sendqueue
    delegate method Pump to sendqueue
    delegate method Queued to sendqueue
    delegate method Settled to sendqueue

    # What comes into a chat, opened and read (eventsin.tcl).
    component eventsin
    delegate method Binding to eventsin
    delegate method ChatOfStanza to eventsin
    delegate method DecryptInPlace to eventsin
    delegate method MessageOf to eventsin
    delegate method NativeAuthor to eventsin
    delegate method NativeEvent to eventsin
    delegate method NoteSeen to eventsin
    delegate method OnMessage to eventsin
    delegate method Open to eventsin
    delegate method OwnStanza to eventsin
    delegate method Redaction to eventsin
    delegate method Refusal to eventsin
    delegate method RoomOfSession to eventsin
    delegate method Sealed to eventsin
    delegate method ShareOf to eventsin
    delegate method VerificationEvent to eventsin
    delegate method decryptForwarded to eventsin
    delegate method decryptRoom to eventsin

    constructor args {
        $self configurelist $args
        package require tacky::xmpp::matrix
        package require tacky::xmpp::megolm
        set client $options(-client)
        set store [$client store]
        install olmrows using tacky_matrix_rows $self.rows -client $client -matrix $self
        $self Enrol
        # No Olm in the build (protocols.mk WITH_OLM, since 1.3.0, or no binding
        # to be had): the module is inert, Enabled 0 whatever the setting.
        set Crypto [expr {[::tacky::core::build::has olm] && ![catch {package require tacky::olm}]}]
        install olmdevice using tacky_matrix_device $self.device -client $client -matrix $self -rows $olmrows \
            -crosssigning $self.crosssign -olmusers $self.users
        install bridge using tacky_matrix_bridge $self.bridge -client $client -matrix $self
        install keypool using tacky_matrix_pool $self.pool -client $client -matrix $self -rows $olmrows \
            -olmdevice $self.device
        install keyclaims using tacky_matrix_claims $self.claims -client $client -matrix $self -rows $olmrows \
            -olmdevice $self.device -keypool $self.pool -olmusers $self.users
        install olmsessions using tacky_matrix_olmsessions $self.olmsessions -client $client -matrix $self -rows $olmrows \
            -olmdevice $self.device -keypool $self.pool -keyclaims $self.claims -todevices $self.todevice \
            -olmusers $self.users
        install todevices using tacky_matrix_todevice $self.todevice -client $client -matrix $self -rows $olmrows \
            -olmdevice $self.device -olmsessions $self.olmsessions -verifications $self.verification \
            -olmusers $self.users -keysin $self.keysin
        install verifications using tacky_matrix_verification $self.verification -client $client -matrix $self -rows $olmrows \
            -olmdevice $self.device -keyclaims $self.claims -todevices $self.todevice \
            -syncedkeys $self.secrets -crosssigning $self.crosssign -olmusers $self.users \
            -devicetrust $self.devicetrust -sendqueue $self.sendqueue
        install syncedkeys using tacky_matrix_secrets $self.secrets -client $client -matrix $self -rows $olmrows \
            -bridge $self.bridge -crosssigning $self.crosssign -olmusers $self.users
        install crosssigning using tacky_matrix_crosssign $self.crosssign -client $client -matrix $self -rows $olmrows \
            -olmdevice $self.device -syncedkeys $self.secrets -olmusers $self.users
        install olmusers using tacky_matrix_users $self.users -client $client -matrix $self -rows $olmrows \
            -olmdevice $self.device -bridge $self.bridge -todevices $self.todevice -syncedkeys $self.secrets \
            -crosssigning $self.crosssign -devicetrust $self.devicetrust
        install devicetrust using tacky_matrix_devicetrust $self.devicetrust -client $client -matrix $self -rows $olmrows \
            -olmusers $self.users
        install roomsession using tacky_matrix_roomsession $self.roomsession -client $client -matrix $self -rows $olmrows \
            -olmdevice $self.device -bridge $self.bridge -olmsessions $self.olmsessions \
            -todevices $self.todevice -olmusers $self.users -devicetrust $self.devicetrust \
            -sendqueue $self.sendqueue
        install keysin using tacky_matrix_keysin $self.keysin -client $client -matrix $self -rows $olmrows \
            -bridge $self.bridge -olmsessions $self.olmsessions -todevices $self.todevice \
            -olmusers $self.users -chatrooms $self.chatrooms -eventsin $self.eventsin
        install eventfiles using tacky_matrix_eventfiles $self.eventfiles -client $client -matrix $self -rows $olmrows \
            -bridge $self.bridge -ownevents $self.ownevents -sendqueue $self.sendqueue
        install ownevents using tacky_matrix_ownevents $self.ownevents -client $client -matrix $self -rows $olmrows \
            -bridge $self.bridge -olmusers $self.users -eventfiles $self.eventfiles -sendqueue $self.sendqueue \
            -eventsin $self.eventsin
        install chatrooms using tacky_matrix_chatrooms $self.chatrooms -client $client -matrix $self -rows $olmrows \
            -olmdevice $self.device -bridge $self.bridge -syncedkeys $self.secrets -olmusers $self.users \
            -roomsession $self.roomsession -keysin $self.keysin -sendqueue $self.sendqueue \
            -eventsin $self.eventsin
        install sendqueue using tacky_matrix_sendqueue $self.sendqueue -client $client -matrix $self -rows $olmrows \
            -olmdevice $self.device -bridge $self.bridge -verifications $self.verification \
            -olmusers $self.users -roomsession $self.roomsession -ownevents $self.ownevents \
            -chatrooms $self.chatrooms
        install eventsin using tacky_matrix_eventsin $self.eventsin -client $client -matrix $self -rows $olmrows \
            -bridge $self.bridge -keypool $self.pool -todevices $self.todevice \
            -verifications $self.verification -olmusers $self.users -keysin $self.keysin \
            -eventfiles $self.eventfiles -ownevents $self.ownevents -chatrooms $self.chatrooms \
            -sendqueue $self.sendqueue
        $self Load
        $syncedkeys HealStamps
        $client iq handler get $::tacky::xmpp::client::matrix::NSM [list $keyclaims OnNativeIq]
        $client pubsub handler $::tacky::xmpp::client::matrix::NSM -allowed [list $olmusers NotifyFrom] \
            [list $olmusers OnNodeEvent]
        $client pubsub old $::tacky::xmpp::client::matrix::NSM hand
        $client bus subscribe $self muc:<MembersChanged> [list $chatrooms OnMucMembers]
        $client bus subscribe $self muc:<RoomInfo> [list $chatrooms OnMucRoomInfo]
        $client bus subscribe $self pubsub:<OwnInfo> [list $keypool OnOwnInfo]
        # Our OMEMO identity is up (after ours at a first connect): the
        # item gets its binding (megolm-0 §8.3; nothing goes out when it
        # has it already).
        foreach ev {omemo:<SelfReady> omemo:<IdentityReady>} {
            $client bus subscribe $self $ev [list $olmdevice OnOmemoReady]
        }
        $client bus subscribe $self omemo:<ListsOut> [mymethod OnListsOut]
        $client bus subscribe $self omemo:<TrustChanged> [list $devicetrust OnOmemoTrustEvent]
        $client bus subscribe $self <Ready> [mymethod OnReady]
        $client bus subscribe $self <Disconnect> [mymethod OnDisconnect]
        $client bus subscribe $self search:<Services> [list $keypool OnServices]
        $self Advertise
        $syncedkeys watch
    }

    destructor {
        catch {$client ask forget matrix}
        catch {$client iq unhandler get $::tacky::xmpp::client::matrix::NSM}
        catch {$client bus unsubscribe $self}
        catch {$bridge destroy}
        if {$TickTimer ne ""} { tacky::clock after cancel $TickTimer }
        foreach id $Afters { tacky::clock after cancel $id }
        catch {$keypool destroy}
        catch {$olmsessions destroy}
        catch {$todevices destroy}
        catch {$keyclaims destroy}
        catch {$olmdevice destroy}
        catch {$verifications destroy}
        catch {$syncedkeys destroy}
        catch {$crosssigning destroy}
        catch {$olmusers destroy}
        catch {$devicetrust destroy}
        catch {$roomsession destroy}
        catch {$keysin destroy}
        catch {$eventfiles destroy}
        catch {$ownevents destroy}
        catch {$chatrooms destroy}
        catch {$sendqueue destroy}
        catch {$eventsin destroy}
        # Last: what is above may read a row.
        catch {$olmrows destroy}
    }

    # =====================================================================
    # Persistence
    # =====================================================================

    # The rows, and what is made of them here: which room a chat is, the Olm
    # account.
    method Load {} {
        $olmrows Load
        $chatrooms Load
        if {$Crypto} { $olmdevice Load }
    }

    # The stream's number: an answer to one that is gone says another.
    method Stream {} { return $PoolGen }

    # SCRIPT (a method and its arguments) once the event loop is idle, its
    # id kept so the module's end cancels it.
    method Later {args} {
        set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
        lappend Afters [tacky::clock after idle [list {*}[mymethod {*}$args]]]
    }

    # The same for a part's method: CMD whole.
    method LaterDo {cmd} {
        set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
        lappend Afters [tacky::clock after idle [list {*}$cmd]]
    }

    # Whether CMD, a publish of ours, is kept for later: a new device's OMEMO
    # lists go out first (omemo FirstListing). What we publish at a first
    # sign-in is more than they are, and until they are out nobody can write
    # to the device.
    variable Behind {}
    method WaitsBehind {cmd} {
        if {![$client has omemo] || ![$client omemo FirstListing]} { return 0 }
        if {$cmd ni $Behind} { lappend Behind $cmd }
        return 1
    }
    method OnListsOut {args} {
        set cmds $Behind
        set Behind {}
        foreach cmd $cmds { {*}$cmd }
    }

    # And one MS from now.
    method AfterDo {ms cmd} {
        set Afters [lmap id $Afters { if {$id ni [tacky::clock after info]} continue; set id }]
        lappend Afters [tacky::clock after $ms $cmd]
    }

    # VALUE kept for a callback: the token it goes by.
    method Hold {value} {
        set tok h[incr HeldSeq]
        dict set Held $tok $value
        return $tok
    }
    # The value under TOK, let go.
    method Take {tok} {
        set v [dict getdef $Held $tok ""]
        dict unset Held $tok
        return $v
    }
    # The value under TOK, kept on.
    method Peek {tok} { dict getdef $Held $tok "" }
    # A callback by token: CMD called with the held value in place of TOK.
    method ViaTo {cmd tok args} { {*}$cmd [$self Take $tok] {*}$args }

    # =====================================================================
    # Settings and predicates
    # =====================================================================

    method Enabled {} {
        if {!$Crypto} { return 0 }
        set v ""
        catch {set v [tacky_setting_get $client olm_enabled 1]}
        expr {$v ne "0"}
    }

    method Advertise {} {
        # megolm/0 needs no gateway: in our caps, with its node's +notify,
        # while the module is on.
        set nsm $::tacky::xmpp::client::matrix::NSM
        if {[$self Enabled]} {
            $client caps addFeature $nsm
            $client caps addFeature ${nsm}+notify
        } else {
            $client caps removeFeature $nsm
            $client caps removeFeature ${nsm}+notify
        }
        $bridge advertise
    }

    method OnSetting {key value} {
        if {$key ne "olm_enabled"} return
        $self Advertise
        if {![$self Enabled] || !$Live} return
        # (A device first switched on in mid-session has no Olm account yet.)
        $self StartNative
        $bridge start
    }

    proc Bare {chat} {
        regsub {\?join$} $chat {} chat
        return [jid norm [jid bare $chat]]
    }

    # Why nothing goes to CHAT, of which the bridge says `wait`.
    method WhyShut {chat} {
        set why [$bridge shut $chat]
        if {$why ne ""} { return $why }
        string cat "this encrypted chat went through a gateway that is not the account's; not sent in the clear"
    }

    # What joins Megolm's chats to another network (bridge.tcl).
    component bridge -public bridge

    # Whether CHAT is, or may be, a chat of another network's: `claims` for
    # those with two ways to go. Unsaid it is not XMPP's own.
    method IsMatrix {chat} { expr {[$bridge claims $chat] ne "0"} }

    # Whether the room/ row R is of a room between XMPP accounts. `native 1` is
    # the only proof of one: a gateway's row has no such field.
    proc RowOurs {r} { string is true -strict [dict getdef $r native 0] }


    # A room's JID on the gateway (!id%srv or #alias%srv), as against a user's.
    proc RoomShaped {bare} {
        expr {[string index $bare 0] in {! #}}
    }


    # Whether `message send` on the chat goes through Send: the room is known
    # to be encrypted, or the chat is a DM with no room yet that we would
    # create encrypted (matrix_encrypt_dms).
    method Routes {chat} {
        if {![$self Enabled]} { return 0 }
        switch -- [$bridge claims $chat] {
            0 { return [$chatrooms IsMegolm $chat] }
            wait { return 1 }
        }
        set b [Bare $chat]
        set room [$chatrooms RoomOf $b]
        if {$room ne ""} {
            set r [$olmrows Get room/$room]
            # (Another room than the encrypted one we knew: the send is the
            # queue's all the same, which refuses it, Plain.)
            if {$r ne ""} { return [expr {[$chatrooms RoomSealed $room $b] || [$chatrooms ChatWasEncrypted $b]}] }
            # A room known only by the Megolm session of a carbon of ours
            # (Open: our own event names no room) has no row yet: it is
            # encrypted, which a session in it says. Until 1.3.0 such a
            # chat counted as plain, and a device that had read our other
            # device's sends alone wrote into it in the clear.
            if {[llength [$olmrows Keys megolm_in/$room/*]]} { return 1 }
        }
        # Known by its lines alone (its room's row is not here).
        if {[$chatrooms ChatWasEncrypted $b]} { return 1 }
        return [$bridge begins $chat]
    }


    # =====================================================================
    # Connection and discovery
    # =====================================================================

    method OnReady {args} {
        set Live 1
        $todevices start
        $olmusers start
        $sendqueue start
        $chatrooms start
        $keysin start
        $roomsession start
        $syncedkeys start
        $olmdevice start
        $crosssigning start
        $keyclaims start
        incr PoolGen
        $keypool start
        if {![$self Enabled]} return
        $self StartNative
    }

    method OnDisconnect {args} {
        set Live 0
        set Behind {}
        $olmdevice stop
        $olmusers stop
        $sendqueue stop
        $chatrooms stop
        $keysin stop
        $roomsession stop
        $syncedkeys stop
        if {$TickTimer ne ""} { tacky::clock after cancel $TickTimer; set TickTimer "" }
        $crosssigning stop
        $keypool stop
        $keyclaims stop
    }

    # The MXID a gateway user's bare JID names, "" for a JID of no such shape
    # (megolm-0 §1.1, tacky::xmpp::megolm).
    proc JidMxid {b} { ::tacky::xmpp::megolm::gateway_user_id $b }

    # Whether the account speaks Matrix here: a gateway pinned or
    # seen to speak the protocol, or cross-signing seeds or verified users
    # kept. Only then are its 1.3.10 lists read to move them into the sync
    # store (MoveOrSync): an account that never had a Matrix gateway has no
    # such nodes to ask for, and is asked them when it first finds one
    # (Start).
    method InUse {} {
        if {![$self Enabled]} { return 0 }
        # megolm/0 needs no gateway, but an account that has never had a
        # Megolm chat, a verified user or a second device has nothing in
        # these lists and no need of cross-signing yet: they are read when
        # it first does (WantLists).
        expr {[$bridge present] || [$olmrows Get xsign] ne "" || [llength [$olmrows Keys xsign_verified/*]]
            || [$olmrows KeyCount room] > 0
            || [dict getdef [$olmrows Get user/[$olmrows OwnMxid]] master ""] ne ""
            || [llength [$olmrows Keys device/[$olmrows OwnMxid]/*]] > 1}
    }

    method ScheduleTick {} {
        if {$TickTimer ne ""} { tacky::clock after cancel $TickTimer }
        set TickTimer [tacky::clock after 60000 [mymethod Tick]]
    }

    method Tick {{now ""}} {
        set TickTimer ""
        if {$now eq ""} { set now [tacky::clock milliseconds] }
        $verifications minute $now
        $todevices AsideDue $now
        $keysin AskDue
        $olmdevice minute $now
        if {$Live} { $self ScheduleTick }
    }

    # =====================================================================
    # The wire
    # =====================================================================

    # An iq; CMD hears {ok STANZA} or {error {cond app text}}. ARGS: more
    # for `iq request` (-timeout).
    method Iq {kind to payload cmd args} {
        $client iq request -type $kind -to $to -payload $payload \
            -command [mymethod OnIqAnswer $cmd] {*}$args
    }

    method OnIqAnswer {cmd stanza} {
        if {[xsearch $stanza -get @type] eq "result"} {
            {*}$cmd ok $stanza
            return
        }
        {*}$cmd error [$self ErrorOf $stanza]
    }

    method ErrorOf {stanza} {
        set cond unknown
        set app ""
        set text ""
        set err [xsearch $stanza error -get node]
        if {$err ne ""} {
            foreach ch [dict getdef $err children {}] {
                set ns [dict getdef $ch ns ""]
                if {$ns eq $::tacky::xmpp::client::matrix::NS_STANZAS} {
                    if {[dict get $ch tag] eq "text"} {
                        set text [xsearch $ch -get body]
                    } else {
                        set cond [dict get $ch tag]
                    }
                } elseif {$ns eq $::tacky::xmpp::client::matrix::NS} {
                    set app [dict get $ch tag]
                }
            }
        }
        list $cond $app $text
    }

    proc ErrorText {e} {
        lassign $e cond app text
        set out $cond
        if {$app ne ""} { append out " ($app)" }
        if {$text ne ""} { append out ": $text" }
        return $out
    }

    proc Ignore {args} {}

    # =====================================================================
    # What an Olm message says
    # =====================================================================

    # {*}CMD ROOM USER DEVICE CONTENT hears of every call's media key that came
    # out of Olm, from the device whose Olm session brought it, and answers 1
    # for one of OWNER's calls. CMD "": OWNER hears no more.
    method CallKeys {owner cmd} {
        if {$cmd eq ""} { dict unset KeyTakers $owner } else { dict set KeyTakers $owner $cmd }
    }
    variable KeyTakers {}

    # What the Olm message PLAIN of SENDER's device DEV (row D) says to us
    # (ID our identity): the five checks, then its type's work.
    method OlmSays {sender dev d plain id} {
        set p [::tacky::xmpp::matrix::olm_check [encoding convertfrom utf-8 $plain] $sender \
            [dict get $d ed25519] [$olmrows OwnMxid] [dict get $id ed25519]]
        set etype [::tacky::xmpp::matrix::jval $p type]
        set c [::tacky::xmpp::matrix::jget $p content]
        switch -glob -- $etype {
            m.room_key { $keysin OnRoomKey $sender $dev $d $c 0 }
            m.forwarded_room_key { $keysin OnForwardedKey $sender $dev $d $c }
            m.room_key_request { $keysin OnKeyRequest $sender $dev $c }
            m.room_key.withheld { $keysin OnWithheld $sender $c }
            m.key.verification.* { $verifications SasToDevice $etype $sender $c }
            io.element.call.encryption_keys - m.rtc.encryption_key {
                # A call's media key (megolm-0 §9): only ever taken here, out
                # of Olm; one sent in the clear reaches OnToDevice's default
                # and is dropped. Whose call it is of is known by the room id
                # it names (CallKeys); nobody's is the bridge's.
                set room [::tacky::xmpp::matrix::jval $c room_id]
                dict for {owner cmd} $KeyTakers {
                    if {[catch {{*}$cmd $room $sender $dev $c} mine]} {
                        jlog warn "matrix: a call key $owner was asked about: $mine"
                    } elseif {$mine eq "1"} {
                        return
                    }
                }
                $bridge callKey $sender $dev $c
            }
            m.dummy {}
            default { jlog debug "matrix: an Olm $etype from $sender ignored" }
        }
    }


    # The nick a room's row stands under.
    proc RowNick {row} { jid resource [dict get $row from_jid] }

    # =====================================================================
    # Rooms
    # =====================================================================

    method SessionEnd {room} { $roomsession Ends $room }
    # Whether JID is of DOMAIN.
    proc IsAt {jid domain} { expr {$jid ne "" && ![catch {jid norm [jid domain $jid]} d] && $d eq $domain} }

    # Whether the trust of the device/ row D rests on compared codes: ours or
    # his, a chain to a master key that was, or the bound OMEMO device's
    # comparison. Not `manual`, the user's word alone; nor `omemo`, whose
    # device may have been trusted by a tap of before 1.4.0 (BindingOf).
    proc Compared {d} {
        expr {[dict getdef $d trust ""] eq "verified"
            && [dict getdef $d verified_by ""] in {sas master compared omemo_compared}}
    }

    # Whether the user took back the trust of our own device D (or blocked
    # it), marked by hand since or not: our signing key's signature gives it
    # none back, a new comparison does.
    proc TakenBack {d} { expr {[dict getdef $d verified_by ""] in {user remarked}} }

    proc Members {r} {
        set out {}
        dict for {m st} [dict getdef $r members {}] {
            if {$st in {join invite}} { lappend out $m }
        }
        return $out
    }


    proc EventNode {stanza} {
        lindex [xsearch $stanza event -ns $::tacky::xmpp::client::matrix::NS] 0
    }

    proc ToDeviceNode {stanza} {
        lindex [xsearch $stanza to-device -ns $::tacky::xmpp::client::matrix::NSM] 0
    }

    # A stanza's namespace, jabber:client when it names none (its raw_xml
    # is parsed again for a decryption in place).
    proc StanzaNs {stanza} {
        set ns [dict getdef $stanza ns ""]
        if {$ns eq ""} {string cat jabber:client} else {string cat $ns}
    }

    proc Node {tag attrs children {body ""} {ns ""}} {
        dict create tag $tag attrs $attrs children $children body $body tail {} ns $ns
    }

    # The stanza's children kept beside an opened event: routing and the
    # server's (delay, stanza-id, the gateway's p1:matrix, markers).
    proc Kept {stanza} {
        set out {}
        foreach c [dict get $stanza children] {
            set ns [dict getdef $c ns ""]
            set tag [dict get $c tag]
            if {$tag in {body event encryption store origin-id} } continue
            if {$ns in {urn:xmpp:delay urn:xmpp:sid:0 p1:matrix http://jabber.org/protocol/muc#user
                        urn:xmpp:occupant-id:0 urn:xmpp:hints}} { lappend out $c }
        }
        return $out
    }

    # =====================================================================
    # The chat list and the state of a chat
    # =====================================================================

    # ChatEntry.matrix: {encrypted trust} on a Matrix chat, "" on any other.
    method entryOf {chat} {
        if {![$self Enabled]} { return "" }
        $self EntryNow $chat
    }


    # Whether a chat is shown as encrypted: its room's row R says so, or, of a
    # gateway's, what else is kept (KeptSealed).
    method ShownSealed {jid r} {
        expr {($r ne "" && [dict getdef $r encrypted 0]) || ([$bridge claims $jid] eq "1" && [$chatrooms KeptSealed $jid])}
    }

    method EmitState {jid} {
        set room [$chatrooms RoomOf $jid]
        set r [expr {$room eq "" ? "" : [$olmrows Get room/$room]}]
        set enc [$self ShownSealed $jid $r]
        $client emit matrix <State> -jid $jid -encrypted $enc \
            -attention [expr {$room eq "" ? 0 : [$devicetrust Attention $room]}]
        set chat [if {$r ne "" ? ![dict getdef $r direct 1] : [RoomShaped $jid]} {string cat "$jid?join"} else {string cat $jid}]
        catch {$client chatlist EmitEntry $chat}
    }

    # Any chat with a bare JID can be asked about (megolm-0 §5.1).
    method NeedJid {jid} {
        if {[catch {Bare $jid} b] || [string first @ $b] < 0} {
            return -code error -errorcode {MATRIX NO_CHAT} "$jid is no chat"
        }
    }

    # =====================================================================
    # https://ns.another.im/megolm/0 (docs/protocol/megolm-0.md): the
    # transport between XMPP accounts, no gateway in it. Keys in PEP,
    # to-device as messages to the bare JID, one-time keys by a claim,
    # rooms from the chat itself.
    # =====================================================================

    # The session is up: the device made sure of, its item published, the
    # account's lists and our own node read.
    method StartNative {} {
        if {!$Live || ![$self Enabled]} return
        if {![$olmdevice EnsureDevice]} return
        $syncedkeys WantLists
        if {$TickTimer eq ""} { $self ScheduleTick }
        $olmdevice PublishDevice
        $crosssigning PublishSigning
        if {![$olmusers OwnRead]} { $olmusers QueryOwn }
        $todevices Work
        # Our devices verified while no stream was up, or whose requests
        # were not all answered.
        foreach dev [$keysin KeyHolders] { if {[llength [$olmrows Keys asked/$dev/*]]} { $keysin AnswerAsked $dev } }
        $keysin AskAnew
        $keysin AskDue
        $keysin RefileSoon
        $sendqueue begin
    }


    # ---- for a call's keys (megolm-0 §9; muxvoice.tcl) -------------------------------

    # A call's key content Olm-encrypted to DEVS, a flat list {mxid device
    # mxid device ...}; CMD hears two lists, SendOlm's: UNREACHED (the
    # devices with no Olm session to reach them by) and FAILED (those whose
    # <to-device/> was refused, or that are to have none, CallKeyGoes), each a
    # flat {mxid device ...}. The one way out of such a key: nobody else seals it.
    method SendCallKey {devs room content cmd} {
        set to {}
        set not {}
        foreach {m d} $devs {
            if {[$devicetrust CallKeyGoes $m $d]} {
                lappend to $m $d
            } else {
                jlog inform "matrix: no call key to $d of $m: blocked, or the user's identity changed"
                lappend not $m $d
            }
        }
        if {![llength $to]} { {*}$cmd {} $not; return }
        $olmsessions SendOlm $to io.element.call.encryption_keys $content [list $self CallKeySent $cmd $not]
    }
    method CallKeySent {cmd not unreached {failed {}}} { {*}$cmd $unreached [concat $not $failed] }

    # =====================================================================
    # Wire methods
    # =====================================================================

    tackymethod state {args} {
        set jid [dict get $args -jid]
        $self NeedJid $jid
        set room [$chatrooms RoomOf $jid]
        set r [expr {$room eq "" ? "" : [$olmrows Get room/$room]}]
        set members {}
        set reason ""
        set gw [expr {[$bridge claims $jid] eq "1"}]
        # (With Megolm off nothing else may have asked: a <State> follows
        # where the gateway says that it is encrypted.)
        if {$gw} { catch {$client ask of sealUnsaid $jid} }
        if {[$bridge claims $jid] eq "0" && [$self Enabled] && [$olmdevice Acc] ne ""} {
            # A chat between XMPP accounts: who it would be shared with now,
            # their nodes read meanwhile (a <Members> follows what they say).
            set nf [$chatrooms NativeFacts $jid]
            set reason [dict get $nf reason]
            if {$r eq ""} {
                set room [dict get $nf id]
                set r [dict create direct [dict get $nf direct] members [dict get $nf members] native 1]
            }
            set stale {}
            set now [tacky::clock milliseconds]
            foreach m [Members $r] {
                set u [$olmrows Get user/$m]
                if {$u eq "" || $now - [dict getdef $u fetched_at 0] > $::tacky::xmpp::client::matrix::QUERY_MAX_AGE_MS} {
                    lappend stale $m
                }
            }
            foreach m [concat {*}[$olmusers StaleOf [Members $r] 1]] { if {$m ni $stale} { lappend stale $m } }
            if {$Live && [llength $stale]} { $olmusers Query $stale [mymethod OnStateQueried [Bare $jid]] }
            if {$reason eq ""} {
                foreach m [Members $r] {
                    if {$m ne [$olmrows OwnMxid] && ![llength [$olmusers DevicesOf $m]]} { set reason no_devices }
                }
            }
        }
        if {$gw && $r ne "" && $Live && [$self Enabled]} {
            # A gateway's: who changed while we were away is found here too.
            set stale [concat {*}[$olmusers StaleOf [Members $r] 1]]
            if {[llength $stale]} { $olmusers Query $stale [mymethod OnStateQueried [Bare $jid]] }
        }
        if {$r ne ""} { foreach m [Members $r] { lappend members [$devicetrust MemberView $m] } }
        set own [$olmrows Get device/[$olmrows OwnMxid]/[$olmrows OwnDevice]]
        dict create jid [Bare $jid] room_id $room \
            encrypted [$self ShownSealed $jid $r] \
            algorithm [if {$r ne ""} {dict getdef $r algorithm ""}] \
            direct [expr {$r eq "" ? ![RoomShaped [Bare $jid]] : [dict getdef $r direct 0]}] \
            members $members own_device [$olmrows OwnDevice] \
            own_verified [expr {$own ne "" && [dict get $own signed_by_ssk]}] \
            attention [expr {$room eq "" || ![$olmrows Has room/$room] ? 0 : [$devicetrust Attention $room]}] \
            gateway $gw can_encrypt [expr {!$gw && $reason eq ""}] reason $reason \
            megolm_offer [expr {!$gw && $r ne "" && [dict getdef $r offer 0] && ![dict getdef $r encrypted 0]}]
    }

    method OnStateQueried {jid ok} { $client emit matrix <Members> -jid $jid }

    tackymethod set_encrypted {args} {
        set jid [dict get $args -jid]
        $self NeedJid $jid
        if {![$self Enabled]} {
            return -code error -errorcode {MATRIX NOT_READY} "Megolm is off for this account"
        }
        if {[$bridge claims $jid] eq "wait"} {
            return -code error -errorcode {MATRIX NO_USER} [$self WhyShut $jid]
        }
        if {[$bridge claims $jid] eq "0"} {
            if {[$olmdevice Acc] eq ""} {
                return -code error -errorcode {MATRIX NOT_READY} "Megolm is off for this account"
            }
            set f [$chatrooms NativeFacts $jid]
            if {[dict getdef $f channel 0]} {
                $chatrooms TakeNative $jid 1
                return ""
            }
            if {[dict get $f reason] ne ""} {
                return -code error -errorcode [list MATRIX [string toupper [dict get $f reason]]] \
                    "$jid cannot be a Megolm chat: [dict get $f reason]"
            }
            $chatrooms NativeSetEncrypted $jid [mymethod OnSetEncrypted $jid]
            return ""
        }
        $bridge begin $jid [mymethod OnSetEncrypted $jid]
        return ""
    }

    method OnSetEncrypted {jid verdict {x ""}} {
        if {$verdict ne "ok"} {
            jlog inform "matrix: encryption of $jid refused: $x"
            $client emit matrix <DecryptFailed> -jid [Bare $jid] -reason check -code encryption_refused \
                -text "Encryption could not be turned on: $x"
            # The host that waits for <State> after set_encrypted is told
            # it stayed off; `matrix state` has the reason.
            $self EmitState [Bare $jid]
            return
        }
        $self EmitState [Bare $jid]
    }

    tackymethod members {args} {
        set jid [dict get $args -jid]
        $self NeedJid $jid
        set room [$chatrooms RoomOf $jid]
        if {$room eq "" || ![$olmrows Has room/$room]} {
            if {[$bridge claims $jid] ne "0" || [$olmdevice Acc] eq ""} { return {} }
            return [lmap m [dict keys [dict get [$chatrooms NativeFacts $jid] members]] { $devicetrust MemberView $m }]
        }
        lmap m [Members [$olmrows Get room/$room]] { $devicetrust MemberView $m }
    }

    tackymethod own_keys {args} {
        set ed ""
        set curve ""
        if {[$olmdevice Acc] ne ""} {
            set id [::tacky::olm account identity [$olmdevice Acc]]
            set ed [dict get $id ed25519]
            set curve [dict get $id curve25519]
        }
        set own [$olmrows Get device/[$olmrows OwnMxid]/[$olmrows OwnDevice]]
        set pub [$crosssigning XsignPublic]
        dict create mxid [$olmrows OwnMxid] device_id [$olmrows OwnDevice] ed25519 $ed curve25519 $curve \
            cross_signing_ready [expr {[llength $pub] > 0 && $own ne "" && [dict get $own signed_by_ssk]}] \
            cross_signing [$crosssigning XsignState] \
            master_key [dict getdef $pub master ""]
    }

    tackymethod request_keys {args} {
        set jid [dict get $args -jid]
        $self NeedJid $jid
        set room [$chatrooms RoomOf $jid]
        if {$room eq ""} { return "" }
        foreach k [$olmrows Keys pending/$room/*] {
            $keysin MaybeRequest $room [string range $k [string length pending/$room/] end] 1
        }
        return ""
    }

    # The server-side key backup's (matrixbackup.tcl).
    tackymethod backup_status {args} { $bridge backup Status }
    tackymethod backup_enable {args} { $bridge backup Enable }
    tackymethod backup_disable {args} { $bridge backup Disable }
    tackymethod backup_recovery_key {args} { $bridge backup RecoveryKey }
    tackymethod backup_restore {args} { $bridge backup RestoreVerb [dict getdef $args -recovery_key ""] }

    tackymethod pull {args} {
        set jid [dict getdef $args -jid ""]
        switch -- [dict get $args -event] {
            State { if {$jid ne ""} { $self EmitState [Bare $jid] } }
            Members { if {$jid ne ""} { $client emit matrix <Members> -jid [Bare $jid] } }
            Sas { $verifications tellAll }
            default {
                return -code error -errorcode {MATRIX ARG} "pull: State, Sas or Members"
            }
        }
        return ""
    }
}

# The parts, once the type is there.
source [file join [file dirname [info script]] bridge.tcl]
source [file join [file dirname [info script]] rows.tcl]
source [file join [file dirname [info script]] pool.tcl]
source [file join [file dirname [info script]] olmsessions.tcl]
source [file join [file dirname [info script]] todevice.tcl]
source [file join [file dirname [info script]] claims.tcl]
source [file join [file dirname [info script]] device.tcl]
source [file join [file dirname [info script]] verification.tcl]
source [file join [file dirname [info script]] secrets.tcl]
source [file join [file dirname [info script]] crosssign.tcl]
source [file join [file dirname [info script]] users.tcl]
source [file join [file dirname [info script]] devicetrust.tcl]
source [file join [file dirname [info script]] roomsession.tcl]
source [file join [file dirname [info script]] keysin.tcl]
source [file join [file dirname [info script]] eventfiles.tcl]
source [file join [file dirname [info script]] ownevents.tcl]
source [file join [file dirname [info script]] chatrooms.tcl]
source [file join [file dirname [info script]] sendqueue.tcl]
source [file join [file dirname [info script]] eventsin.tcl]
